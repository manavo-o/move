import AlarmKit
import SwiftUI

extension Color {
  static let ember = Color(
    uiColor: UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor(red: 1, green: 0.47, blue: 0.23, alpha: 1)
        : UIColor(red: 0.76, green: 0.24, blue: 0.04, alpha: 1)
    })
}

@main struct MoveApp: App {
  @AppStorage("followSystemAppearance") private var followSystemAppearance = false
  @State private var health = HealthExport()
  @State private var store: Store?
  private let opening = Task.detached(priority: .userInitiated) { MoveApp.makeStore() }

  #if DEBUG
    nonisolated private static var testRoutines: [Workout] {
      [
        Workout.routine(
          "Full Body",
          ["Squat", "Bench Press", "Dumbbell Row", "Shoulder Press", "Romanian Deadlift"]),
        Workout.routine(
          "Upper Body",
          [
            "Bench Press", "Lat Pulldown", "Shoulder Press", "Dumbbell Row", "Biceps Curl",
            "Triceps Pushdown",
          ]),
        Workout.routine(
          "Lower Body", ["Squat", "Leg Press", "Romanian Deadlift", "Reverse Lunge", "Glute Bridge"]),
        Workout.routine("Bodyweight", ["Push-Up", "Squat", "Reverse Lunge", "Glute Bridge"]),
      ]
    }
  #endif

  nonisolated private static func makeStore() -> Store {
    #if DEBUG
      if let key = UserDefaults.standard.string(forKey: "testJournal"),
        let id = UUID(uuidString: key)
      {
        let url = URL.temporaryDirectory.appending(path: id.uuidString)
        let seed = !UserDefaults.standard.bool(forKey: "emptyJournal")
          && !FileManager.default.fileExists(atPath: url.appendingPathExtension("sqlite").path)
        let store = Store(url: url)
        if seed { store.journal.routines = testRoutines }
        return store
      }
    #endif
    return Store()
  }
  var body: some Scene {
    WindowGroup {
      if let store {
        JournalView(store: store, health: health)
          .preferredColorScheme(followSystemAppearance ? nil : .dark)
      } else {
        ProgressView().preferredColorScheme(followSystemAppearance ? nil : .dark).task {
          let opened = await opening.value
          if opened.journal.active == nil && TimerControl.shared.timer != nil {
            TimerControl.shared.stop()
          }
          store = opened
        }
      }
    }
  }
}

private struct JournalView: View {
  @Environment(\.scenePhase) private var scenePhase
  @State private var savedWorkout = false
  @State private var showingRecap = false
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  let store: Store
  let health: HealthExport

