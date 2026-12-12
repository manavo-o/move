import XCTest

@testable import Move

final class CompanionTests: XCTestCase {
  func testRoutineAccessAndPersistence() throws {
    let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url.appendingPathExtension("sqlite")) }
    let store = Store(url: url)
    store.start(store.journal.routines[0])
    let active = store.journal.active?.id
    let count = store.journal.routines.count
    let request =
      #"{"method":"create_routine","name":"Tuesday","exercises":[{"name":"Bench","sets":3,"kg":20.5,"reps":8}]}"#
    func failed(_ text: String, writable: Bool = true) throws -> Bool {
      let response = CompanionAPI.reply(to: Data(text.utf8), store: store, writable: writable)
      let object = try JSONSerialization.jsonObject(with: response) as? [String: Any]
      return object?["error"] != nil
    }
    XCTAssertTrue(try failed(request, writable: false))
    XCTAssertTrue(try failed(request.replacingOccurrences(of: "20.5", with: "-1")))
    XCTAssertTrue(try failed(request.replacingOccurrences(of: ":3", with: ":51")))
    XCTAssertTrue(try failed(request.replacingOccurrences(of: "Bench", with: " ")))
    XCTAssertTrue(try failed(#"{"method":"delete"}"#))
    XCTAssertEqual(store.journal.routines.count, count)
    XCTAssertFalse(try failed(request))
    XCTAssertTrue(try failed(request))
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
