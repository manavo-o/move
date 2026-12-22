import Foundation
import SQLite3
import Synchronization

final class CancellationToken: Sendable {
  private let cancelled = Mutex(false)
  var isCancelled: Bool { cancelled.withLock { $0 } }
  func cancel() { cancelled.withLock { $0 = true } }
}

struct LiftPoint: Identifiable, Sendable, Encodable {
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
  private enum BindValue {
    case text(String)
    case real(Double)
    case int(Int64)
  }

  private var connection: OpaquePointer?
  let url: URL
  var cancellation: CancellationToken?
  private let encoder: JSONEncoder = {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return encoder
  }()
  private let decoder = JSONDecoder()
  private var statements = [String: OpaquePointer]()
  private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

  private var failure: DatabaseError {
    DatabaseError(errorDescription: String(cString: sqlite3_errmsg(connection)))
  }

  private var isOperationCancelled: Bool {
    (cancellation?.isCancelled ?? false) || Task.isCancelled
  }

  func checkCancellation() throws {
    if isOperationCancelled { throw CancellationError() }
  }

  private static let schemaVersion: Int64 = 3

  init(_ url: URL, reader: Bool = false, staging: Bool = false) throws {
    self.url = url
    let flags = reader ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
    guard sqlite3_open_v2(url.path, &connection, flags, nil) == SQLITE_OK else { throw failure }
    sqlite3_busy_timeout(connection, 1500)
    if reader { return }
    if staging {
      try execute(
        """
        PRAGMA journal_mode=OFF;
        PRAGMA synchronous=OFF;
        CREATE TABLE IF NOT EXISTS session(
            id TEXT PRIMARY KEY, name TEXT NOT NULL, ended REAL NOT NULL,
            exercises INTEGER, sets INTEGER, payload TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS lift(
            sessionID TEXT, name TEXT NOT NULL,
            ended REAL, weight REAL, reps INTEGER, sets INTEGER, PRIMARY KEY(sessionID,name)
        );
        CREATE TABLE IF NOT EXISTS liftAlias(
            sessionID TEXT, name TEXT NOT NULL,
            PRIMARY KEY(sessionID,name)
        );
        """)
      return
    }
    try execute("PRAGMA synchronous=NORMAL; PRAGMA foreign_keys=ON;")
    let version = try integer("PRAGMA user_version")
    guard version < Self.schemaVersion else { return }
    try execute("PRAGMA journal_mode=WAL;")
    try transaction {
      try execute(
        """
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
        CREATE INDEX IF NOT EXISTS aliasName ON liftAlias(name,sessionID);
        CREATE TABLE IF NOT EXISTS liftSummary(
            name TEXT PRIMARY KEY, sets INTEGER NOT NULL, sessions INTEGER NOT NULL,
            bestKg REAL NOT NULL, bestReps INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS routineSummary(name TEXT PRIMARY KEY, count INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS aliasSummary(name TEXT PRIMARY KEY, count INTEGER NOT NULL);
        """)
      if version < 2 {
        try execute(
          """
          DELETE FROM liftSummary;
          INSERT INTO liftSummary
            SELECT name, SUM(sets), COUNT(*), MAX(weight), MAX(reps) FROM lift GROUP BY name;
          DELETE FROM routineSummary;
          INSERT INTO routineSummary SELECT name, COUNT(*) FROM session GROUP BY name;
          DELETE FROM aliasSummary;
          INSERT INTO aliasSummary SELECT name, COUNT(*) FROM liftAlias GROUP BY name;
          """)
      }
      try execute(
        """
        DROP TRIGGER IF EXISTS accumulate;
        DROP TRIGGER IF EXISTS subtract;
        DROP TABLE IF EXISTS totals;
        DROP TRIGGER IF EXISTS liftSummaryDelete;
        CREATE TRIGGER IF NOT EXISTS liftSummaryInsert AFTER INSERT ON lift BEGIN
            INSERT INTO liftSummary VALUES(NEW.name,NEW.sets,1,NEW.weight,NEW.reps)
            ON CONFLICT(name) DO UPDATE SET
              sets=sets+NEW.sets,
              sessions=sessions+1,
              bestKg=MAX(bestKg,NEW.weight),
              bestReps=MAX(bestReps,NEW.reps);
        END;
        CREATE TRIGGER liftSummaryDelete AFTER DELETE ON lift BEGIN
            UPDATE liftSummary SET
              sets=sets-OLD.sets,
              sessions=sessions-1
            WHERE name=OLD.name;
            DELETE FROM liftSummary WHERE name=OLD.name AND sessions<=0;
        END;
        CREATE TRIGGER IF NOT EXISTS routineSummaryInsert AFTER INSERT ON session BEGIN
            INSERT INTO routineSummary VALUES(NEW.name,1)
            ON CONFLICT(name) DO UPDATE SET count=count+1;
        END;
        CREATE TRIGGER IF NOT EXISTS routineSummaryDelete AFTER DELETE ON session BEGIN
            UPDATE routineSummary SET count=count-1 WHERE name=OLD.name;
            DELETE FROM routineSummary WHERE name=OLD.name AND count<=0;
        END;
        CREATE TRIGGER IF NOT EXISTS aliasSummaryInsert AFTER INSERT ON liftAlias BEGIN
            INSERT INTO aliasSummary VALUES(NEW.name,1)
            ON CONFLICT(name) DO UPDATE SET count=count+1;
        END;
        CREATE TRIGGER IF NOT EXISTS aliasSummaryDelete AFTER DELETE ON liftAlias BEGIN
            UPDATE aliasSummary SET count=count-1 WHERE name=OLD.name;
            DELETE FROM aliasSummary WHERE name=OLD.name AND count<=0;
        END;
        PRAGMA user_version = 3;
        """)
    }
  }