  var body: some View {
    @Bindable var model = store
    TabView {
      Tab("Today", systemImage: "figure.strengthtraining.traditional") { Today() }
      Tab("History", systemImage: "calendar") { History() }
      Tab("Progress", systemImage: "chart.xyaxis.line") { Progress() }
    }
    .tabViewBottomAccessory(isEnabled: store.journal.active != nil || savedWorkout) {
      if let workout = store.journal.active {
        Button {
          store.presenting = true
        } label: {
          HStack {
            Image(systemName: workout.displayIcon).foregroundStyle(Color.ember)
            Text(workout.name).font(.headline).lineLimit(1)
            Spacer()
            if let timer = TimerControl.shared.timer {
              Image(systemName: timer.phase == .ringing ? "bell.fill" : timer.phase.deadline == nil ? "pause.fill" : "timer")
                .foregroundStyle(Color.ember)
              RestTime(phase: timer.phase).fixedSize()
            } else {
              Text(workout.started, style: .timer).monospacedDigit().fixedSize()
            }
            Image(systemName: "chevron.up").font(.caption.bold())
          }.padding(.horizontal).frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("Open active workout")
      } else if savedWorkout {
        Button {
          showingRecap = true
          savedWorkout = false
        } label: {
          HStack {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            ViewThatFits {
              Text("Workout saved")
              Text("Saved")
            }.font(.headline)
            Spacer()
            Text("View recap").foregroundStyle(Color.ember)
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
          }.lineLimit(1).padding(.horizontal).frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("View workout recap")
      }
    }
    .task(id: store.finishes) {
      guard store.finishes > 0 else { return }
      savedWorkout = true
      try? await Task.sleep(for: .seconds(voiceOver ? 20 : 7))
      if !Task.isCancelled { savedWorkout = false }
    }
    .onChange(of: store.journal.active?.id) {
      if store.journal.active != nil { savedWorkout = false }
    }
    .sheet(isPresented: $showingRecap) {
      if let id = store.lastFinishedID {
        NavigationStack {
          SessionDestination(id: id.uuidString, readOnly: true)
            .toolbar { Button("Done") { showingRecap = false } }
        }
      }
    }
    .sheet(isPresented: $model.presenting) {
      if let session = store.journal.active {
        ActiveEditor(session: session)
      }
    }
    .alert(
      "Journal Error",
      isPresented: Binding(get: { store.error != nil }, set: { _ in store.error = nil })
    ) {
      Button("OK") {}
    } message: {
      Text(store.error ?? "")
    }
    .modifier(WorkoutFeedback(finishedCount: store.finishes))
    .environment(store).environment(health).tint(.ember)
    .onChange(of: scenePhase, initial: true) {
      if scenePhase == .active {
        health.flush(store)
      } else {
        let token = UIApplication.shared.beginBackgroundTask()
        Task {
          await store.flushActive()
          UIApplication.shared.endBackgroundTask(token)
        }
      }
    }
    .onChange(of: store.finishes) { health.flush(store) }
  }
}

extension Workout {
  var setCount: Int { exercises.reduce(0) { $0 + $1.sets.count } }

  var displayIcon: String { icon ?? defaultIcon }

  var defaultIcon: String {
    switch name {
    case "Lower Body": "figure.step.training"
    case "Upper Body": "dumbbell.fill"
    case "Bodyweight": "figure.core.training"
    default: "figure.strengthtraining.traditional"
    }
  }
}

private struct SunPlate: View {
  private let ivory = Color(red: 1, green: 0.96, blue: 0.78)
  private let gold = Color(red: 1, green: 0.59, blue: 0.15)
  private let bronze = Color(red: 0.55, green: 0.19, blue: 0.04)

  var body: some View {
    ZStack {
      Circle().fill(LinearGradient(colors: [ivory, gold, bronze],
        startPoint: .topLeading, endPoint: .bottomTrailing))
      Circle().strokeBorder(ivory.opacity(0.85), lineWidth: 1)
      Circle().fill(LinearGradient(colors: [gold, ivory, gold],
        startPoint: .topLeading, endPoint: .bottomTrailing))
        .overlay {
          Circle().strokeBorder(LinearGradient(colors: [bronze, ivory],
            startPoint: .top, endPoint: .bottom), lineWidth: 2)
        }.padding(6)
      ForEach(0..<2, id: \.self) { side in
        Text("20 KG").font(.system(size: 8, weight: .heavy, design: .rounded))
          .tracking(0.5).foregroundStyle(bronze).shadow(color: ivory, radius: 0.5, y: 1)
          .offset(y: -21).rotationEffect(.degrees(Double(side) * 180))
        Capsule().fill(bronze.opacity(0.55)).frame(width: 3, height: 12)
          .offset(x: side == 0 ? -22 : 22)
      }
      Circle().fill(LinearGradient(colors: [ivory, gold, bronze],
        startPoint: .top, endPoint: .bottom)).frame(width: 28, height: 28)
        .shadow(color: bronze.opacity(0.6), radius: 1, y: 1)
      Circle().fill(LinearGradient(colors: [bronze, ivory, gold],
        startPoint: .top, endPoint: .bottom)).frame(width: 20, height: 20)
      Circle().fill(Color(red: 0.27, green: 0.11, blue: 0.13)).frame(width: 13, height: 13)
    }.compositingGroup().shadow(color: gold.opacity(0.8), radius: 20)
  }
}

private struct SummitSky: View {
  let progress: CGFloat
  let compact: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let height: CGFloat = compact ? 228 : 346
    let horizon = height * 0.61
    ZStack(alignment: .top) {
      LinearGradient(stops: [
        .init(color: Color(red: 0.03, green: 0.037, blue: 0.08), location: 0),
        .init(color: Color(red: 0.145, green: 0.115, blue: 0.22), location: 0.31),
        .init(color: Color(red: 0.62, green: 0.25, blue: 0.23), location: 0.55),
        .init(color: Color(red: 1, green: 0.54, blue: 0.25), location: 0.69),
        .init(color: .black, location: 1)
      ], startPoint: .top, endPoint: .bottom)
      RadialGradient(colors: [.orange.opacity(0.65), .orange.opacity(0.15), .clear],
        center: UnitPoint(x: 0.5, y: 0.59), startRadius: 12, endRadius: 177)
      Canvas { context, size in
        for i in 1...104 {
          let x = CGFloat((i * 197) % 521) / 521 * size.width
          let y = CGFloat((i * i * 23) % 541) / 541 * horizon
          let radius: CGFloat = i.isMultiple(of: 13) ? 0.95 : 0.48
          let star = CGRect(x: x, y: y, width: radius * 2, height: radius * 2)
          context.fill(Path(ellipseIn: star), with: .color(.white.opacity(0.45)))
        }
      }
      if !compact {
        ZStack {
          Circle().stroke(.white.opacity(progress > 0 ? 0.35 : 0), lineWidth: 1)
          Circle().trim(from: 0, to: progress)
            .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .animation(reduceMotion ? nil : .smooth(duration: 0.65), value: progress)
          SunPlate().padding(8)
        }.frame(width: 92, height: 92).offset(y: horizon - 75)
      }
      Canvas { context, size in
        let ridges: [[CGFloat]] = [
          [0.43,0.51,0.48,0.57,0.53,0.63,0.68,0.63,0.56,0.59,0.48,0.4,0.45],
          [0.52,0.44,0.57,0.61,0.66,0.69,0.73,0.67,0.63,0.54,0.6,0.54,0.52],
          [0.49,0.59,0.62,0.69,0.71,0.76,0.77,0.74,0.7,0.65,0.56,0.48,0.39],
          [0.42,0.53,0.65,0.71,0.78,0.82,0.84,0.79,0.76,0.71,0.67,0.65,0.55],
          [0.64,0.69,0.76,0.79,0.84,0.89,0.87,0.83,0.8,0.74,0.7,0.61,0.52]
        ]
        let colors = [Color(red: 0.69, green: 0.29, blue: 0.22),
          Color(red: 0.43, green: 0.19, blue: 0.21), Color(red: 0.23, green: 0.11, blue: 0.16),
          Color(red: 0.105, green: 0.066, blue: 0.105), Color.black]
        for (layer, ridge) in ridges.enumerated() {
          var path = Path()
          path.move(to: CGPoint(x: 0, y: size.height))
          for sample in 0...360 {
            let position = CGFloat(sample) / 30
            let i = min(11, Int(position))
            let level = ridge[i] + (ridge[i + 1] - ridge[i]) * (position - CGFloat(i))
            let phase = CGFloat(sample + layer * 41)
            let noise = sin(phase * 0.29) * 1.7 + sin(phase * 0.83) + sin(phase * 2.31) * 0.72
            path.addLine(to: CGPoint(x: size.width * position / 12, y: size.height * level + noise))
          }
          path.addLine(to: CGPoint(x: size.width, y: size.height))
          path.closeSubpath()
          context.fill(path, with: .linearGradient(Gradient(colors: [colors[layer], .black]),
            startPoint: CGPoint(x: 0, y: horizon), endPoint: CGPoint(x: 0, y: size.height)))
        }
      }
      LinearGradient(colors: [.clear, .black], startPoint: UnitPoint(x: 0.5, y: 0.63),
        endPoint: UnitPoint(x: 0.5, y: 0.91))
    }.frame(height: height).accessibilityHidden(true).allowsHitTesting(false)
  }
}

private struct SummitBackground: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var skyOffset: CGFloat = 0
  let progress: CGFloat
  let compact: Bool

