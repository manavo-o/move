import XCTest

@testable import Move

final class CompanionTests: XCTestCase {
  @MainActor func testAllMutationsRequireWriteAccess() async throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url.appendingPathExtension("sqlite")) }
    let store = Store(url: url)
    for method in [
      "create_workout", "update_workout", "delete_workout", "create_routine", "update_routine",
      "delete_routine", "update_plan",
    ] {
      let request = CompanionAPI.decode(try JSONEncoder().encode(["method": method]))
      XCTAssertEqual(request?.isWrite, true)
      let response = await CompanionAPI.reply(to: request, store: store, writable: false)
      XCTAssertEqual(
        try JSONDecoder().decode([String: String].self, from: response)["error"],
        "Write access is off on iPhone")
    }
  }

  @MainActor func testRoutineAccessAndPersistence() async throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url.appendingPathExtension("sqlite")) }
    let store = Store(url: url)
    store.start(.routine("Strength", ["Squat"]))
    let active = store.active?.id
    let count = store.routines.count
    let request =
      #"{"method":"create_routine","name":"Tuesday","exercises":[{"name":"Bench","sets":3,"kg":20.5,"reps":8}]}"#
    func check(_ text: String, writable: Bool = true, expected: Bool) async throws {
      let response = await CompanionAPI.reply(to: Data(text.utf8), store: store, writable: writable)
      let object = try JSONSerialization.jsonObject(with: response) as? [String: Any]
      XCTAssertEqual(object?["error"] != nil, expected)
    }
    try await check(request, writable: false, expected: true)
    try await check(request.replacingOccurrences(of: "20.5", with: "-1"), expected: true)
    try await check(request.replacingOccurrences(of: ":3", with: ":51"), expected: true)
    try await check(request.replacingOccurrences(of: "Bench", with: " "), expected: true)
    try await check(#"{"method":"delete"}"#, expected: true)
    XCTAssertEqual(store.routines.count, count)
    try await check(request, expected: false)
    try await check(request, expected: true)
    let saved = Store(url: url)
    XCTAssertEqual(saved.routines.count, count + 1)
    XCTAssertEqual(saved.active?.id, active)
    let routine = try XCTUnwrap(saved.routines.last)
    XCTAssertEqual(routine.id, store.routines.last?.id)
    XCTAssertEqual(routine.exercises.first?.sets.count, 3)
    XCTAssertEqual(routine.exercises.first?.sets.first?.weight, 20.5)
    XCTAssertTrue(routine.completed.isEmpty)
  }

  @MainActor func testCatalogAndCursorPagination() async throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url.appendingPathExtension("sqlite")) }
    let store = Store(url: url)
    XCTAssertEqual(CompanionAPI.decode(Data(#"{"method":"create_routine"}"#.utf8))?.isWrite, true)
    XCTAssertEqual(CompanionAPI.decode(Data(#"{"method":"list_workouts"}"#.utf8))?.isWrite, false)
    XCTAssertNil(CompanionAPI.decode(Data("not-json".utf8)))

    let catalogData = await CompanionAPI.reply(
      to: Data(#"{"method":"get_catalog"}"#.utf8), store: store, writable: false)
    let catalogObj = try JSONSerialization.jsonObject(with: catalogData) as? [String: Any]
    let entries = try XCTUnwrap(catalogObj?["entries"] as? [[String: Any]])
    XCTAssertEqual(entries.count, ExerciseSearch.index.count)
    let cachedCatalogData = await CompanionAPI.reply(
      to: CompanionAPI.decode(Data(#"{"method":"get_catalog"}"#.utf8)), store: store, writable: false)
    XCTAssertEqual(cachedCatalogData, catalogData)

    let invalidData = await CompanionAPI.reply(to: nil, store: store, writable: false)
    let invalidObj = try JSONSerialization.jsonObject(with: invalidData) as? [String: Any]
    XCTAssertNotNil(invalidObj?["error"])

    let savedRoutine = Workout.routine("Saved Routine", ["Squat"])
    try await store.addRoutine(savedRoutine)
    let routineData = await CompanionAPI.reply(
      to: Data(#"{"method":"get_workout","id":"\#(savedRoutine.id.uuidString)"}"#.utf8),
      store: store, writable: false)
    let routineObj = try JSONSerialization.jsonObject(with: routineData) as? [String: Any]
    XCTAssertEqual(routineObj?["id"] as? String, savedRoutine.id.uuidString)
    XCTAssertEqual(routineObj?["name"] as? String, "Saved Routine")

    let pageData = await CompanionAPI.reply(
      to: Data(#"{"method":"search_catalog","query":"","offset":0}"#.utf8),
      store: store, writable: false)
    let pageObj = try JSONSerialization.jsonObject(with: pageData) as? [String: Any]
    let page = try XCTUnwrap(pageObj?["exercises"] as? [String])
    XCTAssertEqual(page, Array(ExerciseSearch.index.prefix(25).map(\.0)))

    let badOffset = await CompanionAPI.reply(
      to: Data(#"{"method":"search_catalog","offset":-1}"#.utf8),
      store: store, writable: false)
    let badObj = try JSONSerialization.jsonObject(with: badOffset) as? [String: Any]
    XCTAssertNotNil(badObj?["error"])

    let badCursor = await CompanionAPI.reply(
      to: Data(#"{"method":"list_workouts","after":"\#(UUID().uuidString)"}"#.utf8),
      store: store, writable: false)
    let badCursorObj = try JSONSerialization.jsonObject(with: badCursor) as? [String: Any]
    XCTAssertNotNil(badCursorObj?["error"])

    var first = Workout.routine("Day A", ["Squat", "Bench Press"])
    first.exercises[0].sets[0].toggleCompletion()
    first.exercises[1].sets[0].toggleCompletion()
    first.ended = Date(timeIntervalSince1970: 1_700_000_000)
    var second = Workout.routine("Day B", ["Deadlift"])
    second.exercises[0].sets[0].toggleCompletion()
    second.ended = Date(timeIntervalSince1970: 1_700_000_100)
    try await store.perform { db in
      try db.transaction {
        try db.insert(first)
        try db.insert(second)
      }
    }
    await store.refresh()

    let exPage = await CompanionAPI.reply(
      to: Data(#"{"method":"search_exercises","afterName":"Bench Press"}"#.utf8),
      store: store, writable: false)
    let exObj = try JSONSerialization.jsonObject(with: exPage) as? [String: Any]
    let exercises = try XCTUnwrap(exObj?["exercises"] as? [[String: Any]])
    let names = exercises.compactMap { $0["exercise"] as? String }
    XCTAssertEqual(names, ["Deadlift", "Squat"])

    let wPage = await CompanionAPI.reply(
      to: Data(#"{"method":"list_workouts","after":"\#(second.id.uuidString)"}"#.utf8),
      store: store, writable: false)
    let wObj = try JSONSerialization.jsonObject(with: wPage) as? [String: Any]
    let workouts = try XCTUnwrap(wObj?["workouts"] as? [[String: Any]])
    XCTAssertEqual(workouts.count, 1)
    XCTAssertEqual(workouts.first?["id"] as? String, first.id.uuidString)
  }
}
