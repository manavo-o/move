import Foundation
import SQLite3

struct LiftPoint: Identifiable, Sendable {
  let date: Date
  let value: Double
  var id: Date { date }
}

struct SessionRow: Identifiable, Encodable {
  let id: String
  let name: String
  let end: Date
  let exercises: Int
  let sets: Int
}

struct DatabaseError: LocalizedError {
  var errorDescription: String?
}

final class Database {
  private var connection: OpaquePointer?
  let url: URL
  private var failure: DatabaseError {
    DatabaseError(errorDescription: String(cString: sqlite3_errmsg(connection)))
  }

  init(_ url: URL, reader: Bool = false) throws {
    self.url = url
    let flags = reader ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
    guard sqlite3_open_v2(url.path, &connection, flags, nil) == SQLITE_OK else { throw failure }
    sqlite3_busy_timeout(connection, 1500)
    if reader { return }
    try execute(
      """
      PRAGMA journal_mode=WAL;
      PRAGMA foreign_keys=ON;
      CREATE TABLE IF NOT EXISTS state(id INTEGER PRIMARY KEY, payload TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS session(
          id TEXT PRIMARY KEY, name TEXT NOT NULL, ended REAL NOT NULL,
          exercises INTEGER, sets INTEGER, payload TEXT NOT NULL
      );
      CREATE INDEX IF NOT EXISTS chronology ON session(ended DESC,id DESC);
      CREATE INDEX IF NOT EXISTS byRoutine ON session(name,ended DESC);
      CREATE TABLE IF NOT EXISTS lift(
          sessionID TEXT REFERENCES session(id) ON DELETE CASCADE, name TEXT NOT NULL,
          ended REAL, weight REAL, reps INTEGER, sets INTEGER, PRIMARY KEY(sessionID,name)
      );
      CREATE INDEX IF NOT EXISTS series ON lift(name,ended,weight,reps);
      CREATE TABLE IF NOT EXISTS liftAlias(
          sessionID TEXT REFERENCES session(id) ON DELETE CASCADE, name TEXT NOT NULL,
          PRIMARY KEY(sessionID,name)
      );
      CREATE TABLE IF NOT EXISTS totals(name TEXT PRIMARY KEY, sets INTEGER);
      CREATE TRIGGER IF NOT EXISTS accumulate AFTER INSERT ON lift BEGIN
          INSERT INTO totals VALUES(NEW.name,NEW.sets)
          ON CONFLICT(name) DO UPDATE SET sets=sets+NEW.sets;
      END;
      CREATE TRIGGER IF NOT EXISTS subtract AFTER DELETE ON lift BEGIN
          UPDATE totals SET sets=sets-OLD.sets WHERE name=OLD.name;
          DELETE FROM totals WHERE name=OLD.name AND sets=0;
      END;
      """)
  }
  private var statements = [String: OpaquePointer]()
  deinit {
    for statement in statements.values { sqlite3_finalize(statement) }
    sqlite3_close(connection)
  }

  private func execute(_ sql: String) throws {
    guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else { throw failure }
  }

  func transaction(_ body: () throws -> Void) throws {
    try execute("BEGIN IMMEDIATE")
    do {
      try body()
      try execute("COMMIT")
    } catch {
      try? execute("ROLLBACK")
      throw error
    }
  }

  private func query(
    _ sql: String, _ args: [String] = [], row: (OpaquePointer) throws -> Void = { _ in }
  ) throws {
    let statement: OpaquePointer
    if let cached = statements.removeValue(forKey: sql) {
      statement = cached
    } else {
      var prepared: OpaquePointer?
      guard sqlite3_prepare_v2(connection, sql, -1, &prepared, nil) == SQLITE_OK, let prepared
      else { throw failure }
      statement = prepared
    }
    defer {
      sqlite3_reset(statement)
      sqlite3_clear_bindings(statement)
      if statements.count < 24 && statements[sql] == nil {
        statements[sql] = statement
      } else {
        sqlite3_finalize(statement)
      }
    }
    for (i, arg) in args.enumerated() {
      let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
      guard sqlite3_bind_text(statement, Int32(i + 1), arg, -1, transient) == SQLITE_OK else {
        throw failure
      }
    }
    while true {
      switch sqlite3_step(statement) {
      case SQLITE_ROW: try row(statement)
      case SQLITE_DONE: return
      default: throw failure
      }
    }
  }

