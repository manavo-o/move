import Charts
import SwiftUI

struct History: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(Store.self) var store
  @State private var search = ""
  @State private var loading = true
  @State private var rows = [SessionRow]()
  @State private var importing = false
  @State private var revealedSession: String?
  @State private var deleting: SessionRow?
  @State private var more = false
  var body: some View {
    NavigationStack {
      List {
        ForEach(rows) { row in
          NavigationLink {
            SessionDestination(id: row.id)
          } label: {
            HStack(spacing: 14) {
              if typeSize < .xxLarge {
                VStack(spacing: 0) {
                  Text(row.end, format: .dateTime.month(.abbreviated))
                    .textCase(.uppercase).font(.caption2.bold()).foregroundStyle(Color.ember)
                  Text(row.end, format: .dateTime.day()).font(.system(.title2, design: .rounded, weight: .bold))
                }.frame(width: 52, height: 56).background(Color.ember.opacity(0.09), in: .rect(cornerRadius: 15))
                  .accessibilityHidden(true)
                  .opacity(revealedSession == row.id ? 0 : 1)
              }
              VStack(alignment: .leading, spacing: 4) {
                Text(row.name).font(.headline)
                Text("\(row.exercises) \(row.exercises == 1 ? "exercise" : "exercises") · \(row.sets) \(row.sets == 1 ? "set" : "sets")")
                  .font(.subheadline).foregroundStyle(.secondary)
                let date = row.end.formatted(date: .abbreviated, time: .shortened)
                Text(typeSize >= .xxLarge || !Calendar.current.isDate(row.end, equalTo: .now, toGranularity: .year)
                  ? date : row.end.formatted(.dateTime.weekday(.wide).hour().minute()))
                  .font(.caption).foregroundStyle(.secondary).accessibilityLabel(date)
              }.padding(.leading, revealedSession == row.id && typeSize < .xxLarge ? 18 : 0)
            }.padding(.vertical, 4)
          }
          .swipeActions(allowsFullSwipe: false) {
            Button("Delete", systemImage: "trash") { deleting = row }.tint(.red)
          } onPresentationChanged: { visible in
            if visible { revealedSession = row.id }
            else if revealedSession == row.id { revealedSession = nil }
          }
        }
        if more {
          ProgressView().id(rows.last?.id).task { await load(after: rows.last) }
        }
      }.scrollEdgeEffectHidden(true, for: .bottom)
        .contentMargins(.bottom, 24, for: .scrollContent)
        .navigationTitle("History")
        .toolbarTitleDisplayMode(.inlineLarge)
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
        .task(id: "\(store.revision)-\(search)") {
          more = false
          loading = true
          rows = []
          if !search.isEmpty { try? await Task.sleep(for: .milliseconds(180)) }
          if !Task.isCancelled { await load(after: nil) }
        }
        .overlay {
          if !loading && rows.isEmpty && !search.isEmpty {
            ContentUnavailableView.search(text: search)
          } else if loading && rows.isEmpty && store.latest != nil {
            ProgressView("Loading workouts")
          } else if store.latest == nil {
            ContentUnavailableView {
              Label("No Workouts Yet", systemImage: "calendar")
            } description: {
              Text("Finish a workout to see its sets and weights here.")
            } actions: {
              Button("Import Workouts") { importing = true }.buttonStyle(.bordered)
            }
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

struct SessionDestination: View {
  @Environment(Store.self) private var store
  let id: String
  var readOnly = false
  @State private var session: Workout?
  @State private var unavailable = false

  var body: some View {
    Group {
      if let session { WorkoutDetail(workout: session, allowRepeat: !readOnly, isRecap: readOnly) }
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
  var isRecap = false

  private func metric(_ title: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.subheadline).foregroundStyle(.secondary)
      Text(value).font(.system(.title3, design: .rounded, weight: .bold)).monospacedDigit()
    }.accessibilityElement(children: .combine)
  }

  var body: some View {
    List {
      Section {
        VStack(alignment: .leading, spacing: 15) {
          Text(workout.name).font(.system(.title, design: .rounded, weight: .bold))
            .fixedSize(horizontal: false, vertical: true)
          if let end = workout.ended {
            Text(end, format: .dateTime.weekday(.wide).month().day().year().hour().minute())
              .font(.subheadline).foregroundStyle(.secondary)
          }
          let duration = Duration.seconds(workout.duration).formatted(
            .time(pattern: workout.duration >= 3600 ? .hourMinuteSecond : .minuteSecond))
          let volume = (workout.volume * store.journal.scale).formatted(.number.precision(.fractionLength(0...1)))
          let metrics = Group {
            metric("Duration", duration)
            metric("Sets", String(workout.completedCount))
            if workout.volume > 0 {
              metric("Volume", "\(volume) \(store.journal.unit)")
            } else {
              metric("Exercises", String(workout.exercises.count))
            }
          }
          ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
              metrics.fixedSize().frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 12) { metrics }
          }
        }.padding(.vertical, 6)
        if allowRepeat {
          Button("Repeat Workout", systemImage: "arrow.clockwise") { store.start(workout) }.disabled(store.journal.active != nil)
        }
      }
      ForEach(workout.exercises) { exercise in
        Section {
          ForEach(exercise.sets.enumerated(), id: \.element.id) { offset, entry in
            HStack(spacing: 4) {
              Text("Set \(offset + 1)").font(.subheadline).foregroundStyle(.secondary)
              Spacer(minLength: 10)
              if entry.weight > 0 {
                Text(
                  entry.weight * store.journal.scale,
                  format: .number.precision(.fractionLength(0...2)))
                Text(store.journal.unit + " ×")
              }
              Text("\(entry.reps) " + (exercise.timed ? "sec" : "reps"))
            }.monospacedDigit()
          }
        } header: {
          Text(exercise.name).font(.headline).foregroundStyle(Color.primary).textCase(nil)
        }
      }
    }.navigationTitle(isRecap ? "Workout Recap" : "Workout Details").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if allowRepeat { Button("Edit") { editing = true } }
      }
      .sheet(isPresented: $editing) {
        HistoryEditor(draft: workout) { workout = $0 }
      }
  }
}

struct Progress: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(Store.self) var store
  @State private var selected = ""
  @State private var group = ""
  @State private var days = 0
  var body: some View {
    let journal = store.journal
    let names = store.totals.keys.sorted()
    let name = names.contains(selected) ? selected : names.first ?? ""
    NavigationStack {
      ScrollViewReader { proxy in
        List {
          Section {
            if names.isEmpty {
              ContentUnavailableView {
                Label("No lifts yet", systemImage: "chart.xyaxis.line")
              } description: {
                Text("Finish a workout to see your best weight and reps for each exercise.")
              }
            } else {
              Picker("Exercise", selection: Binding(get: { name }, set: { selected = $0 })) {
                ForEach(names, id: \.self) { Text($0) }
              }
              .id("exercise")
              StrengthChart(name: name, journal: journal, days: $days).id(name)
            }
          } header: {
            Text("Strength").font(.title2.bold()).foregroundStyle(Color.primary).textCase(nil)
          }
          Section {
            MuscleMap(totals: store.totals, group: $group)
              .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            if !group.isEmpty {
              let matches = names.filter { Catalog.exercises[$0] == group }
              Text(group).font(.headline).id("groupResults")
              if matches.isEmpty {
                Text("No sets recorded for \(group.lowercased()).").foregroundStyle(.secondary)
              }
              ForEach(matches, id: \.self) { lift in
                Button {
                  selected = lift
                  withAnimation(reduceMotion ? nil : .snappy) { proxy.scrollTo("exercise", anchor: .top) }
                } label: {
                  HStack {
                    Text(lift).foregroundStyle(Color.primary)
                    Spacer()
                    let count = store.totals[lift, default: 0]
                    Text(count == 1 ? "1 set" : "\(count) sets").foregroundStyle(Color(uiColor: .secondaryLabel))
                    if name == lift { Image(systemName: "checkmark") }
                  }
                }
              }
            }
          } header: {
            Text("Muscle Groups").font(.title2.bold()).foregroundStyle(Color.primary).textCase(nil)
          } footer: {
            Text(
              "Total completed sets by primary muscle group. Custom exercises without a group are excluded."
            )
          }
        }
        .onChange(of: group) { _, value in
          if !value.isEmpty {
            withAnimation(reduceMotion ? nil : .snappy) { proxy.scrollTo("groupResults", anchor: .center) }
          }
        }
      }.scrollEdgeEffectHidden(true, for: .bottom)
        .contentMargins(.bottom, 24, for: .scrollContent)
        .navigationTitle("Progress").toolbarTitleDisplayMode(.inlineLarge)
    }
  }
}

