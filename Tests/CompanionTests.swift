import XCTest

@testable import Move

final class CompanionTests: XCTestCase {
  @MainActor func testRoutineAccessAndPersistence() async throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url.appendingPathExtension("sqlite")) }
    let store = Store(url: url)
    store.start(.routine("Strength", ["Squat"]))
    let active = store.journal.active?.id
    let count = store.journal.routines.count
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
    XCTAssertEqual(store.journal.routines.count, count)
    try await check(request, expected: false)
    try await check(request, expected: true)
    let saved = Store(url: url).journal
    XCTAssertEqual(saved.routines.count, count + 1)
    XCTAssertEqual(saved.active?.id, active)
    let routine = try XCTUnwrap(saved.routines.last)
    XCTAssertEqual(routine.id, store.journal.routines.last?.id)
    XCTAssertEqual(routine.exercises.first?.sets.count, 3)
    XCTAssertEqual(routine.exercises.first?.sets.first?.weight, 20.5)
    XCTAssertTrue(routine.completed.isEmpty)
  }
}
