import AlarmKit
import Observation
import SQLite3
import FoundationModels
import XCTest

@testable import Move

final class JournalTests: XCTestCase {
  func testRoutineTargetSummary() {
    var exercise = Exercise(name: "Squat")
    XCTAssertEqual(exercise.targetSummary, "3 × 8 reps")
    exercise.sets[1].target = RepTarget(lower: 8, upper: 12)
    XCTAssertEqual(exercise.targetSummary, "8, 8–12, 8 reps")
    exercise.sets = Array(repeating: exercise.sets[1], count: 3)
    XCTAssertEqual(exercise.targetSummary, "3 × 8–12 reps")
    exercise.name = "Plank"
    XCTAssertEqual(exercise.targetSummary, "3 × 8–12 sec")
  }

  func testCustomIconsFollowTheExercise() throws {
    var routine = Workout.routine("Strength", ["Squat"])
    routine.icon = "flame.fill"
    routine.exercises[0].icon = "bolt.fill"
    let saved = try JSONDecoder().decode(Workout.self, from: JSONEncoder().encode(routine))
    var active = saved.fresh()
    XCTAssertEqual(active.displayIcon, "flame.fill")
    XCTAssertEqual(active.exercises.first?.icon, "bolt.fill")
    active.swapRemaining(active.exercises[0].id, to: "Leg Press")
    XCTAssertNil(active.exercises.first?.icon)
    active.swapRemaining(active.exercises[0].id, to: "Squat")
    XCTAssertEqual(active.exercises.first?.icon, "bolt.fill")
  }

  @MainActor func testRecoveryAndFinish() async throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url.appendingPathExtension("sqlite")) }
    let store = Store(url: url)
    XCTAssertTrue(store.journal.routines.isEmpty)
    let routine = Workout.routine("Full Body", ["Squat"])
    store.journal.routines = [routine]
    store.journal.schedule = [2: routine.id]
    store.start(routine)
    store.journal.active?.exercises[0].sets[0] = Entry(weight: 30, reps: 10, done: true)
    await store.flushActive()
    let reloaded = Store(url: url)
    XCTAssertEqual(reloaded.journal.active?.completed.count, 1)
    await reloaded.finish()
    let reopened = Store(url: url)
    let saved = reopened.journal
    let last = try reopened.database?.workout(lift: "Squat")
    XCTAssertNil(saved.active)
    XCTAssertEqual(last?.exercises.count, 1)
    XCTAssertEqual(last?.volume, 300)
    XCTAssertEqual(last?.fresh().completed.count, 0)
    XCTAssertEqual(saved.routines.map(\.id), [routine.id])
    XCTAssertEqual(saved.schedule, [2: routine.id])
    XCTAssertEqual(saved.routines.first?.completed.count, 0)
  }

  func testWeightedRangeImport() throws {
    let items = RoutineImport.parse("Squat 60,5 kg x 8–12 x 3")
    let lift = try XCTUnwrap(RoutineImport.convert(items, journal: Journal()).first)
    XCTAssertEqual(lift.sets.count, 3)
    XCTAssertEqual(lift.sets.first?.goal, RepTarget(lower: 8, upper: 12))
    XCTAssertEqual(lift.sets.first?.weight, 60.5)
  }

  func testImport() throws {
    let items = RoutineImport.parse("Bench press 3x8 @ 100 lb\nSquat 2 × 10 50 kg")
    let exercises = RoutineImport.convert(items, journal: Journal())
    XCTAssertEqual(exercises.count, 2)
    XCTAssertEqual(exercises.first?.name, "Bench Press")
    XCTAssertEqual(exercises.first?.sets.count, 3)
    XCTAssertEqual(try XCTUnwrap(exercises.first?.sets.first?.weight), 45.359, accuracy: 0.001)
    XCTAssertEqual(exercises.last?.sets.last?.weight, 50)
    XCTAssertTrue(
      RoutineImport.convert(RoutineImport.parse("Squat 500x2"), journal: Journal()).isEmpty)
  }

  func testWeekBoundary() throws {
    let db = try temporaryDatabase()
    let date = Date.now
    let week = try XCTUnwrap(Calendar.current.dateInterval(of: .weekOfYear, for: date))
    for end in [week.start, week.end, week.start.addingTimeInterval(-1)] {
      var session = Workout.routine("Strength", ["Squat"])
      session.ended = end
      try db.insert(session)
    }
    XCTAssertEqual(try db.sessions(in: week).count, 1)
  }
}

extension JournalTests {
  private func temporaryDatabase() throws -> Database {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    return try Database(folder.appending(path: "test.sqlite"))
  }

  func testExerciseSuggestions() {
    XCTAssertEqual(ExerciseSearch.suggestions("rdl", known: [:]).first, "Romanian Deadlift")
    XCTAssertEqual(ExerciseSearch.suggestions("ohp", known: [:]).first, "Overhead Press")
    XCTAssertEqual(
      ExerciseSearch.suggestions("press ben", known: ["Bench Press": 12]).first, "Bench Press")
    XCTAssertEqual(ExerciseSearch.suggestions("test", known: ["Test Lift": 1]).first, "Test Lift")
    XCTAssertEqual(ExerciseSearch.canonical("push up"), "Push-Up")
  }

  func testLargeHistory() throws {
    let db = try temporaryDatabase()
    let start = Date(timeIntervalSince1970: 1_500_000_000)
    try db.transaction {
      for i in 0..<10_000 {
        let time = start.addingTimeInterval(Double(i) * 86400)
        let set = Entry(weight: i == 5555 ? 999 : Double(i % 170), reps: 8, done: true)
        try db.insert(
          Workout(
            name: "Test", exercises: [Exercise(name: "Bench Press", sets: [set])], started: time,
            ended: time))
      }
    }
    let first = try db.page()
    let second = try db.page(after: first.last)
    XCTAssertEqual(first.count, 40)
    XCTAssertEqual(second.count, 40)
    XCTAssertTrue(Set(first.map(\.id)).isDisjoint(with: second.map(\.id)))
    let reader = try Database(db.url, reader: true)
    let clock = ContinuousClock()
    let before = clock.now
    let series = try reader.series(name: "Bench Press", since: .distantPast, reps: false)
    print("10k chart query: \(clock.now - before), \(series.count) points")
    XCTAssertLessThanOrEqual(series.count, 262)
    XCTAssertEqual(series.first?.date, start)
    XCTAssertEqual(series.last?.date, first.first?.end)
    XCTAssertEqual(series.map(\.value).max(), 999)
    XCTAssertEqual(series.map(\.date), series.map(\.date).sorted())
    XCTAssertEqual(try db.totals()["Bench Press"], 10_000)
    let exported = try XCTUnwrap(db.summary().first)
    XCTAssertEqual(exported.sessions, 10_000)
    XCTAssertEqual(exported.bestKg, 999)
    try db.delete(first[0].id)
    XCTAssertEqual(try db.totals()["Bench Press"], 9999)
    XCTAssertEqual(try db.workout(routine: "Test")?.id.uuidString, first[1].id)
  }

  func testLegacyMigrationIsIdempotent() throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer {
      try? FileManager.default.removeItem(at: url)
      try? FileManager.default.removeItem(at: url.appendingPathExtension("sqlite"))
    }
    var json = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(Journal())) as? [String: Any])
    var previous = Workout.routine("Upper", ["Bench Press"])
    previous.ended = .now
    previous.exercises[0].sets[0].done = true
    json["history"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode([previous]))
    try JSONSerialization.data(withJSONObject: json).write(to: url)
    XCTAssertEqual(Store(url: url).latest?.name, "Upper")
    XCTAssertEqual(Store(url: url).totals["Bench Press"], 1)
  }
}

extension JournalTests {
  func testStreamingHistoryImport() throws {
    let db = try temporaryDatabase()
    let file = db.url.deletingLastPathComponent().appending(path: "history.jsonl")
    func record(_ id: UUID, name: String = "Morning") -> String {
      #"{"id":"\#(id)","name":"\#(name)","started":"2025-01-01T09:00:00Z","ended":"2025-01-01T10:00:00Z","exercises":[{"name":"Squat","sets":[{"kg":65.5,"reps":8}]}]}"#
    }
    func write(_ text: String) throws { try Data(text.utf8).write(to: file) }
    let first = UUID()
    try write(
      record(first) + "\r\n" + (1..<10_000).map { _ in record(UUID()) }.joined(separator: "\n"))
    var checked = 0
    XCTAssertEqual(try HistoryImport.run(file: file, database: db) { checked = $0 }.added, 10_000)
    XCTAssertEqual(checked, 10_000)
    let export = try HistoryExport.prepare(databaseURL: db.url)
    XCTAssertEqual(export.count, 10_000)
    XCTAssertEqual(try HistoryImport.run(file: export.file, database: db).skipped, 10_000)
    XCTAssertEqual(try db.totals()["Squat"], 10_000)
    try write(record(first))
    XCTAssertEqual(try HistoryImport.run(file: file, database: db).skipped, 1)
    for invalid in [
      "{}", record(first, name: "Conflict"), String(repeating: "a", count: 262145),
      record(UUID()).replacingOccurrences(of: "65.5", with: "-1"),
    ] {
      try write(record(UUID()) + "\n" + invalid)
      XCTAssertThrowsError(try HistoryImport.run(file: file, database: db)) {
        XCTAssertTrue($0.localizedDescription.contains("Line 2"))
      }
      XCTAssertEqual(try db.totals()["Squat"], 10_000)
    }
  }
}

