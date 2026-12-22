import Charts
import SwiftUI

private struct HistoryDisplayRow: Identifiable, Equatable {
  let row: SessionRow
  let month: String
  let day: String
  let fullDate: String
  let weekdayDate: String
  var id: String { row.id }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.row.id == rhs.row.id && lhs.row.name == rhs.row.name && lhs.row.end == rhs.row.end
      && lhs.row.exercises == rhs.row.exercises && lhs.row.sets == rhs.row.sets
      && lhs.fullDate == rhs.fullDate && lhs.weekdayDate == rhs.weekdayDate
  }

  static func make(_ rows: [SessionRow]) -> [Self] {
    let calendar = Calendar.current
    let now = Date.now
    return rows.map { row in
      let fullDate = row.end.formatted(date: .abbreviated, time: .shortened)
      let weekdayDate = calendar.isDate(row.end, equalTo: now, toGranularity: .year)
        ? row.end.formatted(.dateTime.weekday(.wide).hour().minute())
        : fullDate
      return Self(
        row: row,
        month: row.end.formatted(.dateTime.month(.abbreviated)),
        day: row.end.formatted(.dateTime.day()),
        fullDate: fullDate,
        weekdayDate: weekdayDate)
    }
  }
}

private struct HistoryRowView: View, Equatable {
  let item: HistoryDisplayRow
  let isRevealed: Bool
  let compactDate: Bool

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.item == rhs.item && lhs.isRevealed == rhs.isRevealed && lhs.compactDate == rhs.compactDate
  }

  var body: some View {
    let row = item.row
    HStack(spacing: 14) {
      if compactDate {
        VStack(spacing: 0) {
          Text(item.month)
            .textCase(.uppercase).font(.caption2.bold()).foregroundStyle(Color.ember)
          Text(item.day).font(.system(.title2, design: .rounded, weight: .bold))
        }.frame(width: 52, height: 56).background(Color.ember.opacity(0.09), in: .rect(cornerRadius: 15))
          .accessibilityHidden(true)
          .opacity(isRevealed ? 0 : 1)
      }
      VStack(alignment: .leading, spacing: 4) {
        Text(row.name).font(.headline)
        Text("\(row.exercises) \(row.exercises == 1 ? "exercise" : "exercises") · \(row.sets) \(row.sets == 1 ? "set" : "sets")")
          .font(.subheadline).foregroundStyle(.secondary)
        Text(compactDate ? item.weekdayDate : item.fullDate)
          .font(.caption).foregroundStyle(.secondary).accessibilityLabel(item.fullDate)
      }.padding(.leading, isRevealed && compactDate ? 18 : 0)
    }.padding(.vertical, 4)
  }
}

@MainActor
private final class HistoryRowRevealTracker {
  private var activeID: String?
  private var hideActive: (() -> Void)?

  func reveal(id: String, hide: @escaping () -> Void) {
    if activeID != id {
      let previousHide = hideActive
      activeID = id
      hideActive = hide
      previousHide?()
    } else {
      hideActive = hide
    }
  }

  func hide(id: String) {
    if activeID == id {
      activeID = nil
      hideActive = nil
    }
  }
}

private struct HistoryListRow: View, Equatable {
  let item: HistoryDisplayRow
  let compactDate: Bool
  let revealTracker: HistoryRowRevealTracker
  let onDelete: (SessionRow) -> Void
  @State private var isRevealed = false

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.item == rhs.item && lhs.compactDate == rhs.compactDate
  }

  var body: some View {
    let row = item.row
    NavigationLink(value: row.id) {
      HistoryRowView(
        item: item, isRevealed: isRevealed, compactDate: compactDate
      ).equatable()
    }
    .swipeActions(allowsFullSwipe: false) {
      Button("Delete", systemImage: "trash") { onDelete(row) }.tint(.red)
    } onPresentationChanged: { visible in
      if visible {
        isRevealed = true
        revealTracker.reveal(id: row.id) { isRevealed = false }
      } else {
        isRevealed = false
        revealTracker.hide(id: row.id)
      }
    }
    .onDisappear {
      isRevealed = false
      revealTracker.hide(id: row.id)
    }
  }
}