  func body(content: Content) -> some View {
    content
      .scrollContentBackground(.hidden)
      .toolbarBackground(Color.black, for: .navigationBar)
      .toolbarBackgroundVisibility(skyOffset > 8 ? .visible : .hidden, for: .navigationBar)
      .background {
        Color.black.overlay(alignment: .top) {
          SummitSky(progress: progress, compact: compact)
            .offset(y: reduceMotion ? 0 : -skyOffset * 0.75)
            .opacity(max(0, 1 - Double(skyOffset) / (compact ? 80 : 175)))
        }.ignoresSafeArea()
      }
      .onScrollGeometryChange(for: CGFloat.self) { geometry in
        min(180, max(0, geometry.contentOffset.y + geometry.contentInsets.top)).rounded()
      } action: { _, value in
        skyOffset = value
      }
  }
}

struct Today: View {
  @Environment(\.verticalSizeClass) private var verticalSize
  private var compact: Bool { typeSize.isAccessibilitySize || verticalSize == .compact }
  @Environment(Store.self) private var store
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.scenePhase) private var scenePhase
  @State private var settings = false
  @State private var alarmAccess = AlarmManager.shared.authorizationState
  @AppStorage("dismissedSilentRestNotice") private var dismissedSilentRest = false
  @State private var revealedRoutine: UUID?
  @State private var deleting: Workout?
  @State private var workouts = [SessionRow]()
  @State private var editingSchedule = false
  @State private var draft: Workout?
  @State private var importing = false
  var journal: Journal { store.journal }
  var fallback: Workout? {
    let routines = journal.routines
    return routines.first { $0.name != store.latest?.name } ?? routines.first
  }

  var body: some View {
    NavigationStack {
      List {
        Section {
          TimelineView(.periodic(from: .now, by: 60)) { time in
            let next = journal.scheduledWorkout(from: time.date, sessions: workouts)
            if let featured = journal.active ?? next?.workout ?? fallback {
              ScheduleCard(content: feature(featured, scheduled: next?.date)) {
                editingSchedule = true
              }
            } else {
              feature(nil, scheduled: nil)
            }
          }
          .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        }.listSectionMargins(.horizontal, 20)
        Section {
          TimelineView(.periodic(from: .now, by: 60)) { time in
            Week(date: time.date, journal: journal, workouts: $workouts) { editingSchedule = true }
          }
          .contextMenu { scheduleAction }
          .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        }.listSectionMargins(.horizontal, 20)
        Section {
          ForEach(journal.routines) { routine in
            Button { draft = routine } label: {
              HStack(spacing: 14) {
                if !typeSize.isAccessibilitySize {
                  Image(systemName: routine.displayIcon).font(.title3.weight(.medium))
                    .frame(width: 42, height: 42)
                    .background(Color.ember.opacity(0.1), in: .rect(cornerRadius: 13))
                    .foregroundStyle(Color.ember).accessibilityHidden(true)
                    .opacity(revealedRoutine == routine.id ? 0 : 1)
                }
                VStack(alignment: .leading, spacing: 3) {
                  Text(routine.name).font(.headline).foregroundStyle(.primary)
                  Text(summary(routine, stacked: typeSize.isAccessibilitySize))
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .offset(x: revealedRoutine == routine.id ? (typeSize.isAccessibilitySize ? 82 : 14) : 0)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                  .opacity(revealedRoutine == routine.id ? 0 : 1)
                  .accessibilityHidden(true)
              }.padding(.leading, typeSize.isAccessibilitySize ? 0 : 14).contentShape(Rectangle())
            }
            .buttonStyle(RoutineButtonStyle())
            .listRowSeparator(.hidden)
            .swipeActions(allowsFullSwipe: false) {
              Button("Delete", systemImage: "trash") { deleting = routine }.tint(.red)
            } onPresentationChanged: { visible in
              if visible { revealedRoutine = routine.id }
              else if revealedRoutine == routine.id { revealedRoutine = nil }
            }
            .contextMenu { scheduleAction }
          }
          Button("New Routine", systemImage: "plus") { draft = .routine("", []) }
            .listRowSeparator(.hidden)
        } header: {
          let header =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout())
          header {
            Text("Routines").font(.title2.bold()).foregroundStyle(Color.primary)
            if !typeSize.isAccessibilitySize { Spacer() }
            Button("Import", systemImage: "square.and.arrow.down") { importing = true }.font(
              .subheadline
            ).frame(minHeight: 44).contentShape(Rectangle())
          }.textCase(nil).listRowInsets(.horizontal, 4)
        }.listSectionMargins(.horizontal, 20)
        if journal.rest > 0, alarmAccess == .denied, !dismissedSilentRest,
          let url = URL(string: UIApplication.openSettingsURLString)
        {
          Section {
            let stacked = typeSize >= .xxLarge
            let layout = stacked
              ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
              : AnyLayout(HStackLayout(spacing: 8))
            layout {
              Label("Silent rest timers", systemImage: "bell.slash")
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
              HStack(spacing: 4) {
                Link(destination: url) {
                  Text("Settings").font(.subheadline.bold())
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color.ember.opacity(0.12), in: Capsule())
                    .frame(minHeight: 44)
                }
                .accessibilityLabel("Open Settings")
                .accessibilityHint("Allow alarms so your timer rings when your phone is locked.")
                if stacked { Spacer() }
                Button {
                  dismissedSilentRest = true
                } label: {
                  Image(systemName: "xmark").font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary).frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }.accessibilityLabel("Dismiss reminder")
              }
            }.buttonStyle(.borderless)
              .listRowInsets(.vertical, 4)
              .listRowInsets(.trailing, 6)
          }
        }
      }
      .modifier(SummitBackground(
        progress: min(1, CGFloat(workouts.count) / CGFloat(max(1, journal.goal))), compact: compact))
      .environment(\.colorScheme, .dark)
      .toolbarColorScheme(.dark, for: .navigationBar)
      .toolbarColorScheme(.dark, for: .tabBar)
      .scrollEdgeEffectStyle(.hard, for: .bottom)
      .scrollIndicators(.hidden, axes: .vertical)
      .listSectionSpacing(10)
      .onChange(of: scenePhase) {
        if scenePhase == .active { alarmAccess = AlarmManager.shared.authorizationState }
      }
      .onChange(of: alarmAccess, initial: true) {
        if alarmAccess == .authorized { dismissedSilentRest = false }
      }
      .onChange(of: journal.rest) {
        if journal.rest == 0 { dismissedSilentRest = false }
      }
      .task {
        for await access in AlarmManager.shared.authorizationUpdates {
          alarmAccess = access
        }
      }
      .contentMargins(.top, 6, for: .scrollContent)
      .contentMargins(.bottom, 24, for: .scrollContent)
      .sheet(isPresented: $editingSchedule) {
        ScheduleEditor(schedule: journal.schedule ?? [:], routines: journal.routines) {
          store.journal.schedule = $0.isEmpty ? nil : $0
        }
      }
      .navigationTitle("Today")
      .toolbarTitleDisplayMode(.inlineLarge)
      .navigationSubtitle(Date.now.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
      .toolbar {
        ToolbarItemGroup(placement: .topBarTrailing) {
          Button("Settings", systemImage: "gearshape") { settings = true }
          if !journal.routines.isEmpty && journal.active == nil {
            Button("Empty Workout", systemImage: "plus") { store.start(.routine("Workout", [])) }
          }
        }
      }
      .alert(
        "Delete routine?",
        isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
        presenting: deleting
      ) { routine in
        Button("Delete", role: .destructive) {
          store.journal.removeRoutine(routine.id)
        }
        Button("Cancel", role: .cancel) {}
      } message: { routine in
        Text("Delete \(routine.name)? Completed workouts will stay in History.")
      }
      .fullScreenCover(isPresented: $settings) { SettingsView() }
      .sheet(item: $draft, onDismiss: store.presentPendingWorkout) { RoutineSheet(original: $0) }
      .sheet(isPresented: $importing, onDismiss: store.presentPendingWorkout) { ImportView() }
    }
  }

  private var scheduleAction: some View {
    Button("Edit Schedule", systemImage: "calendar") { editingSchedule = true }
  }

  private func feature(_ featured: Workout?, scheduled: Date?) -> some View {
    let active = journal.active != nil
    let action = active ? "Resume" : featured == nil ? "Empty Workout" : "Start Workout"
    return VStack(spacing: 5) {
      Group {
        if active {
          Text("In Progress")
        } else if featured == nil {
          Text("Get Started")
        } else if let scheduled {
          let format = Calendar.current.isDateInToday(scheduled)
            ? Date.FormatStyle.dateTime.weekday(.wide) : .dateTime.weekday(.abbreviated).month(.abbreviated).day()
          Text("Up Next · \(scheduled.formatted(format))")
        } else {
          Text("Up Next")
        }
      }.font(.subheadline.bold()).tracking(0.6).foregroundStyle(Color(red: 1, green: 0.76, blue: 0.54))
      Text(featured?.name ?? (store.latest == nil ? "First workout" : "New workout"))
        .font(.system(.largeTitle, design: .rounded, weight: .bold))
        .lineLimit(typeSize.isAccessibilitySize ? nil : 2).minimumScaleFactor(0.8)
      Group {
        if let featured {
          if active && featured.setCount == 0 {
            Text("Add your first exercise.")
          } else if active {
            if let next = featured.exercises.first(where: { $0.sets.contains { !$0.done } }) {
              Text("Next · \(next.name)").lineLimit(2)
            } else {
              Text("Ready to finish")
            }
            let unit = featured.setCount == 1 ? "set" : "sets"
            Text("\(featured.completedCount) of \(featured.setCount) \(unit) done")
          } else {
            Text(summary(featured))
          }
        } else {
          Text("Add exercises as you go, or build a routine below.")
        }
      }.font(.subheadline).foregroundStyle(.white.opacity(0.8))
      Button {
        store.start(featured ?? .routine("Workout", []))
      } label: {
        Label(typeSize >= .accessibility2 && !active ? "Start" : action, systemImage: "play.fill")
          .font(.headline).lineLimit(1).minimumScaleFactor(0.75)
          .accessibilityLabel(action)
      }.buttonStyle(.borderedProminent).controlSize(.large).tint(.white).foregroundStyle(.black)
        .padding(.top, typeSize.isAccessibilitySize ? 2 : 12)
    }
    .foregroundStyle(.white)
    .multilineTextAlignment(.center)
    .padding(.horizontal, 12).padding(.bottom, 6)
    .frame(maxWidth: .infinity)
    .padding(.top, compact ? 38 : 122)
  }
}

