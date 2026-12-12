import Foundation

enum CompanionAPI {
  private struct Request: Decodable {
    let method: String
    let id: UUID?
    let name: String?
    let exercises: [Lift]?
    let offset: Int?
    let query: String?
    let after: String?
  }

  private struct Lift: Decodable {
    let name: String
    let sets: Int
    let reps: Int
    let kg: Double
  }

  private struct RoutineRow: Encodable {
    let id: UUID
    let name: String
    let exercises: Int
  }

  private static func valid(_ name: String) -> Bool {
    !name.isEmpty && name.count <= 120
      && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
      && name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
  }

  static func reply(to data: Data, store: Store, writable: Bool) -> Data {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    func failure(_ message: String) -> Data {
      Data("{\"error\":\"\(message)\"}".utf8)
    }
    guard let request = try? JSONDecoder().decode(Request.self, from: data),
      let db = store.database
    else { return failure("Invalid request or unavailable journal") }
    do {
      switch request.method {
      case "list_routines":
        let offset = request.offset ?? 0
        guard offset >= 0 else { return failure("Invalid offset") }
        let rows = store.journal.routines.dropFirst(offset).prefix(25).map {
          RoutineRow(id: $0.id, name: $0.name, exercises: $0.exercises.count)
        }
        return try encoder.encode(["routines": rows])
      case "list_workouts":
        var cursor: SessionRow?
        if let after = request.after {
          guard let workout = try db.workout(id: after), let end = workout.ended else {
            return failure("Invalid cursor")
          }
          cursor = SessionRow(id: after, name: workout.name, end: end, exercises: 0, sets: 0)
        }
        return try encoder.encode([
          "workouts": db.page(after: cursor, matching: request.query ?? "")
        ])
      case "get_workout":
        guard let id = request.id,
          let workout = try store.journal.routines.first(where: { $0.id == id })
            ?? db.workout(id: id.uuidString)
        else { return failure("Workout not found") }
        return try encoder.encode(workout)
      case "create_routine":
        guard writable else { return failure("Write access is off on iPhone") }
        guard let name = request.name, valid(name), let lifts = request.exercises,
          (1...80).contains(lifts.count),
          lifts.allSatisfy({
            valid($0.name) && (1...50).contains($0.sets) && (1...9999).contains($0.reps)
              && (0...100000).contains($0.kg)
          })
        else { return failure("Invalid routine name, exercises or set values") }
        guard
          !store.journal.routines.contains(where: {
            $0.name.caseInsensitiveCompare(name) == .orderedSame
          })
        else { return failure("Routine name already exists") }
        let routine = Workout(
          name: name,
          exercises: lifts.map { lift in
            Exercise(
              name: lift.name,
              sets: (0..<lift.sets).map { _ in Entry(weight: lift.kg, reps: lift.reps) })
          })
        try store.addRoutine(routine)
        return try encoder.encode(RoutineRow(id: routine.id, name: name, exercises: lifts.count))
      default: return failure("Unknown method")
      }
    } catch { return failure("Journal operation failed") }
  }
}