extension JournalTests {
  func testWorkoutCSVFormats() throws {
    let db = try temporaryDatabase()
    let file = db.url.deletingLastPathComponent().appending(path: "workouts.csv")
    let strong = """
      Date;Workout Name;Duration;Exercise Name;Set Order;Weight;Reps;Notes
      2025-01-01 10:00:00;Morning;1h 2m;Squat;1;100,5;8;"long
      note"
      2025-01-01 10:00:00;Morning;1h 2m;Squat;2;101;6;
      2025-01-02 10:00:00;Evening;00:20:01;Squat;1;80;10;
      """
    try Data(strong.utf8).write(to: file)
    XCTAssertEqual(try HistoryImport.run(file: file, database: db, defaultPounds: true).added, 2)
    let morning = try XCTUnwrap(db.workout(routine: "Morning"))
    XCTAssertEqual(morning.duration, 3720)
    XCTAssertEqual(morning.completed.count, 2)
    XCTAssertEqual(morning.completed[0].weight, 100.5 / 2.20462262185, accuracy: 0.001)
    XCTAssertEqual(try HistoryImport.run(file: file, database: db, defaultPounds: true).skipped, 2)
    let hevy = """
      title,start_time,end_time,exercise_title,weight_kg,reps,duration_seconds
      "Core, Day","1 Jan 2025, 11:30","1 Jan 2025, 12:00",Plank,0,,45
      "Core, Day","1 Jan 2025, 11:30","1 Jan 2025, 12:00",Squat,80,5,
      """
    try Data(hevy.utf8).write(to: file)
    XCTAssertEqual(try HistoryImport.run(file: file, database: db, defaultPounds: true).added, 1)
    let core = try XCTUnwrap(db.workout(routine: "Core, Day"))
    XCTAssertEqual(core.duration, 1800)
    XCTAssertEqual(core.completed.map(\.reps), [45, 5])
    XCTAssertEqual(core.completed.last?.weight, 80)
    let tabbed = strong.replacingOccurrences(of: ";", with: "\t")
    try Data(tabbed.utf8).write(to: file)
    XCTAssertEqual(try HistoryImport.run(file: file, database: db, defaultPounds: true).skipped, 2)
  }
}

extension JournalTests {
  func testRoutineFormats() {
    let items = RoutineImport.parse(
      """
      • Squat: 3 sets of 8 reps at 60,5 KG
      2. Bench Press 100 lbs x 8 x 3
      - Plank 3×45
      """)
    XCTAssertEqual(items.map(\.sets), [3, 3, 3])
    XCTAssertEqual(items.map(\.reps), [8, 8, 45])
    XCTAssertEqual(items.map(\.weight), [60.5, 100, 0])
  }
}

extension JournalTests {
  func testCancelledHistoryRollsBack() async throws {
    let db = try temporaryDatabase()
    let file = db.url.deletingLastPathComponent().appending(path: "cancel.csv")
    let rows = (0..<300).map { "2025-01-01 09:00:00,Day \($0),20m,Squat,20,8" }
    let text =
      "Date,Workout Name,Duration,Exercise Name,Weight,Reps\n" + rows.joined(separator: "\n")
    try Data(text.utf8).write(to: file)
    let task = Task {
      try HistoryImport.run(file: file, database: db) { _ in
        withUnsafeCurrentTask { $0?.cancel() }
      }
    }
    do {
      _ = try await task.value
      XCTFail("Cancelled import committed")
    } catch is CancellationError {}
    XCTAssertTrue(try db.page().isEmpty)
    XCTAssertTrue(try db.totals().isEmpty)
  }
}

extension JournalTests {
  func testHistorySearchAcrossPages() throws {
    let db = try temporaryDatabase()
    try db.transaction {
      for index in 0..<55 {
        let lift = Exercise(name: "Incline Press", sets: [Entry(done: true)])
        let date = Date(timeIntervalSince1970: Double(index) + 1_600_000_000)
        try db.insert(
          Workout(
            name: index == 0 ? "100% Day" : "Morning", exercises: [lift], started: date, ended: date
          ))
      }
    }
    let first = try db.page(matching: " PRESS ")
    XCTAssertEqual(first.count, 40)
    let rest = try db.page(after: first.last, matching: "press")
    XCTAssertEqual(rest.count, 15)
    XCTAssertEqual(rest.last?.name, "100% Day")
    XCTAssertEqual(try db.page(matching: "%").count, 1)
    XCTAssertTrue(try db.page(matching: "absent").isEmpty)
  }
}

extension JournalTests {
  func testHistoryExportRoundTrip() throws {
    let source = try temporaryDatabase()
    let destination = try temporaryDatabase()
    let start = Date(timeIntervalSinceReferenceDate: 812345678.9876543)
    let workout = Workout(
      name: "Café \"A\"",
      exercises: [
        Exercise(name: "Plank", sets: [Entry(weight: 0, reps: 45, done: true)]),
        Exercise(
          name: "Row",
          sets: [
            Entry(weight: 35 / 2.20462262185, reps: 9, done: true),
            Entry(weight: 17.75, reps: 7, done: true),
          ]),
      ], started: start, ended: start.addingTimeInterval(140.25))
    try source.insert(workout)
    var journal = Journal()
    journal.active = workout.fresh()
    try source.save(journal)
    let export = try HistoryExport.prepare(databaseURL: source.url)
    XCTAssertEqual(export.count, 1)
    XCTAssertEqual(try HistoryImport.run(file: export.file, database: source).skipped, 1)
    XCTAssertEqual(try HistoryImport.run(file: export.file, database: destination).added, 1)
    let restored = try XCTUnwrap(destination.workout(id: workout.id.uuidString))
    XCTAssertEqual(try HistoryRecord.from(restored), try HistoryRecord.from(workout))
    XCTAssertEqual(restored.completed.count, 3)
    XCTAssertEqual(try destination.totals(), try source.totals())
    XCTAssertNil(try destination.load())

  }

  func testExportRejectsUnrestorableHistory() throws {
    let db = try temporaryDatabase()
    XCTAssertThrowsError(try HistoryExport.prepare(databaseURL: db.url))
    try db.insert(Workout(name: "Invalid", exercises: [], ended: .now))
    XCTAssertThrowsError(try HistoryExport.prepare(databaseURL: db.url))
  }
}

extension JournalTests {
  func testExportCancellationAndCleanup() async throws {
    let db = try temporaryDatabase()
    let date = Date.now
    try db.transaction {
      for _ in 0..<251 {
        try db.insert(
          Workout(
            name: "A",
            exercises: [
              Exercise(name: "Row", sets: [Entry(done: true)])
            ], started: date, ended: date))
      }
    }
    let url = db.url
    let task = Task.detached {
      try HistoryExport.prepare(databaseURL: url) { _ in
        withUnsafeCurrentTask { $0?.cancel() }
      }
    }
    do {
      _ = try await task.value
      XCTFail("Cancelled export returned a file")
    } catch is CancellationError {}
    let file: URL
    do {
      let export = try HistoryExport.prepare(databaseURL: url)
      file = export.file
      XCTAssertEqual(export.count, 251)
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
  }
}

extension JournalTests {
  func testStagedImportAndOriginal() async throws {
    let db = try temporaryDatabase()
    let input = db.url.deletingLastPathComponent().appending(path: "training.txt")
    let text = """
      Day|Session|Movement|Sets|Repetitions|Load|Unit|RPE
      2025-05-01|Morning|Bench|3|8|100|lb|7
      2025-05-01|Morning|Row|2|12|25|kg|9
      """
    try Data(text.utf8).write(to: input)
    let stage = try await HistoryStage.prepare(file: input, pounds: false, notes: false) { _ in }
    XCTAssertTrue(try db.page().isEmpty)
    XCTAssertEqual(stage.count, 1)
    XCTAssertEqual(try stage.commit(to: db.url, keepOriginal: true).added, 1)
    XCTAssertEqual(try stage.commit(to: db.url, keepOriginal: false).skipped, 1)
    XCTAssertEqual(try db.totals(), ["Bench": 3, "Row": 2])
    let workout = try XCTUnwrap(db.workout(routine: "Morning"))
    XCTAssertEqual(workout.completed[0].weight, 100 / 2.20462262185, accuracy: 0.001)
    XCTAssertEqual(workout.completed.last?.weight, 25)
    let folders = try FileManager.default.contentsOfDirectory(
      at: HistoryStage.archives(for: db.url), includingPropertiesForKeys: nil)
    XCTAssertEqual(
      try Data(contentsOf: folders[0].appending(path: "training.txt")), Data(text.utf8))
    try Data(text.replacingOccurrences(of: "100", with: "110").utf8).write(to: input)
    let changed = try await HistoryStage.prepare(file: input, pounds: false, notes: false) { _ in }
    XCTAssertThrowsError(try changed.commit(to: db.url, keepOriginal: true))
    XCTAssertEqual(try db.totals(), ["Bench": 3, "Row": 2])
  }

  func testLargeJSONArrayPreview() async throws {
    let count = 100_000
    let db = try temporaryDatabase()
    let input = db.url.deletingLastPathComponent().appending(path: "log.json")
    let stream = OutputStream(url: input, append: false)!
    stream.open()
    func write(_ string: String) {
      let bytes = Array(string.utf8)
      XCTAssertEqual(stream.write(bytes, maxLength: bytes.count), bytes.count)
    }
    write("[")
    for i in 0..<count {
      if i > 0 { write(",") }
      write(
        #"{"date":"2025-04-\#(10 + i % 20)","workout":"Day \#(i)","exercise":"Row } \"A\"","kg":51.5,"reps":9}"#
      )
    }
    write("]")
    stream.close()
    let clock = ContinuousClock()
    var before = rusage()
    getrusage(RUSAGE_SELF, &before)
    let start = clock.now
    let stage = try await HistoryStage.prepare(file: input, pounds: false, notes: false) { _ in }
    let checked = clock.now
    XCTAssertEqual(stage.count, count)
    XCTAssertEqual(try stage.commit(to: db.url, keepOriginal: false).added, count)
    var after = rusage()
    getrusage(RUSAGE_SELF, &after)
    print("100k process peak RSS increase \(after.ru_maxrss - before.ru_maxrss) bytes")
    print("100k JSON preview \(checked - start), commit \(clock.now - checked)")
    XCTAssertEqual(try db.totals()["Row } \"A\""], count)
    try Data("[{\"date\":\"2025-01-01\",\"exercise\":\"Row\",\"reps\":2},".utf8).write(to: input)
    XCTAssertThrowsError(try HistoryImport.run(file: input, database: db))
    XCTAssertEqual(try db.page(matching: "Workout").count, 0)
  }