private struct ScheduleCard<Content: View>: UIViewRepresentable {
  let content: Content
  let edit: () -> Void

  private var configuration: UIHostingConfiguration<Content, EmptyView> {
    UIHostingConfiguration { content }.margins(.all, 0)
  }

  func makeCoordinator() -> Coordinator { Coordinator(edit: edit) }

  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    let hosted = configuration.makeContentView()
    hosted.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(hosted)
    NSLayoutConstraint.activate([
      hosted.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      hosted.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      hosted.topAnchor.constraint(equalTo: view.topAnchor),
      hosted.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    context.coordinator.hosted = hosted
    view.addInteraction(UIContextMenuInteraction(delegate: context.coordinator))
    return view
  }

  func updateUIView(_ view: UIView, context: Context) {
    context.coordinator.hosted?.configuration = configuration
    context.coordinator.edit = edit
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, uiView: UIView, context: Context
  ) -> CGSize? {
    guard let width = proposal.width else { return nil }
    return uiView.systemLayoutSizeFitting(
      CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel)
  }

  final class Coordinator: NSObject, UIContextMenuInteractionDelegate {
    weak var hosted: (UIView & UIContentView)?
    var edit: () -> Void

    init(edit: @escaping () -> Void) { self.edit = edit }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [edit] _ in
        let action = UIAction(title: "Edit Schedule", image: UIImage(systemName: "calendar")) { _ in
          edit()
        }
        return UIMenu(children: [action])
      }
    }

