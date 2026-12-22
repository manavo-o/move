import Foundation
import Observation
import Synchronization

struct RepTarget: Codable, Equatable {
  var lower: Int
  var upper: Int
  var toFailure: Bool?
  var isFailure: Bool { toFailure == true }
  var isRange: Bool { lower != upper }
  var isValid: Bool { isFailure ? lower == 0 && upper == 0 : lower > 0 && upper >= lower && upper <= 9999 }
  var label: String { isFailure ? "Failure" : isRange ? "\(lower)–\(upper)" : "\(lower)" }
}

struct Entry: Codable, Identifiable, Equatable {
  var id = UUID()
  var weight = 0.0
  var reps = 8
  var done = false
  var target: RepTarget?
  var goal: RepTarget { target ?? RepTarget(lower: reps, upper: reps) }
  var isValid: Bool { reps > 0 && weight >= 0 && weight.isFinite }
  var canComplete: Bool {
    isValid || (reps == 0 && !goal.isRange && !goal.isFailure && goal.isValid && weight >= 0 && weight.isFinite)
  }

  func unlogged() -> Entry { Entry(reps: 0, target: goal) }

  mutating func toggleCompletion() {
    if done {
      done = false
      return
    }
    guard canComplete else { return }
    if reps == 0 { reps = goal.lower }
    done = true
  }
}

struct GymVariant: Codable, Equatable {
  struct Movement: Codable, Equatable {
    var name: String
    var historyName: String?
    var historyStart: Date?
  }

  var utName: String
  var home: Movement?
}

struct GymLocation: Codable, Identifiable, Equatable {
  var id: String
  var name: String
}

struct Exercise: Codable, Identifiable, Equatable {
  var id = UUID()
  var name: String
  var icon: String?
  var sets = (0..<3).map { _ in Entry() }
  var historyName: String?
  var historyStart: Date?
  var gym: String?
  var gymVariant: GymVariant?
  var onlyAt: String?
  var availableGyms: [String]?
  var separateGymHistory: Bool?
  var paused: Bool?
  var restSeconds: Int?

  func planned(at location: String?) -> Exercise? {
    guard paused != true else { return nil }
    if let location {
      if let availableGyms, !availableGyms.contains(location) { return nil }
      if availableGyms == nil, let onlyAt, onlyAt != location { return nil }
    }
    var exercise = self
    if let gymVariant, let location {
      let home = gymVariant.home ?? .init(
        name: name, historyName: historyName, historyStart: historyStart)
      let movement = location == "UT" ? .init(name: gymVariant.utName) : home
      exercise.name = movement.name
      exercise.historyName = movement.historyName
      exercise.historyStart = movement.historyStart
    }
    if separateGymHistory ?? (gymVariant != nil || gym != nil) {
      exercise.gym = location
    } else {
      exercise.gym = nil
    }
    return exercise
  }

  struct Identity: Codable, Equatable {
    let id: UUID
    let name: String
    let icon: String?
    let historyName: String?
    let historyStart: Date?
  }

  var priorNames: [Identity]?
  var identity: Identity {
    Identity(id: id, name: name, icon: icon, historyName: historyName, historyStart: historyStart)
  }

  mutating func restoreName(_ name: String) -> Bool {
    guard let names = priorNames, let index = names.lastIndex(where: { $0.name == name })
    else { return false }
    let original = names[index]
    self.name = original.name
    id = original.id
    icon = original.icon
    historyName = original.historyName
    historyStart = original.historyStart
    priorNames = index == 0 ? nil : Array(names.prefix(index))
    return true
  }

  var movementKey: String { historyName ?? name }
  var historyKey: String {
    guard let gym else { return movementKey }
    return movementKey + "\u{001F}" + gym
  }
  var timed: Bool { historyKey.localizedCaseInsensitiveContains("plank") }

  mutating func editName(_ newName: String, keepingHistory: Bool, matchingHistory: String? = nil) {
    let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != name else { return }
    if restoreName(trimmed) { return }
    priorNames = (priorNames ?? []) + [identity]
    if keepingHistory {
      historyName = movementKey == trimmed ? nil : movementKey
    } else {
      id = UUID()
      icon = nil
      historyName = matchingHistory == trimmed ? nil : matchingHistory
      historyStart = nil
    }
    name = trimmed
  }

  var sharedGoal: RepTarget? {
    guard let first = sets.first?.goal, sets.allSatisfy({ $0.goal == first }) else { return nil }
    return first
  }

