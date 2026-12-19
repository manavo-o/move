import Foundation

enum CompanionAPI {
  private struct Request: Decodable {
    let method: String
    let id: UUID?
    let name: String?
    let exercises: [Lift]?
    let offset: Int?
    let query: String?
    let after: UUID?
    let afterName: String?
  }

  private struct MethodHeader: Decodable {
    let method: String
  }

  private struct Lift: Decodable {
    let name: String
    let sets: Int
    let reps: Int
    let maxReps: Int?
    let kg: Double
    var goal: RepTarget { RepTarget(lower: reps, upper: maxReps ?? reps) }
  }

  private struct RoutineRow: Encodable {
    let id: UUID
    let name: String
    let exercises: Int
  }

  private struct CatalogEntry: Encodable {
    let name: String
    let terms: [String]
  }

  private static let writeMethods: Set<String> = ["create_routine"]

  static func isWriteRequest(_ data: Data) -> Bool {
    guard let header = try? JSONDecoder().decode(MethodHeader.self, from: data) else { return false }
    return writeMethods.contains(header.method)
  }

  private static func valid(_ name: String) -> Bool {
    !name.isEmpty && name.count <= 120
      && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
      && name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
  }

  static func reply(to data: Data, store: Store, writable: Bool) async -> Data {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    func failure(_ message: String) -> Data {
      (try? encoder.encode(["error": message])) ?? Data()
    }
    let hasDatabase = await MainActor.run { store.database != nil }
    guard let request = try? JSONDecoder().decode(Request.self, from: data),
      hasDatabase
    else { return failure("Invalid request or unavailable journal") }
    do {
      switch request.method {
      case "get_catalog":
        let entries = ExerciseSearch.index.map { CatalogEntry(name: $0.0, terms: $0.1) }
        return try encoder.encode(["entries": entries])
      case "search_catalog":
        let offset = request.offset ?? 0
        guard offset >= 0 else { return failure("Invalid offset") }
        let query = request.query ?? ""
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          let page = ExerciseSearch.index.dropFirst(offset).prefix(25).map(\.0)
          return try encoder.encode(["exercises": page])
        }
        let matches = ExerciseSearch.suggestions(query, known: [:])
        return try encoder.encode(["exercises": Array(matches.dropFirst(offset).prefix(25))])
      case "search_exercises":
        let query = request.query ?? ""
        if let afterName = request.afterName {
          return try encoder.encode([
            "exercises": await store.read {
              try $0.summary(matching: query, after: afterName, limit: 25)
            }
          ])
        }
        let offset = request.offset ?? 0
        guard offset >= 0 else { return failure("Invalid offset") }
        return try encoder.encode([
          "exercises": await store.read {
            try $0.summary(matching: query, offset: offset)
          }
        ])
      case "training_totals":
        let totals = await MainActor.run { store.totals }
        return try encoder.encode(["exercises": totals.count, "sets": totals.values.reduce(0, +)])
      case "list_routines":
        let offset = request.offset ?? 0
        guard offset >= 0 else { return failure("Invalid offset") }
        let rows = await MainActor.run {
          store.routines.dropFirst(offset).prefix(25).map {
            RoutineRow(id: $0.id, name: $0.name, exercises: $0.exercises.count)
          }
        }
        return try encoder.encode(["routines": rows])
      case "list_workouts":
        let query = request.query ?? ""
        if let after = request.after?.uuidString {
          guard
            let rows = try await store.read({
              try $0.page(afterID: after, matching: query)
            })
          else {
            return failure("Invalid cursor")
          }
          return try encoder.encode(["workouts": rows])
        }
        return try encoder.encode([
          "workouts": await store.read {
            try $0.page(after: nil, matching: query)
          }
        ])
      case "get_workout":
        guard let id = request.id else { return failure("Workout not found") }
        let routineData: Data? = try await MainActor.run {
          guard let routine = store.routines.first(where: { $0.id == id }) else { return nil }
          return try encoder.encode(routine)
        }
        if let routineData {
          return routineData
        }
        guard let workout = try await store.read({ try $0.workout(id: id.uuidString) })
        else { return failure("Workout not found") }
        return try encoder.encode(workout)
      case "create_routine":
        guard writable else { return failure("Write access is off on iPhone") }
        guard let name = request.name, valid(name), let lifts = request.exercises,
          (1...80).contains(lifts.count),
          lifts.allSatisfy({
            valid($0.name) && (1...50).contains($0.sets) && $0.goal.isValid
              && (0...100000).contains($0.kg)
          })
        else { return failure("Invalid routine name, exercises or set values") }
        let duplicate = await MainActor.run {
          store.routines.contains(where: {
            $0.name.caseInsensitiveCompare(name) == .orderedSame
          })
        }
        guard !duplicate else { return failure("Routine name already exists") }
        let routine = Workout(
          name: name,
          exercises: lifts.map { lift in
            Exercise(
              name: ExerciseSearch.canonical(lift.name) ?? lift.name,
              sets: (0..<lift.sets).map { _ in
                Entry(weight: lift.kg, reps: lift.reps, target: lift.goal.isRange ? lift.goal : nil)
              })
          })
        try await store.addRoutine(routine)
        return try encoder.encode(RoutineRow(id: routine.id, name: name, exercises: lifts.count))
      default: return failure("Unknown method")
      }
    } catch { return failure("Journal operation failed") }
  }
}