    private func preview(_ interaction: UIContextMenuInteraction) -> UITargetedPreview? {
      guard let view = interaction.view else { return nil }
      let parameters = UIPreviewParameters()
      parameters.backgroundColor = .clear
      parameters.visiblePath = UIBezierPath(roundedRect: view.bounds, cornerRadius: 26)
      guard let snapshot = view.snapshotView(afterScreenUpdates: false) else { return nil }
      let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
      let target = UIPreviewTarget(container: view, center: center)
      return UITargetedPreview(view: snapshot, parameters: parameters, target: target)
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
      highlightPreviewForItemWithIdentifier identifier: NSCopying
    ) -> UITargetedPreview? { preview(interaction) }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
      dismissalPreviewForItemWithIdentifier identifier: NSCopying
    ) -> UITargetedPreview? { preview(interaction) }
  }
}

private struct RoutineButtonStyle: PrimitiveButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .gesture(RoutineTap(activate: configuration.trigger))
      .accessibilityRepresentation {
        Button(action: configuration.trigger) { configuration.label }.buttonStyle(.plain)
      }
  }
}

private struct RoutineTap: UIGestureRecognizerRepresentable {
  let activate: () -> Void

  final class Tap: UITapGestureRecognizer {
    private var start = CGPoint.zero

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
      start = touches.first?.location(in: nil) ?? .zero
      super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
      if let point = touches.first?.location(in: nil),
        hypot(point.x - start.x, point.y - start.y) > 10
      {
        state = .failed
      } else {
        super.touchesMoved(touches, with: event)
      }
    }
  }

  func makeUIGestureRecognizer(context: Context) -> Tap { Tap() }

  func handleUIGestureRecognizerAction(_ recognizer: Tap, context: Context) {
    if recognizer.state == .ended { activate() }
  }
}