  private func text(_ row: OpaquePointer, _ column: Int32 = 0) -> String {
    String(cString: sqlite3_column_text(row, column))
  }

  private func payload(_ row: OpaquePointer, _ column: Int32 = 0) -> Data {
    Data(bytes: sqlite3_column_blob(row, column), count: Int(sqlite3_column_bytes(row, column)))
  }

  private func json<T: Encodable>(_ value: T) throws -> String {
    String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
  }

  func save(_ journal: Journal) throws {
    try query("INSERT OR REPLACE INTO state VALUES(1,?)", [try json(journal)])
  }

  func load() throws -> Journal? {
    var journal: Journal?
    try query("SELECT payload FROM state WHERE id=1") {
      journal = try JSONDecoder().decode(Journal.self, from: payload($0))
    }
    return journal
  }

  func insert(_ workout: Workout) throws {
    let id = workout.id.uuidString
    let time = String((workout.ended ?? workout.started).timeIntervalSince1970)
    try query(
      "INSERT INTO session VALUES(?,?,?,?,?,?)",
      [
        id, workout.name, time,
        String(workout.exercises.count), String(workout.completedCount), try json(workout),
      ])
    for lift in workout.exercises where lift.historyName != nil {
      try query("INSERT OR IGNORE INTO liftAlias VALUES(?,?)", [id, lift.name])
    }
    var lifts = [String: (weight: Double, reps: Int, count: Int)]()
    for exercise in workout.exercises {
      var best = lifts[exercise.historyKey] ?? (0, 0, 0)
      for entry in exercise.sets where entry.done {
        best = (max(best.0, entry.weight), max(best.1, entry.reps), best.2 + 1)
      }
      if best.2 > 0 { lifts[exercise.historyKey] = best }
    }
    for (name, best) in lifts {
      try query(
        "INSERT INTO lift VALUES(?,?,?,?,?,?)",
        [id, name, time, String(best.weight), String(best.reps), String(best.count)])
    }
  }

  func forEachWorkout(_ visit: (Workout) throws -> Void) throws {
    let decoder = JSONDecoder()
    try query("SELECT payload FROM session ORDER BY ended, id") { row in
      try Task.checkCancellation()
      try visit(decoder.decode(Workout.self, from: payload(row)))
    }
  }

  func mergePreview(_ url: URL, matches: (Workout, Workout) throws -> Bool) throws -> Int {
    try query("ATTACH DATABASE ? AS preview", [url.path])
    defer { try? execute("DETACH DATABASE preview") }
    var skipped = 0
    try transaction {
      sqlite3_progress_handler(connection, 4000, { _ in Task.isCancelled ? 1 : 0 }, nil)
      defer { sqlite3_progress_handler(connection, 0, nil, nil) }
      do {
        let decoder = JSONDecoder()
        try query(
          """
          SELECT s.payload, p.payload FROM preview.session p
          CROSS JOIN main.session s ON s.id=p.id
          """
        ) { row in
          try Task.checkCancellation()
          let saved = try decoder.decode(Workout.self, from: payload(row))
          let incoming = try decoder.decode(Workout.self, from: payload(row, 1))
          guard try matches(saved, incoming) else {
            throw DatabaseError(errorDescription: "A different workout already uses this ID.")
          }
          skipped += 1
        }
        try execute(
          """
          INSERT INTO main.session SELECT p.* FROM preview.session p
            WHERE NOT EXISTS (SELECT 1 FROM main.session s WHERE s.id=p.id);
          INSERT OR IGNORE INTO main.liftAlias SELECT * FROM preview.liftAlias;
          INSERT INTO main.lift SELECT p.* FROM preview.lift p
            WHERE NOT EXISTS (SELECT 1 FROM main.lift l WHERE l.sessionID=p.sessionID AND l.name=p.name);
          """)
        try Task.checkCancellation()
      } catch {
        try Task.checkCancellation()
        throw error
      }
    }
    return skipped
  }

