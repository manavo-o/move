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
      } else {
        ProgressView().task {
          store = await opening.value
        }
      }
    }
  }
}

private struct JournalView: View {
  @Environment(\.scenePhase) private var scenePhase
  let store: Store
  let health: HealthExport

  var body: some View {
    @Bindable var model = store
    TabView {
      Tab("Today", systemImage: "figure.strengthtraining.traditional") { Today() }
      Tab("History", systemImage: "calendar") { History() }
      Tab("Progress", systemImage: "chart.xyaxis.line") { Progress() }
    }
    .tabViewBottomAccessory(isEnabled: store.journal.active != nil) {
      if let workout = store.journal.active {
        Button {
          store.presenting = true
        } label: {
          HStack {
            Image(systemName: workout.displayIcon).foregroundStyle(Color.ember)
            Text(workout.name).font(.headline).lineLimit(1)
            Spacer()
            Text(workout.started, style: .timer).monospacedDigit().fixedSize()
            Image(systemName: "chevron.up").font(.caption.bold())
          }.padding(.horizontal).frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("Open active workout")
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

struct Today: View {
  @Environment(Store.self) private var store
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var settings = false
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
            Week(date: time.date, journal: journal, workouts: $workouts)
          }
          .contextMenu { scheduleAction }
          .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        }
        if journal.active != nil || !journal.routines.isEmpty {
          Section {
            TimelineView(.periodic(from: .now, by: 60)) { time in
              let next = journal.scheduledWorkout(from: time.date, sessions: workouts)
              if let featured = journal.active ?? next?.workout ?? fallback {
                ScheduleCard(content: feature(featured, scheduled: next?.date)) {
                  editingSchedule = true
                }
              }
            }
            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
          }
        }
        Section {
          ForEach(journal.routines) { routine in
            Button { draft = routine } label: {
              HStack(spacing: 14) {
                Image(systemName: routine.displayIcon).resizable().scaledToFit()
                  .frame(width: 32, height: 24)
                  .foregroundStyle(Color.ember).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                  Text(routine.name).font(.headline).foregroundStyle(.primary)
                  Text(summary(routine)).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                  .accessibilityHidden(true)
              }.padding(.vertical, 4).contentShape(Rectangle())
            }
            .buttonStyle(RoutineButtonStyle())
            .swipeActions(allowsFullSwipe: false) {
              Button("Delete", systemImage: "trash") { deleting = routine }.tint(.red)
            }
            .contextMenu { scheduleAction }
          }
          Button("New Routine", systemImage: "plus") { draft = .routine("", []) }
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
      }
      .listSectionSpacing(18)
      .contentMargins(.top, 6, for: .scrollContent)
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
          Button("Weekly Schedule", systemImage: "calendar") { editingSchedule = true }
          Button("Settings", systemImage: "gearshape") { settings = true }
          Button("Empty Workout", systemImage: "plus") { store.start(.routine("Workout", [])) }
            .disabled(journal.active != nil)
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
      .sheet(isPresented: $settings) { SettingsView() }
      .sheet(item: $draft, onDismiss: store.presentPendingWorkout) { RoutineSheet(original: $0) }
      .sheet(isPresented: $importing, onDismiss: store.presentPendingWorkout) { ImportView() }
    }
  }

  private var scheduleAction: some View {
    Button("Edit Schedule", systemImage: "calendar") { editingSchedule = true }
  }

  func feature(_ featured: Workout, scheduled: Date?) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Group {
        if journal.active != nil {
          Text("In Progress")
        } else if let scheduled {
          let format = Calendar.current.isDateInToday(scheduled)
            ? Date.FormatStyle.dateTime.weekday(.wide) : .dateTime.weekday(.abbreviated).month(.abbreviated).day()
          Text("Up Next · \(scheduled.formatted(format))")
        } else {
          Text("Up Next")
        }
      }.font(.subheadline.bold())
        .foregroundStyle(Color(red: 1, green: 0.47, blue: 0.23))
      Text(featured.name).font(.title.bold()).lineLimit(2).minimumScaleFactor(0.75)
      Text(summary(featured)).font(.subheadline).foregroundStyle(.white.opacity(0.74))
      Button {
        store.start(featured)
      } label: {
        let start = typeSize >= .accessibility2 ? "Start" : "Start Workout"
        Label(journal.active == nil ? start : "Resume", systemImage: "play.fill")
          .font(.headline).lineLimit(1).minimumScaleFactor(0.8)
          .accessibilityLabel(journal.active == nil ? "Start Workout" : "Resume")
      }.buttonStyle(.borderedProminent).controlSize(.large).tint(.white).foregroundStyle(.black)
        .padding(.top, typeSize.isAccessibilitySize ? 2 : 13)
    }
    .foregroundStyle(.white)
    .padding(.vertical, 18).padding(.leading, 22)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.trailing, typeSize >= .xLarge ? 22 : 144)
    .background(alignment: .trailing) {
      if typeSize < .xLarge {
        Image(.equipment).resizable().scaledToFit().frame(width: 220, height: 220).offset(
          x: 62, y: -6
        )
        .shadow(color: .black.opacity(0.45), radius: 10, y: 14).accessibilityHidden(true)
      }
    }
    .background(
      LinearGradient(
        colors: [
          Color(red: 0.11, green: 0.085, blue: 0.08), Color(red: 0.32, green: 0.13, blue: 0.08),
        ], startPoint: .leading, endPoint: .trailing)
    )
    .clipShape(.rect(cornerRadius: 26))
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
    let view = configuration.makeContentView()
    view.addInteraction(UIContextMenuInteraction(delegate: context.coordinator))
    return view
  }

  func updateUIView(_ view: UIView, context: Context) {
    (view as? UIContentView)?.configuration = configuration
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

func summary(_ workout: Workout) -> String {
  let n = workout.exercises.count
  let sets = workout.exercises.reduce(0) { $0 + $1.sets.count }
  return "\(n) \(n == 1 ? "exercise" : "exercises") · \(sets) \(sets == 1 ? "set" : "sets")"
}

struct Week: View {
  @ScaledMetric private var diameter: CGFloat = 37
  @Environment(\.dynamicTypeSize) private var typeSize
  let date: Date
  let journal: Journal
  @Environment(Store.self) var store
  @Binding var workouts: [SessionRow]
  var body: some View {
    let calendar = Calendar.current
    let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date
    VStack(spacing: 15) {
      let stacked = typeSize >= .accessibility1
      let header =
        stacked
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
        : AnyLayout(HStackLayout())
      header {
        Text("Weekly Goal").font(.headline)
        if !stacked { Spacer() }
        Text("\(workouts.count) of \(journal.goal) workouts").foregroundStyle(.secondary).font(
          .subheadline)
      }.frame(maxWidth: .infinity, alignment: .leading)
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
            Text(day, format: .dateTime.weekday(.narrow)).font(.caption.weight(.medium))
              .foregroundStyle(.secondary)
            Text(day, format: .dateTime.day()).font(.body.weight(.medium))
              .foregroundStyle(logged ? Color.white : today ? .ember : .primary)
              .lineLimit(1).minimumScaleFactor(0.5)
              .frame(width: min(diameter, 43), height: min(diameter, 43))
              .background(logged ? Color.ember : .clear, in: Circle())
              .overlay(
                Circle().stroke(today ? Color.ember : .secondary.opacity(0.16), lineWidth: 2.5))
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
    }.padding(.top, 10).padding(.bottom, 10).padding(.horizontal, 6)
      .task(id: "\(store.revision)-\(start)") {
        if let week = calendar.dateInterval(of: .weekOfYear, for: date) {
          let sessions = try? await store.perform { try $0.sessions(in: week) }
          if !Task.isCancelled { workouts = sessions ?? [] }
        }
      }
  }
}

struct SettingsView: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var alarmAccess = AlarmManager.shared.authorizationState
  @State private var detent = PresentationDetent.medium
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
          CompanionView().onAppear { detent = .large }
        } label: {
          Label("MCP Companion", systemImage: "desktopcomputer")
        }
        SummaryExport()
        HealthSettings()
      }
      .task {
        for await access in AlarmManager.shared.authorizationUpdates { alarmAccess = access }
      }
      .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
    }.presentationDetents(
      typeSize.isAccessibilitySize ? [.large] : [.medium, .large],
      selection: typeSize.isAccessibilitySize ? .constant(.large) : $detent)
  }
}
