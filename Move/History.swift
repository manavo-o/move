import Charts
import SwiftUI

struct History: View {
  @Environment(Store.self) var store
  @State private var search = ""
  @State private var loading = true
  @State private var rows = [SessionRow]()
  @State private var importing = false
  @State private var deleting: SessionRow?
  @State private var selectedWorkout: String?
  @State private var openWorkout: String?
  @State private var more = false
  var body: some View {
    NavigationStack {
      List {
        ForEach(rows) { row in
          SwipeDeleteRow(
            id: row.id, open: $openWorkout,
            activate: { selectedWorkout = row.id }, requestDelete: { deleting = row }
          ) { _ in
            VStack(alignment: .leading, spacing: 5) {
              Text(row.end, format: .dateTime.month().day().year().hour().minute())
                .font(.caption).foregroundStyle(.secondary)
              Text(row.name).font(.headline)
              Text(
                "\(row.exercises) \(row.exercises == 1 ? "exercise" : "exercises") · \(row.sets) \(row.sets == 1 ? "set" : "sets")"
              ).foregroundStyle(.secondary)
            }
          }
        }
        if more {
          ProgressView().id(rows.last?.id).task { await load(after: rows.last) }
        }
      }.navigationTitle("History")
        .toolbarTitleDisplayMode(.inlineLarge)
        .onDisappear { openWorkout = nil }
        .searchable(text: $search, prompt: "Workout or exercise")
        .toolbar {
          Button("Import History", systemImage: "square.and.arrow.down") { importing = true }
          HistoryExportButton()
        }
        .sheet(isPresented: $importing) { HistoryImporter() }
        .alert(
          "Delete workout?",
          isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
          presenting: deleting
        ) { row in
          Button("Delete", role: .destructive) { Task { await store.delete([row.id]) } }
          Button("Cancel", role: .cancel) {}
        } message: { row in
          Text("\(row.name) on \(row.end.formatted()) will be removed from History and Progress.")
        }
        .navigationDestination(item: $selectedWorkout) { id in
          SessionDestination(id: id)
        }
        .task(id: "\(store.revision)-\(search)") {
          openWorkout = nil
          more = false
          loading = true
          rows = []
          if !search.isEmpty { try? await Task.sleep(for: .milliseconds(180)) }
          if !Task.isCancelled { await load(after: nil) }
        }
        .overlay {
          if !loading && rows.isEmpty && !search.isEmpty {
            ContentUnavailableView.search(text: search)
          } else if store.latest == nil {
            ContentUnavailableView(
              "No Workouts Yet", systemImage: "calendar",
              description: Text("Finish a workout to see its sets and weights here."))
          }
        }
    }
  }

  private func load(after cursor: SessionRow?) async {
    guard let url = store.database?.url else { return }
    let term = search
    do {
      let task = Task.detached(priority: .userInitiated) {
        try Database(url, reader: true).page(after: cursor, matching: term)
      }
      let page = try await withTaskCancellationHandler {
        try await task.value
      } onCancel: {
        task.cancel()
      }
      guard !Task.isCancelled, term == search, cursor?.id == rows.last?.id else { return }
      rows.append(contentsOf: page)
      more = page.count == 40
      loading = false
    } catch {
      guard !Task.isCancelled else { return }
      more = false
      loading = false
      store.error = error.localizedDescription
    }
  }
}

private struct SessionDestination: View {
  @Environment(Store.self) private var store
  let id: String
  @State private var session: Workout?
  @State private var unavailable = false

  var body: some View {
    Group {
      if let session { WorkoutDetail(workout: session) }
      else if unavailable { ContentUnavailableView("Workout unavailable", systemImage: "calendar") }
      else { ProgressView() }
    }.task(id: id) {
      let result = try? await store.perform { try $0.workout(id: id) }
      guard !Task.isCancelled else { return }
      session = result
      unavailable = result == nil
    }
  }
}

struct WorkoutDetail: View {
  @Environment(Store.self) var store
  @State var workout: Workout
  @State private var editing = false
  var allowRepeat = true
  var body: some View {
    List {
      Section {
        Text(workout.name).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
        LabeledContent(
          "Duration",
          value: Duration.seconds(workout.duration).formatted(
            .time(pattern: workout.duration >= 3600 ? .hourMinuteSecond : .minuteSecond)))
        LabeledContent(
          "Volume",
          value:
            "\((workout.volume * store.journal.scale).formatted(.number.precision(.fractionLength(0...1)))) \(store.journal.unit)"
        )
        if allowRepeat {
          Button("Repeat Workout") { store.start(workout) }.disabled(store.journal.active != nil)
        }
      }
      ForEach(workout.exercises) { exercise in
        Section(exercise.name) {
          ForEach(exercise.sets) { entry in
            HStack {
              if entry.weight > 0 {
                Text(
                  entry.weight * store.journal.scale,
                  format: .number.precision(.fractionLength(0...2)))
                Text(store.journal.unit + " ×")
              }
              Text("\(entry.reps) " + (exercise.timed ? "sec" : "reps"))
            }
          }
        }
      }
    }.navigationTitle("Workout Details").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if allowRepeat { Button("Edit") { editing = true } }
      }
      .sheet(isPresented: $editing) {
        HistoryEditor(draft: workout) { workout = $0 }
      }
  }
}