  func testNotesSplitAndCarryContext() async throws {
    let db = try temporaryDatabase()
    let file = db.url.deletingLastPathComponent().appending(path: "notes.txt")
    let out = file.appendingPathExtension("tsv")
    try Data(Array(repeating: "Row", count: 101).joined(separator: "\n").utf8).write(to: file)
    var seen = 0
    let ignored = try await HistoryNotes.convert(
      file, to: out, progress: { _ in },
      extract: {
        lines, prior in
        if lines.count > 3 { throw DatabaseError(errorDescription: "Too long") }
        XCTAssertEqual(prior, seen == 0 ? "" : String(seen))
        let rows = lines.enumerated().map { i, name in
          NoteBatch.Row(
            line: i + 1, date: "2025-01-01", workout: "Session \(seen+i)", duration: nil,
            exercise: name, sets: 1,
            reps: 5, weight: 5, unit: "kg")
        }
        seen += lines.count
        return NoteBatch(rows: rows, headings: [], unparsed: [], context: String(seen))
      })
    XCTAssertEqual(ignored, 0)
    XCTAssertEqual(seen, 101)
    XCTAssertEqual(try HistoryImport.run(file: out, database: db).added, 101)
  }
}

extension JournalTests {
  func testManualMappingAndCancelledCommit() async throws {
    let db = try temporaryDatabase()
    let input = db.url.deletingLastPathComponent().appending(path: "unfamiliar.data")
    let text = "Quand;Mouvement;Séries;Répétitions;Charge;Nom\n2025-05-01;Squat;4;8;60,5;Legs\n"
    try Data(text.utf8).write(to: input)
    XCTAssertEqual(try TableColumns.read(input).labels.count, 6)
    let stage = try await HistoryStage.prepare(
      file: input, pounds: false, notes: false,
      mapping: ["Date", "Exercise", "Sets", "Reps", "Weight", "Workout"]
    ) { _ in }
    let url = db.url
    let job = Task.detached {
      withUnsafeCurrentTask { $0?.cancel() }
      return try stage.commit(to: url, keepOriginal: true)
    }
    do {
      _ = try await job.value
      XCTFail("Cancelled preview was committed")
    } catch is CancellationError {}
    XCTAssertTrue(try db.page().isEmpty)
    XCTAssertEqual(try stage.commit(to: url, keepOriginal: false).added, 1)
    let workout = try XCTUnwrap(db.workout(routine: "Legs"))
    XCTAssertEqual(workout.completed.count, 4)
    XCTAssertEqual(workout.completed.first?.weight, 60.5)
  }
}

extension JournalTests {
  func testNoteCoverageAndReport() async throws {
    let db = try temporaryDatabase()
    let folder = db.url.deletingLastPathComponent()
    let input = folder.appending(path: "journal.md")
    let output = folder.appending(path: "converted.tsv")
    try Data("March 1, 2025\nRow 3x6\nfelt tired\n".utf8).write(to: input)
    let count = try await HistoryNotes.convert(
      input, to: output, progress: { _ in },
      extract: { _, _ in
        NoteBatch(
          rows: [
            .init(
              line: 2, date: "2025-03-01", workout: "AM", duration: "00:25:00",
              exercise: "Row", sets: 3, reps: 6, weight: 0, unit: "")
          ],
          headings: [1], unparsed: [3], context: "")
      })
    XCTAssertEqual(count, 1)
    XCTAssertEqual(
      try String(contentsOf: folder.appending(path: "Unparsed Notes.txt"), encoding: .utf8),
      "3. felt tired\n")
    XCTAssertEqual(try HistoryImport.run(file: output, database: db).added, 1)
    XCTAssertEqual(try db.workout(routine: "AM")?.duration, 1500)
    do {
      _ = try await HistoryNotes.convert(
        input, to: output, progress: { _ in },
        extract: { _, _ in
          NoteBatch(rows: [], headings: [], unparsed: [], context: "")
        })
      XCTFail("Unaccounted notes were accepted")
    } catch {
      XCTAssertTrue(error.localizedDescription.contains("Incomplete extraction"))
    }
  }
}

extension JournalTests {
  func testTargetsStaySeparateFromActuals() throws {
    let target = RepTarget(lower: 8, upper: 12)
    let imported = RoutineImport.convert(RoutineImport.parse("Squat 3x8–12"), journal: Journal())
    XCTAssertEqual(imported.first?.sets.first?.goal, target)
    XCTAssertTrue(
      RoutineImport.convert(RoutineImport.parse("Squat 3x12-8"), journal: Journal()).isEmpty)
    let previous = Entry(weight: 62.5, reps: 10, done: true, target: target)
    let workout = Workout(
      name: "Lower", exercises: [Exercise(name: "Squat", sets: [previous])],
      started: .now.addingTimeInterval(-300), ended: .now)
    let copy = try JSONDecoder().decode(Workout.self, from: JSONEncoder().encode(workout))
    var set = copy.fresh().exercises[0].sets[0]
    XCTAssertEqual(set.goal, target)
    XCTAssertEqual(set.weight, 0)
    XCTAssertEqual(set.reps, 0)
    set.toggleCompletion()
    XCTAssertFalse(set.done)
    set.reps = 7
    set.weight = 55
    set.toggleCompletion()
    XCTAssertTrue(set.done)
    XCTAssertEqual(set.goal, target)
    XCTAssertEqual(set.reps, 7)
    XCTAssertEqual(set.unlogged().weight, 0)
    XCTAssertEqual(set.unlogged().goal, target)
    let restored = try HistoryRecord.from(workout).workout()
    XCTAssertEqual(restored.completed.first?.goal, target)
    XCTAssertEqual(restored.completed.first?.weight, 62.5)
    var legacy = Entry(weight: 10, reps: 6).unlogged()
    XCTAssertEqual(legacy.weight, 0)
    legacy.toggleCompletion()
    XCTAssertTrue(legacy.done)
    XCTAssertEqual(legacy.reps, 6)
  }
}

extension JournalTests {
  func testExerciseNameSuggestions() {
    XCTAssertEqual(ExerciseNameSuggestion.local(from: "Push-Up", to: "push up"), true)
    XCTAssertEqual(ExerciseNameSuggestion.local(from: "Romanian Deadlift", to: "RDL"), true)
    XCTAssertEqual(ExerciseNameSuggestion.local(from: "Bench Press", to: "Incline Bench Press"), false)
    XCTAssertNil(ExerciseNameSuggestion.local(from: "Squat", to: "Custom movement"))
  }

  func testRoutineNameEditHistory() throws {
    let db = try temporaryDatabase()
    let set = Entry(weight: 20, reps: 30, done: true, target: .init(lower: 25, upper: 35))
    var exercise = Exercise(name: "Plank", sets: [set])
    let id = exercise.id
    let date = Date.now
    let old = Workout(name: "A", exercises: [exercise], started: date, ended: date)
    try db.insert(old)
    exercise.editName(" Core Hold ", keepingHistory: true)
    exercise.editName("Hold", keepingHistory: true)
    XCTAssertTrue(exercise.timed)
    XCTAssertEqual(exercise.id, id)
    XCTAssertEqual(exercise.historyKey, "Plank")
    XCTAssertEqual(PreviousSets(session: old, key: exercise.historyKey).sets, [set])
    let recent = Workout(name: "B", exercises: [exercise], started: date, ended: date.addingTimeInterval(1))
    try db.insert(recent)
    XCTAssertEqual(try db.workout(lift: "Plank")?.id, recent.id)
    XCTAssertEqual(try db.totals(), ["Plank": 2])
    XCTAssertEqual(try db.page(matching: "Hold").map(\.id), [recent.id.uuidString])
    XCTAssertEqual(try HistoryRecord.from(recent).workout().exercises.first?.historyKey, "Plank")
    let restored = try temporaryDatabase()
    _ = try restored.mergePreview(db.url) { _, _ in false }
    XCTAssertEqual(try restored.page(matching: "Hold").first?.id, recent.id.uuidString)
    XCTAssertEqual(try restored.totals(), ["Plank": 2])
    exercise.editName("Squat", keepingHistory: false)
    XCTAssertNotEqual(exercise.id, id)
    XCTAssertFalse(exercise.timed)
    XCTAssertEqual(exercise.historyKey, "Squat")
    XCTAssertEqual(exercise.sets, [set])
    var other = Workout(name: "C", exercises: [exercise], started: date, ended: date)
    XCTAssertNil(exercise.historyStart)
    XCTAssertEqual(PreviousSets(session: other, key: "Squat").sets, [set])
    other.ended = date.addingTimeInterval(3)
    exercise.editName("Back Squat", keepingHistory: true)
    XCTAssertEqual(PreviousSets(session: other, key: "Squat").sets, [set])
    let fresh = other.fresh().exercises[0]
    XCTAssertEqual(fresh.historyStart, exercise.historyStart)
    XCTAssertEqual(fresh.sets.first?.goal, set.goal)
    XCTAssertEqual(fresh.sets.first?.weight, 0)
  }
}

extension JournalTests {
  func testSwapRetainsOnlyCompletedResultsAndPlans() throws {
    var session = Workout.routine("A", ["Bench Press"]).fresh()
    let id = session.exercises[0].id
    let range = RepTarget(lower: 8, upper: 12)
    let logged = Entry(weight: 50, reps: 7, done: true, target: range)
    session.exercises[0].sets = [logged, Entry(weight: 42, reps: 10, target: range)]
    session.swapRemaining(id, to: "Plank")
    XCTAssertEqual(session.exercises.count, 1)
    session.swapRemaining(id, to: "Push-Up")
    XCTAssertEqual(session.exercises.map(\.historyKey), ["Bench Press", "Push-Up"])
    XCTAssertEqual(session.exercises[0].sets, [logged])
    let next = try XCTUnwrap(session.exercises.last?.sets.first)
    XCTAssertEqual(next.goal, range)
    XCTAssertEqual(next.weight, 0)
    XCTAssertEqual(next.reps, 0)
    XCTAssertFalse(next.canComplete)
    XCTAssertTrue(Substitutions.candidates(for: session.exercises[0], known: [:], query: "")
      .contains("Dumbbell Bench Press"))
  }