private struct ScheduleEditor: View {
  @Environment(\.dismiss) private var dismiss
  @State var schedule: [Int: UUID]
  let routines: [Workout]
  let save: ([Int: UUID]) -> Void

  var body: some View {
    let calendar = Calendar.current
    NavigationStack {
      Form {
        Section {
          ForEach(0..<7) { offset in
            let day = (calendar.firstWeekday - 1 + offset) % 7 + 1
            Picker(calendar.standaloneWeekdaySymbols[day - 1], selection: $schedule[day]) {
              Text("Rest").tag(UUID?.none)
              ForEach(routines) { routine in
                Text(routine.name).tag(Optional(routine.id))
              }
            }
          }
        } footer: {
          Text("Your schedule repeats each week. Leave every day on Rest to use automatic suggestions.")
        }
      }
      .navigationTitle("Weekly Schedule")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") {
            save(schedule)
            dismiss()
          }
        }
      }
    }
  }
}

func summary(_ workout: Workout, stacked: Bool = false) -> String {
  let n = workout.exercises.count
  let sets = workout.setCount
  let exercises = "\(n) \(n == 1 ? "exercise" : "exercises")"
  let count = "\(sets) \(sets == 1 ? "set" : "sets")"
  return exercises + (stacked ? "\n" : " · ") + count
}

