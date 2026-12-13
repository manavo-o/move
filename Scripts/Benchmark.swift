import Foundation

@main
enum Benchmark {
  static func measure(_ name: String, iterations: Int, run: () throws -> Void) rethrows {
    let clock = ContinuousClock()
    let elapsed = try clock.measure {
      for _ in 0..<iterations { try run() }
    }
    print(name, elapsed / iterations)
  }

  static func main() async throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try await benchmark(url: folder.appending(path: "journal"))
  }

  @MainActor private static func benchmark(url: URL) async throws {
    let store = Store(url: url)
    guard let database = store.database else {
      throw DatabaseError(errorDescription: store.error)
    }
    let names = Array(Catalog.exercises.keys.sorted().prefix(10))
    var workout = Workout.routine("Benchmark", names)
    store.start(workout)
    await store.flushActive()
    for exercise in workout.exercises.indices {
      for set in workout.exercises[exercise].sets.indices {
        workout.exercises[exercise].sets[set].done = true
      }
    }
    try measure("Insert 1,000 sessions", iterations: 1) {
      try database.transaction {
        for index in 1...1000 {
          workout.id = UUID()
          workout.ended = Date(timeIntervalSince1970: Double(1_600_000_000 + index))
          try database.insert(workout)
        }
      }
    }
    measure("Reopen journal", iterations: 100) {
      precondition(Store(url: url).latest?.id == workout.id.uuidString)
    }
    let keys = Set(names)
    try measure("Load previous sets for ten lifts", iterations: 200) {
      let (last, results) = try database.previous(routine: workout.name, lifts: keys)
      precondition(results.count == keys.count && last?.id == workout.id)
    }
    measure("Submit one edit in a burst", iterations: 300) {
      var session = store.journal.active!
      session.name = UUID().uuidString
      store.updateActive(session)
    }
    let drain = await ContinuousClock().measure { await store.flushActive() }
    print("Drain pending saves", drain)
    precondition(Store(url: url).journal.active?.name == store.journal.active?.name)
    precondition(ExerciseSearch.canonical("rdl") == "Romanian Deadlift")
    measure("Look up a catalog alias", iterations: 10_000) {
      precondition(ExerciseSearch.canonical("rdl") == "Romanian Deadlift")
    }
  }
}
