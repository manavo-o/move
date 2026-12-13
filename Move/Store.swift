import Foundation
import Observation
import Synchronization

struct RepTarget: Codable, Equatable {
  var lower: Int
  var upper: Int
  var isRange: Bool { lower != upper }
  var isValid: Bool { lower > 0 && upper >= lower && upper <= 9999 }
  var label: String { isRange ? "\(lower)–\(upper)" : "\(lower)" }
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
    isValid || (reps == 0 && !goal.isRange && goal.isValid && weight >= 0 && weight.isFinite)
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

struct Exercise: Codable, Identifiable, Equatable {
  var id = UUID()
  var name: String
  var sets = (0..<3).map { _ in Entry() }
  var historyName: String?
  var historyStart: Date?
  struct Identity: Codable, Equatable {
    let id: UUID
    let name: String
    let historyName: String?
    let historyStart: Date?
  }

  var priorNames: [Identity]?
  var identity: Identity {
    Identity(id: id, name: name, historyName: historyName, historyStart: historyStart)
  }

  mutating func restoreName(_ name: String) -> Bool {
    guard let names = priorNames, let index = names.lastIndex(where: { $0.name == name })
    else { return false }
    let original = names[index]
    self.name = original.name
    id = original.id
    historyName = original.historyName
    historyStart = original.historyStart
    priorNames = index == 0 ? nil : Array(names.prefix(index))
    return true
  }

  var historyKey: String { historyName ?? name }
  var timed: Bool { historyKey.localizedCaseInsensitiveContains("plank") }

  mutating func editName(_ newName: String, keepingHistory: Bool, matchingHistory: String? = nil) {
    let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != name else { return }
    if restoreName(trimmed) { return }
    priorNames = (priorNames ?? []) + [identity]
    if keepingHistory {
      historyName = historyKey == trimmed ? nil : historyKey
    } else {
      id = UUID()
      historyName = matchingHistory == trimmed ? nil : matchingHistory
      historyStart = nil
    }
    name = trimmed
  }

  var completed: [Entry] { sets.filter(\.done) }
}

struct Workout: Codable, Identifiable {
  var id = UUID()
  var name: String
  var exercises: [Exercise]
  var started = Date.now
  var ended: Date?
  var completed: [Entry] { exercises.flatMap(\.completed) }
  var hasPendingSets: Bool {
    exercises.contains { exercise in exercise.sets.contains { !$0.done } }
  }
  var completedCount: Int {
    exercises.reduce(0) { $0 + $1.sets.count(where: \.done) }
  }
  var volume: Double {
    exercises.reduce(0.0) { total, exercise in
      exercise.sets.reduce(total) { $1.done ? $0 + $1.weight * Double($1.reps) : $0 }
    }
  }
  var duration: Int { Int((ended ?? .now).timeIntervalSince(started)) }
  func fresh(at date: Date = .now) -> Self {
    var copy = self
    copy.id = UUID()
    copy.started = date
    copy.ended = nil
    for i in exercises.indices {
      copy.exercises[i].priorNames = nil
      copy.exercises[i].sets = exercises[i].sets.map { $0.unlogged() }
    }
    return copy
  }
  static func routine(_ name: String, _ names: [String]) -> Self {
    Self(name: name, exercises: names.map { Exercise(name: $0) })
  }
}

struct Journal: Codable {
  var routines: [Workout]

