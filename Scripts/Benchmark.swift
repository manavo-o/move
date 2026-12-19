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
    try benchmarkIO(in: folder)
  }

  private static func benchmarkIO(in root: URL) throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let sessions = 10_000
    let setsPerSession = 10
    let csvFile = root.appending(path: "sets.csv")
    var csvText = "Date,Workout Name,Exercise Name,Weight,Reps,Notes\n"
    csvText.reserveCapacity(7_000_000)
    var dates = [String]()
    dates.reserveCapacity(sessions)
    for session in 0..<sessions {
      let day = 1 + (session % 28)
      let month = 1 + ((session / 28) % 12)
      let year = 2020 + (session / 336)
      let date = String(format: "%04d-%02d-%02d 10:00:00", year, month, day)
      dates.append(date)
      for _ in 0..<setsPerSession {
        csvText += "\(date),\"Day, \(session)\",Développé,80.5,8,\"one \"\"two\"\"\"\n"
      }
    }
    try Data(csvText.utf8).write(to: csvFile)
    csvText = ""

    let flatFile = root.appending(path: "flat.json")
    var flatText = "["
    flatText.reserveCapacity(12_000_000)
    for session in 0..<sessions {
      let date = dates[session]
      for setIndex in 0..<setsPerSession {
        if session > 0 || setIndex > 0 { flatText += "," }
        flatText +=
          "{\"date\":\"\(date)\",\"workout\":\"Day \(session)\",\"exercise\":\"Développé\",\"weight\":80.5,\"reps\":8,\"notes\":\"one\"}"
      }
    }
    flatText += "]"
    try Data(flatText.utf8).write(to: flatFile)
    flatText = ""

    let csvDB = try Database(root.appending(path: "csv.sqlite"))
    try measure("CSV import (10k sessions, 100k rows)", iterations: 1) {
      let result = try HistoryImport.run(file: csvFile, database: csvDB)
      precondition(result.added == sessions && result.skipped == 0)
    }
    try measure("CSV re-import all-dupe (10k sessions)", iterations: 1) {
      let result = try HistoryImport.run(file: csvFile, database: csvDB)
      precondition(result.added == 0 && result.skipped == sessions)
    }

    let flatDB = try Database(root.appending(path: "flat.sqlite"))
    try measure("Flat JSON import (10k sessions, 100k rows)", iterations: 1) {
      let result = try HistoryImport.run(file: flatFile, database: flatDB)
      precondition(result.added == sessions && result.skipped == 0)
    }

    var exported: HistoryExport?
    try measure("JSONL export (10k sessions)", iterations: 1) {
      let result = try HistoryExport.prepare(databaseURL: csvDB.url)
      precondition(result.count == sessions)
      exported = result
    }
    let jsonlFile = exported!.file
    let jsonlDB = try Database(root.appending(path: "jsonl.sqlite"))
    try measure("JSONL import (10k sessions)", iterations: 1) {
      let result = try HistoryImport.run(file: jsonlFile, database: jsonlDB)
      precondition(result.added == sessions && result.skipped == 0)
    }
    try measure("JSONL re-import all-dupe (10k sessions)", iterations: 1) {
      let result = try HistoryImport.run(file: jsonlFile, database: jsonlDB)
      precondition(result.added == 0 && result.skipped == sessions)
    }
    exported = nil

    let mergeDB = try Database(root.appending(path: "merge.sqlite"))
    try measure("mergePreview fresh (10k sessions)", iterations: 1) {
      let skipped = try mergeDB.mergePreview(csvDB.url) {
        try HistoryRecord.from($0) == HistoryRecord.from($1)
      }
      precondition(skipped == 0)
    }
    try measure("mergePreview all-dupe (10k sessions)", iterations: 1) {
      let skipped = try mergeDB.mergePreview(csvDB.url) {
        try HistoryRecord.from($0) == HistoryRecord.from($1)
      }
      precondition(skipped == sessions)
    }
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