  var targetSummary: String {
    guard !sets.isEmpty else { return "No sets" }
    let unit = timed ? "sec" : "reps"
    if let sharedGoal {
      return sharedGoal.isFailure ? "\(sets.count) sets to failure" : "\(sets.count) × \(sharedGoal.label) \(unit)"
    }
    let targets = sets.prefix(4).map { $0.goal.label }.joined(separator: ", ")
    if sets.count > 4 { return "\(sets.count) sets · \(targets), … \(unit)" }
    return "\(targets) \(unit)"
  }

  var isComplete: Bool { sets.allSatisfy(\.done) }
  var completed: [Entry] { sets.filter(\.done) }
}

struct Workout: Codable, Identifiable {
  var id = UUID()
  var name: String
  var exercises: [Exercise]
  var icon: String?
  var started = Date.now
  var ended: Date?
  var gym: String?
  var completed: [Entry] { exercises.flatMap(\.completed) }
  var completedCount: Int {
    exercises.reduce(0) { $0 + $1.sets.count(where: \.done) }
  }
  var volume: Double {
    exercises.reduce(0.0) { total, exercise in
      exercise.sets.reduce(total) { $1.done ? $0 + $1.weight * Double($1.reps) : $0 }
    }
  }
  var duration: Int { Int((ended ?? .now).timeIntervalSince(started)) }
  func fresh(at date: Date = .now, gym: String? = nil) -> Self {
    var copy = self
    copy.id = UUID()
    copy.started = date
    copy.ended = nil
    copy.gym = gym ?? self.gym
    copy.exercises = exercises.compactMap { $0.planned(at: copy.gym) }
    for i in copy.exercises.indices {
      copy.exercises[i].priorNames = nil
      copy.exercises[i].sets = copy.exercises[i].sets.map { $0.unlogged() }
    }
    return copy
  }
  static func routine(_ name: String, _ names: [String]) -> Self {
    Self(name: name, exercises: names.map { Exercise(name: $0) })
  }
}

struct Journal: Codable {
  var routines = [Workout]()
  var schedule: [Int: UUID]?
  var gym: String?
  var gyms: [GymLocation]?

  mutating func removeRoutine(_ id: UUID) {
    routines.removeAll { $0.id == id }
    schedule = schedule?.filter { $0.value != id }
    if schedule?.isEmpty == true { schedule = nil }
  }

  func scheduledWorkout(from date: Date, sessions: [SessionRow], calendar: Calendar = .current)
    -> (workout: Workout, date: Date)?
  {
    Self.scheduledWorkout(
      schedule: schedule, routines: routines, from: date, sessions: sessions, calendar: calendar)
  }

  static func scheduledWorkout(
    schedule: [Int: UUID]?, routines: [Workout], from date: Date, sessions: [SessionRow],
    calendar: Calendar = .current
  ) -> (workout: Workout, date: Date)? {
    guard let schedule, !schedule.isEmpty else { return nil }
    for offset in 0...7 {
      guard let day = calendar.date(byAdding: .day, value: offset, to: date),
        let id = schedule[calendar.component(.weekday, from: day)],
        let routine = routines.first(where: { $0.id == id })
      else { continue }
      if offset == 0,
        sessions.contains(where: {
          $0.name == routine.name && calendar.isDate($0.end, inSameDayAs: day)
        })
      {
        continue
      }
      return (routine, day)
    }
    return nil
  }

  var active: Workout?
  var healthQueue: [UUID]?
  var goal = 3
  var rest = 90
  var pounds = Locale.current.measurementSystem == .us
  var unit: String { pounds ? "lb" : "kg" }
  var scale: Double { pounds ? 2.20462262185 : 1 }

  mutating func finish(at date: Date = .now) -> Workout? {
    guard var workout = active,
      workout.exercises.contains(where: { $0.sets.contains(where: \.done) })
    else { return nil }
    workout.ended = date
    for i in workout.exercises.indices {
      workout.exercises[i].priorNames = nil
      workout.exercises[i].sets.removeAll { !$0.done }
    }
    workout.exercises.removeAll { $0.sets.isEmpty }
    if date > workout.started { healthQueue?.append(workout.id) }
    active = nil
    return workout
  }
}

private struct QueueBox<Value>: @unchecked Sendable {
  let value: Value
}