struct Progress: View {
  @Environment(Store.self) var store
  @State private var selected = ""
  @State private var group = ""
  var body: some View {
    let journal = store.journal
    let names = store.totals.keys.sorted()
    let name = names.contains(selected) ? selected : names.first ?? ""
    NavigationStack {
      ScrollViewReader { proxy in
        List {
          Section("Strength") {
            if names.isEmpty {
              Text("Complete a set to start tracking your lifts.").foregroundStyle(.secondary)
            } else {
              Picker("Exercise", selection: Binding(get: { name }, set: { selected = $0 })) {
                ForEach(names, id: \.self) { Text($0) }
              }
              .id("exercise")
              StrengthChart(name: name, journal: journal).id(name)
            }
          }
          Section {
            MuscleMap(totals: store.totals, group: $group)
            if !group.isEmpty {
              let matches = names.filter { Catalog.exercises[$0] == group }
              Text(group).font(.headline).id("groupResults")
              if matches.isEmpty {
                Text("No \(group.lowercased()) sets recorded.").foregroundStyle(.secondary)
              }
              ForEach(matches, id: \.self) { lift in
                Button {
                  selected = lift
                  withAnimation { proxy.scrollTo("exercise", anchor: .top) }
                } label: {
                  HStack {
                    Text(lift)
                    Spacer()
                    if name == lift { Image(systemName: "checkmark") }
                  }
                }
              }
            }
          } header: {
            Text("Muscle Groups")
          } footer: {
            Text(
              "Total completed sets by primary muscle group. Custom exercises without a group are excluded."
            )
          }
        }
        .onChange(of: group) { _, value in
          if !value.isEmpty {
            withAnimation { proxy.scrollTo("groupResults", anchor: .center) }
          }
        }
      }.navigationTitle("Progress").toolbarTitleDisplayMode(.inlineLarge)
    }
  }
}

struct StrengthChart: View {
  @Environment(Store.self) var store
  let name: String
  let journal: Journal
  @State private var reps: Bool?
  @State private var days = 0
  @State private var points = [LiftPoint]()
  @State private var selection: Date?
  @State private var loading = true

  var body: some View {
    let useReps = reps ?? false
    let unit = useReps ? (name.localizedCaseInsensitiveContains("plank") ? "sec" : "reps") : journal.unit
    let scale = useReps ? 1.0 : journal.scale
    let current =
      selection.flatMap { date in
        points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
      } ?? points.last
    VStack(spacing: 12) {
      Picker("Metric", selection: Binding(get: { useReps }, set: { reps = $0 })) {
        Text("Best weight").tag(false)
        Text(name.localizedCaseInsensitiveContains("plank") ? "Most seconds" : "Most reps").tag(true)
      }.pickerStyle(.segmented)
      Picker("Period", selection: $days) {
        Text("1M").tag(30)
        Text("3M").tag(90)
        Text("1Y").tag(365)
        Text("All").tag(0)
      }.pickerStyle(.segmented)
      if let current {
        let metric = HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(current.value * scale, format: .number.precision(.fractionLength(0...2)))
            .font(.title2.bold()).lineLimit(1).minimumScaleFactor(0.6)
          Text(unit).fixedSize()
        }
        let date = Text(current.date, format: .dateTime.month().day().year())
          .foregroundStyle(.secondary)
        ViewThatFits(in: .horizontal) {
          HStack {
            metric.fixedSize()
            Spacer()
            date.fixedSize()
          }
          VStack(alignment: .leading, spacing: 4) {
            metric
            date
          }
        }
      }
      Chart {
        ForEach(points) { point in
          LineMark(x: .value("Date", point.date), y: .value(unit, point.value * scale))
            .foregroundStyle(Color.ember)
            .symbolSize(points.count < 35 ? 28 : 0)
            .symbol(.circle)
        }
        if let current {
          RuleMark(x: .value("Date", current.date)).foregroundStyle(.secondary.opacity(0.3))
          PointMark(x: .value("Date", current.date), y: .value(unit, current.value * scale))
            .foregroundStyle(Color.ember)
        }
      }
      .chartXSelection(value: $selection).frame(height: 190)
      .overlay {
        if loading {
          ProgressView()
        } else if points.isEmpty {
          Text("No sets in this period").foregroundStyle(.secondary)
        }
      }
    }
    .task(id: "\(days)-\(useReps)-\(store.revision)") {
      guard let url = store.database?.url else { return }
      selection = nil
      loading = true
      let start =
        days == 0
        ? Date.distantPast
        : Calendar.current.date(byAdding: .day, value: -days, to: .now) ?? .distantPast
      let request = Task.detached(priority: .userInitiated) { [name] in
        try Database(url, reader: true).series(name: name, since: start, reps: useReps)
      }
      do {
        let values = try await withTaskCancellationHandler(
          operation: { try await request.value }, onCancel: { request.cancel() })
        try Task.checkCancellation()
        if reps == nil && !values.isEmpty && values.allSatisfy({ $0.value == 0 }) {
          reps = true
          return
        }
        points = values
        loading = false
      } catch is CancellationError { return } catch {
        loading = false
        store.error = error.localizedDescription
      }
    }
  }
}