  func delete(_ id: String) throws {
    try query("DELETE FROM session WHERE id=?", [id])
  }

  func latest() throws -> SessionRow? {
    try sessionRows("ORDER BY ended DESC,id DESC LIMIT 1", []).first
  }

  func page(after cursor: SessionRow? = nil, matching search: String = "") throws -> [SessionRow] {
    var conditions = [String]()
    var args = [String]()
    if let cursor {
      conditions.append("(ended,id) < (?,?)")
      args += [String(cursor.end.timeIntervalSince1970), cursor.id]
    }
    let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
    if !term.isEmpty {
      conditions.append(
        """
        (instr(lower(session.name),lower(?)) > 0 OR EXISTS (
          SELECT 1 FROM lift WHERE sessionID=session.id AND instr(lower(lift.name),lower(?)) > 0
        ) OR EXISTS (
          SELECT 1 FROM liftAlias WHERE sessionID=session.id AND instr(lower(liftAlias.name),lower(?)) > 0
        ))
        """)
      args += [term, term, term]
    }
    let filter = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
    if !term.isEmpty {
      sqlite3_progress_handler(connection, 4000, { _ in Task.isCancelled ? 1 : 0 }, nil)
    }
    defer { if !term.isEmpty { sqlite3_progress_handler(connection, 0, nil, nil) } }
    return try sessionRows("\(filter) ORDER BY ended DESC,id DESC LIMIT 40", args)
  }

  private func sessionRows(_ clause: String, _ args: [String]) throws -> [SessionRow] {
    var rows = [SessionRow]()
    try query("SELECT id,name,ended,exercises,sets FROM session \(clause)", args) { r in
      rows.append(
        SessionRow(
          id: text(r), name: text(r, 1),
          end: Date(timeIntervalSince1970: sqlite3_column_double(r, 2)),
          exercises: Int(sqlite3_column_int(r, 3)), sets: Int(sqlite3_column_int(r, 4))))
    }
    return rows
  }

  func dates(in interval: DateInterval) throws -> [Date] {
    var dates = [Date]()
    try query(
      "SELECT ended FROM session WHERE ended>=? AND ended<?",
      [String(interval.start.timeIntervalSince1970), String(interval.end.timeIntervalSince1970)]
    ) {
      dates.append(Date(timeIntervalSince1970: sqlite3_column_double($0, 0)))
    }
    return dates
  }

  func workout(id: String? = nil, routine: String? = nil, lift: String? = nil) throws -> Workout? {
    let sql: String
    let argument: String
    if let id {
      sql = "SELECT payload FROM session WHERE id=?"
      argument = id
    } else if let routine {
      sql = "SELECT payload FROM session WHERE name=? ORDER BY ended DESC LIMIT 1"
      argument = routine
    } else if let lift {
      sql =
        "SELECT payload FROM session WHERE id=(SELECT sessionID FROM lift WHERE name=? ORDER BY ended DESC LIMIT 1)"
      argument = lift
    } else {
      return nil
    }
    var result: Workout?
    try query(sql, [argument]) {
      result = try JSONDecoder().decode(Workout.self, from: payload($0))
    }
    return result
  }