private final class JournalQueue {
  private struct Pending {
    var base: Journal?
    var baseScheduled = false
    var active: Workout??
    var activeToken: UInt64 = 0
    var activeWorkItem: DispatchWorkItem?
    var activeScheduled = false
  }

  private let queue = DispatchQueue(label: "Move.journal", qos: .userInitiated)
  private let debounceInterval: DispatchTimeInterval = .milliseconds(350)
  private let pending = Mutex(Pending())

  func submitBase(_ journal: Journal, to database: Database, failed: @escaping (String) -> Void) {
    let box = QueueBox(value: database)
    var base = journal
    base.active = nil
    let shouldEnqueue = pending.withLock { state in
      state.base = base
      guard !state.baseScheduled else { return false }
      state.baseScheduled = true
      return true
    }
    guard shouldEnqueue else { return }
    queue.async { [weak self] in
      guard let self else { return }
      let snapshot = self.pending.withLock { state -> Journal? in
        defer {
          state.base = nil
          state.baseScheduled = false
        }
        return state.base
      }
      guard let snapshot else { return }
      do { try box.value.saveBase(snapshot) } catch {
        let message = error.localizedDescription
        DispatchQueue.main.async { failed(message) }
      }
    }
  }

  func submitActive(
    _ active: Workout?, to database: Database, immediate: Bool,
    failed: @escaping (String) -> Void
  ) {
    let box = QueueBox(value: database)
    if immediate {
      let shouldEnqueue = pending.withLock { state in
        state.activeToken &+= 1
        state.activeWorkItem?.cancel()
        state.activeWorkItem = nil
        state.active = .some(active)
        guard !state.activeScheduled else { return false }
        state.activeScheduled = true
        return true
      }
      guard shouldEnqueue else { return }
      queue.async { [weak self] in
        guard let self else { return }
        let snapshot = self.pending.withLock { state -> Workout?? in
          defer {
            state.active = nil
            state.activeScheduled = false
          }
          return state.active
        }
        guard let snapshot else { return }
        do { try box.value.saveActive(snapshot) } catch {
          let message = error.localizedDescription
          DispatchQueue.main.async { failed(message) }
        }
      }
      return
    }
    let work = pending.withLock { state -> DispatchWorkItem in
      state.activeToken &+= 1
      let token = state.activeToken
      state.activeWorkItem?.cancel()
      state.active = .some(active)
      let item = DispatchWorkItem { [weak self] in
        guard let self else { return }
        let snapshot = self.pending.withLock { current -> Workout?? in
          guard current.activeToken == token else { return nil }
          defer {
            current.active = nil
            current.activeWorkItem = nil
          }
          return current.active
        }
        guard let snapshot else { return }
        do { try box.value.saveActive(snapshot) } catch {
          let message = error.localizedDescription
          DispatchQueue.main.async { failed(message) }
        }
      }
      state.activeWorkItem = item
      return item
    }
    queue.asyncAfter(deadline: .now() + debounceInterval, execute: work)
  }

  @MainActor func perform<T>(
    database: Database, replacePending: Bool, token: CancellationToken,
    _ operation: @escaping (Database) throws -> T
  ) async throws -> T {
    let box = QueueBox(value: database)
    let flushed = pending.withLock { state -> (base: Journal?, active: Workout??) in
      state.activeToken &+= 1
      state.activeWorkItem?.cancel()
      state.activeWorkItem = nil
      if replacePending {
        state.base = nil
        state.active = nil
        return (nil, nil)
      }
      let base = state.base
      let active = state.active
      state.base = nil
      state.active = nil
      return (base, active)
    }
    return try await withCheckedThrowingContinuation { continuation in
      queue.async {
        if let base = flushed.base {
          do { try box.value.saveBase(base) } catch {
            continuation.resume(throwing: error)
            return
          }
        }
        if let active = flushed.active {
          do { try box.value.saveActive(active) } catch {
            continuation.resume(throwing: error)
            return
          }
        }
        if token.isCancelled {
          continuation.resume(throwing: CancellationError())
          return
        }
        box.value.cancellation = token
        defer { box.value.cancellation = nil }
        continuation.resume(with: Result { try operation(box.value) })
      }
    }
  }
}

private final class ReaderQueue {
  private let queue = DispatchQueue(label: "Move.reader", qos: .userInitiated)
  private let database: QueueBox<Database>

  init(_ database: Database) {
    self.database = QueueBox(value: database)
  }

