import AlarmKit
import SwiftUI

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
        if seed { store.routines = testRoutines }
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
          if opened.active == nil, UserDefaults.standard.object(forKey: "restTimer") != nil,
            TimerControl.shared.timer != nil
          {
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
    .tabViewBottomAccessory(isEnabled: (store.active != nil && !store.presenting) || savedWorkout) {
      if let workout = store.active {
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
    .onChange(of: store.active?.id) {
      if store.active != nil { savedWorkout = false }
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
      if let session = store.active {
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
    .modifier(WorkoutFeedback(finishedCount: store.finishes, active: store.active != nil))
    .environment(store).environment(health).tint(.ember)
    .onChange(of: scenePhase, initial: true) {
      if scenePhase == .active {
        health.flush(store)
      } else {
        let backgroundTask = BackgroundTaskHandle()
        backgroundTask.start()
        Task {
          await store.flushActive()
          backgroundTask.end()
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

@MainActor private final class BackgroundTaskHandle {
  private var token: UIBackgroundTaskIdentifier = .invalid

  func start() {
    token = UIApplication.shared.beginBackgroundTask { [weak self] in
      MainActor.assumeIsolated { self?.end() }
    }
  }

  func end() {
    guard token != .invalid else { return }
    let current = token
    token = .invalid
    UIApplication.shared.endBackgroundTask(current)
  }
}

private struct SummitBackdrop: Equatable {
  struct Key: Equatable {
    let width: Int
    let compact: Bool
    let scale: CGFloat
  }

  let key: Key
  let skyScale: CGFloat
  let mountainScale: CGFloat
  let sky: CGImage
  let mountains: CGImage
  let sun: CGImage?

  static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }

  @MainActor static func render(key: Key) -> Self? {
    let width = CGFloat(key.width)
    guard width > 0, key.scale > 0 else { return nil }
    let height: CGFloat = key.compact ? 228 : 346
    let horizon = height * 0.61
    let mountainTop = (height * 0.35).rounded(.down)
    let mountainHeight = height - mountainTop
    let skyScale = min(key.scale, 1)
    let mountainScale = min(key.scale, 2)

    let skyRenderer = ImageRenderer(
      content: SummitSkyLayer(width: width, height: height, horizon: horizon))
    skyRenderer.scale = skyScale
    skyRenderer.isOpaque = true
    skyRenderer.colorMode = .nonLinear
    skyRenderer.allowedDynamicRange = .standard

    let mountainRenderer = ImageRenderer(
      content: SummitMountainLayer(
        width: width, fullHeight: height, top: mountainTop, height: mountainHeight, horizon: horizon
      ))
    mountainRenderer.scale = mountainScale
    mountainRenderer.isOpaque = false
    mountainRenderer.colorMode = .nonLinear
    mountainRenderer.allowedDynamicRange = .standard

    guard let sky = skyRenderer.cgImage, let mountains = mountainRenderer.cgImage else {
      return nil
    }

    var sun: CGImage?
    if !key.compact {
      let sunRenderer = ImageRenderer(content: SunPlate().frame(width: 76, height: 76).padding(40))
      sunRenderer.scale = key.scale
      sunRenderer.isOpaque = false
      sunRenderer.colorMode = .nonLinear
      sunRenderer.allowedDynamicRange = .standard
      sun = sunRenderer.cgImage
    }

    return Self(
      key: key, skyScale: skyScale, mountainScale: mountainScale,
      sky: sky, mountains: mountains, sun: sun)
  }
}

private struct SummitSkyLayer: View {
  let width: CGFloat
  let height: CGFloat
  let horizon: CGFloat

  var body: some View {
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
    }.frame(width: width, height: height)
  }
}

private struct SummitMountainLayer: View {
  let width: CGFloat
  let fullHeight: CGFloat
  let top: CGFloat
  let height: CGFloat
  let horizon: CGFloat

  private static let ridges: [[CGFloat]] = [
    [0.43,0.51,0.48,0.57,0.53,0.63,0.68,0.63,0.56,0.59,0.48,0.4,0.45],
    [0.52,0.44,0.57,0.61,0.66,0.69,0.73,0.67,0.63,0.54,0.6,0.54,0.52],
    [0.49,0.59,0.62,0.69,0.71,0.76,0.77,0.74,0.7,0.65,0.56,0.48,0.39],
    [0.42,0.53,0.65,0.71,0.78,0.82,0.84,0.79,0.76,0.71,0.67,0.65,0.55],
    [0.64,0.69,0.76,0.79,0.84,0.89,0.87,0.83,0.8,0.74,0.7,0.61,0.52]
  ]

  private static let colors = [
    Color(red: 0.69, green: 0.29, blue: 0.22),
    Color(red: 0.43, green: 0.19, blue: 0.21),
    Color(red: 0.23, green: 0.11, blue: 0.16),
    Color(red: 0.105, green: 0.066, blue: 0.105),
    Color.black,
  ]

  var body: some View {
    let startFade = (fullHeight * 0.63 - top) / height
    let endFade = (fullHeight * 0.91 - top) / height
    ZStack(alignment: .top) {
      Canvas { context, size in
        for (layer, ridge) in Self.ridges.enumerated() {
          var path = Path()
          path.move(to: CGPoint(x: 0, y: size.height))
          for sample in 0...360 {
            let position = CGFloat(sample) / 30
            let i = min(11, Int(position))
            let level = ridge[i] + (ridge[i + 1] - ridge[i]) * (position - CGFloat(i))
            let phase = CGFloat(sample + layer * 41)
            let noise = sin(phase * 0.29) * 1.7 + sin(phase * 0.83) + sin(phase * 2.31) * 0.72
            path.addLine(
              to: CGPoint(x: size.width * position / 12, y: fullHeight * level + noise - top))
          }
          path.addLine(to: CGPoint(x: size.width, y: size.height))
          path.closeSubpath()
          context.fill(
            path,
            with: .linearGradient(
              Gradient(colors: [Self.colors[layer], .black]),
              startPoint: CGPoint(x: 0, y: horizon - top),
              endPoint: CGPoint(x: 0, y: size.height)))
        }
      }
      LinearGradient(
        colors: [.clear, .black],
        startPoint: UnitPoint(x: 0.5, y: startFade),
        endPoint: UnitPoint(x: 0.5, y: endFade))
    }.frame(width: width, height: height)
  }
}

private struct SummitSky: View, Equatable {
  let progress: CGFloat
  let compact: Bool
  let backdrop: SummitBackdrop?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.progress == rhs.progress && lhs.compact == rhs.compact && lhs.backdrop == rhs.backdrop
  }

  var body: some View {
    let height: CGFloat = compact ? 228 : 346
    let horizon = height * 0.61
    let mountainTop = (height * 0.35).rounded(.down)
    ZStack(alignment: .top) {
      if let backdrop, backdrop.key.compact == compact {
        Image(decorative: backdrop.sky, scale: backdrop.skyScale)
        if !compact {
          ZStack {
            Circle().stroke(.white.opacity(progress > 0 ? 0.35 : 0), lineWidth: 1)
            Circle().trim(from: 0, to: progress)
              .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
              .rotationEffect(.degrees(-90))
              .animation(reduceMotion ? nil : .smooth(duration: 0.65), value: progress)
          }
          .frame(width: 92, height: 92)
          .overlay {
            if let sun = backdrop.sun {
              Image(decorative: sun, scale: backdrop.key.scale)
            }
          }
          .offset(y: horizon - 75)
        }
        Image(decorative: backdrop.mountains, scale: backdrop.mountainScale)
          .offset(y: mountainTop)
      }
    }.frame(height: height).accessibilityHidden(true).allowsHitTesting(false)
  }
}

private struct SummitBackground: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.displayScale) private var displayScale
  @State private var skyOffset: CGFloat = 0
  @State private var width = 0
  @State private var backdrop: SummitBackdrop?
  let progress: CGFloat
  let compact: Bool

  private var key: SummitBackdrop.Key {
    SummitBackdrop.Key(width: width, compact: compact, scale: displayScale)
  }

  private func updateBackdrop(for next: SummitBackdrop.Key) {
    guard next.width > 0, backdrop?.key != next else { return }
    backdrop = SummitBackdrop.render(key: next)
  }

  func body(content: Content) -> some View {
    let fade = min(1, max(0, Double(skyOffset) / (compact ? 80 : 175)))
    content
      .scrollContentBackground(.hidden)
      .background {
        Color.black
          .overlay(alignment: .top) {
            SummitSky(progress: progress, compact: compact, backdrop: backdrop)
              .equatable()
              .offset(y: reduceMotion ? 0 : -skyOffset * 0.75)
          }
          .overlay {
            if fade > 0 {
              Color.black.opacity(fade).allowsHitTesting(false)
            }
          }
          .onGeometryChange(for: Int.self) { proxy in
            Int(proxy.size.width.rounded())
          } action: { _, newWidth in
            width = newWidth
            updateBackdrop(for: SummitBackdrop.Key(width: newWidth, compact: compact, scale: displayScale))
          }
          .onChange(of: key) { _, next in updateBackdrop(for: next) }
          .ignoresSafeArea()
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
  @State private var todayDate = Date.now
  @State private var settings = false
  @State private var alarmAccess = AlarmManager.shared.authorizationState
  @AppStorage("dismissedSilentRestNotice") private var dismissedSilentRest = false
  @State private var revealedRoutine: UUID?
  @State private var deleting: Workout?
  @State private var workouts = [SessionRow]()
  @State private var editingSchedule = false
  @State private var draft: Workout?
  @State private var importing = false
  @State private var selectedRoutine: UUID?
  @State private var lastRoutineAtGym: String?

  private var rotationGym: UUID? {
    store.gyms.rotateRoutines ? store.gyms.current?.id : nil
  }

  private var workoutCard: some View {
    let gym = store.gyms.current
    let routines = store.routines.map { $0.planned(at: gym) }.filter { !$0.exercises.isEmpty }
    let next = Journal.scheduledWorkout(
      schedule: store.schedule, routines: routines, from: todayDate, sessions: workouts)
    let last = rotationGym == nil ? store.latest?.name : lastRoutineAtGym
    let fallback = routines.firstIndex { $0.name == last }.map {
      routines[($0 + 1) % routines.count]
    } ?? routines.first
    let chosen = routines.first { $0.id == selectedRoutine }
    let featured = store.active ?? chosen ?? next?.workout ?? fallback
    var state = heroState(featured, scheduled: chosen == nil ? next?.date : nil)
    if store.active == nil {
      state.gyms = store.gyms.enabled ? store.gyms.locations : []
      state.gym = gym
      state.routines = routines.map { .init(id: $0.id, name: $0.name) }
      state.selection = chosen?.id
      state.suggested = (next?.workout ?? fallback)?.name
    }
    return ScheduleCard(state: state, allowsMenu: featured != nil, choose: { choice in
      switch choice {
      case .gym(let id):
        store.gyms.selected = id
        selectedRoutine = nil
      case .routine(let id): selectedRoutine = id
      }
    }) {
      store.start(featured ?? .routine("Workout", []))
      selectedRoutine = nil
    } edit: {
      editingSchedule = true
    }
    .task(id: "\(rotationGym?.uuidString ?? "")-\(store.revision)") {
      lastRoutineAtGym = nil
      guard let id = rotationGym else { return }
      let name = try? await store.read { try $0.lastRoutine(at: id) }
      if !Task.isCancelled { lastRoutineAtGym = name }
    }
    .onChange(of: gym?.id) { selectedRoutine = nil }
    .onChange(of: store.active?.id) { selectedRoutine = nil }
  }

  var body: some View {
    NavigationStack {
      List {
        Section {
          workoutCard
            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        }.listSectionMargins(.horizontal, 20)
        Section {
          Week(date: todayDate, workouts: $workouts) { editingSchedule = true }
            .contextMenu { scheduleAction }
            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        }.listSectionMargins(.horizontal, 20)
        Section {
          ForEach(store.routines) { routine in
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
                  Text(summary(routine.planned(at: store.gyms.current), stacked: typeSize.isAccessibilitySize))
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, revealedRoutine == routine.id && !typeSize.isAccessibilitySize ? 28 : 0)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                  .opacity(revealedRoutine == routine.id ? 0 : 1)
                  .accessibilityHidden(true)
              }.contentShape(Rectangle())
            }
            .buttonStyle(RoutineButtonStyle())
            .listRowInsets(.vertical, typeSize.isAccessibilitySize ? nil : 8)
            .listRowSeparator(.hidden)
            .swipeActions(allowsFullSwipe: false) {
              Button("Delete", systemImage: "trash") { deleting = routine }.tint(.red)
            } onPresentationChanged: { visible in
              if visible { revealedRoutine = routine.id }
              else if revealedRoutine == routine.id { revealedRoutine = nil }
            }
            .contextMenu { scheduleAction }
          }
          Button { draft = .routine("", []) } label: {
            HStack(spacing: 14) {
              if !typeSize.isAccessibilitySize {
                Image(systemName: "plus").font(.title3.weight(.semibold))
                  .frame(width: 42, height: 42)
                  .background(Color.ember.opacity(0.1), in: .rect(cornerRadius: 13))
                  .foregroundStyle(Color.ember).accessibilityHidden(true)
              }
              Text("New Routine").font(.headline).foregroundStyle(Color.ember)
              Spacer()
            }.contentShape(Rectangle())
          }
            .buttonStyle(.plain)
            .listRowSeparator(.visible, edges: .top)
            .listRowSeparatorTint(.white.opacity(0.08))
            .listRowSeparator(.hidden, edges: .bottom)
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
        if store.rest > 0, alarmAccess == .denied, !dismissedSilentRest,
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
      .safeAreaPadding(.bottom, 24)
      .modifier(SummitBackground(
        progress: min(1, CGFloat(workouts.count) / CGFloat(max(1, store.goal))), compact: compact))
      .environment(\.colorScheme, .dark)
      .toolbarColorScheme(.dark, for: .navigationBar)
      .scrollEdgeEffectHidden(true, for: .bottom)
      .scrollIndicators(.hidden, axes: .vertical)
      .listSectionSpacing(10)
      .onChange(of: scenePhase) {
        if scenePhase == .active {
          todayDate = .now
          alarmAccess = AlarmManager.shared.authorizationState
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
        todayDate = .now
      }
      .onChange(of: alarmAccess, initial: true) {
        if alarmAccess == .authorized { dismissedSilentRest = false }
      }
      .onChange(of: store.rest) {
        if store.rest == 0 { dismissedSilentRest = false }
      }
      .task {
        for await access in AlarmManager.shared.authorizationUpdates {
          alarmAccess = access
        }
      }
      .contentMargins(.top, 6, for: .scrollContent)
      .contentMargins(.bottom, 24, for: .scrollContent)
      .sheet(isPresented: $editingSchedule) {
        ScheduleEditor(schedule: store.schedule ?? [:], routines: store.routines) {
          store.schedule = $0.isEmpty ? nil : $0
        }
      }
      .toolbarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          ViewThatFits(in: .horizontal) {
            todayTitle(
              font: .largeTitle.bold(),
              format: .dateTime.weekday(.wide).month(.abbreviated).day())
            todayTitle(
              font: .title.bold(),
              format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
            todayTitle(font: .title2.bold(), format: .dateTime.month(.abbreviated).day())
          }
          .frame(width: 220, alignment: .leading)
          .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
          .accessibilityElement(children: .combine)
          .accessibilityAddTraits(.isHeader)
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItemGroup(placement: .topBarTrailing) {
          Button("Settings", systemImage: "gearshape") { settings = true }
          if !store.routines.isEmpty && (store.active == nil || store.presenting) {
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
          store.removeRoutine(routine.id)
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

  private func todayTitle(font: Font, format: Date.FormatStyle) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Today").font(font).foregroundStyle(.primary)
      Text(todayDate.formatted(format))
        .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
    }
    .lineLimit(1)
    .fixedSize()
  }

  private func heroState(_ featured: Workout?, scheduled: Date?) -> HeroState {
    let active = store.active != nil
    let eyebrow: String
    if active {
      eyebrow = "In Progress"
    } else if featured == nil {
      eyebrow = "Get Started"
    } else if let scheduled {
      let format = Calendar.current.isDateInToday(scheduled)
        ? Date.FormatStyle.dateTime.weekday(.wide)
        : .dateTime.weekday(.abbreviated).month(.abbreviated).day()
      eyebrow = "Up Next · \(scheduled.formatted(format))"
    } else {
      eyebrow = "Up Next"
    }
    let title = featured?.name ?? (store.latest == nil ? "First workout" : "New workout")
    let detail: String
    var secondary: String?
    if let featured {
      if active && featured.setCount == 0 {
        detail = "Add your first exercise."
      } else if active {
        if let next = featured.exercises.first(where: { $0.sets.contains { !$0.done } }) {
          detail = "Next · \(next.name)"
        } else {
          detail = "Ready to finish"
        }
        let unit = featured.setCount == 1 ? "set" : "sets"
        secondary = "\(featured.completedCount) of \(featured.setCount) \(unit) done"
      } else {
        detail = summary(featured)
      }
    } else {
      detail = store.routines.isEmpty
        ? "Add exercises as you go, or build a routine below."
        : "No exercises are available. Edit a routine or start an empty workout."
    }
    let action = active ? "Resume" : featured == nil ? "Empty Workout" : "Start Workout"
    let buttonTitle = typeSize >= .accessibility2 && !active ? "Start" : action
    return HeroState(
      eyebrow: eyebrow, title: title, detail: detail, secondary: secondary,
      action: action, buttonTitle: buttonTitle, compact: compact)
  }
}

private enum WorkoutChoice {
  case gym(UUID)
  case routine(UUID?)
}

private struct HeroState: Equatable {
  struct Routine: Identifiable, Equatable {
    let id: UUID
    let name: String
  }
  var gyms = [Gym]()
  var gym: Gym?
  var routines = [Routine]()
  var selection: UUID?
  var suggested: String?
  let eyebrow: String
  let title: String
  let detail: String
  let secondary: String?
  let action: String
  let buttonTitle: String
  let compact: Bool
}

@Observable private final class HeroModel {
  var state: HeroState
  var start: () -> Void
  var choose: (WorkoutChoice) -> Void = { _ in }

  init(state: HeroState, start: @escaping () -> Void) {
    self.state = state
    self.start = start
  }
}

private struct WorkoutMenuButton: UIViewRepresentable {
  let label: String
  let menu: UIMenu

  func makeUIView(context: Context) -> UIButton {
    let button = UIButton(type: .custom)
    button.showsMenuAsPrimaryAction = true
    button.isAccessibilityElement = true
    return button
  }

  func updateUIView(_ button: UIButton, context: Context) {
    button.accessibilityLabel = label
    button.menu = menu
  }
}

private struct HeroView: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let model: HeroModel

  private func routineMenu(_ state: HeroState) -> UIMenu {
    let suggested = UIAction(
      title: state.suggested.map { "Suggested · \($0)" } ?? "Suggested",
      state: state.selection == nil ? .on : .off
    ) { _ in model.choose(.routine(nil)) }
    let actions = state.routines.map { routine in
      UIAction(title: routine.name, state: state.selection == routine.id ? .on : .off) { _ in
        model.choose(.routine(routine.id))
      }
    }
    return UIMenu(children: [suggested, UIMenu(options: .displayInline, children: actions)])
  }

  var body: some View {
    let state = model.state
    let crossfade = reduceMotion ? nil : Animation.smooth(duration: 0.24)
    VStack(spacing: 5) {
      Text(state.eyebrow)
        .font(.subheadline.bold()).tracking(0.6)
        .foregroundStyle(Color(red: 1, green: 0.76, blue: 0.54))
        .contentTransition(.opacity)
        .animation(crossfade, value: state.eyebrow)
      Group {
        if state.routines.count > 1 {
          HStack(spacing: 7) {
            Text(state.title)
            Image(systemName: "chevron.down").font(.headline).foregroundStyle(.secondary)
          }
          .frame(minHeight: 44)
          .accessibilityHidden(true)
          .overlay {
            WorkoutMenuButton(label: "Choose Routine, \(state.title)", menu: routineMenu(state))
          }
        } else {
          Text(state.title)
        }
      }
        .font(.system(.largeTitle, design: .rounded, weight: .bold))
        .lineLimit(typeSize.isAccessibilitySize ? nil : 2).minimumScaleFactor(0.8)
        .contentTransition(.opacity)
        .animation(crossfade, value: state.title)
      VStack(spacing: 2) {
        Text(state.detail)
          .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
          .contentTransition(.opacity)
          .animation(crossfade, value: state.detail)
        if let gym = state.gym {
          HStack(spacing: 6) {
            Image(systemName: "building.2")
            Text(gym.name).lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            Image(systemName: "chevron.down").font(.caption.bold())
          }
          .frame(minHeight: 44)
          .accessibilityHidden(true)
          .overlay {
            WorkoutMenuButton(label: "Gym, \(gym.name)", menu: UIMenu(children: state.gyms.map { location in
              UIAction(title: location.name, state: location.id == gym.id ? .on : .off) { _ in
                model.choose(.gym(location.id))
              }
            }))
          }
        } else {
          Text(state.secondary ?? " ")
            .opacity(state.secondary == nil ? 0 : 1)
            .contentTransition(.opacity)
            .accessibilityHidden(state.secondary == nil)
            .animation(crossfade, value: state.secondary)
        }
      }
      .font(.subheadline).foregroundStyle(.white.opacity(0.8))
      Button {
        model.start()
      } label: {
        Label(state.buttonTitle, systemImage: "play.fill")
          .font(.headline).lineLimit(1).minimumScaleFactor(0.75)
          .contentTransition(.opacity)
          .frame(minWidth: typeSize.isAccessibilitySize ? nil : 152)
          .animation(crossfade, value: state.buttonTitle)
      }
      .buttonStyle(.glass).controlSize(.large).foregroundStyle(.white)
      .accessibilityLabel(state.action)
      .padding(.top, typeSize.isAccessibilitySize || state.gym != nil ? 2 : 12)
    }
    .foregroundStyle(.white)
    .multilineTextAlignment(.center)
    .padding(.horizontal, 12).padding(.bottom, 6)
    .frame(maxWidth: .infinity)
    .padding(.top, state.compact ? 38 : 122)
  }
}

private struct ScheduleCard: UIViewControllerRepresentable {
  let state: HeroState
  let allowsMenu: Bool
  let choose: (WorkoutChoice) -> Void
  let start: () -> Void
  let edit: () -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(model: HeroModel(state: state, start: start), allowsMenu: allowsMenu, edit: edit)
  }

  func makeUIViewController(context: Context) -> UIHostingController<HeroView> {
    let controller = UIHostingController(rootView: HeroView(model: context.coordinator.model))
    controller.overrideUserInterfaceStyle = .dark
    controller.safeAreaRegions = []
    controller.view.backgroundColor = .clear
    controller.view.addInteraction(UIContextMenuInteraction(delegate: context.coordinator))
    return controller
  }

  func updateUIViewController(_ controller: UIHostingController<HeroView>, context: Context) {
    controller.overrideUserInterfaceStyle = .dark
    if context.coordinator.model.state != state {
      withTransaction(context.transaction) {
        context.coordinator.model.state = state
      }
    }
    context.coordinator.model.choose = choose
    context.coordinator.model.start = start
    context.coordinator.allowsMenu = allowsMenu
    context.coordinator.edit = edit
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, uiViewController controller: UIHostingController<HeroView>,
    context: Context
  ) -> CGSize? {
    guard let width = proposal.width else { return nil }
    return controller.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
  }

  final class Coordinator: NSObject, UIContextMenuInteractionDelegate {
    let model: HeroModel
    var allowsMenu: Bool
    var edit: () -> Void

    init(model: HeroModel, allowsMenu: Bool, edit: @escaping () -> Void) {
      self.model = model
      self.allowsMenu = allowsMenu
      self.edit = edit
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard allowsMenu else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [edit] _ in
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
  @Environment(Store.self) var store
  @Binding var workouts: [SessionRow]
  let editSchedule: () -> Void
  var body: some View {
    let calendar = Calendar.current
    let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date
    VStack(spacing: 8) {
      let stacked = typeSize >= .xxLarge
      let count = Text("\(workouts.count) of \(store.goal) workouts")
        .foregroundStyle(workouts.count >= store.goal ? Color.ember : .secondary)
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
          let planned = store.schedule?[calendar.component(.weekday, from: day)]
          let routine = store.routines.first { $0.id == planned }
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
          let sessions = try? await store.read { try $0.sessions(in: week) }
          if !Task.isCancelled { workouts = sessions ?? [] }
        }
      }
  }
}

struct SettingsView: View {
  @Environment(\.colorScheme) private var colorScheme
  @AppStorage("followSystemAppearance") private var followSystemAppearance = false
  @State private var alarmAccess = AlarmManager.shared.authorizationState
  @AppStorage("haptics") private var haptics = true
  @AppStorage("exerciseRest") private var exerciseRest = false
  @Environment(Store.self) private var store
  @Environment(\.dismiss) var dismiss
  var body: some View {
    @Bindable var model = store
    let dark = colorScheme == .dark || !followSystemAppearance
    let canvas = dark ? Color.black : Color(uiColor: .systemGroupedBackground)
    let card = dark ? Color(white: 0.085) : Color(uiColor: .secondarySystemGroupedBackground)
    NavigationStack {
      Form {
        Section {
          Toggle("Haptics", isOn: $haptics)
          Stepper(
            "Weekly Goal: \(store.goal) workouts", value: $model.goal, in: 1...14)
          Picker("Weight", selection: $model.pounds) {
            Text("Pounds").tag(true)
            Text("Kilograms").tag(false)
          }
          Picker("Rest Timer", selection: $model.rest) {
            Text("Off").tag(0)
            ForEach(restDurations, id: \.self) {
              Text("\($0) seconds").tag($0)
            }
          }
          Toggle("Rest by Exercise", isOn: $exerciseRest)
          if store.rest > 0, alarmAccess == .denied,
            let settings = URL(string: UIApplication.openSettingsURLString)
          {
            Link(destination: settings) {
              Label("Enable Alarms in Settings", systemImage: "bell.slash")
            }
          }
        } header: {
          Text("Workout")
        } footer: {
          Text("Rest by Exercise lets you override the default timer when editing a routine.")
        }
        .listRowBackground(card)
        TrainingSettings()
          .listRowBackground(card)
        Section("Companion") {
          NavigationLink {
            CompanionView()
          } label: {
            Label("MCP Companion", systemImage: "desktopcomputer")
          }
        }
        .listRowBackground(card)
        Section {
          Toggle("Use System Appearance", isOn: $followSystemAppearance)
        } header: {
          Text("Appearance")
        } footer: {
          Text("Today keeps its night sky. Other screens use dark mode unless you follow your iPhone’s appearance.")
        }
        .listRowBackground(card)
        SummaryExport(rowBackground: card)
        HealthSettings(rowBackground: card)
      }
      .scrollContentBackground(.hidden)
      .background(canvas)
      .task {
        for await access in AlarmManager.shared.authorizationUpdates { alarmAccess = access }
      }
      .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Close", systemImage: "xmark") { dismiss() }.tint(.primary)
        }
      }
    }
    .presentationDetents([.large])
    .presentationDragIndicator(.visible)
    .presentationBackground(canvas)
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

let restDurations = [30, 45, 60, 90, 120, 180, 240, 300]

private struct TrainingSettings: View {
  @Environment(Store.self) private var store
  @AppStorage("progressionHints") private var progression = false

  var body: some View {
    @Bindable var model = store
    Section {
      Toggle("Progressive Overload", isOn: $progression)
    } footer: {
      Text("Suggest more weight after two consecutive workouts at the same gym where every set reaches its upper rep target at the same weight.")
    }
    Section {
      Toggle("Multiple Gyms", isOn: $model.gyms.enabled)
        .disabled(store.active != nil)
      if store.gyms.enabled {
        NavigationLink {
          GymManager()
        } label: {
          LabeledContent("Manage Gyms", value: String(store.gyms.locations.count))
        }
        .disabled(store.active != nil)
        if !store.gyms.locations.isEmpty {
          Toggle("Rotate Routines by Gym", isOn: $model.gyms.rotateRoutines)
        }
      }
    } header: {
      Text("Gyms")
    } footer: {
      if store.active != nil {
        Text("Finish your workout before changing gyms.")
      } else if store.gyms.enabled && store.gyms.locations.isEmpty {
        Text("Add a gym to choose where you train on Today.")
      } else if store.gyms.enabled {
        Text("Rotation suggests the next routine based on your last workout at the selected gym. Your schedule takes priority.")
      } else {
        Text("Choose where you train on Today. Customize exercise availability and weight history for each gym.")
      }
    }
  }
}

private struct GymManager: View {
  @Environment(Store.self) private var store
  @State private var deleting: Gym?

  var body: some View {
    List {
      Section {
        ForEach(store.gyms.locations) { gym in
          NavigationLink(gym.name) { GymEditor(gym: gym) }
            .accessibilityHint("Rename gym")
            .swipeActions {
              Button("Delete", systemImage: "trash", role: .destructive) { deleting = gym }
                .tint(.red)
            }
        }
        NavigationLink {
          GymEditor(gym: Gym(name: ""))
        } label: {
          Label("Add Gym", systemImage: "plus").foregroundStyle(.tint)
        }
      } footer: {
        if store.gyms.locations.isEmpty {
          Text("Add a place you train, like Home or Campus. You can switch gyms on Today.")
        } else {
          Text("Tap a gym to rename it or swipe left to delete it.")
        }
      }
    }
    .navigationTitle("Gyms")
    .alert("Delete gym?", isPresented: Binding(
      get: { deleting != nil }, set: { if !$0 { deleting = nil } }
    ), presenting: deleting) { gym in
      Button("Delete", role: .destructive) {
        store.gyms.locations.removeAll { $0.id == gym.id }
        if store.gyms.selected == gym.id { store.gyms.selected = nil }
      }
      Button("Cancel", role: .cancel) {}
    } message: { gym in
      Text("Workouts at \(gym.name) will remain in All Gyms.")
    }
  }
}

private struct GymEditor: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focused: Bool
  @State var gym: Gym

  private var index: Int? { store.gyms.locations.firstIndex { $0.id == gym.id } }
  private var name: String { gym.name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var duplicate: Bool {
    store.gyms.locations.contains {
      $0.id != gym.id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
    }
  }
  private var valid: Bool { !name.isEmpty && name.count <= 60 && !duplicate }

  private func save() {
    guard valid else { return }
    let saved = Gym(id: gym.id, name: name)
    if let index { store.gyms.locations[index] = saved }
    else { store.gyms.locations.append(saved) }
    dismiss()
  }

  var body: some View {
    Form {
      Section {
        TextField("Gym name", text: $gym.name)
          .focused($focused).submitLabel(.done).onSubmit(save)
      } footer: {
        if duplicate { Text("You already have a gym with this name.") }
        else if name.count > 60 { Text("Use 60 characters or fewer.") }
      }
    }
    .navigationTitle(index == nil ? "New Gym" : "Rename Gym")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("Save", action: save).disabled(!valid)
      }
    }
    .onAppear { focused = true }
  }
}
