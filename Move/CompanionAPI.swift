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
    let since: String?
    let metric: String?
    let started: String?
    let ended: String?
    let schedule: [Int: UUID]?
    let goal: Int?
    let rest: Int?
    let unit: String?

    var isWrite: Bool { CompanionAPI.writeMethods.contains(method) }
  }

  struct Lift: Decodable, Sendable {
    let name: String
    let entries: [SetGroup]?
    let sets: Int?
    let reps: Int?
    let maxReps: Int?
    let kg: Double?
  }

  struct SetGroup: Decodable, Sendable {
    let sets: Int?
    let reps: Int?
    let maxReps: Int?
    let kg: Double?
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

  private static let writeMethods: Set<String> = [
    "create_routine", "update_routine", "delete_routine",
    "create_workout", "update_workout", "delete_workout", "update_plan",
  ]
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
      if request.isWrite {
        guard writable else { return failure("Write access is off on iPhone") }
        return try await write(request, store: store)
      }
      switch request.method {
      case "get_plan":
        let plan = await MainActor.run {
          Plan(
            schedule: store.schedule ?? [:], goal: store.goal, rest: store.rest, unit: store.unit,
            active: store.active, writable: writable, now: .now,
            timeZone: TimeZone.current.identifier)
        }
        return try codecs.encode(plan)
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
      case "latest_workout":
        let query = request.query ?? ""
        guard
          let item = try await store.read({ database -> Workout? in
            let row = try query.isEmpty ? database.latest() : database.page(matching: query).first
            guard let row else { return nil }
            return try database.workout(id: row.id)
          })
        else { return failure("No matching workout") }
        return try codecs.encode(item)
      case "exercise_progress":
        guard let name = request.name, let metric = request.metric, ["kg", "reps"].contains(metric)
        else { return failure("Provide an exercise name and kg or reps") }
        let since = try request.since.map(date) ?? Date.distantPast
        let points = try await store.read {
          try $0.series(name: name, since: since, reps: metric == "reps")
        }
        return try codecs.encode(["points": points])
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
      default: return failure("Unknown method")
      }
    } catch let error as Invalid { return failure(error.message) } catch {
      return failure("Journal operation failed")
    }
  }
  private struct Plan: Encodable {
    let schedule: [Int: UUID]
    let goal: Int
    let rest: Int
    let unit: String
    let active: Workout?
    let writable: Bool
    let now: Date
    let timeZone: String
  }

  private struct Invalid: Error {
    let message: String
    init(_ message: String) { self.message = message }
  }

  private static func date(_ text: String) throws -> Date {
    let parser = ISO8601DateFormatter()
    if let date = parser.date(from: text) { return date }
    parser.formatOptions.insert(.withFractionalSeconds)
    guard let date = parser.date(from: text) else { throw Invalid("Include a time and UTC offset") }
    return date
  }

  private static func apply(_ request: Request, to original: Workout?, history: Bool) throws
    -> Workout
  {
    var item = original ?? Workout(name: "", exercises: [])
    if let name = request.name { item.name = name }
    guard valid(item.name) else { throw Invalid("Provide a name of 1–120 characters") }
    if let lifts = request.exercises {
      guard (1...80).contains(lifts.count) else { throw Invalid("Include 1–80 exercises") }
      item.exercises = try lifts.map { lift in
        guard valid(lift.name) else { throw Invalid("Invalid exercise name") }
        let groups =
          lift.entries ?? [
            SetGroup(sets: lift.sets, reps: lift.reps, maxReps: lift.maxReps, kg: lift.kg)
          ]
        guard !groups.isEmpty,
          lift.entries == nil
            || (lift.sets == nil && lift.reps == nil && lift.kg == nil && lift.maxReps == nil)
        else { throw Invalid("Use entries or a single set prescription") }
        var sets = [Entry]()
        for group in groups {
          let count = group.sets ?? 1
          guard let reps = group.reps, let kg = group.kg, (0...100000).contains(kg),
            (1...50).contains(count), sets.count + count <= 50, !history || group.maxReps == nil
          else { throw Invalid("Check kg, sets and reps. History requires actual reps.") }
          let goal = RepTarget(lower: reps, upper: group.maxReps ?? reps)
          guard goal.isValid else { throw Invalid("Invalid rep range") }
          for _ in 0..<count {
            sets.append(
              Entry(weight: kg, reps: reps, done: history, target: goal.isRange ? goal : nil))
          }
        }
        return Exercise(name: ExerciseSearch.canonical(lift.name) ?? lift.name, sets: sets)
      }
    }
    guard !item.exercises.isEmpty else { throw Invalid("Provide exercises") }
    if history {
      if let started = request.started { item.started = try date(started) }
      if let ended = request.ended { item.ended = try date(ended) }
      guard original != nil || request.started != nil, let end = item.ended,
        end >= item.started, end <= Date.now.addingTimeInterval(60)
      else { throw Invalid("Provide ordered start and end times for a completed workout") }
    }
    return item
  }

  @MainActor private static func write(_ request: Request, store: Store) async throws -> Data {
    let creating = request.method.hasPrefix("create_")
    let deleting = request.method.hasPrefix("delete_")
    if request.method == "update_plan" {
      try await store.editPlan { journal in
        if let schedule = request.schedule {
          guard
            schedule.allSatisfy({ day, id in
              (1...7).contains(day) && journal.routines.contains { $0.id == id }
            })
          else { throw Invalid("Use days 1–7 and saved routine IDs") }
          journal.schedule = schedule.isEmpty ? nil : schedule
        }
        if let goal = request.goal {
          guard (1...14).contains(goal) else { throw Invalid("Invalid weekly goal") }
          journal.goal = goal
        }
        if let rest = request.rest {
          guard [0, 30, 45, 60, 90, 120, 180, 240, 300].contains(rest) else {
            throw Invalid("Invalid rest timer")
          }
          journal.rest = rest
        }
        if let unit = request.unit {
          guard ["kg", "lb"].contains(unit) else { throw Invalid("Invalid unit") }
          journal.pounds = unit == "lb"
        }
      }
      return try codecs.encode(["updated": true])
    }
    guard creating == (request.id == nil) else { throw Invalid("Check the record ID") }
    if request.method.hasSuffix("_routine") {
      let original = store.routines.first { $0.id == request.id }
      guard creating || original != nil else { throw Invalid("Routine not found") }
      if deleting, let id = request.id {
        try await store.editPlan { $0.removeRoutine(id) }
        return try codecs.encode(["deleted": id])
      }
      let item = try apply(request, to: original, history: false)
      try await store.editPlan { journal in
        guard
          !journal.routines.contains(where: {
            $0.id != item.id && $0.name.caseInsensitiveCompare(item.name) == .orderedSame
          })
        else { throw Invalid("Routine name already exists") }
        if creating {
          journal.routines.append(item)
        } else if let index = journal.routines.firstIndex(where: { $0.id == item.id }) {
          journal.routines[index] = item
        } else {
          throw Invalid("Routine not found")
        }
      }
      return try codecs.encode(
        RoutineRow(id: item.id, name: item.name, exercises: item.exercises.count))
    }
    let result = try await store.perform { database in
      var response = Data()
      try database.transaction {
        var original: Workout?
        if let id = request.id {
          original = try database.workout(id: id.uuidString)
          guard original != nil else { throw Invalid("Workout not found") }
          try database.delete(id.uuidString)
          if deleting {
            response = try codecs.encode(["deleted": id])
            return
          }
        }
        let item = try apply(request, to: original, history: true)
        try database.insert(item)
        response = try codecs.encode(
          RoutineRow(id: item.id, name: item.name, exercises: item.exercises.count))
      }
      return response
    }
    await store.refresh()
    return result
  }
}