  func finishStaging() throws {
    try execute("CREATE INDEX IF NOT EXISTS chronology ON session(ended DESC,id DESC);")
  }

  deinit {
    for statement in statements.values { sqlite3_finalize(statement) }
    sqlite3_close(connection)
  }

  private func execute(_ sql: String) throws {
    guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
      if isOperationCancelled { throw CancellationError() }
      throw failure
    }
  }

  private func integer(_ sql: String) throws -> Int64 {
    var value: Int64 = 0
    try query(sql) { value = sqlite3_column_int64($0, 0) }
    return value
  }

  private func withReadSnapshot<T>(_ body: () throws -> T) throws -> T {
    guard sqlite3_get_autocommit(connection) != 0 else { return try body() }
    try execute("BEGIN")
    defer { try? execute("ROLLBACK") }
    return try body()
  }

  private func withCancellationHandler<T>(_ body: () throws -> T) throws -> T {
    sqlite3_progress_handler(
      connection,
      4000,
      { context in
        guard let context else { return 0 }
        let database = Unmanaged<Database>.fromOpaque(context).takeUnretainedValue()
        return database.isOperationCancelled ? 1 : 0
      },
      Unmanaged.passUnretained(self).toOpaque())
    defer { sqlite3_progress_handler(connection, 0, nil, nil) }
    return try body()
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

  private func prepare(_ sql: String, cache: Bool = true) throws -> OpaquePointer {
    if cache, let cached = statements.removeValue(forKey: sql) { return cached }
    var prepared: OpaquePointer?
    guard sqlite3_prepare_v2(connection, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else {
      throw failure
    }
    return prepared
  }

  private func release(_ statement: OpaquePointer, for sql: String, cache: Bool = true) {
    if cache && statements.count < 24 && statements[sql] == nil {
      sqlite3_reset(statement)
      sqlite3_clear_bindings(statement)
      statements[sql] = statement
    } else {
      sqlite3_finalize(statement)
    }
  }

  private func bind(_ value: BindValue, at index: Int32, on statement: OpaquePointer) throws {
    let status: Int32
    switch value {
    case .text(let string):
      status = sqlite3_bind_text(statement, index, string, -1, transient)
    case .real(let number):
      status = sqlite3_bind_double(statement, index, number)
    case .int(let integer):
      status = sqlite3_bind_int64(statement, index, integer)
    }
    guard status == SQLITE_OK else { throw failure }
  }

  private func stepRows(_ statement: OpaquePointer, row: (OpaquePointer) throws -> Void) throws {
    while true {
      switch sqlite3_step(statement) {
      case SQLITE_ROW:
        try row(statement)
      case SQLITE_DONE:
        return
      case SQLITE_INTERRUPT:
        throw CancellationError()
      default:
        if isOperationCancelled { throw CancellationError() }
        throw failure
      }
    }
  }

  private func query(
    _ sql: String, _ args: [BindValue] = [], cache: Bool = true,
    row: (OpaquePointer) throws -> Void = { _ in }
  ) throws {
    let statement = try prepare(sql, cache: cache)
    defer { release(statement, for: sql, cache: cache) }
    for (i, arg) in args.enumerated() {
      try bind(arg, at: Int32(i + 1), on: statement)
    }
    try stepRows(statement, row: row)
  }

  private func executeUTF8(
    _ sql: String, prefix: [BindValue] = [], utf8: Data
  ) throws {
    let statement = try prepare(sql)
    defer { release(statement, for: sql) }
    for (i, arg) in prefix.enumerated() {
      try bind(arg, at: Int32(i + 1), on: statement)
    }
    let column = Int32(prefix.count + 1)
    try utf8.withUnsafeBytes { raw in
      let status: Int32
      if let base = raw.baseAddress {
        status = sqlite3_bind_text(
          statement, column, base.assumingMemoryBound(to: CChar.self), Int32(raw.count), nil)
      } else {
        status = sqlite3_bind_text(statement, column, "", 0, nil)
      }
      guard status == SQLITE_OK else { throw failure }
      try stepRows(statement) { _ in }
    }
  }

  private func text(_ row: OpaquePointer, _ column: Int32 = 0) -> String {
    guard let pointer = sqlite3_column_text(row, column) else { return "" }
    return String(cString: pointer)
  }

  private func decodePayload<T: Decodable>(
    _ type: T.Type, _ row: OpaquePointer, _ column: Int32 = 0
  ) throws -> T {
    let count = Int(sqlite3_column_bytes(row, column))
    guard count > 0, let bytes = sqlite3_column_blob(row, column) else {
      return try decoder.decode(type, from: Data())
    }
    let view = Data(
      bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes), count: count, deallocator: .none)
    return try decoder.decode(type, from: view)
  }

  private func rowMatchesRawBytes(_ row: OpaquePointer, _ first: Int32, _ second: Int32) -> Bool {
    let leftCount = sqlite3_column_bytes(row, first)
    let rightCount = sqlite3_column_bytes(row, second)
    guard leftCount == rightCount else { return false }
    if leftCount == 0 { return true }
    guard let left = sqlite3_column_blob(row, first),
      let right = sqlite3_column_blob(row, second)
    else { return false }
    return memcmp(left, right, Int(leftCount)) == 0
  }

  private static let nullJSON = Data("null".utf8)

  func saveBase(_ journal: Journal) throws {
    var base = journal
    base.active = nil
    let data = try encoder.encode(base)
    try executeUTF8("INSERT OR REPLACE INTO state VALUES(1,?)", utf8: data)
  }

  func saveActive(_ active: Workout?) throws {
    let data = try active.map { try encoder.encode($0) } ?? Self.nullJSON
    try executeUTF8("INSERT OR REPLACE INTO state VALUES(2,?)", utf8: data)
  }

  func save(_ journal: Journal) throws {
    if sqlite3_get_autocommit(connection) != 0 {
      try transaction {
        try saveBase(journal)
        try saveActive(journal.active)
      }
    } else {
      try saveBase(journal)
      try saveActive(journal.active)
    }
  }

  func load() throws -> Journal? {
    try loadState().journal
  }

  func loadState() throws -> (journal: Journal?, needsActiveSplitMigration: Bool) {
    var journal: Journal?
    var hasBase = false
    var hasActiveRow = false
    var activeOverride: Workout?
    try query("SELECT id, payload FROM state WHERE id IN (1, 2) ORDER BY id") { row in
      let id = sqlite3_column_int64(row, 0)
      if id == 1 {
        hasBase = true
        journal = try decodePayload(Journal.self, row, 1)
      } else if id == 2 {
        hasActiveRow = true
        activeOverride = try decodePayload(Workout?.self, row, 1)
      }
    }
    let needsMigration = hasBase && !hasActiveRow
    if var loaded = journal {
      if hasActiveRow { loaded.active = activeOverride }
      return (loaded, needsMigration)
    }
    if hasActiveRow {
      var loaded = Journal()
      loaded.active = activeOverride
      return (loaded, needsMigration)
    }
    return (nil, needsMigration)
  }

  func needsActiveSplitMigration() throws -> Bool {
    var hasBase = false
    var hasActive = false
    try query("SELECT id FROM state WHERE id IN (1, 2)") { row in
      let id = sqlite3_column_int64(row, 0)
      if id == 1 { hasBase = true }
      if id == 2 { hasActive = true }
    }
    return hasBase && !hasActive
  }

  func insert(_ workout: Workout) throws {
    let id = workout.id.uuidString
    let time = (workout.ended ?? workout.started).timeIntervalSince1970
    let data = try encoder.encode(workout)
    try executeUTF8(
      "INSERT INTO session VALUES(?,?,?,?,?,?)",
      prefix: [
        .text(id), .text(workout.name), .real(time),
        .int(Int64(workout.exercises.count)), .int(Int64(workout.completedCount)),
      ],
      utf8: data)
    for lift in workout.exercises where lift.historyName != nil {
      try query("INSERT OR IGNORE INTO liftAlias VALUES(?,?)", [.text(id), .text(lift.name)])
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
        [
          .text(id), .text(name), .real(time),
          .real(best.weight), .int(Int64(best.reps)), .int(Int64(best.count)),
        ])
    }
  }

  func forEachWorkout(_ visit: (Workout) throws -> Void) throws {
    let previousMmap = try integer("PRAGMA mmap_size")
    if previousMmap < 67_108_864 {
      try execute("PRAGMA mmap_size=67108864;")
    }
    defer {
      if previousMmap < 67_108_864 {
        try? execute("PRAGMA mmap_size=\(previousMmap);")
      }
    }
    try withCancellationHandler {
      try query("SELECT payload FROM session ORDER BY ended, id") { row in
        try checkCancellation()
        try visit(decodePayload(Workout.self, row))
      }
    }
  }

  func mergePreview(_ url: URL, matches: (Workout, Workout) throws -> Bool) throws -> Int {
    try query("ATTACH DATABASE ? AS preview", [.text(url.path)])
    defer { try? execute("DETACH DATABASE preview") }
    var skipped = 0
    try transaction {
      try withCancellationHandler {
        do {
          try query(
            """
            SELECT s.payload, p.payload FROM preview.session p
            CROSS JOIN main.session s ON s.id=p.id
            """
          ) { row in
            try checkCancellation()
            if rowMatchesRawBytes(row, 0, 1) {
              skipped += 1
              return
            }
            let saved = try decodePayload(Workout.self, row, 0)
            let incoming = try decodePayload(Workout.self, row, 1)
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
          try checkCancellation()
        } catch {
          try checkCancellation()
          throw error
        }
      }
    }
    return skipped
  }

  func delete(_ id: String) throws {
    try delete([id])
  }

  func delete(_ ids: [String]) throws {
    guard !ids.isEmpty else { return }
    let unique = Array(Set(ids))
    let runDelete: () throws -> Void = {
      var affectedLifts = Set<String>()
      let chunkSize = 500
      var index = 0
      while index < unique.count {
        let end = min(index + chunkSize, unique.count)
        let chunk = Array(unique[index..<end])
        let marks = Self.placeholders(chunk.count)
        let args = chunk.map(BindValue.text)
        try self.query(
          """
          SELECT DISTINCT l.name FROM lift l
          JOIN liftSummary s ON s.name = l.name
          WHERE l.sessionID IN (\(marks))
            AND ((s.bestKg != 0 AND l.weight >= s.bestKg) OR (s.bestReps != 0 AND l.reps >= s.bestReps))
          """,
          args, cache: false
        ) { row in
          affectedLifts.insert(self.text(row))
        }
        try self.query("DELETE FROM session WHERE id IN (\(marks))", args, cache: false)
        index = end
      }
      guard !affectedLifts.isEmpty else { return }
      let names = Array(affectedLifts)
      var nameIndex = 0
      while nameIndex < names.count {
        let end = min(nameIndex + chunkSize, names.count)
        let chunk = Array(names[nameIndex..<end])
        let marks = Self.placeholders(chunk.count)
        var updates = [(name: String, bestKg: Double, bestReps: Int64)]()
        try self.query(
          "SELECT name, COALESCE(MAX(weight), 0), COALESCE(MAX(reps), 0) FROM lift WHERE name IN (\(marks)) GROUP BY name",
          chunk.map(BindValue.text), cache: false
        ) { row in
          updates.append((
            self.text(row, 0),
            sqlite3_column_double(row, 1),
            sqlite3_column_int64(row, 2)
          ))
        }
        for update in updates {
          try self.query(
            "UPDATE liftSummary SET bestKg=?, bestReps=? WHERE name=?",
            [.real(update.bestKg), .int(update.bestReps), .text(update.name)])
        }
        nameIndex = end
      }
    }
    if sqlite3_get_autocommit(connection) != 0 {
      try transaction(runDelete)
    } else {
      try runDelete()
    }
  }

  func latest() throws -> SessionRow? {
    try sessionRows("ORDER BY ended DESC,id DESC LIMIT 1", []).first
  }

  func ended(of id: String) throws -> Date? {
    var result: Date?
    try query("SELECT ended FROM session WHERE id=?", [.text(id)]) { row in
      result = Date(timeIntervalSince1970: sqlite3_column_double(row, 0))
    }
    return result
  }

  func page(afterID: String, matching search: String = "") throws -> [SessionRow]? {
    try withReadSnapshot {
      guard let end = try ended(of: afterID) else { return nil }
      let cursor = SessionRow(id: afterID, name: "", end: end, exercises: 0, sets: 0)
      return try page(after: cursor, matching: search)
    }
  }

  private static func placeholders(_ count: Int) -> String {
    Array(repeating: "?", count: count).joined(separator: ",")
  }

  private func matchingNames(in table: String, term: String) throws -> ([String], Int64) {
    var names = [String]()
    var total: Int64 = 0
    let countColumn = table == "liftSummary" ? "sessions" : "count"
    try query(
      "SELECT name,\(countColumn) FROM \(table) WHERE instr(lower(name),lower(?)) > 0",
      [.text(term)]
    ) { row in
      names.append(text(row))
      total += sqlite3_column_int64(row, 1)
    }
    return (names, total)
  }

  func page(after cursor: SessionRow? = nil, matching search: String = "") throws -> [SessionRow] {
    var conditions = [String]()
    var args = [BindValue]()
    if let cursor {
      conditions.append("(ended,id) < (?,?)")
      args += [.real(cursor.end.timeIntervalSince1970), .text(cursor.id)]
    }
    let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
    if term.isEmpty {
      let filter = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
      return try sessionRows("\(filter) ORDER BY ended DESC,id DESC LIMIT 40", args)
    }
    return try withReadSnapshot {
      try withCancellationHandler {
        let (routines, routineTotal) = try matchingNames(in: "routineSummary", term: term)
        let (lifts, liftTotal) = try matchingNames(in: "liftSummary", term: term)
        let (aliases, aliasTotal) = try matchingNames(in: "aliasSummary", term: term)
        if routines.isEmpty && lifts.isEmpty && aliases.isEmpty {
          return []
        }
        let matchCount = routines.count + lifts.count + aliases.count
        if matchCount > 400 {
          conditions.append(
            """
            (instr(lower(session.name),lower(?)) > 0 OR EXISTS (
              SELECT 1 FROM lift WHERE sessionID=session.id AND instr(lower(lift.name),lower(?)) > 0
            ) OR EXISTS (
              SELECT 1 FROM liftAlias WHERE sessionID=session.id AND instr(lower(liftAlias.name),lower(?)) > 0
            ))
            """)
          args += [.text(term), .text(term), .text(term)]
          let filter = "WHERE " + conditions.joined(separator: " AND ")
          return try sessionRows("\(filter) ORDER BY ended DESC,id DESC LIMIT 40", args)
        }
        let estimate = routineTotal + liftTotal + aliasTotal
        if estimate <= 200 {
          var unionParts = [String]()
          var unionArgs = [BindValue]()
          if !routines.isEmpty {
            unionParts.append("SELECT id AS sessionID FROM session WHERE name IN (\(Self.placeholders(routines.count)))")
            unionArgs += routines.map(BindValue.text)
          }
          if !lifts.isEmpty {
            unionParts.append("SELECT sessionID FROM lift WHERE name IN (\(Self.placeholders(lifts.count)))")
            unionArgs += lifts.map(BindValue.text)
          }
          if !aliases.isEmpty {
            unionParts.append("SELECT sessionID FROM liftAlias WHERE name IN (\(Self.placeholders(aliases.count)))")
            unionArgs += aliases.map(BindValue.text)
          }
          conditions.append("session.id IN (\(unionParts.joined(separator: " UNION ")))")
          args += unionArgs
          let filter = "WHERE " + conditions.joined(separator: " AND ")
          return try sessionRows(
            "\(filter) ORDER BY ended DESC,id DESC LIMIT 40", args, cache: false)
        }
        var clauses = [String]()
        var searchArgs = [BindValue]()
        if !routines.isEmpty {
          clauses.append("session.name IN (\(Self.placeholders(routines.count)))")
          searchArgs += routines.map(BindValue.text)
        }
        if !lifts.isEmpty {
          clauses.append(
            "EXISTS (SELECT 1 FROM lift WHERE sessionID=session.id AND name IN (\(Self.placeholders(lifts.count))))")
          searchArgs += lifts.map(BindValue.text)
        }
        if !aliases.isEmpty {
          clauses.append(
            "EXISTS (SELECT 1 FROM liftAlias WHERE sessionID=session.id AND name IN (\(Self.placeholders(aliases.count))))")
          searchArgs += aliases.map(BindValue.text)
        }
        conditions.append("(" + clauses.joined(separator: " OR ") + ")")
        args += searchArgs
        let filter = "WHERE " + conditions.joined(separator: " AND ")
        return try sessionRows("\(filter) ORDER BY ended DESC,id DESC LIMIT 40", args, cache: false)
      }
    }
  }

  private func sessionRows(
    _ clause: String, _ args: [BindValue], cache: Bool = true
  ) throws -> [SessionRow] {
    var rows = [SessionRow]()
    try query("SELECT id,name,ended,exercises,sets FROM session \(clause)", args, cache: cache) { r in
      rows.append(
        SessionRow(
          id: text(r), name: text(r, 1),
          end: Date(timeIntervalSince1970: sqlite3_column_double(r, 2)),
          exercises: Int(sqlite3_column_int(r, 3)), sets: Int(sqlite3_column_int(r, 4))))
    }
    return rows
  }

  func sessions(in interval: DateInterval) throws -> [SessionRow] {
    try sessionRows(
      "WHERE ended>=? AND ended<?",
      [.real(interval.start.timeIntervalSince1970), .real(interval.end.timeIntervalSince1970)])
  }

  func sessionBounds(ids: [UUID]) throws -> [UUID: (started: Date, ended: Date)] {
    guard !ids.isEmpty else { return [:] }
    var byString = [String: UUID](minimumCapacity: ids.count)
    for id in ids {
      byString[id.uuidString] = id
    }
    let keys = Array(byString.keys)
    return try withReadSnapshot {
      var bounds = [UUID: (started: Date, ended: Date)]()
      bounds.reserveCapacity(keys.count)
      var fallback = [String]()
      let chunkSize = 500
      var index = 0
      while index < keys.count {
        try checkCancellation()
        let end = min(index + chunkSize, keys.count)
        let chunk = Array(keys[index..<end])
        let marks = Self.placeholders(chunk.count)
        try query(
          """
          SELECT id,
            json_extract(payload, '$.started'),
            json_extract(payload, '$.ended'),
            CASE WHEN json_type(payload, '$.started') IN ('real','integer') THEN 1 ELSE 0 END,
            CASE WHEN json_type(payload, '$.ended') IN ('real','integer') THEN 1
                 WHEN json_type(payload, '$.ended') IS NULL THEN -1
                 ELSE 0 END
          FROM session WHERE id IN (\(marks))
          """,
          chunk.map(BindValue.text), cache: false
        ) { row in
          let idString = text(row, 0)
          guard let id = byString[idString] else { return }
          let startedKind = sqlite3_column_int64(row, 3)
          let endedKind = sqlite3_column_int64(row, 4)
          if endedKind == -1 { return }
          if startedKind == 1 && endedKind == 1 {
            bounds[id] = (
              started: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 1)),
              ended: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, 2))
            )
          } else {
            fallback.append(idString)
          }
        }
        index = end
      }
      if !fallback.isEmpty {
        var fallbackIndex = 0
        while fallbackIndex < fallback.count {
          try checkCancellation()
          let end = min(fallbackIndex + chunkSize, fallback.count)
          let chunk = Array(fallback[fallbackIndex..<end])
          let marks = Self.placeholders(chunk.count)
          try query(
            "SELECT id, payload FROM session WHERE id IN (\(marks))",
            chunk.map(BindValue.text), cache: false
          ) { row in
            guard let id = byString[text(row, 0)] else { return }
            let workout = try decodePayload(Workout.self, row, 1)
            if let end = workout.ended {
              bounds[id] = (started: workout.started, ended: end)
            }
          }
          fallbackIndex = end
        }
      }
      return bounds
    }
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
    try query(sql, [.text(argument)]) {
      result = try decodePayload(Workout.self, $0)
    }
    return result
  }

  func previous(routine: String, lifts: Set<String>) throws -> (Workout?, [String: PreviousSets]) {
    try withReadSnapshot {
      let last = routine.isEmpty ? nil : try workout(routine: routine)
      var grouped = [String: [String]]()
      for lift in lifts {
        try checkCancellation()
        try query(
          "SELECT sessionID FROM lift WHERE name=? ORDER BY ended DESC LIMIT 1", [.text(lift)]
        ) {
          grouped[text($0), default: []].append(lift)
        }
      }
      var results = [String: PreviousSets]()
      for (id, keys) in grouped {
        try checkCancellation()
        guard let session = try (id == last?.id.uuidString ? last : workout(id: id)) else {
          continue
        }
        for key in keys { results[key] = PreviousSets(session: session, key: key) }
      }
      return (last, results)
    }
  }

  func lastRoutine(at gym: String?) throws -> String? {
    guard let gym else { return try latest()?.name }
    var result: String?
    try query(
      """
      SELECT session.name FROM session
      WHERE json_extract(session.payload,'$.gym')=?
        OR (json_extract(session.payload,'$.gym') IS NULL AND EXISTS (
          SELECT 1 FROM lift WHERE lift.sessionID=session.id
            AND substr(lift.name,instr(lift.name,char(31))+1)=? AND instr(lift.name,char(31))>0
        ))
      ORDER BY session.ended DESC LIMIT 1
      """, [.text(gym), .text(gym)]
    ) { result = text($0) }
    return result
  }

  func suggestsIncrease(for key: String, gym: String?) throws -> Bool {
    var sessions = [[Entry]]()
    try query(
      """
      SELECT session.payload FROM lift JOIN session ON session.id=lift.sessionID
      WHERE lift.name=? AND (
        CASE WHEN instr(lift.name,char(31)) > 0 THEN substr(lift.name,instr(lift.name,char(31))+1)
        ELSE coalesce(json_extract(session.payload,'$.gym'),'') END
      )=?
      ORDER BY lift.ended DESC LIMIT 2
      """, [.text(key), .text(gym ?? "")]
    ) { row in
      let workout = try decodePayload(Workout.self, row, 0)
      sessions.append(PreviousSets(session: workout, key: key).sets)
    }
    guard sessions.count == 2, let weight = sessions.first?.first?.weight, weight > 0 else {
      return false
    }
    return sessions.allSatisfy { sets in
      sets.count == 2 && sets.allSatisfy { $0.weight == weight && $0.reps >= 12 }
    }
  }

  func totals() throws -> [String: Int] {
    var counts = [String: Int]()
    try query("SELECT name,sets FROM \(Self.movementSummary)") {
      counts[text($0)] = Int(sqlite3_column_int64($0, 1))
    }
    return counts
  }

  private struct SeriesBucketer {
    var result = [LiftPoint]()
    private var minimum: LiftPoint?
    private var maximum: LiftPoint?
    private var last: LiftPoint?
    private var bucket = -1

    mutating func append(_ point: LiftPoint) {
      if result.last?.date != point.date { result.append(point) }
    }

    mutating func flush() {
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

    mutating func add(date: Date, value: Double, bucket index: Int) {
      let point = LiftPoint(date: date, value: value)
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

    mutating func finish() -> [LiftPoint] {
      flush()
      if let last { append(last) }
      return result
    }
  }

  private func seriesRange(args: [BindValue], filter: String) throws -> (start: Double, end: Double)? {
    var start: Double?
    try query("SELECT ended \(filter) ORDER BY ended LIMIT 1", args) {
      start = sqlite3_column_double($0, 0)
    }
    guard let start else { return nil }
    var end = start
    try query("SELECT ended \(filter) ORDER BY ended DESC LIMIT 1", args) {
      end = sqlite3_column_double($0, 0)
    }
    return (start, end)
  }

  private static let movement =
    "CASE WHEN instr(name,char(31)) > 0 THEN substr(name,1,instr(name,char(31))-1) ELSE name END"
  private static let movementSummary =
    "(SELECT \(movement) AS name,sum(sets) AS sets,sum(sessions) AS sessions,max(bestKg) AS bestKg,max(bestReps) AS bestReps FROM liftSummary GROUP BY 1)"

  private func seriesFilter(name: String, since: Date, gym: String?, combineGyms: Bool)
    -> ([BindValue], String)
  {
    var args: [BindValue] = [.text(name), .real(since.timeIntervalSince1970)]
    var filter = "FROM lift WHERE \(combineGyms ? Self.movement : "name")=? AND ended>=?"
    if let gym {
      filter += """
       AND (CASE WHEN instr(name,char(31)) > 0 THEN substr(name,instr(name,char(31))+1)
       ELSE (SELECT json_extract(payload,'$.gym') FROM session WHERE id=lift.sessionID) END)=?
      """
      args.append(.text(gym))
    }
    return (args, filter)
  }

  private func seriesPoints(
    name: String, since: Date, reps: Bool, buckets: Int, gym: String? = nil, combineGyms: Bool = false
  ) throws -> [LiftPoint] {
    let (args, filter) = seriesFilter(name: name, since: since, gym: gym, combineGyms: combineGyms)
    guard let (start, end) = try seriesRange(args: args, filter: filter) else { return [] }
    let span = max(end - start, 1)
    let scale = Double(buckets - 1)
    var bucketer = SeriesBucketer()
    let field = reps ? "reps" : "weight"
    try query("SELECT ended,MAX(\(field)) \(filter) GROUP BY ended ORDER BY ended", args) { r in
      try checkCancellation()
      let time = sqlite3_column_double(r, 0)
      let index = Int((time - start) / span * scale)
      bucketer.add(
        date: Date(timeIntervalSince1970: time),
        value: sqlite3_column_double(r, 1),
        bucket: index)
    }
    return bucketer.finish()
  }

  func series(name: String, since: Date, reps: Bool, buckets: Int = 130) throws -> [LiftPoint] {
    try withReadSnapshot {
      try withCancellationHandler {
        try seriesPoints(name: name, since: since, reps: reps, buckets: buckets, combineGyms: true)
      }
    }
  }

  func seriesWithFallback(
    name: String, since: Date, preferReps: Bool?, buckets: Int = 130,
    gym: String? = nil, combineGyms: Bool = false
  ) throws -> (points: [LiftPoint], isReps: Bool) {
    try withReadSnapshot {
      try withCancellationHandler {
        if let preferReps {
          let points = try seriesPoints(
            name: name, since: since, reps: preferReps, buckets: buckets, gym: gym, combineGyms: combineGyms)
          return (points, preferReps)
        }
        let (args, filter) = seriesFilter(name: name, since: since, gym: gym, combineGyms: combineGyms)
        guard let (start, end) = try seriesRange(args: args, filter: filter) else {
          return ([], false)
        }
        let span = max(end - start, 1)
        let scale = Double(buckets - 1)
        var weights = SeriesBucketer()
        var reps = SeriesBucketer()
        var hasWeight = false
        try query(
          "SELECT ended,MAX(weight),MAX(reps) \(filter) GROUP BY ended ORDER BY ended", args
        ) { row in
          try checkCancellation()
          let time = sqlite3_column_double(row, 0)
          let index = Int((time - start) / span * scale)
          let date = Date(timeIntervalSince1970: time)
          let weight = sqlite3_column_double(row, 1)
          if weight != 0 { hasWeight = true }
          weights.add(date: date, value: weight, bucket: index)
          reps.add(date: date, value: sqlite3_column_double(row, 2), bucket: index)
        }
        if hasWeight {
          return (weights.finish(), false)
        }
        let weightPoints = weights.finish()
        if weightPoints.isEmpty {
          return ([], false)
        }
        return (reps.finish(), true)
      }
    }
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
    var sql = "SELECT name,sets,sessions,bestKg,bestReps FROM \(Self.movementSummary)"
    var args = [BindValue]()
    if !search.isEmpty {
      sql += " WHERE instr(lower(name),lower(?)) > 0"
      args.append(.text(search))
    }
    sql += " ORDER BY name"
    if let offset {
      sql += " LIMIT 25 OFFSET ?"
      args.append(.int(Int64(offset)))
    }
    try query(sql, args) { row in
      records.append(
        LiftSummary(
          exercise: text(row), sets: Int(sqlite3_column_int64(row, 1)),
          sessions: Int(sqlite3_column_int64(row, 2)), bestKg: sqlite3_column_double(row, 3),
          bestReps: Int(sqlite3_column_int64(row, 4))))
    }
    return records
  }

  func summary(
    matching search: String = "", after: String?, limit: Int? = 25
  ) throws -> [LiftSummary] {
    var records = [LiftSummary]()
    var conditions = [String]()
    var args = [BindValue]()
    if let after {
      conditions.append("name > ?")
      args.append(.text(after))
    }
    if !search.isEmpty {
      conditions.append("instr(lower(name),lower(?)) > 0")
      args.append(.text(search))
    }
    var sql = "SELECT name,sets,sessions,bestKg,bestReps FROM \(Self.movementSummary)"
    if !conditions.isEmpty { sql += " WHERE " + conditions.joined(separator: " AND ") }
    sql += " ORDER BY name"
    if let limit {
      sql += " LIMIT ?"
      args.append(.int(Int64(limit)))
    }
    try query(sql, args) { row in
      records.append(
        LiftSummary(
          exercise: text(row), sets: Int(sqlite3_column_int64(row, 1)),
          sessions: Int(sqlite3_column_int64(row, 2)), bestKg: sqlite3_column_double(row, 3),
          bestReps: Int(sqlite3_column_int64(row, 4))))
    }
    return records
  }
}