  func perform<T>(
    token: CancellationToken, _ operation: @escaping (Database) throws -> T
  ) async throws -> T {
    let box = database
    return try await withCheckedThrowingContinuation { continuation in
      queue.async {
        if token.isCancelled {
          continuation.resume(throwing: CancellationError())
          return
        }
        box.value.cancellation = token
        defer { box.value.cancellation = nil }
        continuation.resume(with: Result { try operation(box.value) })
      }
    }
  }
}

@Observable final class Store {
  var routines: [Workout] {
    didSet { saveBase() }
  }
  var schedule: [Int: UUID]? {
    didSet { saveBase() }
  }
  @ObservationIgnored private var activeState: Workout?
  @ObservationIgnored private var activeDirty = false
  var active: Workout? {
    get {
      access(keyPath: \.active)
      return activeState
    }
    set {
      activeDirty = false
      withMutation(keyPath: \.active) { activeState = newValue }
      saveActive(immediate: true)
    }
  }
  var healthQueue: [UUID]? {
    didSet { saveBase() }
  }
  var goal: Int {
    didSet { saveBase() }
  }
  var rest: Int {
    didSet { saveBase() }
  }
  var pounds: Bool {
    didSet { saveBase() }
  }
  var unit: String { pounds ? "lb" : "kg" }
  var scale: Double { pounds ? 2.20462262185 : 1 }

  @ObservationIgnored private var batchingBase = false

  private func baseSnapshot() -> Journal {
    Journal(
      routines: routines, schedule: schedule, gym: gym, gyms: gyms, active: nil, healthQueue: healthQueue,
      goal: goal, rest: rest, pounds: pounds)
  }

  var gym: String? { didSet { saveBase() } }
  var gyms: [GymLocation]? { didSet { saveBase() } }

  var locations: [GymLocation] {
    if let gyms { return gyms }
    let legacy = routines.flatMap(\.exercises).contains { $0.gymVariant != nil || $0.onlyAt != nil }
    return legacy ? [.init(id: "Home", name: "Home"), .init(id: "UT", name: "UT")] : []
  }

  private func snapshot() -> Journal {
    Journal(
      routines: routines, schedule: schedule, gym: gym, gyms: gyms, active: active, healthQueue: healthQueue,
      goal: goal, rest: rest, pounds: pounds)
  }

  var journal: Journal {
    get { snapshot() }
    set {
      batchingBase = true
      routines = newValue.routines
      gym = newValue.gym
      gyms = newValue.gyms
      if schedule != newValue.schedule { schedule = newValue.schedule }
      if healthQueue != newValue.healthQueue { healthQueue = newValue.healthQueue }
      if goal != newValue.goal { goal = newValue.goal }
      if rest != newValue.rest { rest = newValue.rest }
      if pounds != newValue.pounds { pounds = newValue.pounds }
      batchingBase = false
      saveBase()
      active = newValue.active
    }
  }

  func removeRoutine(_ id: UUID) {
    batchingBase = true
    routines.removeAll { $0.id == id }
    let filtered = schedule?.filter { $0.value != id }
    schedule = filtered?.isEmpty == true ? nil : filtered
    batchingBase = false
    saveBase()
  }

  func scheduledWorkout(
    from date: Date, sessions: [SessionRow], calendar: Calendar = .current
  ) -> (workout: Workout, date: Date)? {
    Journal.scheduledWorkout(
      schedule: schedule, routines: routines, from: date, sessions: sessions, calendar: calendar)
  }

  var error: String?
  var presenting = false {
    didSet {
      if oldValue && !presenting && activeDirty {
        activeDirty = false
        withMutation(keyPath: \.active) {}
      }
    }
  }
  var pendingStart: Workout?

  func presentPendingWorkout() {
    guard let pendingStart else { return }
    self.pendingStart = nil
    start(pendingStart)
  }

  private(set) var database: Database?
  @ObservationIgnored private var reader: ReaderQueue?
  private(set) var latest: SessionRow?
  private(set) var totals = [String: Int]()
  @ObservationIgnored private var totalsByNormalized = [String: [String]]()
  @ObservationIgnored private var totalsByCanonical = [String: [String]]()
  @ObservationIgnored private var totalsIndexReady = false
  private(set) var revision = 0

  private func setTotals(_ next: [String: Int]) {
    totals = next
    totalsIndexReady = false
    totalsByNormalized.removeAll(keepingCapacity: true)
    totalsByCanonical.removeAll(keepingCapacity: true)
  }