struct Week: View {
  @ScaledMetric private var diameter: CGFloat = 37
  @Environment(\.dynamicTypeSize) private var typeSize
  let date: Date
  let journal: Journal
  @Environment(Store.self) var store
  @Binding var workouts: [SessionRow]
  let editSchedule: () -> Void
  var body: some View {
    let calendar = Calendar.current
    let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date
    VStack(spacing: 8) {
      let stacked = typeSize >= .xxLarge
      let count = Text("\(workouts.count) of \(journal.goal) workouts")
        .foregroundStyle(workouts.count >= journal.goal ? Color.ember : .secondary)
        .font(.subheadline).monospacedDigit()
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 4) {
          Text("Weekly Goal").font(.headline)
          Spacer(minLength: 4)
          if !stacked { count }
          Button(action: editSchedule) {
            Image(systemName: "calendar").font(.body.weight(.medium))
              .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
              .frame(width: 44, height: 44, alignment: .trailing).contentShape(Rectangle())
          }.buttonStyle(.plain).foregroundStyle(Color.ember).accessibilityLabel("Weekly Schedule")
        }
        if stacked { count }
      }.padding(.horizontal, 4)
      HStack(spacing: 0) {
        ForEach(0..<7) { i in
          let day = calendar.date(byAdding: .day, value: i, to: start) ?? date
          let today = calendar.isDate(day, inSameDayAs: date)
          let logged = workouts.contains { calendar.isDate($0.end, inSameDayAs: day) }
          let planned = journal.schedule?[calendar.component(.weekday, from: day)]
          let routine = journal.routines.first { $0.id == planned }
          let pending = routine.map { plan in
            !workouts.contains { $0.name == plan.name && calendar.isDate($0.end, inSameDayAs: day) }
          } ?? false
          VStack(spacing: 7) {
            Text(day, format: .dateTime.weekday(.narrow)).font(.caption.weight(.semibold)).tracking(0.7)
              .foregroundStyle(.secondary)
            Text(day, format: .dateTime.day()).font(.body.weight(.medium))
              .foregroundStyle(logged ? Color.white : today ? .ember : .primary)
              .lineLimit(1).minimumScaleFactor(0.5)
              .padding(3).frame(width: min(diameter, 43), height: min(diameter, 43))
              .background(logged ? Color(red: 0.76, green: 0.24, blue: 0.04) : today ? Color.ember.opacity(0.1) : .clear, in: Circle())
              .overlay(
                Circle().stroke(today ? Color.ember : .clear, lineWidth: 1.5))
          }.frame(maxWidth: .infinity)
            .overlay(alignment: .bottom) {
              if pending {
                Circle().fill(Color.ember).frame(width: 5, height: 5).offset(y: 8)
              }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
              day.formatted(date: .complete, time: .omitted) + (routine.map { ", " + $0.name } ?? "")
                + (logged ? ", workout completed" : "")
            )
        }
      }
    }.padding(.bottom, 8)
      .task(id: "\(store.revision)-\(start)") {
        if let week = calendar.dateInterval(of: .weekOfYear, for: date) {
          let sessions = try? await store.perform { try $0.sessions(in: week) }
          if !Task.isCancelled { workouts = sessions ?? [] }
        }
      }
  }
}