  init() {
    routines = [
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

  var schedule: [Int: UUID]?

  mutating func removeRoutine(_ id: UUID) {
    routines.removeAll { $0.id == id }
    schedule = schedule?.filter { $0.value != id }
    if schedule?.isEmpty == true { schedule = nil }
  }

  func scheduledWorkout(from date: Date, sessions: [SessionRow], calendar: Calendar = .current)
    -> (workout: Workout, date: Date)?
  {
    guard let schedule, !schedule.isEmpty else { return nil }
    for offset in 0...7 {
      guard let day = calendar.date(byAdding: .day, value: offset, to: date),
        let id = schedule[calendar.component(.weekday, from: day)],
        let routine = routines.first(where: { $0.id == id })
      else { continue }
      if offset == 0, sessions.contains(where: {
        $0.name == routine.name && calendar.isDate($0.end, inSameDayAs: day)
      }) {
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

private final class JournalQueue {
  private let queue = DispatchQueue(label: "Move.journal", qos: .userInitiated)
  private final class Batch {
    let value = Mutex<Journal?>(nil)
  }
  private var batch: Batch?

  func submit(_ journal: Journal, to database: Database, failed: @escaping (String) -> Void) {
    if let batch,
      batch.value.withLock({ value in
        guard value != nil else { return false }
        value = journal
        return true
      })
    {
      return
    }
    let next = Batch()
    next.value.withLock { $0 = journal }
    batch = next
    queue.async {
      let snapshot = next.value.withLock { value in
        defer { value = nil }
        return value
      }
      guard let snapshot else { return }
      do { try database.save(snapshot) } catch {
        let message = error.localizedDescription
        DispatchQueue.main.async { failed(message) }
      }
    }
  }

  @MainActor func perform<T>(_ operation: @escaping () throws -> T) async throws -> T {
    batch = nil
    return try await withCheckedThrowingContinuation { continuation in
      queue.async { continuation.resume(with: Result(catching: operation)) }
    }
  }
}

@Observable final class Store {
  @ObservationIgnored private var state: Journal
  var journal: Journal {
    get {
      access(keyPath: \.journal)
      return state
    }
    set {
      withMutation(keyPath: \.journal) { state = newValue }
      save()
    }
  }
  var error: String?
  var presenting = false {
    didSet {
      if oldValue && !presenting { withMutation(keyPath: \.journal) {} }
    }
  }
  var pendingStart: Workout?

  func presentPendingWorkout() {
    guard let pendingStart else { return }
    self.pendingStart = nil
    start(pendingStart)
  }
  private(set) var database: Database?
  private(set) var latest: SessionRow?
  private(set) var totals = [String: Int]()
  private(set) var revision = 0

  func matchingHistory(for name: String) -> String? {
    if totals[name] != nil { return name }
    let normalized = ExerciseSearch.normalize(name)
    guard !normalized.isEmpty else { return nil }
    let aliases = Set(journal.routines.flatMap(\.exercises).compactMap { lift in
      lift.name == name && totals[lift.historyKey] != nil ? lift.historyKey : nil
    })
    if aliases.count == 1 { return aliases.first }
    let canonical = ExerciseSearch.canonical(name)
    if let canonical, totals[canonical] != nil { return canonical }
    let matches = totals.keys.filter {
      ExerciseSearch.normalize($0) == normalized
        || (canonical != nil && ExerciseSearch.canonical($0) == canonical)
    }
    return matches.count == 1 ? matches.first : nil
  }

  private(set) var finishes = 0
  @ObservationIgnored private let writer = JournalQueue()
  private(set) var committing = false
  @ObservationIgnored private var changedDuringCommit = false

  init(url: URL = URL.applicationSupportDirectory.appending(path: "journal.json")) {
    do {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      let db = try Database(url.appendingPathExtension("sqlite"))
      if let existing = try db.load() {
        state = existing
      } else if FileManager.default.fileExists(atPath: url.path) {
        struct Legacy: Decodable { var history: [Workout] }
        let data = try Data(contentsOf: url)
        let legacy = try JSONDecoder().decode(Legacy.self, from: data)
        let state = try JSONDecoder().decode(Journal.self, from: data)
        try db.transaction {
          for workout in legacy.history { try db.insert(workout) }
          try db.save(state)
        }
        self.state = state
      } else {
        state = Journal()
      }
      database = db
      do {
        latest = try db.latest()
        totals = try db.totals()
      } catch { self.error = error.localizedDescription }
    } catch {
      state = Journal()
      self.error =
        "Couldn’t open the journal. Changes won’t be saved. " + error.localizedDescription
    }
  }

  @MainActor func perform<T>(_ operation: @escaping (Database) throws -> T) async throws -> T {
    guard let database else { throw DatabaseError(errorDescription: "Journal unavailable.") }
    return try await writer.perform { try operation(database) }
  }

  @MainActor func refresh() async {
    do {
      let result = try await perform { (try $0.latest(), try $0.totals()) }
      latest = result.0
      totals = result.1
      revision += 1
    } catch { self.error = error.localizedDescription }
  }

  func updateActive(_ workout: Workout) {
    guard state.active?.id == workout.id else { return }
    state.active = workout
    save()
  }

  @MainActor func flushActive() async { _ = try? await writer.perform {} }

  private func save() {
    if committing {
      changedDuringCommit = true
      return
    }
    guard let database else { return }
    writer.submit(state, to: database) { [weak self] message in self?.error = message }
  }

  @MainActor private func commit(_ snapshot: Journal, workout: Workout? = nil) async throws {
    guard !committing else { throw DatabaseError(errorDescription: "Journal busy. Try again.") }
    committing = true
    defer {
      committing = false
      if changedDuringCommit {
        changedDuringCommit = false
        save()
      }
    }
    try await perform { database in
      try database.transaction {
        if let workout { try database.insert(workout) }
        try database.save(snapshot)
      }
    }
    withMutation(keyPath: \.journal) {
      if !changedDuringCommit {
        state = snapshot
      } else if let workout {
        if state.active?.id == workout.id { state.active = nil }
        if let end = workout.ended, end > workout.started { state.healthQueue?.append(workout.id) }
      } else if let routine = snapshot.routines.last {
        state.routines.append(routine)
      }
    }
  }

  @MainActor func addRoutine(_ routine: Workout) async throws {
    var snapshot = state
    snapshot.routines.append(routine)
    try await commit(snapshot)
  }

  @MainActor func finish(at date: Date = .now) async {
    var snapshot = state
    guard let workout = snapshot.finish(at: date) else { return }
    do {
      try await commit(snapshot, workout: workout)
      await refresh()
      finishes += 1
    } catch { self.error = error.localizedDescription }
  }

  @MainActor func delete(_ ids: [String]) async {
    do {
      try await perform { database in
        try database.transaction { for id in ids { try database.delete(id) } }
      }
      await refresh()
    } catch { self.error = error.localizedDescription }
  }

  func start(_ routine: Workout) {
    if journal.active == nil { journal.active = routine.fresh() }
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
