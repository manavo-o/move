import Foundation

enum CompanionAPI {
  struct Request: Decodable, Sendable {
    let method: String
    let id: UUID?
    let name: String?
    let exercises: [Lift]?
    let offset: Int?
    let query: String?
    let after: UUID?
    let afterName: String?

    var isWrite: Bool { CompanionAPI.writeMethods.contains(method) }
  }

  struct Lift: Decodable, Sendable {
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

  private final class CodecPool: @unchecked Sendable {
    private static let maxCached = 8
    private let lock = NSLock()
    private var encoders = [JSONEncoder]()
    private var decoders = [JSONDecoder]()

    func encode<T: Encodable>(_ value: T) throws -> Data {
      let encoder = takeEncoder()
      defer { returnEncoder(encoder) }
      return try encoder.encode(value)
    }

    func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
      let decoder = takeDecoder()
      defer { returnDecoder(decoder) }
      return try decoder.decode(type, from: data)
    }

    private func takeEncoder() -> JSONEncoder {
      lock.lock()
      let encoder = encoders.popLast()
      lock.unlock()
      if let encoder { return encoder }
      let fresh = JSONEncoder()
      fresh.dateEncodingStrategy = .iso8601
      return fresh
    }

    private func returnEncoder(_ encoder: JSONEncoder) {
      lock.lock()
      if encoders.count < Self.maxCached {
        encoders.append(encoder)
      }
      lock.unlock()
    }

    private func takeDecoder() -> JSONDecoder {
      lock.lock()
      let decoder = decoders.popLast()
      lock.unlock()
      return decoder ?? JSONDecoder()
    }

    private func returnDecoder(_ decoder: JSONDecoder) {
      lock.lock()
      if decoders.count < Self.maxCached {
        decoders.append(decoder)
      }
      lock.unlock()
    }
  }

  private static let writeMethods: Set<String> = ["create_routine"]
  private static let codecs = CodecPool()
  private static let catalogResponse: Data? = {
    let entries = ExerciseSearch.index.map { CatalogEntry(name: $0.0, terms: $0.1) }
    return try? codecs.encode(["entries": entries])
  }()

  static func decode(_ data: Data) -> Request? {
    try? codecs.decode(Request.self, from: data)
  }

  private static func valid(_ name: String) -> Bool {
    !name.isEmpty && name.count <= 120
      && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
      && name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
  }

  static func reply(to data: Data, store: Store, writable: Bool) async -> Data {
    await reply(to: decode(data), store: store, writable: writable)
  }

  static func reply(to request: Request?, store: Store, writable: Bool) async -> Data {
    func failure(_ message: String) -> Data {
      (try? codecs.encode(["error": message])) ?? Data()
    }
    guard let request else {
      return failure("Invalid request or unavailable journal")
    }
    let hasDatabase = await MainActor.run { store.database != nil }
    guard hasDatabase else {
      return failure("Invalid request or unavailable journal")
    }
    do {
      switch request.method {
      case "get_catalog":
        guard let catalogResponse else { return failure("Journal operation failed") }
        return catalogResponse
      case "search_catalog":
        let offset = request.offset ?? 0
        guard offset >= 0 else { return failure("Invalid offset") }
        let query = request.query ?? ""
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          let page = ExerciseSearch.index.dropFirst(offset).prefix(25).map(\.0)
          return try codecs.encode(["exercises": page])
        }
        let matches = ExerciseSearch.suggestions(query, known: [:])
        return try codecs.encode(["exercises": Array(matches.dropFirst(offset).prefix(25))])
      case "search_exercises":
        let query = request.query ?? ""
        if let afterName = request.afterName {
          return try codecs.encode([
            "exercises": await store.read {
              try $0.summary(matching: query, after: afterName, limit: 25)
            }
          ])
        }
        let offset = request.offset ?? 0
        guard offset >= 0 else { return failure("Invalid offset") }
        return try codecs.encode([
          "exercises": await store.read {
            try $0.summary(matching: query, offset: offset)
          }
        ])
      case "training_totals":
        let totals = await MainActor.run { store.totals }
        return try codecs.encode(["exercises": totals.count, "sets": totals.values.reduce(0, +)])
      case "list_routines":
        let offset = request.offset ?? 0
        guard offset >= 0 else { return failure("Invalid offset") }
        let rows = await MainActor.run {
          store.routines.dropFirst(offset).prefix(25).map {
            RoutineRow(id: $0.id, name: $0.name, exercises: $0.exercises.count)
          }
        }
        return try codecs.encode(["routines": rows])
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
          return try codecs.encode(["workouts": rows])
        }
        return try codecs.encode([
          "workouts": await store.read {
            try $0.page(after: nil, matching: query)
          }
        ])
      case "get_workout":
        guard let id = request.id else { return failure("Workout not found") }
        let routine = await MainActor.run {
          store.routines.first(where: { $0.id == id })
        }
        if let routine {
          return try codecs.encode(routine)
        }
        guard let workout = try await store.read({ try $0.workout(id: id.uuidString) })
        else { return failure("Workout not found") }
        return try codecs.encode(workout)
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
        return try codecs.encode(RoutineRow(id: routine.id, name: name, exercises: lifts.count))
      default: return failure("Unknown method")
      }
    } catch { return failure("Journal operation failed") }
  }
}