struct SettingsView: View {
  @AppStorage("followSystemAppearance") private var followSystemAppearance = false
  @State private var alarmAccess = AlarmManager.shared.authorizationState
  @AppStorage("haptics") private var haptics = true
  @Environment(Store.self) private var store
  @Environment(\.dismiss) var dismiss
  var body: some View {
    @Bindable var model = store
    NavigationStack {
      Form {
        Toggle("Workout Haptics", isOn: $haptics)
        Stepper(
          "Weekly goal: \(store.journal.goal) workouts", value: $model.journal.goal, in: 1...14)
        Picker("Weight", selection: $model.journal.pounds) {
          Text("Pounds").tag(true)
          Text("Kilograms").tag(false)
        }
        Picker("Rest Timer", selection: $model.journal.rest) {
          Text("Off").tag(0)
          ForEach([30, 45, 60, 90, 120, 180, 240, 300], id: \.self) {
            Text("\($0) seconds").tag($0)
          }
        }
        if store.journal.rest > 0, alarmAccess == .denied,
          let settings = URL(string: UIApplication.openSettingsURLString)
        {
          Link(destination: settings) {
            Label("Enable Alarms in Settings", systemImage: "bell.slash")
          }
        }
        NavigationLink {
          CompanionView()
        } label: {
          Label("MCP Companion", systemImage: "desktopcomputer")
        }
        Section {
          Toggle("Use System Appearance", isOn: $followSystemAppearance)
        } footer: {
          Text("Today keeps its night sky. Other screens use dark mode unless you follow your iPhone’s appearance.")
        }
        SummaryExport()
        HealthSettings()
      }
      .task {
        for await access in AlarmManager.shared.authorizationUpdates { alarmAccess = access }
      }
      .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
    }
  }
}

struct GoalRing: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let value: Int
  let total: Int
  let size: CGFloat

  var body: some View {
    let fraction = min(1, CGFloat(value) / CGFloat(max(total, 1)))
    ZStack {
      Circle().stroke(Color.ember.opacity(0.18), lineWidth: size * 0.15)
      Circle().trim(from: 0, to: fraction)
        .stroke(Color.ember, style: StrokeStyle(lineWidth: size * 0.15, lineCap: .round))
        .rotationEffect(.degrees(-90))
      if fraction == 1 {
        Image(systemName: "checkmark").font(.system(size: size * 0.52, weight: .bold))
          .foregroundStyle(Color.ember)
      }
    }.frame(width: size, height: size).animation(reduceMotion ? nil : .smooth, value: fraction)
      .accessibilityHidden(true)
  }
}
