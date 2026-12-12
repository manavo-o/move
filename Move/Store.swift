import Foundation
import Observation

struct RepTarget: Codable, Equatable {
  var lower: Int
  var upper: Int
  var isRange: Bool { lower != upper }
  var isValid: Bool { lower > 0 && upper >= lower && upper <= 9999 }
  var label: String { isRange ? "\(lower)–\(upper)" : "\(lower)" }
}

struct Entry: Codable, Identifiable, Equatable {
  var id = UUID()
  var weight = 0.0  // kilograms
  var reps = 8
  var done = false
  // Older journals used reps for both the prescription and the result.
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

struct Exercise: Codable, Identifiable {
  var id = UUID()
  var name: String
  var sets = (0..<3).map { _ in Entry() }
  // Keep the original lift index across routine-local display name edits.
  var historyName: String?
  var historyStart: Date?
  var historyKey: String { historyName ?? name }
  var timed: Bool { historyKey.localizedCaseInsensitiveContains("plank") }

  mutating func editName(_ newName: String, keepingHistory: Bool, now: Date = .now) {
    let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != name else { return }
    if keepingHistory {
      historyName = historyKey == trimmed ? nil : historyKey
    } else {
      id = UUID()
      historyName = nil
      historyStart = now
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
  var volume: Double { completed.reduce(0) { $0 + $1.weight * Double($1.reps) } }
  var duration: Int { Int((ended ?? .now).timeIntervalSince(started)) }
  func fresh(at date: Date = .now) -> Self {
    var copy = self
    copy.id = UUID()
    copy.started = date
    copy.ended = nil
    for i in exercises.indices {
      copy.exercises[i].sets = exercises[i].sets.map { $0.unlogged() }
    }
    return copy
  }
  static func routine(_ name: String, _ names: [String]) -> Self {
    Self(name: name, exercises: names.map { Exercise(name: $0) })
  }
}

struct Journal: Codable {
  var routines = [
    Workout.routine(
      "Full Body", ["Squat", "Bench Press", "Dumbbell Row", "Shoulder Press", "Romanian Deadlift"]),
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
  var active: Workout?
  var goal = 3
  var rest = 90
  var pounds = Locale.current.measurementSystem == .us
  var unit: String { pounds ? "lb" : "kg" }
  var scale: Double { pounds ? 2.20462262185 : 1 }

  mutating func finish(at date: Date = .now) -> Workout? {
    guard var workout = active, !workout.completed.isEmpty else { return nil }
    workout.ended = date
    for i in workout.exercises.indices {
      workout.exercises[i].sets.removeAll { !$0.done }
    }
    workout.exercises.removeAll { $0.sets.isEmpty }
    active = nil
    return workout
  }
}

@Observable final class Store {
  var journal: Journal { didSet { save() } }
  var error: String?
  var presenting = false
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
  private(set) var finishes = 0
  private var saving = false

  init(url: URL = URL.applicationSupportDirectory.appending(path: "journal.json")) {
    journal = Journal()
    do {
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      let db = try Database(url.appendingPathExtension("sqlite"))
      if let existing = try db.load() {
        journal = existing
      } else if FileManager.default.fileExists(atPath: url.path) {
        struct Legacy: Decodable { var history: [Workout] }
        let data = try Data(contentsOf: url)
        let legacy = try JSONDecoder().decode(Legacy.self, from: data)
        let state = try JSONDecoder().decode(Journal.self, from: data)
        try db.transaction {
          for workout in legacy.history { try db.insert(workout) }
          try db.save(state)
        }
        journal = state
      }
      database = db
      refresh()
    } catch {
      self.error =
        "Couldn’t open the journal. Changes won’t be saved. " + error.localizedDescription
    }
  }

  func refresh() {
    do {
      latest = try database?.page().first
      totals = try database?.totals() ?? [:]
      revision += 1
    } catch { self.error = error.localizedDescription }
  }

  private func save() {
    guard !saving else { return }
    do { try database?.save(journal) } catch { self.error = error.localizedDescription }
  }

  func addRoutine(_ routine: Workout) throws {
    guard let database else { throw DatabaseError(errorDescription: "Journal unavailable") }
    var state = journal
    state.routines.append(routine)
    try database.save(state)
    saving = true
    journal = state
    saving = false
  }

  func finish(at date: Date = .now) {
    var state = journal
    guard let database, let workout = state.finish(at: date) else { return }
    do {
      try database.transaction {
        try database.insert(workout)
        try database.save(state)
      }
      saving = true
      journal = state
      saving = false
      refresh()
      finishes += 1
    } catch { self.error = error.localizedDescription }
  }

  func delete(_ ids: [String]) {
    guard let database else { return }
    do {
      try database.transaction { for id in ids { try database.delete(id) } }
      refresh()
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
    sets = session.exercises.filter { $0.historyKey == key }.flatMap(\.sets)
  }

  func entries(for exercise: Exercise) -> [Entry] {
    if let start = exercise.historyStart, date < start { return [] }
    return sets
  }
}
