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

  nonisolated private static func makeStore() -> Store {
    #if DEBUG
      if let key = UserDefaults.standard.string(forKey: "testJournal"),
        let id = UUID(uuidString: key)
      {
        return Store(url: URL.temporaryDirectory.appending(path: id.uuidString))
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
            Image(systemName: "figure.strengthtraining.traditional").foregroundStyle(Color.ember)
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

struct Today: View {
  @Environment(Store.self) private var store
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var settings = false
  @State private var deleting: Workout?
  @State private var openRoutine: UUID?
  @State private var draft: Workout?
  @State private var importing = false
  var journal: Journal { store.journal }
  var featured: Workout {
    if let active = journal.active { return active }
    let routines = journal.routines
    return routines.first { $0.name != store.latest?.name } ?? routines.first
      ?? .routine("Workout", [])
  }

  var body: some View {
    NavigationStack {
      List {
        Section {
          TimelineView(.periodic(from: .now, by: 60)) { time in
            Week(date: time.date, journal: journal)
          }
          .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        }
        Section {
          feature.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        }
        Section {
          ForEach(journal.routines) { routine in
            SwipeDeleteRow(
              id: routine.id, open: $openRoutine, iconSpace: 46,
              activate: { draft = routine }, requestDelete: { deleting = routine }
            ) { progress in
              HStack(spacing: 14) {
                Image(systemName: symbol(for: routine)).font(.title2).frame(width: 32)
                  .foregroundStyle(Color.ember).opacity(1 - progress)
                VStack(alignment: .leading, spacing: 3) {
                  Text(routine.name).font(.headline).foregroundStyle(.primary)
                  Text(summary(routine)).font(.subheadline).foregroundStyle(.secondary)
                }
              }
            }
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
      .onDisappear { openRoutine = nil }
      .navigationTitle("Today")
      .toolbarTitleDisplayMode(.inlineLarge)
      .navigationSubtitle(Date.now.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
      .toolbar {
        ToolbarItemGroup(placement: .topBarTrailing) {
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
          store.journal.routines.removeAll { $0.id == routine.id }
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

  func symbol(for routine: Workout) -> String {
    switch routine.name {
    case "Lower Body": "figure.step.training"
    case "Upper Body": "dumbbell.fill"
    case "Bodyweight": "figure.core.training"
    default: "figure.strengthtraining.traditional"
    }
  }

  var feature: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(journal.active == nil ? "Up Next" : "In Progress").font(.subheadline.bold())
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
  @State private var workouts = [Date]()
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
          let logged = workouts.contains { calendar.isDate($0, inSameDayAs: day) }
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
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
              day.formatted(date: .complete, time: .omitted) + (logged ? ", workout completed" : "")
            )
        }
      }
    }.padding(.top, 10).padding(.bottom, 5).padding(.horizontal, 6)
      .task(id: "\(store.revision)-\(start)") {
        if let week = calendar.dateInterval(of: .weekOfYear, for: date) {
          let dates = try? await store.perform { try $0.dates(in: week) }
          if !Task.isCancelled { workouts = dates ?? [] }
        }
      }
  }
}

struct SettingsView: View {
  @Environment(\.dynamicTypeSize) private var typeSize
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
        NavigationLink {
          CompanionView().onAppear { detent = .large }
        } label: {
          Label("MCP Companion", systemImage: "desktopcomputer")
        }
        SummaryExport()
        HealthSettings()
      }.navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
    }.presentationDetents(
      typeSize.isAccessibilitySize ? [.large] : [.medium, .large],
      selection: typeSize.isAccessibilitySize ? .constant(.large) : $detent)
  }
}