  private func ensureTotalsIndex() {
    guard !totalsIndexReady else { return }
    var byNormalized = [String: [String]]()
    var byCanonical = [String: [String]]()
    for key in totals.keys {
      let norm = ExerciseSearch.normalize(key)
      if !norm.isEmpty { byNormalized[norm, default: []].append(key) }
      if let canon = ExerciseSearch.canonical(key) {
        byCanonical[canon, default: []].append(key)
      }
    }
    totalsByNormalized = byNormalized
    totalsByCanonical = byCanonical
    totalsIndexReady = true
  }

  func matchingHistory(for name: String) -> String? {
    if totals[name] != nil { return name }
    let normalized = ExerciseSearch.normalize(name)
    guard !normalized.isEmpty else { return nil }
    var alias: String?
    var ambiguousAlias = false
    for routine in routines {
      for lift in routine.exercises where lift.name == name {
        let key = lift.historyKey
        guard totals[key] != nil else { continue }
        if alias == nil {
          alias = key
        } else if alias != key {
          ambiguousAlias = true
          break
        }
      }
      if ambiguousAlias { break }
    }
    if !ambiguousAlias, let alias { return alias }
    let canonical = ExerciseSearch.canonical(name)
    if let canonical, totals[canonical] != nil { return canonical }
    ensureTotalsIndex()
    var matched: String?
    if let entries = totalsByNormalized[normalized] {
      for entry in entries {
        if matched == nil {
          matched = entry
        } else if matched != entry {
          return nil
        }
      }
    }
    if let canonical, let entries = totalsByCanonical[canonical] {
      for entry in entries {
        if matched == nil {
          matched = entry
        } else if matched != entry {
          return nil
        }
      }
    }
    return matched
  }

  private(set) var finishes = 0
  private(set) var lastFinishedID: UUID?
  @ObservationIgnored private let writer = JournalQueue()
  private(set) var committing = false
  @ObservationIgnored private var changedBaseDuringCommit = false
  @ObservationIgnored private var changedActiveDuringCommit = false

  init(url: URL = URL.applicationSupportDirectory.appending(path: "journal.json")) {
    var initial = Journal()
    var openedDB: Database?
    var openedReader: ReaderQueue?
    var initialLatest: SessionRow?
    var initialTotals = [String: Int]()
    var initError: String?
    do {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      let db = try Database(url.appendingPathExtension("sqlite"))
      let (existing, needsMigration) = try db.loadState()
      if let existing {
        initial = existing
        if needsMigration {
          try db.save(existing)
        }
      } else if FileManager.default.fileExists(atPath: url.path) {
        struct Legacy: Decodable { var history: [Workout] }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        let legacy = try decoder.decode(Legacy.self, from: data)
        let state = try decoder.decode(Journal.self, from: data)
        try db.transaction {
          for workout in legacy.history { try db.insert(workout) }
          try db.save(state)
        }
        initial = state
      } else {
        initial = Journal()
      }
      openedDB = db
      openedReader = ReaderQueue(try Database(db.url, reader: true))
      do {
        initialLatest = try db.latest()
        initialTotals = try db.totals()
      } catch { initError = error.localizedDescription }
    } catch {
      initial = Journal()
      initError =
        "Couldn’t open the journal. Changes won’t be saved. " + error.localizedDescription
    }
    batchingBase = true
    routines = initial.routines
    schedule = initial.schedule
    gym = initial.gym
    gyms = initial.gyms
    activeState = initial.active
    healthQueue = initial.healthQueue
    goal = initial.goal
    rest = initial.rest
    pounds = initial.pounds
    batchingBase = false
    database = openedDB
    reader = openedReader
    latest = initialLatest
    totals = initialTotals
    error = initError
  }

  @MainActor func read<T>(_ operation: @escaping (Database) throws -> T) async throws -> T {
    guard let reader else { throw DatabaseError(errorDescription: "Journal unavailable.") }
    let token = CancellationToken()
    return try await withTaskCancellationHandler {
      try await reader.perform(token: token, operation)
    } onCancel: {
      token.cancel()
    }
  }

  @MainActor func perform<T>(_ operation: @escaping (Database) throws -> T) async throws -> T {
    try await perform(replacePending: false, operation)
  }

  @MainActor private func perform<T>(
    replacePending: Bool, _ operation: @escaping (Database) throws -> T
  ) async throws -> T {
    guard let database else { throw DatabaseError(errorDescription: "Journal unavailable.") }
    let token = CancellationToken()
    return try await withTaskCancellationHandler {
      try await writer.perform(
        database: database, replacePending: replacePending, token: token, operation)
    } onCancel: {
      token.cancel()
    }
  }