  @MainActor func testHealthRetrySkipsMissingAndSentSessions() async throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url.appendingPathExtension("sqlite")) }
    let store = Store(url: url)
    store.journal.healthQueue = [UUID()]
    store.start(.routine("Strength", ["Squat"]))
    let workout = try XCTUnwrap(store.journal.active)
    store.journal.active?.exercises[0].sets[0].toggleCompletion()
    let end = workout.started.addingTimeInterval(480)
    await store.finish(at: end)
    do {
      try await HealthExport.drain(store) { _, _, _ in throw CancellationError() }
      XCTFail("Expected a failed export")
    } catch is CancellationError {}
    await store.flushActive()
    let reopened = Store(url: url)
    XCTAssertEqual(reopened.journal.healthQueue, [workout.id])
    var sent = [UUID]()
    try await HealthExport.drain(reopened) { id, start, finish in
      sent.append(id)
      XCTAssertEqual(start, workout.started)
      XCTAssertEqual(finish, end)
    }
    try await HealthExport.drain(reopened) { id, _, _ in sent.append(id) }
    XCTAssertEqual(sent, [workout.id])
    await reopened.flushActive()
    XCTAssertEqual(Store(url: url).journal.healthQueue, [])
  }

  @MainActor func testHistoryReplacementAndHealthQueue() async throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url.appendingPathExtension("sqlite")) }
    let store = Store(url: url)
    XCTAssertNil(store.journal.healthQueue)
    store.journal.healthQueue = []
    store.start(.routine("Strength", ["Squat"]))
    store.journal.active?.exercises[0].sets[0] = Entry(weight: 42, reps: 8, done: true)
    await store.finish(at: Date.now.addingTimeInterval(120))
    let db = try XCTUnwrap(store.database)
    var workout = try XCTUnwrap(db.workout(lift: "Squat"))
    store.start(.routine("Press", ["Bench Press"]))
    let active = store.journal.active?.id
    workout.name = "Corrected"
    workout.exercises = [Exercise(name: "Row", sets: [Entry(weight: 10, reps: 12, done: true)])]
    try await store.replaceSession(workout)
    XCTAssertEqual(store.totals, ["Row": 1])
    XCTAssertEqual(try db.page(matching: "Corrected").count, 1)
    XCTAssertNil(try db.workout(lift: "Squat"))
    workout.exercises[0].sets[0].reps = 0
    do {
      try await store.replaceSession(workout)
      XCTFail("Invalid session accepted")
    } catch {}
    let reopened = Store(url: url)
    XCTAssertEqual(reopened.journal.active?.id, active)
    XCTAssertEqual(reopened.journal.healthQueue, [workout.id])
    XCTAssertEqual(try reopened.database?.workout(lift: "Row")?.volume, 120)
    XCTAssertEqual(store.finishes, 1)
  }
}

extension JournalTests {
  func testOnDeviceSubstitutionUsesCatalog() async throws {
    try XCTSkipUnless(SystemLanguageModel.default.isAvailable, "On-device model unavailable")
    let original = Exercise(name: "Squat")
    let names = Array(Substitutions.candidates(for: original, known: [:], query: "").prefix(24))
    let choice = await Substitutions.suggestion(for: original, from: names)
    XCTAssertTrue(names.contains(try XCTUnwrap(choice)))
  }
}

extension JournalTests {
  @MainActor func testLiveEditsDrainBeforeStateChanges() async throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "journal")
    let store = Store(url: url)
    store.start(.routine("Workout", ["Row"]))
    var workout = try XCTUnwrap(store.journal.active)
    for value in 1...100 {
      workout.exercises[0].sets[0] = Entry(weight: Double(value), reps: 5, done: true)
      store.updateActive(workout)
    }
    await store.flushActive()
    XCTAssertEqual(Store(url: url).journal.active?.volume, 500)
    workout.name = "Final name"
    store.updateActive(workout)
    store.journal.goal = 6
    store.updateActive(workout)
    await store.finish()
    store.updateActive(workout)
    let reopened = Store(url: url)
    XCTAssertEqual(reopened.journal.goal, 6)
    XCTAssertNil(reopened.journal.active)
    XCTAssertEqual(reopened.latest?.name, "Final name")
    XCTAssertEqual(try reopened.database?.workout(lift: "Row")?.volume, 500)
    store.start(workout)
    store.updateActive(try XCTUnwrap(store.journal.active))
    store.journal.active = nil
    await store.flushActive()
    XCTAssertNil(Store(url: url).journal.active)
  }

  func testPreviousGroupsSharedSessionsAndPreservesSetOrder() throws {
    let db = try temporaryDatabase()
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let first = Entry(weight: 30, reps: 8, done: true)
    let second = Entry(weight: 20, reps: 12, done: true)
    let original = Workout(name: "Original", exercises: [
      Exercise(name: "Row", sets: [first]), Exercise(name: "Press", sets: [second]),
      Exercise(name: "Squat", sets: [first]),
    ], ended: date)
    let recent = Workout(name: "Other", exercises: [
      Exercise(name: "Row", sets: [first]), Exercise(name: "Press", sets: [first]),
      Exercise(name: "Cable Row", sets: [second], historyName: "Row"),
    ], ended: date.addingTimeInterval(60))
    try db.insert(original)
    try db.insert(recent)
    let (last, results) = try db.previous(routine: "Original", lifts: ["Row", "Press", "Squat", "New"])
    XCTAssertEqual(last?.id, original.id)
    XCTAssertEqual(results["Row"]?.sets, [first, second])
    XCTAssertEqual(results["Press"]?.date, recent.ended)
    XCTAssertEqual(results["Squat"]?.date, original.ended)
    XCTAssertNil(results["New"])
    XCTAssertEqual(try db.latest()?.id, recent.id.uuidString)
    XCTAssertEqual(try db.totals()["Row"], 3)
  }
}

extension JournalTests {
  @MainActor func testJournalIsolationDuringEditing() async throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url.appendingPathExtension("sqlite")) }
    let store = Store(url: url)
    store.start(.routine("Strength", ["Squat"]))
    let notification = expectation(description: "Journal updated after minimizing")
    withObservationTracking {
      _ = store.journal.active
    } onChange: {
      MainActor.assumeIsolated {
        XCTAssertFalse(store.presenting)
        notification.fulfill()
      }
    }
    var workout = try XCTUnwrap(store.journal.active)
    workout.exercises[0].sets[0].weight = 87
    store.updateActive(workout)
    store.presenting = false
    await fulfillment(of: [notification], timeout: 1)
    let saved = try await store.perform { database in
      XCTAssertFalse(Thread.isMainThread)
      return try database.load()
    }
    XCTAssertEqual(saved?.active?.exercises[0].sets[0].weight, 87)
  }

  func testCSVByteScanner() throws {
    let line = " ,\"💪, café\",\"a\"\"b\",\u{a0}row\u{a0},"
    XCTAssertEqual(try WorkoutCSV.fields(line, delimiter: ","), ["", "💪, café", "a\"b", "row", ""])
    XCTAssertThrowsError(try WorkoutCSV.fields("first,\"open", delimiter: ","))
  }
}

extension JournalTests {
  func testSwitchBackRestoresHistoryAfterReload() throws {
    let db = try temporaryDatabase()
    let set = Entry(weight: 45, reps: 8, done: true)
    var lift = Exercise(name: "Bench Press", sets: [set])
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    try db.insert(Workout(name: "Upper", exercises: [lift], started: date, ended: date))
    lift.editName("Flat Bench", keepingHistory: true)
    let original = lift.identity
    lift.editName("Push-Up", keepingHistory: false)
    lift = try JSONDecoder().decode(Exercise.self, from: JSONEncoder().encode(lift))
    lift.editName("Flat Bench", keepingHistory: false)
    XCTAssertEqual(lift.identity, original)
    let previous = try db.previous(routine: "Upper", lifts: [lift.historyKey]).1
    XCTAssertEqual(previous[lift.historyKey]?.sets, [set])
    XCTAssertTrue(lift.restoreName("Bench Press"))
    XCTAssertNil(lift.priorNames)
  }

  func testLiveRevertPreservesCompletedSetsAndAlias() throws {
    var session = Workout.routine("Upper", ["Bench Press"])
    session.exercises[0].editName("Flat Bench", keepingHistory: true)
    session = session.fresh()
    let original = session.exercises[0].identity
    session.exercises[0].sets[0].toggleCompletion()
    session.swapRemaining(original.id, to: "Push-Up")
    session.exercises[1].sets[0].toggleCompletion()
    session.swapRemaining(session.exercises[1].id, to: "Flat Bench")
    XCTAssertEqual(session.exercises.map(\.name), ["Flat Bench", "Push-Up"])
    XCTAssertEqual(session.exercises[0].identity, original)
    XCTAssertEqual(session.exercises[0].sets.map(\.done), [true, false])
    XCTAssertEqual(session.exercises[1].sets.map(\.done), [true])
  }