struct StrengthChart: View {
  @Environment(Store.self) var store
  let name: String
  let journal: Journal
  @Binding var days: Int
  @State private var reps: Bool?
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
      if let current, !loading {
        let metric = HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(current.value * scale, format: .number.precision(.fractionLength(0...2)))
            .font(.system(.largeTitle, design: .rounded, weight: .bold)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.6)
          Text(unit).font(.headline).foregroundStyle(.secondary).fixedSize()
        }
        let date = Text(current.date, format: .dateTime.month().day().year())
          .foregroundStyle(.secondary)
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .firstTextBaseline) {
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
      if loading {
        ProgressView().frame(minHeight: points.count > 1 ? 242 : 64)
      } else if points.isEmpty {
        Text("No sets in this period").foregroundStyle(.secondary).padding(.top)
        if days != 0 {
          Button("Show All") { days = 0 }.buttonStyle(.bordered)
        }
      } else if points.count == 1 {
        Label("One workout in this period. Trends appear after two.", systemImage: "chart.line.uptrend.xyaxis")
          .font(.subheadline).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
      } else {
        let values = points.map { $0.value * scale }
        let low = values.min() ?? 0
        let high = values.max() ?? 0
        let padding = max(1, (high - low) * 0.15, high * 0.025)
        let baseline = max(0, (low - padding).rounded(.down))
        Chart {
          ForEach(points) { point in
            AreaMark(x: .value("Date", point.date), yStart: .value(unit, baseline),
              yEnd: .value(unit, point.value * scale))
              .foregroundStyle(LinearGradient(colors: [Color.ember.opacity(0.22), Color.ember.opacity(0.01)],
                startPoint: .top, endPoint: .bottom))
              .interpolationMethod(.linear)
            LineMark(x: .value("Date", point.date), y: .value(unit, point.value * scale))
              .foregroundStyle(Color.ember)
              .interpolationMethod(.linear)
              .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
              .symbolSize(points.count < 35 ? 28 : 0)
              .symbol(.circle)
          }
          if let current {
            if selection != nil {
              RuleMark(x: .value("Date", current.date)).foregroundStyle(Color.ember.opacity(0.4))
                .lineStyle(StrokeStyle(dash: [4, 4]))
            }
            PointMark(x: .value("Date", current.date), y: .value(unit, current.value * scale))
              .foregroundStyle(Color.ember).symbolSize(80)
          }
        }
        .chartXScale(range: .plotDimension(padding: 10))
        .chartYScale(domain: baseline...(high + padding).rounded(.up))
        .chartXSelection(value: $selection).frame(height: 190)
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
        points = []
        loading = false
        store.error = error.localizedDescription
      }
    }
  }
}