  func previous(routine: String, lifts: Set<String>) throws -> (Workout?, [String: PreviousSets]) {
    try execute("BEGIN")
    defer { try? execute("ROLLBACK") }
    let last = try workout(routine: routine)
    var grouped = [String: [String]]()
    for lift in lifts {
      try Task.checkCancellation()
      try query("SELECT sessionID FROM lift WHERE name=? ORDER BY ended DESC LIMIT 1", [lift]) {
        grouped[text($0), default: []].append(lift)
      }
    }
    var results = [String: PreviousSets]()
    for (id, keys) in grouped {
      try Task.checkCancellation()
      guard let session = try (id == last?.id.uuidString ? last : workout(id: id)) else { continue }
      for key in keys { results[key] = PreviousSets(session: session, key: key) }
    }
    return (last, results)
  }

  func totals() throws -> [String: Int] {
    var counts = [String: Int]()
    try query("SELECT name,sets FROM totals") {
      counts[text($0)] = Int(sqlite3_column_int64($0, 1))
    }
    return counts
  }

  func series(name: String, since: Date, reps: Bool, buckets: Int = 130) throws -> [LiftPoint] {
    try execute("BEGIN")
    defer { try? execute("ROLLBACK") }
    let args = [name, String(since.timeIntervalSince1970)]
    let filter = "FROM lift WHERE name=? AND ended>=?"
    var start = 0.0
    var end = 0.0
    try query("SELECT ended \(filter) ORDER BY ended LIMIT 1", args) {
      start = sqlite3_column_double($0, 0)
    }
    try query("SELECT ended \(filter) ORDER BY ended DESC LIMIT 1", args) {
      end = sqlite3_column_double($0, 0)
    }
    var result = [LiftPoint]()
    var minimum: LiftPoint?
    var maximum: LiftPoint?
    var last: LiftPoint?
    var bucket = -1
    func append(_ point: LiftPoint) {
      if result.last?.date != point.date { result.append(point) }
    }
    func flush() {
      if let minimum, let maximum {
        if minimum.date < maximum.date {
          append(minimum)
          append(maximum)
        } else {
          append(maximum)
          append(minimum)
        }
      }
    }
    let field = reps ? "reps" : "weight"
    try query("SELECT ended,MAX(\(field)) \(filter) GROUP BY ended ORDER BY ended", args) { r in
      try Task.checkCancellation()
      let time = sqlite3_column_double(r, 0)
      let index = Int((time - start) / max(end - start, 1) * Double(buckets - 1))
      let point = LiftPoint(
        date: Date(timeIntervalSince1970: time), value: sqlite3_column_double(r, 1))
      if bucket != index {
        flush()
        if bucket == -1 { append(point) }
        minimum = point
        maximum = point
        bucket = index
      }
      if point.value < minimum?.value ?? .infinity { minimum = point }
      if point.value > maximum?.value ?? -.infinity { maximum = point }
      last = point
    }
    flush()
    if let last { append(last) }
    return result
  }
}

struct LiftSummary: Codable, Sendable {
  let exercise: String
  let sets: Int
  let sessions: Int
  let bestKg: Double
  let bestReps: Int
}

extension Database {
  func summary(matching search: String = "", offset: Int? = nil) throws -> [LiftSummary] {
    var records = [LiftSummary]()
    var sql = "SELECT name,SUM(sets),COUNT(*),MAX(weight),MAX(reps) FROM lift"
    var args = [String]()
    if !search.isEmpty {
      sql += " WHERE instr(lower(name),lower(?)) > 0"
      args.append(search)
    }
    sql += " GROUP BY name ORDER BY name"
    if let offset {
      sql += " LIMIT 25 OFFSET ?"
      args.append(String(offset))
    }
    try query(sql, args) {
      row in
      records.append(
        LiftSummary(
          exercise: text(row), sets: Int(sqlite3_column_int64(row, 1)),
          sessions: Int(sqlite3_column_int64(row, 2)), bestKg: sqlite3_column_double(row, 3),
          bestReps: Int(sqlite3_column_int64(row, 4))))
    }
    return records
  }
}