  func testWeeklyScheduleWrapsAndSurvivesRename() throws {
    var journal = Journal()
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let calendar = Calendar(identifier: .gregorian)
    let weekday = calendar.component(.weekday, from: date)
    XCTAssertNil(journal.scheduledWorkout(from: date, sessions: []))
    let routine = Workout.routine("Lower Body", ["Squat"])
    journal.routines = [routine]
    let id = routine.id
    journal.schedule = [weekday: id]
    journal.routines[0].name = "Legs"
    journal = try JSONDecoder().decode(Journal.self, from: JSONEncoder().encode(journal))
    let next = journal.scheduledWorkout(from: date, sessions: [], calendar: calendar)
    XCTAssertEqual(next?.workout.name, "Legs")
    XCTAssertEqual(next?.date, date)
    let latest = SessionRow(id: "1", name: "Legs", end: date, exercises: 1, sets: 1)
    let following = journal.scheduledWorkout(from: date, sessions: [latest], calendar: calendar)
    XCTAssertEqual(following?.date, calendar.date(byAdding: .day, value: 7, to: date))
    journal.removeRoutine(id)
    XCTAssertNil(journal.schedule)
    XCTAssertNil(journal.scheduledWorkout(from: date, sessions: [], calendar: calendar))
  }
}

extension JournalTests {
  func testRestTimerFollowsSystemPauseResumeAndRepeat() {
    let now = Date(timeIntervalSince1970: 100)
    var timer = RestTimer(
      id: UUID(), name: "Squat", duration: 90, phase: .running(now.addingTimeInterval(90)),
      usesAlarm: true)
    let pause = AlarmPresentationState.Mode.paused(
      .init(totalCountdownDuration: 90, previouslyElapsedDuration: 12))
    timer.synchronize(with: .paused, mode: pause, at: now)
    XCTAssertEqual(timer.phase, .paused(78))
    timer.synchronize(with: .countdown, mode: pause, at: now)
    XCTAssertEqual(timer.phase, .running(now.addingTimeInterval(78)))
    timer.synchronize(with: .alerting, mode: nil, at: now)
    XCTAssertEqual(timer.phase, .ringing)
    timer.synchronize(with: .countdown, mode: nil, at: now)
    XCTAssertEqual(timer.phase, .running(now.addingTimeInterval(90)))
    let deadline = now.addingTimeInterval(85)
    timer.synchronize(
      with: .countdown,
      mode: .countdown(.init(
        totalCountdownDuration: 90, previouslyElapsedDuration: 0,
        startDate: now.addingTimeInterval(-5), fireDate: deadline)), at: now)
    XCTAssertEqual(timer.phase, .running(deadline))
  }

  func testRestTimerRestoresPausedTimeAndClampsExpiry() throws {
    let start = Date(timeIntervalSince1970: 100)
    var timer = RestTimer(
      id: UUID(), name: "Squat", duration: 90, phase: .running(start.addingTimeInterval(90)),
      usesAlarm: true)
    XCTAssertEqual(timer.phase.remaining(at: start.addingTimeInterval(100)), 0)
    timer.phase = .paused(timer.phase.remaining(at: start.addingTimeInterval(12.5)))
    let restored = try JSONDecoder().decode(RestTimer.self, from: JSONEncoder().encode(timer))
    XCTAssertEqual(restored, timer)
    XCTAssertEqual(restored.phase.remaining(at: start.addingTimeInterval(200)), 77.5)
    XCTAssertNil(restored.phase.deadline)
    XCTAssertEqual(RestTimer.Phase.ringing.remaining(at: start), 0)
  }
}

extension JournalTests {
  @MainActor func testExerciseHistoryFollowsSelectionAcrossRoutines() async throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = Store(url: folder.appending(path: "journal"))
    let db = try XCTUnwrap(store.database)
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let first = Entry(weight: 30, reps: 8, done: true)
    let latest = Entry(weight: 50, reps: 6, done: true)
    let key = "Romanian Deadlift"
    for (index, set) in [first, latest].enumerated() {
      try db.insert(Workout(
        name: "Day \(index)", exercises: [Exercise(name: key, sets: [set])],
        ended: date.addingTimeInterval(Double(index))))
    }
    await store.refresh()
    var routine = Workout.routine("Other", [key])
    routine.exercises[0].editName("My Hinge", keepingHistory: true)
    store.journal.routines.append(routine)
    XCTAssertEqual(store.matchingHistory(for: "My Hinge"), key)
    XCTAssertEqual(store.matchingHistory(for: "RDL"), key)
    XCTAssertEqual(store.matchingHistory(for: "romanian deadlift"), key)
    XCTAssertNil(store.matchingHistory(for: "Dumbbell RDL"))
    var lift = Exercise(name: "Squat", historyStart: .now)
    lift.editName("RDL", keepingHistory: false, matchingHistory: store.matchingHistory(for: "RDL"))
    XCTAssertEqual(lift.historyKey, key)
    XCTAssertNil(lift.historyStart)
    var session = Workout.routine("Other", ["Squat"]).fresh()
    session.swapRemaining(
      session.exercises[0].id, to: "My Hinge", matchingHistory: store.matchingHistory(for: "My Hinge"))
    XCTAssertEqual(session.exercises[0].historyKey, key)
    let previous = try db.previous(routine: session.name, lifts: [lift.historyKey]).1
    XCTAssertEqual(previous[key]?.sets, [latest])
    XCTAssertEqual(session.exercises[0].sets.first?.weight, 0)
    XCTAssertEqual(session.completedCount, 0)
  }
}

extension JournalTests {
  @MainActor func testActiveSplitMigrationAndOverride() async throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appending(path: "journal")
    let sqliteURL = url.appendingPathExtension("sqlite")
    var initial = Journal()
    var active = Workout.routine("Push", ["Bench Press"]).fresh()
    active.exercises[0].sets[0] = Entry(weight: 60, reps: 8, done: true)
    initial.active = active
    let db = try Database(sqliteURL)
    let raw = String(decoding: try JSONEncoder().encode(initial), as: UTF8.self)
    var conn: OpaquePointer?
    XCTAssertEqual(sqlite3_open_v2(sqliteURL.path, &conn, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
    let sql = "INSERT OR REPLACE INTO state VALUES(1, '\(raw.replacingOccurrences(of: "'", with: "''"))'); DELETE FROM state WHERE id=2;"
    XCTAssertEqual(sqlite3_exec(conn, sql, nil, nil, nil), SQLITE_OK)
    sqlite3_close(conn)
    XCTAssertTrue(try db.needsActiveSplitMigration())
    XCTAssertEqual(try db.load()?.active?.id, active.id)
    try db.saveActive(nil)
    XCTAssertNil(try db.load()?.active)

    XCTAssertEqual(sqlite3_open_v2(sqliteURL.path, &conn, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
    XCTAssertEqual(sqlite3_exec(conn, sql, nil, nil, nil), SQLITE_OK)
    sqlite3_close(conn)
    let migrated = Store(url: url)
    XCTAssertEqual(migrated.active?.id, active.id)
    XCTAssertFalse(try XCTUnwrap(migrated.database).needsActiveSplitMigration())
    migrated.goal = 5
    await migrated.flushActive()
    XCTAssertEqual(Store(url: url).active?.id, active.id)
    XCTAssertEqual(Store(url: url).goal, 5)
  }

  func testSummaryAndSearchMigrationFromVersion1() throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let sqliteURL = folder.appending(path: "journal.sqlite")
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    do {
      let db = try Database(sqliteURL)
      var lift = Exercise(name: "Bench Press", sets: [Entry(weight: 100, reps: 5, done: true)])
      lift.editName("Flat Bench", keepingHistory: true)
      try db.insert(Workout(name: "Upper", exercises: [lift], started: date, ended: date))
      try db.insert(
        Workout(
          name: "Upper",
          exercises: [Exercise(name: "Bench Press", sets: [Entry(weight: 80, reps: 10, done: true)])],
          started: date.addingTimeInterval(60), ended: date.addingTimeInterval(60)))
    }
    var conn: OpaquePointer?
    XCTAssertEqual(sqlite3_open_v2(sqliteURL.path, &conn, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
    let reset = "DELETE FROM liftSummary; DELETE FROM routineSummary; DELETE FROM aliasSummary; PRAGMA user_version = 1;"
    XCTAssertEqual(sqlite3_exec(conn, reset, nil, nil, nil), SQLITE_OK)
    sqlite3_close(conn)

    let reopened = try Database(sqliteURL)
    let summary = try XCTUnwrap(reopened.summary().first)
    XCTAssertEqual(summary.exercise, "Bench Press")
    XCTAssertEqual(summary.sessions, 2)
    XCTAssertEqual(summary.sets, 2)
    XCTAssertEqual(summary.bestKg, 100)
    XCTAssertEqual(summary.bestReps, 10)
    XCTAssertEqual(try reopened.page(matching: "Flat Bench").count, 1)
    XCTAssertEqual(try reopened.page(matching: "Upper").count, 2)
    XCTAssertTrue(try reopened.page(matching: "Missing").isEmpty)

    let firstID = try XCTUnwrap(reopened.page(matching: "Flat Bench").first?.id)
    try reopened.delete(firstID)
    let afterDelete = try XCTUnwrap(reopened.summary().first)
    XCTAssertEqual(afterDelete.sessions, 1)
    XCTAssertEqual(afterDelete.bestKg, 80)
    XCTAssertEqual(afterDelete.bestReps, 10)
    XCTAssertTrue(try reopened.page(matching: "Flat Bench").isEmpty)

    let lastID = try XCTUnwrap(reopened.page().first?.id)
    try reopened.delete(lastID)
    XCTAssertTrue(try reopened.summary().isEmpty)
    XCTAssertTrue(try reopened.page(matching: "Upper").isEmpty)
  }

  @MainActor func testDebouncedActiveCannotOverwriteCommit() async throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "journal")
    let store = Store(url: url)
    store.start(.routine("Strength", ["Squat"]))
    var workout = try XCTUnwrap(store.active)
    workout.exercises[0].sets[0] = Entry(weight: 95, reps: 5, done: true)
    store.updateActive(workout)
    var conn: OpaquePointer?
    XCTAssertEqual(sqlite3_open_v2(url.appendingPathExtension("sqlite").path, &conn, SQLITE_OPEN_READONLY, nil), SQLITE_OK)
    sqlite3_close(conn)
    await store.finish()
    try await Task.sleep(for: .milliseconds(450))
    XCTAssertNil(store.active)
    XCTAssertNil(Store(url: url).active)
    XCTAssertEqual(try store.database?.workout(lift: "Squat")?.volume, 475)

    store.start(.routine("Pull", ["Barbell Row"]))
    var pull = try XCTUnwrap(store.active)
    pull.exercises[0].sets[0] = Entry(weight: 70, reps: 6, done: true)
    store.updateActive(pull)
    await store.flushActive()
    XCTAssertEqual(Store(url: url).active?.volume, 420)
  }

  @MainActor func testReaderPropagatesCancellation() async throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = Store(url: folder.appending(path: "journal"))
    let task = Task {
      try await store.read { database in
        withUnsafeCurrentTask { _ in }
        for _ in 0..<20 {
          try database.checkCancellation()
          Thread.sleep(forTimeInterval: 0.01)
        }
        return 1
      }
    }
    try await Task.sleep(for: .milliseconds(20))
    task.cancel()
    do {
      _ = try await task.value
      XCTFail("Expected CancellationError")
    } catch is CancellationError {}
  }