struct History: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(Store.self) var store
  @State private var search = ""
  @State private var loading = true
  @State private var rows = [HistoryDisplayRow]()
  @State private var loadedTerm = ""
  @State private var loadedRevision = -1
  @State private var importing = false
  @State private var revealTracker = HistoryRowRevealTracker()
  @State private var deleting: SessionRow?
  @State private var more = false
  var body: some View {
    let compactDate = typeSize < .xxLarge
    NavigationStack {
      List {
        ForEach(rows) { item in
          HistoryListRow(
            item: item,
            compactDate: compactDate,
            revealTracker: revealTracker
          ) { deleting = $0 }.equatable()
        }
        if more && loadedTerm == search && loadedRevision == store.revision {
          ProgressView().id(rows.last?.id).task { await load(after: rows.last?.row, replace: false) }
        }
      }.scrollEdgeEffectHidden(true, for: .bottom)
        .navigationDestination(for: String.self) { SessionDestination(id: $0) }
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
          if rows.isEmpty { loading = true }
          if !search.isEmpty && search != loadedTerm {
            try? await Task.sleep(for: .milliseconds(180))
          }
          if !Task.isCancelled { await load(after: nil, replace: true) }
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

  private func load(after cursor: SessionRow?, replace: Bool) async {
    let term = search
    let revision = store.revision
    do {
      let page = try await store.read { try $0.page(after: cursor, matching: term) }
      guard !Task.isCancelled, term == search, revision == store.revision else { return }
      if !replace && cursor?.id != rows.last?.row.id { return }
      let display = HistoryDisplayRow.make(page)
      if replace {
        rows = display
        loadedTerm = term
        loadedRevision = revision
      } else {
        rows.append(contentsOf: display)
      }
      more = page.count == 40
      loading = false
    } catch is CancellationError { return } catch {
      guard !Task.isCancelled else { return }
      if replace {
        rows = []
        loadedTerm = term
        loadedRevision = revision
      }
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
      let result = try? await store.read { try $0.workout(id: id) }
      guard !Task.isCancelled else { return }
      session = result ?? nil
      unavailable = session == nil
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
          if let gym = workout.gym {
            Label(store.gyms.locations.first { $0.id == gym.id }?.name ?? gym.name, systemImage: "building.2")
              .font(.subheadline).foregroundStyle(.secondary)
          }
          let duration = Duration.seconds(workout.duration).formatted(
            .time(pattern: workout.duration >= 3600 ? .hourMinuteSecond : .minuteSecond))
          let volume = (workout.volume * store.scale).formatted(.number.precision(.fractionLength(0...1)))
          let metrics = Group {
            metric("Duration", duration)
            metric("Sets", String(workout.completedCount))
            if workout.volume > 0 {
              metric("Volume", "\(volume) \(store.unit)")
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
          Button("Repeat Workout", systemImage: "arrow.clockwise") { store.start(workout) }
            .disabled(store.active != nil || !workout.exercises.contains { $0.available(at: store.gyms.current) })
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
                  entry.weight * store.scale,
                  format: .number.precision(.fractionLength(0...2)))
                Text(store.unit + " ×")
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

struct ChartMetrics {
  let baseline: Double
  let upper: Double

  init(points: [LiftPoint], scale: Double) {
    var low = Double.infinity
    var high = -Double.infinity
    for point in points {
      let value = point.value * scale
      if value < low { low = value }
      if value > high { high = value }
    }
    if !low.isFinite {
      low = 0
      high = 0
    }
    let padding = max(1, (high - low) * 0.15, high * 0.025)
    baseline = max(0, (low - padding).rounded(.down))
    upper = (high + padding).rounded(.up)
  }
}

func nearestLiftPoint(in points: [LiftPoint], to date: Date) -> LiftPoint? {
  guard !points.isEmpty else { return nil }
  var low = 0
  var high = points.count
  while low < high {
    let mid = (low + high) / 2
    if points[mid].date < date {
      low = mid + 1
    } else {
      high = mid
    }
  }
  if low == 0 { return points[0] }
  if low == points.count { return points[points.count - 1] }
  let before = points[low - 1]
  let after = points[low]
  return date.timeIntervalSince(before.date) <= after.date.timeIntervalSince(date) ? before : after
}

private struct StrengthSection: View {
  let revision: Int
  let names: [String]
  let selectedName: String
  let unit: String
  let scale: Double
  @Binding var selected: String
  @Binding var days: Int

  var body: some View {
    Section {
      if names.isEmpty {
        ContentUnavailableView {
          Label("No lifts yet", systemImage: "chart.xyaxis.line")
        } description: {
          Text("Finish a workout to see your best weight and reps for each exercise.")
        }
      } else {
        Picker("Exercise", selection: Binding(get: { selectedName }, set: { selected = $0 })) {
          ForEach(names, id: \.self) { Text($0) }
        }
        .id("exercise")
        StrengthChart(name: selectedName, unit: unit, scale: scale, days: $days)
          .equatable()
          .id(selectedName)
      }
    } header: {
      Text("Strength").font(.title2.bold()).foregroundStyle(Color.primary).textCase(nil)
    }
  }
}

struct Progress: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(Store.self) var store
  @State private var selected = ""
  @State private var group = ""
  @State private var days = 0
  @State private var cachedNames = [String]()
  @State private var cachedGroupCounts = [String: Int]()
  @State private var cachedMaxGroupCount = 1
  @State private var cachedRevision = -1
  @State private var cachedGroup = ""
  @State private var cachedGroupRevision = -1
  @State private var cachedMatches = [String]()

  private func refreshNames() {
    let sorted = store.totals.keys.sorted()
    let summary = MuscleMap.summary(from: store.totals)
    cachedNames = sorted
    cachedGroupCounts = summary.counts
    cachedMaxGroupCount = summary.maxCount
    cachedRevision = store.revision
    refreshMatches(using: sorted)
  }

  private func refreshMatches(using names: [String]) {
    cachedGroup = group
    cachedGroupRevision = store.revision
    cachedMatches = group.isEmpty ? [] : names.filter { Catalog.exercises[$0] == group }
  }

  var body: some View {
    let cacheValid = cachedRevision == store.revision
    let names = cacheValid ? cachedNames : store.totals.keys.sorted()
    let summary = cacheValid
      ? (counts: cachedGroupCounts, maxCount: cachedMaxGroupCount)
      : MuscleMap.summary(from: store.totals)
    let name = store.totals[selected] != nil ? selected : names.first ?? ""
    NavigationStack {
      ScrollViewReader { proxy in
        List {
          StrengthSection(
            revision: store.revision,
            names: names,
            selectedName: name,
            unit: store.unit,
            scale: store.scale,
            selected: $selected,
            days: $days
          )
          Section {
            MuscleMap(groupCounts: summary.counts, maxCount: summary.maxCount, group: $group)
              .equatable()
              .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            if !group.isEmpty {
              let matches = cachedGroup == group && cachedGroupRevision == store.revision
                ? cachedMatches : names.filter { Catalog.exercises[$0] == group }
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
        .onChange(of: store.revision, initial: true) { refreshNames() }
        .onChange(of: group) { _, value in
          refreshMatches(using: names)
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

private struct StrengthReadout: View {
  let current: LiftPoint
  let metricUnit: String
  let metricScale: Double
  let compact: Bool

  var body: some View {
    let metric = HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text(current.value * metricScale, format: .number.precision(.fractionLength(0...2)))
        .font(.system(.largeTitle, design: .rounded, weight: .bold)).monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.6)
      Text(metricUnit).font(.headline).foregroundStyle(.secondary).fixedSize()
    }
    let date = Text(current.date, format: .dateTime.month().day().year())
      .foregroundStyle(.secondary)
    if compact {
      HStack(alignment: .firstTextBaseline) {
        metric.fixedSize()
        Spacer()
        date.fixedSize()
      }
    } else {
      VStack(alignment: .leading, spacing: 4) {
        metric
        date
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

private struct StaticStrengthPlot: View, Equatable {
  private static let areaGradient = LinearGradient(
    colors: [Color.ember.opacity(0.22), Color.ember.opacity(0.01)],
    startPoint: .top,
    endPoint: .bottom
  )
  private static let lineStyle = StrokeStyle(lineWidth: 2.5, lineCap: .round)

  let points: [LiftPoint]
  let metrics: ChartMetrics
  let metricUnit: String
  let metricScale: Double
  let plotVersion: Int
  @Binding var selection: Date?

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.plotVersion == rhs.plotVersion && lhs.metricScale == rhs.metricScale
      && lhs.metricUnit == rhs.metricUnit && lhs.metrics.baseline == rhs.metrics.baseline
      && lhs.metrics.upper == rhs.metrics.upper
  }

  var body: some View {
    Chart {
      ForEach(points) { point in
        AreaMark(
          x: .value("Date", point.date),
          yStart: .value(metricUnit, metrics.baseline),
          yEnd: .value(metricUnit, point.value * metricScale)
        )
        .foregroundStyle(Self.areaGradient)
        .interpolationMethod(.linear)
        LineMark(
          x: .value("Date", point.date),
          y: .value(metricUnit, point.value * metricScale)
        )
        .foregroundStyle(Color.ember)
        .interpolationMethod(.linear)
        .lineStyle(Self.lineStyle)
        .symbolSize(points.count < 35 ? 28 : 0)
        .symbol(.circle)
      }
    }
    .chartXScale(range: .plotDimension(padding: 10))
    .chartYScale(domain: metrics.baseline...metrics.upper)
    .chartOverlay { proxy in
      StrengthScrubOverlay(
        proxy: proxy,
        points: points,
        metricUnit: metricUnit,
        metricScale: metricScale,
        selection: $selection
      )
    }
  }
}

private struct StrengthScrubOverlay: View {
  private enum DragAxis {
    case undecided
    case horizontal
    case vertical
  }

  private static let ruleStyle = StrokeStyle(lineWidth: 1, dash: [4, 4])

  let proxy: ChartProxy
  let points: [LiftPoint]
  let metricUnit: String
  let metricScale: Double
  @Binding var selection: Date?
  @GestureState private var dragAxis: DragAxis = .undecided

  private func select(at location: CGPoint, in plotFrame: CGRect) {
    guard plotFrame.width > 0 else { return }
    let xPosition = min(max(0, location.x - plotFrame.minX), plotFrame.width)
    if let date = proxy.value(atX: xPosition, as: Date.self) {
      selection = date
    }
  }

  private func accessibilitySummary(for point: LiftPoint?) -> String {
    guard let point else { return "" }
    let value = (point.value * metricScale).formatted(.number.precision(.fractionLength(0...2)))
    let date = point.date.formatted(.dateTime.month().day().year())
    return "\(value) \(metricUnit), \(date)"
  }

  var body: some View {
    let current = selection.flatMap { nearestLiftPoint(in: points, to: $0) } ?? points.last
    GeometryReader { geometry in
      if let plotAnchor = proxy.plotFrame {
        let plotFrame = geometry[plotAnchor]
        ZStack(alignment: .topLeading) {
          Color.clear.contentShape(Rectangle())
          if let current,
            let position = proxy.position(for: (current.date, current.value * metricScale))
          {
            let pointX = plotFrame.minX + position.x
            let pointY = plotFrame.minY + position.y
            if selection != nil {
              Path { path in
                path.move(to: CGPoint(x: pointX, y: plotFrame.minY))
                path.addLine(to: CGPoint(x: pointX, y: plotFrame.maxY))
              }
              .stroke(Color.ember.opacity(0.4), style: Self.ruleStyle)
              .accessibilityHidden(true)
            }
            Circle()
              .fill(Color.ember)
              .frame(width: 9, height: 9)
              .position(x: pointX, y: pointY)
              .accessibilityHidden(true)
          }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Chart selection")
        .onChange(of: selection == nil ? nil : current?.date) { _, date in
          if date != nil { MoveHaptics.selection() }
        }
        .accessibilityValue(accessibilitySummary(for: current))
        .accessibilityAdjustableAction { direction in
          guard !points.isEmpty else { return }
          let index =
            current.flatMap { point in points.firstIndex(where: { $0.date == point.date }) }
            ?? points.count - 1
          switch direction {
          case .increment:
            selection = points[min(points.count - 1, index + 1)].date
          case .decrement:
            selection = points[max(0, index - 1)].date
          @unknown default:
            break
          }
        }
        .gesture(
          SpatialTapGesture().onEnded { value in
            select(at: value.location, in: plotFrame)
          }
        )
        .simultaneousGesture(
          DragGesture(minimumDistance: 6)
            .updating($dragAxis) { value, state, _ in
              if state == .undecided {
                state = abs(value.translation.width) > abs(value.translation.height)
                  ? .horizontal : .vertical
              }
            }
            .onChanged { value in
              let axis: DragAxis =
                dragAxis == .undecided
                ? (abs(value.translation.width) > abs(value.translation.height)
                  ? .horizontal : .vertical)
                : dragAxis
              guard axis == .horizontal else { return }
              select(at: value.location, in: plotFrame)
            }
        )
        .onChange(of: dragAxis) { oldValue, newValue in
          if oldValue == .horizontal && newValue == .undecided {
            selection = nil
          }
        }
      }
    }
  }
}

private struct InteractiveStrengthPlot: View {
  let points: [LiftPoint]
  let metrics: ChartMetrics
  let metricUnit: String
  let metricScale: Double
  let plotVersion: Int
  let compact: Bool
  @State private var selection: Date?

  var body: some View {
    let current = selection.flatMap { nearestLiftPoint(in: points, to: $0) } ?? points.last
    VStack(spacing: 12) {
      if let current {
        StrengthReadout(
          current: current,
          metricUnit: metricUnit,
          metricScale: metricScale,
          compact: compact
        )
      }
      StaticStrengthPlot(
        points: points,
        metrics: metrics,
        metricUnit: metricUnit,
        metricScale: metricScale,
        plotVersion: plotVersion,
        selection: $selection
      )
      .equatable()
      .frame(height: 190)
    }
    .onChange(of: plotVersion) { selection = nil }
  }
}

struct StrengthChart: View, Equatable {
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(Store.self) var store
  let name: String
  let unit: String
  let scale: Double
  @Binding var days: Int
  private let isTimed: Bool
  @State private var selectedGym: UUID?
  private var gym: UUID? {
    guard store.gyms.enabled else { return nil }
    return store.gyms.locations.first { $0.id == selectedGym }?.id
  }
  @State private var userReps: Bool?
  @State private var shownReps = false
  @State private var points = [LiftPoint]()
  @State private var metrics = ChartMetrics(points: [], scale: 1)
  @State private var plotVersion = 0
  @State private var loading = true

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.name == rhs.name && lhs.unit == rhs.unit && lhs.scale == rhs.scale
      && lhs.days == rhs.days
  }

  init(name: String, unit: String, scale: Double, days: Binding<Int>) {
    self.name = name
    self.unit = unit
    self.scale = scale
    _days = days
    isTimed = name.localizedCaseInsensitiveContains("plank")
  }

  var body: some View {
    let metricUnit = shownReps ? (isTimed ? "sec" : "reps") : unit
    let metricScale = shownReps ? 1.0 : scale
    VStack(spacing: 12) {
      if store.gyms.current != nil {
        Picker("Gym", selection: $selectedGym) {
          Text("All Gyms").tag(nil as UUID?)
          ForEach(store.gyms.locations) { Text($0.name).tag(Optional($0.id)) }
        }.pickerStyle(.menu)
        .onChange(of: gym) { selectedGym = gym }
      }
      Picker(
        "Metric",
        selection: Binding(
          get: { shownReps },
          set: {
            shownReps = $0
            userReps = $0
          })
      ) {
        Text("Best weight").tag(false)
        Text(isTimed ? "Most seconds" : "Most reps").tag(true)
      }.pickerStyle(.segmented)
      Picker("Period", selection: $days) {
        Text("1M").tag(30)
        Text("3M").tag(90)
        Text("1Y").tag(365)
        Text("All").tag(0)
      }.pickerStyle(.segmented)
      if loading {
        ProgressView().frame(minHeight: points.count > 1 ? 242 : 64)
      } else if points.isEmpty {
        Text("No sets in this period").foregroundStyle(.secondary).padding(.top)
        if days != 0 {
          Button("Show All") { days = 0 }.buttonStyle(.bordered)
        }
      } else if points.count == 1 {
        if let only = points.last {
          StrengthReadout(
            current: only,
            metricUnit: metricUnit,
            metricScale: metricScale,
            compact: typeSize < .xxLarge
          )
        }
        Label("One workout in this period. Trends appear after two.", systemImage: "chart.line.uptrend.xyaxis")
          .font(.subheadline).foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
      } else {
        InteractiveStrengthPlot(
          points: points,
          metrics: metrics,
          metricUnit: metricUnit,
          metricScale: metricScale,
          plotVersion: plotVersion,
          compact: typeSize < .xxLarge
        )
      }
    }
    .onChange(of: scale) { _, newScale in
      if !shownReps {
        metrics = ChartMetrics(points: points, scale: newScale)
        plotVersion &+= 1
      }
    }
    .task(id: "\(days)-\(userReps.map(String.init) ?? "auto")-\(store.revision)-\(gym?.uuidString ?? "")") {
      loading = true
      let start =
        days == 0
        ? Date.distantPast
        : Calendar.current.date(byAdding: .day, value: -days, to: .now) ?? .distantPast
      let liftName = name
      let preferReps = userReps
      let filter = gym
      do {
        let result = try await store.read {
          try $0.seriesWithFallback(name: liftName, since: start, preferReps: preferReps, gym: filter)
        }
        try Task.checkCancellation()
        shownReps = result.isReps
        points = result.points
        metrics = ChartMetrics(points: result.points, scale: result.isReps ? 1.0 : scale)
        plotVersion &+= 1
        loading = false
      } catch is CancellationError { return } catch {
        points = []
        metrics = ChartMetrics(points: [], scale: 1.0)
        plotVersion &+= 1
        loading = false
        store.error = error.localizedDescription
      }
    }
  }
}