  @MainActor func refresh() async {
    do {
      let result = try await read { (try $0.latest(), try $0.totals()) }
      latest = result.0
      setTotals(result.1)
      revision += 1
    } catch { self.error = error.localizedDescription }
  }

  func updateActive(_ workout: Workout) {
    guard activeState?.id == workout.id else { return }
    activeState = workout
    activeDirty = true
    saveActive(immediate: false)
  }

  @MainActor func flushActive() async { _ = try? await perform { _ in } }

  private func saveBase() {
    guard !batchingBase else { return }
    if committing {
      changedBaseDuringCommit = true
      return
    }
    guard let database else { return }
    writer.submitBase(baseSnapshot(), to: database) { [weak self] message in self?.error = message }
  }

  private func saveActive(immediate: Bool) {
    guard !batchingBase else { return }
    if committing {
      changedActiveDuringCommit = true
      return
    }
    guard let database else { return }
    writer.submitActive(activeState, to: database, immediate: immediate) { [weak self] message in
      self?.error = message
    }
  }

  @MainActor private func commit(
    _ next: Journal, workout: Workout? = nil, edit: ((inout Journal) throws -> Void)? = nil
  ) async throws {
    guard !committing else { throw DatabaseError(errorDescription: "Journal busy. Try again.") }
    committing = true
    defer {
      committing = false
      if changedBaseDuringCommit {
        changedBaseDuringCommit = false
        saveBase()
      }
      if changedActiveDuringCommit {
        changedActiveDuringCommit = false
        saveActive(immediate: false)
      }
    }
    try await perform(replacePending: true) { database in
      try database.transaction {
        if let workout { try database.insert(workout) }
        try database.save(next)
      }
    }
    batchingBase = true
    defer { batchingBase = false }
    if !changedBaseDuringCommit && !changedActiveDuringCommit {
      if edit != nil || routines.count != next.routines.count || routines.map(\.id) != next.routines.map(\.id) {
        routines = next.routines
      }
      if schedule != next.schedule { schedule = next.schedule }
      if healthQueue != next.healthQueue { healthQueue = next.healthQueue }
      if goal != next.goal { goal = next.goal }
      if rest != next.rest { rest = next.rest }
      if pounds != next.pounds { pounds = next.pounds }
      if activeState?.id != next.active?.id || activeDirty {
        activeDirty = false
        withMutation(keyPath: \.active) { activeState = next.active }
      }
    } else if let workout {
      if activeState?.id == workout.id {
        activeDirty = false
        withMutation(keyPath: \.active) { activeState = nil }
      }
      if let end = workout.ended, end > workout.started { healthQueue?.append(workout.id) }
    } else if let edit {
      var merged = snapshot()
      try edit(&merged)
      routines = merged.routines
      schedule = merged.schedule
      goal = merged.goal
      rest = merged.rest
      pounds = merged.pounds
    } else if let routine = next.routines.last {
      routines.append(routine)
    }
  }

  @MainActor func editPlan(_ edit: @escaping (inout Journal) throws -> Void) async throws {
    var next = snapshot()
    try edit(&next)
    try await commit(next, edit: edit)
  }

  @MainActor func addRoutine(_ routine: Workout) async throws {
    var next = snapshot()
    next.routines.append(routine)
    try await commit(next)
  }

  @MainActor func finish(at date: Date = .now) async {
    var next = snapshot()
    guard let workout = next.finish(at: date) else { return }
    do {
      try await commit(next, workout: workout)
      await refresh()
      lastFinishedID = workout.id
      finishes += 1
    } catch { self.error = error.localizedDescription }
  }

  @MainActor func delete(_ ids: [String]) async {
    do {
      try await perform { database in
        try database.delete(ids)
      }
      await refresh()
    } catch { self.error = error.localizedDescription }
  }

  func start(_ routine: Workout) {
    if activeState == nil {
      let selected = locations.first { $0.id == gym }?.id ?? locations.first?.id
      if gym != selected { gym = selected }
      active = routine.fresh(gym: selected)
    }
    presenting = true
  }
}

struct PreviousSets {
  let date: Date
  let sets: [Entry]

  init(session: Workout, key: String) {
    date = session.ended ?? session.started
    sets = session.exercises.filter { $0.historyKey == key }.flatMap(\.completed)
  }
}