  func testMergePreviewByteEqualFastPathAndConflict() throws {
    let main = try temporaryDatabase()
    let incoming = try temporaryDatabase()
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let workout = Workout(
      name: "Push", exercises: [Exercise(name: "Bench Press", sets: [Entry(weight: 60, reps: 8, done: true)])],
      started: date, ended: date.addingTimeInterval(1800))
    try main.insert(workout)
    try incoming.insert(workout)
    var calls = 0
    let skipped = try main.mergePreview(incoming.url) { _, _ in
      calls += 1
      return false
    }
    XCTAssertEqual(skipped, 1)
    XCTAssertEqual(calls, 0)

    let conflict = try temporaryDatabase()
    var altered = workout
    altered.name = "Different"
    try conflict.insert(altered)
    XCTAssertThrowsError(
      try main.mergePreview(conflict.url) { a, b in
        calls += 1
        return a.name == b.name
      })
    XCTAssertEqual(calls, 1)
  }

  func testSummaryKeysetPageAfterIDAndSeriesFallback() throws {
    let db = try temporaryDatabase()
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    var ids = [String]()
    try db.transaction {
      for i in 0..<5 {
        let liftName = String(format: "Lift %02d", i)
        let workout = Workout(
          name: "S\(i)",
          exercises: [Exercise(name: liftName, sets: [Entry(weight: Double(10 + i), reps: 8, done: true)])],
          started: date.addingTimeInterval(Double(i) * 60),
          ended: date.addingTimeInterval(Double(i) * 60 + 30))
        ids.append(workout.id.uuidString)
        try db.insert(workout)
      }
      for i in 0..<3 {
        let t = date.addingTimeInterval(Double(i) * 86400)
        try db.insert(
          Workout(
            name: "BW",
            exercises: [Exercise(name: "Pull-Up", sets: [Entry(weight: 0, reps: 5 + i, done: true)])],
            started: t, ended: t.addingTimeInterval(600)))
      }
    }
    let page1 = try db.summary(matching: "Lift", after: nil, limit: 2)
    XCTAssertEqual(page1.map(\.exercise), ["Lift 00", "Lift 01"])
    let page2 = try db.summary(matching: "Lift", after: page1.last?.exercise, limit: 2)
    XCTAssertEqual(page2.map(\.exercise), ["Lift 02", "Lift 03"])
    XCTAssertEqual(try db.ended(of: ids[4]), date.addingTimeInterval(270))
    let afterPage = try XCTUnwrap(try db.page(afterID: ids[4]))
    XCTAssertEqual(afterPage.first?.id, ids[3])
    XCTAssertNil(try db.page(afterID: UUID().uuidString))

    let bodyweight = try db.seriesWithFallback(name: "Pull-Up", since: .distantPast, preferReps: nil)
    XCTAssertTrue(bodyweight.isReps)
    XCTAssertEqual(bodyweight.points.map(\.value), [5, 6, 7])
    let forcedWeight = try db.seriesWithFallback(name: "Pull-Up", since: .distantPast, preferReps: false)
    XCTAssertFalse(forcedWeight.isReps)
    XCTAssertTrue(forcedWeight.points.allSatisfy { $0.value == 0 })
    let weighted = try db.seriesWithFallback(name: "Lift 04", since: .distantPast, preferReps: nil)
    XCTAssertFalse(weighted.isReps)
    XCTAssertEqual(weighted.points.first?.value, 14)
  }

  @MainActor func testFineGrainedObservationAndMatchingHistoryCacheRefresh() async throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = Store(url: folder.appending(path: "journal"))
    store.start(.routine("Strength", ["Squat"]))
    var activeChanges = 0
    withObservationTracking {
      _ = store.active
    } onChange: {
      MainActor.assumeIsolated { activeChanges += 1 }
    }
    store.goal = 5
    store.presenting = false
    XCTAssertEqual(activeChanges, 0)
    store.presenting = true
    var active = try XCTUnwrap(store.active)
    active.exercises[0].sets[0].weight = 42
    store.updateActive(active)
    store.presenting = false
    XCTAssertEqual(activeChanges, 1)

    XCTAssertNil(store.matchingHistory(for: "ohp"))
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    try await store.perform { database in
      try database.insert(
        Workout(
          name: "Shoulders",
          exercises: [Exercise(name: "Overhead Press", sets: [Entry(weight: 40, reps: 5, done: true)])],
          started: date, ended: date.addingTimeInterval(600)))
    }
    await store.refresh()
    XCTAssertEqual(store.matchingHistory(for: "ohp"), "Overhead Press")
    XCTAssertEqual(store.matchingHistory(for: "overhead press"), "Overhead Press")
  }

  @MainActor func testHealthDrainPreservesConcurrentAdditionsAndDeduplicates() async throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "journal")
    let store = Store(url: url)
    store.healthQueue = []
    store.start(.routine("Strength", ["Squat"]))
    let first = try XCTUnwrap(store.active)
    store.active?.exercises[0].sets[0] = Entry(weight: 50, reps: 5, done: true)
    await store.finish(at: first.started.addingTimeInterval(300))
    store.healthQueue?.append(first.id)
    let concurrent = UUID()
    var sent = [UUID]()
    try await HealthExport.drain(store) { id, _, _ in
      sent.append(id)
      store.healthQueue?.append(concurrent)
    }
    XCTAssertEqual(sent, [first.id])
    XCTAssertEqual(store.healthQueue, [concurrent])
  }

  private func sqliteScalarInt(_ url: URL, _ sql: String) throws -> Int64 {
    var conn: OpaquePointer?
    guard sqlite3_open_v2(url.path, &conn, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
      throw DatabaseError(errorDescription: "Unable to open sqlite")
    }
    defer { sqlite3_close(conn) }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(conn, sql, -1, &stmt, nil) == SQLITE_OK else {
      throw DatabaseError(errorDescription: String(cString: sqlite3_errmsg(conn)))
    }
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
    return sqlite3_column_int64(stmt, 0)
  }

  private func sqliteStrings(_ url: URL, _ sql: String, column: Int32 = 0) throws -> [String] {
    var conn: OpaquePointer?
    guard sqlite3_open_v2(url.path, &conn, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
      throw DatabaseError(errorDescription: "Unable to open sqlite")
    }
    defer { sqlite3_close(conn) }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(conn, sql, -1, &stmt, nil) == SQLITE_OK else {
      throw DatabaseError(errorDescription: String(cString: sqlite3_errmsg(conn)))
    }
    defer { sqlite3_finalize(stmt) }
    var rows = [String]()
    while sqlite3_step(stmt) == SQLITE_ROW {
      if let ptr = sqlite3_column_text(stmt, column) {
        rows.append(String(cString: ptr))
      }
    }
    return rows
  }

  func testPRDeleteRecomputesLiftSummaryAndV2Migration() throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let sqliteURL = folder.appending(path: "journal.sqlite")
    let date = Date(timeIntervalSince1970: 1_700_000_000)

    let topWeight = Workout(
      name: "Heavy",
      exercises: [
        Exercise(name: "Squat", sets: [Entry(weight: 140, reps: 5, done: true)]),
        Exercise(name: "Pull-Up", sets: [Entry(weight: 0, reps: 15, done: true)]),
      ],
      started: date, ended: date.addingTimeInterval(600))
    let secondBest = Workout(
      name: "Volume",
      exercises: [
        Exercise(name: "Squat", sets: [Entry(weight: 100, reps: 12, done: true)]),
        Exercise(name: "Pull-Up", sets: [Entry(weight: 0, reps: 10, done: true)]),
      ],
      started: date.addingTimeInterval(3600), ended: date.addingTimeInterval(4200))
    let low = Workout(
      name: "Light",
      exercises: [
        Exercise(name: "Squat", sets: [Entry(weight: 60, reps: 5, done: true)]),
        Exercise(name: "Dip", sets: [Entry(weight: 20, reps: 8, done: true)]),
      ],
      started: date.addingTimeInterval(7200), ended: date.addingTimeInterval(7800))

    do {
      let db = try Database(sqliteURL)
      try db.insert(topWeight)
      try db.insert(secondBest)
      try db.insert(low)
    }

    var conn: OpaquePointer?
    XCTAssertEqual(sqlite3_open_v2(sqliteURL.path, &conn, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
    let downgrade = """
      DROP INDEX IF EXISTS aliasName;
      CREATE TABLE IF NOT EXISTS totals(name TEXT PRIMARY KEY, sets INTEGER);
      DELETE FROM totals;
      INSERT INTO totals SELECT name, SUM(sets) FROM lift GROUP BY name;
      CREATE TRIGGER IF NOT EXISTS accumulate AFTER INSERT ON lift BEGIN
        INSERT INTO totals VALUES(NEW.name,NEW.sets)
        ON CONFLICT(name) DO UPDATE SET sets=sets+NEW.sets;
      END;
      CREATE TRIGGER IF NOT EXISTS subtract AFTER DELETE ON lift BEGIN
        UPDATE totals SET sets=sets-OLD.sets WHERE name=OLD.name;
        DELETE FROM totals WHERE name=OLD.name AND sets=0;
      END;
      DROP TRIGGER IF EXISTS liftSummaryDelete;
      CREATE TRIGGER liftSummaryDelete AFTER DELETE ON lift BEGIN
        UPDATE liftSummary SET
          sets=sets-OLD.sets,
          sessions=sessions-1,
          bestKg=CASE
            WHEN OLD.weight>=bestKg THEN COALESCE((SELECT MAX(weight) FROM lift WHERE name=OLD.name),0)
            ELSE bestKg
          END,
          bestReps=CASE
            WHEN OLD.reps>=bestReps THEN COALESCE((SELECT MAX(reps) FROM lift WHERE name=OLD.name),0)
            ELSE bestReps
          END
        WHERE name=OLD.name;
        DELETE FROM liftSummary WHERE name=OLD.name AND sessions<=0;
      END;
      PRAGMA user_version = 2;
      """
    XCTAssertEqual(sqlite3_exec(conn, downgrade, nil, nil, nil), SQLITE_OK)
    sqlite3_close(conn)

    let db = try Database(sqliteURL)
    XCTAssertEqual(try sqliteScalarInt(sqliteURL, "PRAGMA user_version"), 3)
    XCTAssertEqual(
      try sqliteScalarInt(sqliteURL, "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name='totals'"),
      0)
    XCTAssertEqual(
      try sqliteScalarInt(
        sqliteURL,
        "SELECT COUNT(*) FROM sqlite_master WHERE type='trigger' AND name IN ('accumulate','subtract')"),
      0)
    XCTAssertEqual(
      try sqliteScalarInt(
        sqliteURL, "SELECT COUNT(*) FROM sqlite_master WHERE type='index' AND name='aliasName'"),
      1)
    let triggerSQL = try sqliteStrings(
      sqliteURL, "SELECT sql FROM sqlite_master WHERE type='trigger' AND name='liftSummaryDelete'")
    XCTAssertFalse(triggerSQL.first?.contains("MAX(") ?? true)
    XCTAssertEqual(try db.totals(), ["Squat": 3, "Pull-Up": 2, "Dip": 1])

    let plan = try sqliteStrings(
      sqliteURL, "EXPLAIN QUERY PLAN SELECT sessionID FROM liftAlias WHERE name='Alias'", column: 3)
    XCTAssertTrue(plan.contains { $0.contains("aliasName") })

    try db.delete([topWeight.id.uuidString])
    let afterTop = Dictionary(uniqueKeysWithValues: try db.summary().map { ($0.exercise, $0) })
    XCTAssertEqual(afterTop["Squat"]?.bestKg, 100)
    XCTAssertEqual(afterTop["Squat"]?.bestReps, 12)
    XCTAssertEqual(afterTop["Squat"]?.sessions, 2)
    XCTAssertEqual(afterTop["Pull-Up"]?.bestKg, 0)
    XCTAssertEqual(afterTop["Pull-Up"]?.bestReps, 10)
    XCTAssertEqual(try db.totals(), ["Squat": 2, "Pull-Up": 1, "Dip": 1])

    try db.delete([secondBest.id.uuidString, low.id.uuidString])
    XCTAssertTrue(try db.summary().isEmpty)
    XCTAssertTrue(try db.totals().isEmpty)

    try db.insert(topWeight)
    try db.insert(secondBest)
    var lowered = topWeight
    lowered.exercises[0].sets[0].weight = 90
    try db.transaction {
      try db.delete(topWeight.id.uuidString)
      try db.insert(lowered)
    }
    let afterReplace = Dictionary(uniqueKeysWithValues: try db.summary().map { ($0.exercise, $0) })
    XCTAssertEqual(afterReplace["Squat"]?.bestKg, 100)
    XCTAssertEqual(afterReplace["Squat"]?.bestReps, 12)
    XCTAssertEqual(afterReplace["Squat"]?.sessions, 2)
  }

  func testSessionBoundsParityAndChunking() throws {
    let db = try temporaryDatabase()
    var expected = [UUID: (started: Date, ended: Date)]()
    var ids = [UUID]()
    let base = Date(timeIntervalSinceReferenceDate: 812_345_678.375)
    try db.transaction {
      for i in 0..<520 {
        let start = base.addingTimeInterval(Double(i) * 123.125)
        let end = start.addingTimeInterval(1800.25)
        let workout = Workout(
          name: "S\(i)",
          exercises: [Exercise(name: "Squat", sets: [Entry(weight: 50, reps: 5, done: true)])],
          started: start, ended: end)
        try db.insert(workout)
        ids.append(workout.id)
        expected[workout.id] = (started: start, ended: end)
      }
      let unended = Workout(
        name: "Open",
        exercises: [Exercise(name: "Row", sets: [Entry(weight: 40, reps: 8, done: true)])],
        started: base, ended: nil)
      try db.insert(unended)
      ids.append(unended.id)
    }
    ids.append(ids[0])
    ids.append(UUID())
    let actual = try db.sessionBounds(ids: ids)
    XCTAssertEqual(actual.count, expected.count)
    for (id, interval) in expected {
      XCTAssertEqual(actual[id]?.started, interval.started)
      XCTAssertEqual(actual[id]?.ended, interval.ended)
    }
  }

  @MainActor func testHealthFlushPreflightSkipsDatabaseReadsAndChunks() async throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let blocker = folder.appending(path: "blocker")
    try Data("x".utf8).write(to: blocker)
    let unavailable = Store(url: blocker.appending(path: "journal"))
    unavailable.healthQueue = [UUID()]
    let exporter = HealthExport()
    var writes = 0
    await exporter.flushPending(
      unavailable,
      check: { throw DatabaseError(errorDescription: "Permission revoked") },
      write: { _, _, _ in writes += 1 })
    XCTAssertEqual(exporter.issue, "Permission revoked")
    XCTAssertEqual(writes, 0)
    XCTAssertEqual(unavailable.healthQueue?.count, 1)

    let store = Store(url: folder.appending(path: "journal"))
    var queued = [UUID]()
    let base = Date(timeIntervalSinceReferenceDate: 812_000_000)
    try await store.perform { db in
      try db.transaction {
        for i in 0..<5 {
          let start = base.addingTimeInterval(Double(i) * 3600)
          let w = Workout(
            name: "W\(i)",
            exercises: [Exercise(name: "Squat", sets: [Entry(weight: 60, reps: 5, done: true)])],
            started: start, ended: start.addingTimeInterval(1200))
          try db.insert(w)
          queued.append(w.id)
        }
      }
    }
    store.healthQueue = queued + [queued[0]]
    var seen = [UUID]()
    do {
      try await HealthExport.drain(store, chunkSize: 2) { id, _, _ in
        if seen.count == 3 { throw CancellationError() }
        seen.append(id)
      }
      XCTFail("Expected chunk failure")
    } catch is CancellationError {}
    XCTAssertEqual(seen, Array(queued.prefix(3)))
    XCTAssertEqual(store.healthQueue, Array(queued.suffix(2)))

    exporter.disable(store)
    var checkCalls = 0
    await exporter.flushPending(
      store,
      check: {
        checkCalls += 1
        throw DatabaseError(errorDescription: "Permission revoked")
      },
      write: { _, _, _ in writes += 1 })
    XCTAssertEqual(checkCalls, 0)
    XCTAssertNil(exporter.issue)

    store.healthQueue = queued
    var disabledSeen = [UUID]()
    try await HealthExport.drain(store, chunkSize: 2) { id, _, _ in
      disabledSeen.append(id)
      if disabledSeen.count == 1 { exporter.disable(store) }
    }
    XCTAssertEqual(disabledSeen, Array(queued.prefix(2)))
    XCTAssertNil(store.healthQueue)
  }

  func testStagingModeAndFinishStagingParity() throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let stageURL = folder.appending(path: "preview.sqlite")
    let mainURL = folder.appending(path: "main.sqlite")
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    var lift = Exercise(name: "Bench Press", sets: [Entry(weight: 80, reps: 5, done: true)])
    lift.editName("Flat Bench", keepingHistory: true)
    let first = Workout(name: "Upper", exercises: [lift], started: date, ended: date.addingTimeInterval(600))
    let second = Workout(
      name: "Upper",
      exercises: [Exercise(name: "Row", sets: [Entry(weight: 60, reps: 8, done: true)])],
      started: date.addingTimeInterval(3600), ended: date.addingTimeInterval(4200))

    let staging = try Database(stageURL, staging: true)
    XCTAssertEqual(try sqliteScalarInt(stageURL, "PRAGMA user_version"), 0)
    XCTAssertEqual(
      try sqliteStrings(stageURL, "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name"),
      ["lift", "liftAlias", "session"])
    XCTAssertTrue(
      try sqliteStrings(stageURL, "SELECT name FROM sqlite_master WHERE type='trigger'").isEmpty)
    XCTAssertEqual(
      try sqliteScalarInt(
        stageURL,
        "SELECT COUNT(*) FROM sqlite_master WHERE type='index' AND name IN ('chronology','byRoutine','series','aliasName')"),
      0)
    try staging.transaction {
      try staging.insert(first)
      try staging.insert(second)
    }
    try staging.finishStaging()
    XCTAssertEqual(
      try sqliteScalarInt(
        stageURL, "SELECT COUNT(*) FROM sqlite_master WHERE type='index' AND name='chronology'"),
      1)
    let reader = try Database(stageURL, reader: true)
    XCTAssertEqual(try reader.page().map(\.id), [second.id.uuidString, first.id.uuidString])
    XCTAssertEqual(try reader.workout(id: first.id.uuidString)?.name, "Upper")

    let main = try Database(mainURL)
    XCTAssertEqual(try main.mergePreview(stageURL) { _, _ in false }, 0)
    XCTAssertEqual(try main.totals(), ["Bench Press": 1, "Row": 1])
    XCTAssertEqual(try main.page(matching: "Flat Bench").map(\.id), [first.id.uuidString])
    let exported = try HistoryExport.prepare(databaseURL: mainURL)
    XCTAssertEqual(exported.count, 2)
    var ordered = [String]()
    try main.forEachWorkout { ordered.append($0.id.uuidString) }
    XCTAssertEqual(ordered, [first.id.uuidString, second.id.uuidString])
  }

  func testSeriesWithFallbackSingleScanAndPreviousEmptyRoutine() throws {
    let db = try temporaryDatabase()
    let base = Date(timeIntervalSince1970: 1_700_000_000)
    let empty = try db.seriesWithFallback(name: "Missing", since: .distantPast, preferReps: nil)
    XCTAssertTrue(empty.points.isEmpty)
    XCTAssertFalse(empty.isReps)

    try db.transaction {
      for i in 0..<200 {
        let t = base.addingTimeInterval(Double(i) * 86400)
        try db.insert(
          Workout(
            name: "BW",
            exercises: [Exercise(name: "Push-Up", sets: [Entry(weight: 0, reps: 10 + (i % 15), done: true)])],
            started: t, ended: t.addingTimeInterval(300)))
      }
      try db.insert(
        Workout(
          name: "Mix",
          exercises: [Exercise(name: "Weighted Dip", sets: [Entry(weight: 0, reps: 12, done: true)])],
          started: base, ended: base.addingTimeInterval(600)))
      try db.insert(
        Workout(
          name: "Mix",
          exercises: [Exercise(name: "Weighted Dip", sets: [Entry(weight: 25, reps: 8, done: true)])],
          started: base.addingTimeInterval(86400), ended: base.addingTimeInterval(87000)))
    }
    let bw = try db.seriesWithFallback(name: "Push-Up", since: .distantPast, preferReps: nil)
    let bwExpected = try db.series(name: "Push-Up", since: .distantPast, reps: true)
    XCTAssertTrue(bw.isReps)
    XCTAssertEqual(bw.points.map(\.date), bwExpected.map(\.date))
    XCTAssertEqual(bw.points.map(\.value), bwExpected.map(\.value))

    let mixed = try db.seriesWithFallback(name: "Weighted Dip", since: .distantPast, preferReps: nil)
    let mixedExpected = try db.series(name: "Weighted Dip", since: .distantPast, reps: false)
    XCTAssertFalse(mixed.isReps)
    XCTAssertEqual(mixed.points.map(\.date), mixedExpected.map(\.date))
    XCTAssertEqual(mixed.points.map(\.value), mixedExpected.map(\.value))

    let (last, results) = try db.previous(routine: "", lifts: ["Weighted Dip"])
    XCTAssertNil(last)
    XCTAssertEqual(results["Weighted Dip"]?.sets.first?.weight, 25)
  }

  func testLoadStateReportsActiveSplitMigrationWithoutSecondQuery() throws {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let sqliteURL = folder.appending(path: "journal.sqlite")
    let db = try Database(sqliteURL)
    let emptyState = try db.loadState()
    XCTAssertNil(emptyState.journal)
    XCTAssertFalse(emptyState.needsActiveSplitMigration)
    var journal = Journal()
    journal.goal = 4
    try db.saveBase(journal)
    let needs = try db.loadState()
    XCTAssertEqual(needs.journal?.goal, 4)
    XCTAssertTrue(needs.needsActiveSplitMigration)
    try db.saveActive(nil)
    let settled = try db.loadState()
    XCTAssertEqual(settled.journal?.goal, 4)
    XCTAssertFalse(settled.needsActiveSplitMigration)
  }
}

extension JournalTests {
  func testGymPlanningAndRestOverrides() throws {
    let home = Gym(name: "Home")
    let gym = Gym(name: "Campus")
    var routine = Workout.routine("Upper", ["Bench Press", "Row", "Curl"])
    routine.exercises[0].excludedGyms = [home.id]
    routine.exercises[1].paused = true
    routine.exercises[2].restSeconds = 45
    let preferences = GymPreferences(enabled: true, locations: [home, gym], selected: gym.id)
    let journal = Journal(routines: [routine], gyms: preferences)
    let saved = try JSONDecoder().decode(Journal.self, from: JSONEncoder().encode(journal))
    XCTAssertEqual(saved.gyms?.current, gym)
    let workout = saved.routines[0].fresh(gym: home)
    XCTAssertEqual(workout.exercises.map(\.name), ["Curl"])
    XCTAssertEqual(routine.fresh(gym: gym).exercises.map(\.name), ["Bench Press", "Curl"])
    XCTAssertEqual(routine.fresh().exercises.count, 2)
    XCTAssertEqual(workout.gym, home)
    var curl = workout.exercises[0]
    XCTAssertEqual(curl.restDuration(default: 90, overrides: false), 90)
    XCTAssertEqual(curl.restDuration(default: 90, overrides: true), 45)
    curl.restSeconds = 0
    XCTAssertEqual(curl.restDuration(default: 90, overrides: true), 0)
    curl.restSeconds = nil
    XCTAssertEqual(curl.restDuration(default: 90, overrides: true), 90)
  }

  func testProgressionByRangeAndGym() throws {
    let db = try temporaryDatabase()
    let gym = Gym(name: "Campus")
    let home = Gym(name: "Home")
    let goal = RepTarget(lower: 5, upper: 8)
    let press = Exercise(name: "Press", sets: (0..<3).map { _ in Entry(target: goal) })
    var date = Date(timeIntervalSinceReferenceDate: 820_000_000)
    func log(_ location: Gym?, _ reps: [Int], _ weight: Double = 40) throws {
      date.addTimeInterval(60)
      let lift = Exercise(name: "Press", sets: reps.map {
        Entry(weight: weight, reps: $0, done: true, target: goal)
      })
      try db.insert(Workout(name: location?.name ?? "Unassigned", exercises: [lift],
        started: date, ended: date.addingTimeInterval(30), gym: location))
    }
    try log(gym, [8, 8, 8])
    try log(home, [8, 8, 8], 60)
    XCTAssertFalse(try db.suggestsIncrease(for: press, gym: gym.id))
    XCTAssertEqual(try db.lastRoutine(at: gym.id), "Campus")
    let separate = try db.previous(routine: "", lifts: ["Press"], gym: gym.id, separate: ["Press"])
    XCTAssertEqual(separate.1["Press"]?.sets.first?.weight, 40)
    XCTAssertEqual(try db.previous(routine: "", lifts: ["Press"]).1["Press"]?.sets.first?.weight, 60)
    try log(gym, [9, 8, 8])
    XCTAssertTrue(try db.suggestsIncrease(for: press, gym: gym.id))
    XCTAssertFalse(try db.suggestsIncrease(for: press, gym: nil))
    XCTAssertFalse(try db.suggestsIncrease(for: Exercise(name: "Press"), gym: gym.id))
    for metric in [true, false, nil] {
      let series = try db.seriesWithFallback(name: "Press", since: .distantPast, preferReps: metric, gym: gym.id)
      XCTAssertEqual(series.points.count, 2)
    }
    try log(gym, [8, 8, 7])
    XCTAssertFalse(try db.suggestsIncrease(for: press, gym: gym.id))
    try log(gym, [8, 8, 8])
    XCTAssertFalse(try db.suggestsIncrease(for: press, gym: gym.id))
    try log(gym, [8, 8, 8], 45)
    XCTAssertFalse(try db.suggestsIncrease(for: press, gym: gym.id))
    try log(gym, [8, 8], 45)
    XCTAssertFalse(try db.suggestsIncrease(for: press, gym: gym.id))
    try log(nil, [8, 8, 8])
    try log(nil, [8, 8, 8])
    XCTAssertTrue(try db.suggestsIncrease(for: press, gym: nil))
  }

  func testFailureAndGymHistoryRoundTrip() throws {
    let db = try temporaryDatabase()
    let destination = try temporaryDatabase()
    let gym = Gym(name: "Home")
    var entry = Entry(reps: 0, target: .failure)
    entry.toggleCompletion()
    XCTAssertFalse(entry.done)
    entry.reps = 13
    entry.toggleCompletion()
    XCTAssertTrue(entry.done)
    for location in [gym, nil] {
      let workout = Workout(name: "Push", exercises: [Exercise(name: "Press", sets: [entry])],
        ended: Date.now.addingTimeInterval(60), gym: location)
      try db.insert(workout)
    }
    let export = try HistoryExport.prepare(databaseURL: db.url)
    XCTAssertEqual(try HistoryImport.run(file: export.file, database: destination).added, 2)
    XCTAssertEqual(try destination.lastRoutine(at: gym.id), "Push")
    try destination.forEachWorkout { workout in
      XCTAssertEqual(workout.exercises.first?.sets.first?.target, .failure)
      XCTAssertEqual(workout.exercises.first?.sets.first?.reps, 13)
    }
  }
}
