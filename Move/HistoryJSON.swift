import Foundation

struct HistoryJSON {
  private(set) var line = 1
  private var array = false
  private var started = false
  private var finished = false
  private var needsComma = false
  private var afterComma = false
  private var depth = 0
  private var quoted = false
  private var escaped = false
  private var data = Data()
  private var objectCount = 0
  private var table: WorkoutCSV?
  private var schema: Schema?
  private var native: Bool?
  private let decoder: JSONDecoder = {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }()

  private enum Role {
    case date
    case endTime
    case duration
    case workout
    case exercise
    case weight
    case reps
    case seconds
    case unit
    case sets
    case ignored
  }

  private struct Column {
    let utf8: [UInt8]
    let index: Int
    let role: Role
  }

  private struct Schema {
    let roles: [String: (index: Int, role: Role)]
    var expectedOrder: [Column]
    var orderLocked: Bool
    let count: Int
    let hasReps: Bool
    let hasSeconds: Bool
    let hasSets: Bool
  }

  private struct FlatCache {
    var dateBytes = [UInt8]()
    var dateText = ""
    var endTimeBytes = [UInt8]()
    var endTimeText = ""
    var durationBytes = [UInt8]()
    var durationText = ""
    var workoutBytes = [UInt8]()
    var workoutText = ""
    var exerciseBytes = [UInt8]()
    var exerciseText = ""
    var unitBytes = [UInt8]()
    var unitText = ""
  }

  private var flatCache = FlatCache()

  private struct FlatRow {
    var date = ""
    var endTime = ""
    var duration = ""
    var workout = ""
    var exercise = ""
    var weight = 0.0
    var hasWeight = false
    var reps = 0.0
    var hasReps = false
    var seconds = 0.0
    var hasSeconds = false
    var unit = ""
    var sets = 1
    var hasSets = false
  }

  mutating func read(_ chunk: Data, pounds: Bool, save: (HistoryRecord) throws -> Void) throws {
    try Task.checkCancellation()
    try chunk.withUnsafeBytes { raw in
      guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
      let count = raw.count
      var start = 0
      var index = 0
      while index < count {
        let byte = base[index]
        if byte == 10 { line += 1 }
        if depth == 0 {
          if byte == 9 || byte == 10 || byte == 13 || byte == 32 {
            index += 1
            continue
          }
          guard !finished else { throw invalid }
          if !started {
            started = true
            if byte == 91 {
              array = true
              index += 1
              continue
            }
          }
          if array && byte == 93 && !afterComma {
            finished = true
            index += 1
            continue
          }
          if array && needsComma {
            guard byte == 44 else { throw invalid }
            needsComma = false
            afterComma = true
            index += 1
            continue
          }
          guard byte == 123 else { throw invalid }
          start = index
          afterComma = false
          depth = 1
          index += 1
          continue
        }
        if escaped {
          escaped = false
          index += 1
          continue
        }
        if quoted {
          if byte == 92 {
            escaped = true
          } else if byte == 34 {
            quoted = false
          }
          index += 1
          continue
        }
        if byte == 34 {
          quoted = true
          index += 1
          continue
        }
        if byte == 123 {
          depth += 1
          index += 1
          continue
        }
        if byte == 125 {
          depth -= 1
          if depth == 0 {
            objectCount += 1
            if objectCount & 255 == 0 { try Task.checkCancellation() }
            let slice = UnsafeBufferPointer(start: base + start, count: index - start + 1)
            if data.isEmpty {
              try consumeObject(slice, pounds: pounds, save: save)
            } else {
              try append(slice)
              try data.withUnsafeBytes { combined in
                try consumeObject(combined.bindMemory(to: UInt8.self), pounds: pounds, save: save)
              }
              data.removeAll(keepingCapacity: true)
            }
            needsComma = true
          }
        }
        index += 1
      }
      if depth > 0 {
        let slice = UnsafeBufferPointer(start: base + start, count: count - start)
        try append(slice)
      }
    }
  }

  private mutating func consumeObject(
    _ bytes: UnsafeBufferPointer<UInt8>, pounds: Bool, save: (HistoryRecord) throws -> Void
  ) throws {
    if native != false {
      if let record = parseNativeRecord(bytes) {
        native = true
        try save(record)
        return
      }
      let wrapped = Data(
        bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes.baseAddress!), count: bytes.count,
        deallocator: .none)
      if let record = try? decoder.decode(HistoryRecord.self, from: wrapped) {
        native = true
        try save(record)
        return
      }
      guard native != true else { throw invalid }
    }
    if schema == nil {
      let wrapped = Data(
        bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes.baseAddress!), count: bytes.count,
        deallocator: .none)
      guard let object = try JSONSerialization.jsonObject(with: wrapped) as? [String: Any],
        object["exercises"] == nil
      else { throw invalid }
      native = false
      let names = object.keys.sorted()
      let csv = try WorkoutCSV(labels: names, delimiter: "\t", defaultPounds: pounds)
      var roleMap = [String: (index: Int, role: Role)]()
      roleMap.reserveCapacity(names.count)
      var columns = [Column]()
      columns.reserveCapacity(names.count)
      for (idx, name) in names.enumerated() {
        let normalized = name.lowercased().filter { $0.isLetter || $0.isNumber }
        let role = Self.role(for: normalized)
        roleMap[name] = (idx, role)
        columns.append(Column(utf8: Array(name.utf8), index: idx, role: role))
      }
      table = csv
      schema = Schema(
        roles: roleMap,
        expectedOrder: columns,
        orderLocked: false,
        count: names.count,
        hasReps: csv.columns["reps"] != nil,
        hasSeconds: csv.columns["seconds"] != nil,
        hasSets: csv.columns["sets"] != nil)
    }
    guard var activeSchema = schema, let table else { throw invalid }
    let row = try parseFlatRow(bytes, schema: &activeSchema)
    if !activeSchema.orderLocked {
      activeSchema.orderLocked = true
      schema = activeSchema
    }
    let repsAmount: Double
    if row.hasReps && row.reps != 0 {
      repsAmount = row.reps
    } else if activeSchema.hasSeconds && row.hasSeconds {
      repsAmount = row.seconds
    } else if row.hasReps {
      repsAmount = row.reps
    } else {
      throw invalidRow
    }
    guard (1...9999).contains(repsAmount), repsAmount.rounded() == repsAmount else {
      throw invalidRow
    }
    let copies = activeSchema.hasSets ? row.sets : 1
    if let record = try table.appendParsed(
      date: row.date,
      workout: row.workout,
      endTime: row.endTime,
      duration: row.duration,
      exercise: row.exercise,
      weight: row.hasWeight ? row.weight : 0,
      reps: Int(repsAmount),
      unit: row.unit,
      copies: copies)
    {
      try save(record)
    }
  }

  private static func role(for normalized: String) -> Role {
    switch normalized {
    case "date", "starttime", "start", "started", "datetime", "timestamp", "workoutdate", "day":
      return .date
    case "endtime", "end", "ended":
      return .endTime
    case "duration":
      return .duration
    case "workoutname", "title", "workout", "session", "routine", "sessionname":
      return .workout
    case "exercisename", "exercise", "exercisetitle", "movement", "lift":
      return .exercise
    case "weightkg", "weightlbs", "weightlb", "weight", "kg", "lbs", "lb", "load", "loadkg",
      "loadlbs":
      return .weight
    case "reps", "repetitions", "repcount":
      return .reps
    case "seconds", "durationseconds":
      return .seconds
    case "unit", "weightunit", "units":
      return .unit
    case "sets", "setcount":
      return .sets
    default:
      return .ignored
    }
  }

  private mutating func append(_ bytes: UnsafeBufferPointer<UInt8>) throws {
    guard data.count + bytes.count <= HistoryRecord.byteLimit else {
      throw DatabaseError(errorDescription: "JSON object exceeds 256 KiB.")
    }
    data.append(bytes)
  }

  func finish() throws -> HistoryRecord? {
    guard depth == 0, !array || finished else { throw invalid }
    return table?.session()
  }

  private static let pow10: [Double] = [
    1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11,
    1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22,
  ]

  private static let keyID = Array("id".utf8)
  private static let keyName = Array("name".utf8)
  private static let keyStarted = Array("started".utf8)
  private static let keyEnded = Array("ended".utf8)
  private static let keyExercises = Array("exercises".utf8)
  private static let keyStartedRef = Array("startedReferenceSeconds".utf8)
  private static let keyEndedRef = Array("endedReferenceSeconds".utf8)
  private static let keySets = Array("sets".utf8)
  private static let keyHistoryName = Array("historyName".utf8)
  private static let keyHistoryStart = Array("historyStartReferenceSeconds".utf8)
  private static let keyKg = Array("kg".utf8)
  private static let keyReps = Array("reps".utf8)
  private static let keyTarget = Array("target".utf8)
  private static let keyLower = Array("lower".utf8)
  private static let keyUpper = Array("upper".utf8)

  private static func keyEquals(
    _ bytes: UnsafeBufferPointer<UInt8>, start: Int, end: Int, _ expected: [UInt8]
  ) -> Bool {
    let length = end - start
    guard length == expected.count else { return false }
    if length == 0 { return true }
    return expected.withUnsafeBufferPointer { exp in
      memcmp(bytes.baseAddress! + start, exp.baseAddress!, length) == 0
    }
  }

  private static func hexNibble(_ byte: UInt8) -> UInt8? {
    if byte >= 48 && byte <= 57 { return byte - 48 }
    if byte >= 65 && byte <= 70 { return byte - 55 }
    if byte >= 97 && byte <= 102 { return byte - 87 }
    return nil
  }

  private static func parseHex4(_ bytes: UnsafeBufferPointer<UInt8>, at pos: Int, limit: Int)
    -> UInt16?
  {
    guard pos + 4 <= limit else { return nil }
    var value: UInt16 = 0
    for i in 0..<4 {
      guard let d = hexNibble(bytes[pos + i]) else { return nil }
      value = (value << 4) | UInt16(d)
    }
    return value
  }

  private static func parseUUID(
    _ bytes: UnsafeBufferPointer<UInt8>, start: Int, end: Int
  ) -> UUID? {
    guard end - start == 36 else { return nil }
    guard bytes[start + 8] == 45, bytes[start + 13] == 45,
      bytes[start + 18] == 45, bytes[start + 23] == 45
    else { return nil }
    var out = (
      UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
      UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0)
    )
    let ok = withUnsafeMutableBytes(of: &out) { dst -> Bool in
      var src = start
      for i in 0..<16 {
        if i == 4 || i == 6 || i == 8 || i == 10 { src += 1 }
        guard let hi = hexNibble(bytes[src]), let lo = hexNibble(bytes[src + 1]) else {
          return false
        }
        dst[i] = (hi << 4) | lo
        src += 2
      }
      return true
    }
    return ok ? UUID(uuid: out) : nil
  }

  private static func skipWhitespace(
    _ bytes: UnsafeBufferPointer<UInt8>, _ cursor: inout Int, _ count: Int
  ) {
    while cursor < count {
      let b = bytes[cursor]
      if b == 32 || b == 9 || b == 10 || b == 13 { cursor += 1 } else { break }
    }
  }

  private static func scanStringToken(
    _ bytes: UnsafeBufferPointer<UInt8>, _ cursor: inout Int, _ count: Int
  ) -> (start: Int, end: Int, hasEscape: Bool)? {
    guard cursor < count, bytes[cursor] == 34 else { return nil }
    cursor += 1
    let start = cursor
    var hasEscape = false
    while cursor < count {
      let b = bytes[cursor]
      if b == 34 {
        let end = cursor
        cursor += 1
        return (start, end, hasEscape)
      } else if b == 92 {
        hasEscape = true
        cursor += 2
        if cursor > count { return nil }
      } else if b < 0x20 {
        return nil
      } else {
        cursor += 1
      }
    }
    return nil
  }

  private static func decodeEscapedString(
    _ bytes: UnsafeBufferPointer<UInt8>, start: Int, end: Int
  ) -> String? {
    var out = [UInt8]()
    out.reserveCapacity(end - start)
    var pos = start
    while pos < end {
      let c = bytes[pos]
      if c == 92 {
        pos += 1
        guard pos < end else { return nil }
        let esc = bytes[pos]
        pos += 1
        switch esc {
        case 34: out.append(34)
        case 92: out.append(92)
        case 47: out.append(47)
        case 98: out.append(8)
        case 102: out.append(12)
        case 110: out.append(10)
        case 114: out.append(13)
        case 116: out.append(9)
        case 117:
          guard let unit = parseHex4(bytes, at: pos, limit: end) else { return nil }
          pos += 4
          let scalar: Unicode.Scalar
          if (0xD800...0xDBFF).contains(unit) {
            guard pos + 6 <= end, bytes[pos] == 92, bytes[pos + 1] == 117,
              let low = parseHex4(bytes, at: pos + 2, limit: end),
              (0xDC00...0xDFFF).contains(low)
            else { return nil }
            pos += 6
            let codePoint = 0x10000 + ((UInt32(unit - 0xD800) << 10) | UInt32(low - 0xDC00))
            guard let s = Unicode.Scalar(codePoint) else { return nil }
            scalar = s
          } else {
            guard let s = Unicode.Scalar(unit) else { return nil }
            scalar = s
          }
          for u in String(scalar).utf8 { out.append(u) }
        default:
          return nil
        }
      } else {
        out.append(c)
        pos += 1
      }
    }
    return String(bytes: out, encoding: .utf8)
  }

  private static func decodeStringToken(
    _ bytes: UnsafeBufferPointer<UInt8>, start: Int, end: Int, hasEscape: Bool
  ) -> String? {
    if !hasEscape {
      return String(bytes: UnsafeBufferPointer(rebasing: bytes[start..<end]), encoding: .utf8)
    }
    return decodeEscapedString(bytes, start: start, end: end)
  }

  private static func scanNumberToken(
    _ bytes: UnsafeBufferPointer<UInt8>, _ cursor: inout Int, _ count: Int, parseDouble: Bool
  ) -> (Double?, Int?, Bool)? {
    let start = cursor
    var negative = false
    if cursor < count && bytes[cursor] == 45 {
      negative = true
      cursor += 1
    }
    let intStart = cursor
    var intValue = 0
    var intOverflow = false
    var mantissa: UInt64 = 0
    var totalDigits = 0
    var fastFloatOK = true
    while cursor < count {
      let b = bytes[cursor]
      if b >= 48 && b <= 57 {
        let d = b - 48
        if !intOverflow {
          let (m, mo) = intValue.multipliedReportingOverflow(by: 10)
          let (a, ao) = m.addingReportingOverflow(Int(d))
          if mo || ao { intOverflow = true } else { intValue = a }
        }
        if totalDigits < 15 {
          mantissa = mantissa * 10 + UInt64(d)
        } else {
          fastFloatOK = false
        }
        totalDigits += 1
        cursor += 1
      } else {
        break
      }
    }
    guard cursor > intStart else { return nil }
    if cursor - intStart > 1 && bytes[intStart] == 48 { return nil }
    var isInteger = true
    var fracDigits = 0
    if cursor < count && bytes[cursor] == 46 {
      isInteger = false
      cursor += 1
      let fracStart = cursor
      while cursor < count {
        let b = bytes[cursor]
        if b >= 48 && b <= 57 {
          if totalDigits < 15 {
            mantissa = mantissa * 10 + UInt64(b - 48)
          } else {
            fastFloatOK = false
          }
          totalDigits += 1
          fracDigits += 1
          cursor += 1
        } else {
          break
        }
      }
      guard cursor > fracStart else { return nil }
    }
    var hasExponent = false
    if cursor < count && (bytes[cursor] == 101 || bytes[cursor] == 69) {
      isInteger = false
      hasExponent = true
      fastFloatOK = false
      cursor += 1
      if cursor < count && (bytes[cursor] == 43 || bytes[cursor] == 45) { cursor += 1 }
      let expStart = cursor
      while cursor < count && bytes[cursor] >= 48 && bytes[cursor] <= 57 { cursor += 1 }
      guard cursor > expStart else { return nil }
    }
    guard parseDouble else { return (nil, nil, isInteger) }
    if isInteger && !intOverflow {
      let signed = negative ? -intValue : intValue
      return (Double(signed), signed, true)
    }
    if !hasExponent && fastFloatOK && totalDigits <= 15 && fracDigits <= 22 {
      let magnitude = Double(mantissa) / pow10[fracDigits]
      return (negative ? -magnitude : magnitude, nil, false)
    }
    let slice = UnsafeBufferPointer(rebasing: bytes[start..<cursor])
    guard let text = String(bytes: slice, encoding: .utf8), let number = Double(text),
      number.isFinite
    else { return nil }
    return (number, nil, false)
  }

  private static func skipNull(
    _ bytes: UnsafeBufferPointer<UInt8>, _ cursor: inout Int, _ count: Int
  ) -> Bool {
    guard cursor + 4 <= count, bytes[cursor] == 110, bytes[cursor + 1] == 117,
      bytes[cursor + 2] == 108, bytes[cursor + 3] == 108
    else { return false }
    cursor += 4
    return true
  }

  private static func cachedString(
    _ bytes: UnsafeBufferPointer<UInt8>, start: Int, end: Int,
    cachedBytes: inout [UInt8], cachedText: inout String
  ) -> String? {
    let length = end - start
    if length == cachedBytes.count {
      if length == 0 { return "" }
      let equal = cachedBytes.withUnsafeBufferPointer { cb in
        memcmp(bytes.baseAddress! + start, cb.baseAddress!, length) == 0
      }
      if equal { return cachedText }
    }
    let slice = UnsafeBufferPointer(rebasing: bytes[start..<end])
    guard let decoded = String(bytes: slice, encoding: .utf8) else { return nil }
    cachedBytes.removeAll(keepingCapacity: true)
    if length > 0 { cachedBytes.append(contentsOf: slice) }
    cachedText = decoded
    return decoded
  }

  private func parseNativeRecord(_ bytes: UnsafeBufferPointer<UInt8>) -> HistoryRecord? {
    let count = bytes.count
    var cursor = 0
    Self.skipWhitespace(bytes, &cursor, count)
    guard cursor < count, bytes[cursor] == 123 else { return nil }
    cursor += 1
    Self.skipWhitespace(bytes, &cursor, count)
    guard cursor < count, bytes[cursor] != 125 else { return nil }
    var id: UUID?
    var name: String?
    var started: Date?
    var ended: Date?
    var exercises: [HistoryRecord.Lift]?
    var startedRef: Double?
    var endedRef: Double?
    var seenMask: UInt8 = 0
    while true {
      Self.skipWhitespace(bytes, &cursor, count)
      guard let key = Self.scanStringToken(bytes, &cursor, count), !key.hasEscape else { return nil }
      Self.skipWhitespace(bytes, &cursor, count)
      guard cursor < count, bytes[cursor] == 58 else { return nil }
      cursor += 1
      Self.skipWhitespace(bytes, &cursor, count)
      guard cursor < count else { return nil }
      if Self.keyEquals(bytes, start: key.start, end: key.end, Self.keyID) {
        guard seenMask & 1 == 0 else { return nil }
        seenMask |= 1
        guard let token = Self.scanStringToken(bytes, &cursor, count), !token.hasEscape,
          let parsed = Self.parseUUID(bytes, start: token.start, end: token.end)
        else { return nil }
        id = parsed
      } else if Self.keyEquals(bytes, start: key.start, end: key.end, Self.keyName) {
        guard seenMask & 2 == 0 else { return nil }
        seenMask |= 2
        guard let token = Self.scanStringToken(bytes, &cursor, count),
          let parsed = Self.decodeStringToken(
            bytes, start: token.start, end: token.end, hasEscape: token.hasEscape)
        else { return nil }
        name = parsed
      } else if Self.keyEquals(bytes, start: key.start, end: key.end, Self.keyStarted) {
        guard seenMask & 4 == 0 else { return nil }
        seenMask |= 4
        guard let token = Self.scanStringToken(bytes, &cursor, count), !token.hasEscape,
          let parsed = WorkoutCSV.parseISO8601(
            utf8: UnsafeBufferPointer(rebasing: bytes[token.start..<token.end]))
        else { return nil }
        started = parsed
      } else if Self.keyEquals(bytes, start: key.start, end: key.end, Self.keyEnded) {
        guard seenMask & 8 == 0 else { return nil }
        seenMask |= 8
        guard let token = Self.scanStringToken(bytes, &cursor, count), !token.hasEscape,
          let parsed = WorkoutCSV.parseISO8601(
            utf8: UnsafeBufferPointer(rebasing: bytes[token.start..<token.end]))
        else { return nil }
        ended = parsed
      } else if Self.keyEquals(bytes, start: key.start, end: key.end, Self.keyExercises) {
        guard seenMask & 16 == 0 else { return nil }
        seenMask |= 16
        guard let parsed = Self.parseExercises(bytes, &cursor, count) else { return nil }
        exercises = parsed
      } else if Self.keyEquals(bytes, start: key.start, end: key.end, Self.keyStartedRef) {
        guard seenMask & 32 == 0 else { return nil }
        seenMask |= 32
        if bytes[cursor] == 110 {
          guard Self.skipNull(bytes, &cursor, count) else { return nil }
        } else {
          guard let num = Self.scanNumberToken(bytes, &cursor, count, parseDouble: true),
            let val = num.0
          else { return nil }
          startedRef = val
        }
      } else if Self.keyEquals(bytes, start: key.start, end: key.end, Self.keyEndedRef) {
        guard seenMask & 64 == 0 else { return nil }
        seenMask |= 64
        if bytes[cursor] == 110 {
          guard Self.skipNull(bytes, &cursor, count) else { return nil }
        } else {
          guard let num = Self.scanNumberToken(bytes, &cursor, count, parseDouble: true),
            let val = num.0
          else { return nil }
          endedRef = val
        }
      } else {
        return nil
      }
      Self.skipWhitespace(bytes, &cursor, count)
      guard cursor < count else { return nil }
      if bytes[cursor] == 44 {
        cursor += 1
        continue
      }
      guard bytes[cursor] == 125 else { return nil }
      cursor += 1
      break
    }
    Self.skipWhitespace(bytes, &cursor, count)
    guard cursor == count, seenMask & 31 == 31,
      let id, let name, let started, let ended, let exercises
    else { return nil }
    return HistoryRecord(
      id: id, name: name, started: started, ended: ended, exercises: exercises,
      startedReferenceSeconds: startedRef, endedReferenceSeconds: endedRef)
  }

  private static func parseExercises(
    _ bytes: UnsafeBufferPointer<UInt8>, _ cursor: inout Int, _ count: Int
  ) -> [HistoryRecord.Lift]? {
    guard cursor < count, bytes[cursor] == 91 else { return nil }
    cursor += 1
    skipWhitespace(bytes, &cursor, count)
    var lifts = [HistoryRecord.Lift]()
    if cursor < count && bytes[cursor] == 93 {
      cursor += 1
      return lifts
    }
    while true {
      skipWhitespace(bytes, &cursor, count)
      guard cursor < count, bytes[cursor] == 123 else { return nil }
      cursor += 1
      skipWhitespace(bytes, &cursor, count)
      guard cursor < count, bytes[cursor] != 125 else { return nil }
      var name: String?
      var sets: [HistoryRecord.Lift.SetValue]?
      var historyName: String?
      var historyStart: Double?
      var seenMask: UInt8 = 0
      while true {
        skipWhitespace(bytes, &cursor, count)
        guard let key = scanStringToken(bytes, &cursor, count), !key.hasEscape else { return nil }
        skipWhitespace(bytes, &cursor, count)
        guard cursor < count, bytes[cursor] == 58 else { return nil }
        cursor += 1
        skipWhitespace(bytes, &cursor, count)
        guard cursor < count else { return nil }
        if keyEquals(bytes, start: key.start, end: key.end, keyName) {
          guard seenMask & 1 == 0 else { return nil }
          seenMask |= 1
          guard let token = scanStringToken(bytes, &cursor, count),
            let parsed = decodeStringToken(
              bytes, start: token.start, end: token.end, hasEscape: token.hasEscape)
          else { return nil }
          name = parsed
        } else if keyEquals(bytes, start: key.start, end: key.end, keySets) {
          guard seenMask & 2 == 0 else { return nil }
          seenMask |= 2
          guard let parsed = parseSets(bytes, &cursor, count) else { return nil }
          sets = parsed
        } else if keyEquals(bytes, start: key.start, end: key.end, keyHistoryName) {
          guard seenMask & 4 == 0 else { return nil }
          seenMask |= 4
          if bytes[cursor] == 110 {
            guard skipNull(bytes, &cursor, count) else { return nil }
          } else {
            guard let token = scanStringToken(bytes, &cursor, count),
              let parsed = decodeStringToken(
                bytes, start: token.start, end: token.end, hasEscape: token.hasEscape)
            else { return nil }
            historyName = parsed
          }
        } else if keyEquals(bytes, start: key.start, end: key.end, keyHistoryStart) {
          guard seenMask & 8 == 0 else { return nil }
          seenMask |= 8
          if bytes[cursor] == 110 {
            guard skipNull(bytes, &cursor, count) else { return nil }
          } else {
            guard let num = scanNumberToken(bytes, &cursor, count, parseDouble: true),
              let val = num.0
            else { return nil }
            historyStart = val
          }
        } else {
          return nil
        }
        skipWhitespace(bytes, &cursor, count)
        guard cursor < count else { return nil }
        if bytes[cursor] == 44 {
          cursor += 1
          continue
        }
        guard bytes[cursor] == 125 else { return nil }
        cursor += 1
        break
      }
      guard seenMask & 3 == 3, let name, let sets else { return nil }
      lifts.append(
        HistoryRecord.Lift(
          name: name, sets: sets, historyName: historyName,
          historyStartReferenceSeconds: historyStart))
      skipWhitespace(bytes, &cursor, count)
      guard cursor < count else { return nil }
      if bytes[cursor] == 44 {
        cursor += 1
        continue
      }
      guard bytes[cursor] == 93 else { return nil }
      cursor += 1
      return lifts
    }
  }

  private static func parseSets(
    _ bytes: UnsafeBufferPointer<UInt8>, _ cursor: inout Int, _ count: Int
  ) -> [HistoryRecord.Lift.SetValue]? {
    guard cursor < count, bytes[cursor] == 91 else { return nil }
    cursor += 1
    skipWhitespace(bytes, &cursor, count)
    var sets = [HistoryRecord.Lift.SetValue]()
    if cursor < count && bytes[cursor] == 93 {
      cursor += 1
      return sets
    }
    while true {
      skipWhitespace(bytes, &cursor, count)
      guard cursor < count, bytes[cursor] == 123 else { return nil }
      cursor += 1
      skipWhitespace(bytes, &cursor, count)
      guard cursor < count, bytes[cursor] != 125 else { return nil }
      var kg: Double?
      var reps: Int?
      var target: RepTarget?
      var seenMask: UInt8 = 0
      while true {
        skipWhitespace(bytes, &cursor, count)
        guard let key = scanStringToken(bytes, &cursor, count), !key.hasEscape else { return nil }
        skipWhitespace(bytes, &cursor, count)
        guard cursor < count, bytes[cursor] == 58 else { return nil }
        cursor += 1
        skipWhitespace(bytes, &cursor, count)
        guard cursor < count else { return nil }
        if keyEquals(bytes, start: key.start, end: key.end, keyKg) {
          guard seenMask & 1 == 0 else { return nil }
          seenMask |= 1
          guard let num = scanNumberToken(bytes, &cursor, count, parseDouble: true),
            let val = num.0
          else { return nil }
          kg = val
        } else if keyEquals(bytes, start: key.start, end: key.end, keyReps) {
          guard seenMask & 2 == 0 else { return nil }
          seenMask |= 2
          guard let num = scanNumberToken(bytes, &cursor, count, parseDouble: true),
            num.2, let val = num.1
          else { return nil }
          reps = val
        } else if keyEquals(bytes, start: key.start, end: key.end, keyTarget) {
          guard seenMask & 4 == 0 else { return nil }
          seenMask |= 4
          if bytes[cursor] == 110 {
            guard skipNull(bytes, &cursor, count) else { return nil }
          } else {
            guard let parsed = parseTarget(bytes, &cursor, count) else { return nil }
            target = parsed
          }
        } else {
          return nil
        }
        skipWhitespace(bytes, &cursor, count)
        guard cursor < count else { return nil }
        if bytes[cursor] == 44 {
          cursor += 1
          continue
        }
        guard bytes[cursor] == 125 else { return nil }
        cursor += 1
        break
      }
      guard seenMask & 3 == 3, let kg, let reps else { return nil }
      sets.append(HistoryRecord.Lift.SetValue(kg: kg, reps: reps, target: target))
      skipWhitespace(bytes, &cursor, count)
      guard cursor < count else { return nil }
      if bytes[cursor] == 44 {
        cursor += 1
        continue
      }
      guard bytes[cursor] == 93 else { return nil }
      cursor += 1
      return sets
    }
  }

  private static func parseTarget(
    _ bytes: UnsafeBufferPointer<UInt8>, _ cursor: inout Int, _ count: Int
  ) -> RepTarget? {
    guard cursor < count, bytes[cursor] == 123 else { return nil }
    cursor += 1
    skipWhitespace(bytes, &cursor, count)
    var lower: Int?
    var upper: Int?
    var seenMask: UInt8 = 0
    while true {
      skipWhitespace(bytes, &cursor, count)
      guard let key = scanStringToken(bytes, &cursor, count), !key.hasEscape else { return nil }
      skipWhitespace(bytes, &cursor, count)
      guard cursor < count, bytes[cursor] == 58 else { return nil }
      cursor += 1
      skipWhitespace(bytes, &cursor, count)
      guard cursor < count else { return nil }
      if keyEquals(bytes, start: key.start, end: key.end, keyLower) {
        guard seenMask & 1 == 0 else { return nil }
        seenMask |= 1
        guard let num = scanNumberToken(bytes, &cursor, count, parseDouble: true),
          num.2, let val = num.1
        else { return nil }
        lower = val
      } else if keyEquals(bytes, start: key.start, end: key.end, keyUpper) {
        guard seenMask & 2 == 0 else { return nil }
        seenMask |= 2
        guard let num = scanNumberToken(bytes, &cursor, count, parseDouble: true),
          num.2, let val = num.1
        else { return nil }
        upper = val
      } else {
        return nil
      }
      skipWhitespace(bytes, &cursor, count)
      guard cursor < count else { return nil }
      if bytes[cursor] == 44 {
        cursor += 1
        continue
      }
      guard bytes[cursor] == 125 else { return nil }
      cursor += 1
      break
    }
    guard seenMask == 3, let lower, let upper else { return nil }
    return RepTarget(lower: lower, upper: upper, toFailure: lower == 0 && upper == 0 ? true : nil)
  }

  private mutating func parseFlatRow(
    _ bytes: UnsafeBufferPointer<UInt8>, schema: inout Schema
  ) throws -> FlatRow {
    var cursor = 0
    let count = bytes.count
    let columns = schema.expectedOrder
    var capturedOrder = schema.orderLocked ? nil : [Column]()
    capturedOrder?.reserveCapacity(schema.count)

    func decodeCachedValue(role: Role, start: Int, end: Int, hasEscape: Bool) throws -> String {
      if hasEscape {
        guard let text = Self.decodeEscapedString(bytes, start: start, end: end) else {
          throw invalid
        }
        return text
      }
      let decoded: String?
      switch role {
      case .date:
        decoded = Self.cachedString(
          bytes, start: start, end: end,
          cachedBytes: &flatCache.dateBytes, cachedText: &flatCache.dateText)
      case .endTime:
        decoded = Self.cachedString(
          bytes, start: start, end: end,
          cachedBytes: &flatCache.endTimeBytes, cachedText: &flatCache.endTimeText)
      case .duration:
        decoded = Self.cachedString(
          bytes, start: start, end: end,
          cachedBytes: &flatCache.durationBytes, cachedText: &flatCache.durationText)
      case .workout:
        decoded = Self.cachedString(
          bytes, start: start, end: end,
          cachedBytes: &flatCache.workoutBytes, cachedText: &flatCache.workoutText)
      case .exercise:
        decoded = Self.cachedString(
          bytes, start: start, end: end,
          cachedBytes: &flatCache.exerciseBytes, cachedText: &flatCache.exerciseText)
      case .unit:
        decoded = Self.cachedString(
          bytes, start: start, end: end,
          cachedBytes: &flatCache.unitBytes, cachedText: &flatCache.unitText)
      default:
        decoded = Self.decodeStringToken(bytes, start: start, end: end, hasEscape: false)
      }
      guard let decoded else { throw invalid }
      return decoded
    }

    Self.skipWhitespace(bytes, &cursor, count)
    guard cursor < count, bytes[cursor] == 123 else { throw invalid }
    cursor += 1
    Self.skipWhitespace(bytes, &cursor, count)
    var row = FlatRow()
    var seenKeys = 0
    var seenMask: UInt64 = 0
    var seenOverflow: Set<Int>?
    if cursor < count && bytes[cursor] == 125 {
      cursor += 1
    } else {
      while true {
        Self.skipWhitespace(bytes, &cursor, count)
        guard let keyToken = Self.scanStringToken(bytes, &cursor, count) else { throw invalid }
        let matchedColumn: Column
        let entryIndex: Int
        let role: Role
        if !keyToken.hasEscape {
          if seenKeys < columns.count
            && Self.keyEquals(
              bytes, start: keyToken.start, end: keyToken.end, columns[seenKeys].utf8)
          {
            matchedColumn = columns[seenKeys]
          } else {
            var found: Column?
            for col in columns
            where Self.keyEquals(bytes, start: keyToken.start, end: keyToken.end, col.utf8) {
              found = col
              break
            }
            guard let found else {
              throw DatabaseError(errorDescription: "Inconsistent JSON columns.")
            }
            matchedColumn = found
          }
          entryIndex = matchedColumn.index
          role = matchedColumn.role
          if capturedOrder != nil { capturedOrder!.append(matchedColumn) }
        } else {
          guard
            let key = Self.decodeEscapedString(bytes, start: keyToken.start, end: keyToken.end),
            let entry = schema.roles[key]
          else {
            throw DatabaseError(errorDescription: "Inconsistent JSON columns.")
          }
          entryIndex = entry.index
          role = entry.role
          if capturedOrder != nil {
            capturedOrder!.append(Column(utf8: Array(key.utf8), index: entryIndex, role: role))
          }
        }
        if entryIndex < 64 {
          let bit = UInt64(1) << entryIndex
          guard seenMask & bit == 0 else {
            throw DatabaseError(errorDescription: "Inconsistent JSON columns.")
          }
          seenMask |= bit
        } else {
          if seenOverflow == nil { seenOverflow = Set<Int>() }
          guard seenOverflow!.insert(entryIndex).inserted else {
            throw DatabaseError(errorDescription: "Inconsistent JSON columns.")
          }
        }
        Self.skipWhitespace(bytes, &cursor, count)
        guard cursor < count, bytes[cursor] == 58 else { throw invalid }
        cursor += 1
        Self.skipWhitespace(bytes, &cursor, count)
        guard cursor < count else { throw invalid }
        let peek = bytes[cursor]
        switch role {
        case .ignored:
          if peek == 34 {
            guard Self.scanStringToken(bytes, &cursor, count) != nil else { throw invalid }
          } else if peek == 110 {
            guard Self.skipNull(bytes, &cursor, count) else { throw invalid }
          } else if peek == 45 || (peek >= 48 && peek <= 57) {
            guard Self.scanNumberToken(bytes, &cursor, count, parseDouble: false) != nil else {
              throw invalid
            }
          } else {
            throw invalid
          }
        case .date, .endTime, .duration, .workout, .exercise, .unit:
          let text: String
          if peek == 34 {
            guard let token = Self.scanStringToken(bytes, &cursor, count) else { throw invalid }
            text = try decodeCachedValue(
              role: role, start: token.start, end: token.end, hasEscape: token.hasEscape)
          } else if peek == 110 {
            guard Self.skipNull(bytes, &cursor, count) else { throw invalid }
            text = ""
          } else if peek == 45 || (peek >= 48 && peek <= 57) {
            let startNum = cursor
            guard Self.scanNumberToken(bytes, &cursor, count, parseDouble: false) != nil else {
              throw invalid
            }
            text = try decodeCachedValue(role: role, start: startNum, end: cursor, hasEscape: false)
          } else {
            throw invalid
          }
          switch role {
          case .date: row.date = text
          case .endTime: row.endTime = text
          case .duration: row.duration = text
          case .workout: row.workout = text
          case .exercise: row.exercise = text
          case .unit: row.unit = text
          default: break
          }
        case .weight:
          if peek == 45 || (peek >= 48 && peek <= 57) {
            guard let num = Self.scanNumberToken(bytes, &cursor, count, parseDouble: true),
              let value = num.0
            else { throw invalid }
            row.weight = value
            row.hasWeight = true
          } else if peek == 110 {
            guard Self.skipNull(bytes, &cursor, count) else { throw invalid }
            row.weight = 0
            row.hasWeight = true
          } else if peek == 34 {
            guard let token = Self.scanStringToken(bytes, &cursor, count),
              let raw = Self.decodeStringToken(
                bytes, start: token.start, end: token.end, hasEscape: token.hasEscape)
            else { throw invalid }
            let normalized = raw.contains(",") ? raw.replacingOccurrences(of: ",", with: ".") : raw
            guard let value = Double(normalized.isEmpty ? "0" : normalized) else {
              throw invalidRow
            }
            row.weight = value
            row.hasWeight = true
          } else {
            throw invalid
          }
        case .reps, .seconds:
          let parsed: Double?
          if peek == 45 || (peek >= 48 && peek <= 57) {
            guard let num = Self.scanNumberToken(bytes, &cursor, count, parseDouble: true) else {
              throw invalid
            }
            parsed = num.0
          } else if peek == 110 {
            guard Self.skipNull(bytes, &cursor, count) else { throw invalid }
            parsed = nil
          } else if peek == 34 {
            guard let token = Self.scanStringToken(bytes, &cursor, count),
              let raw = Self.decodeStringToken(
                bytes, start: token.start, end: token.end, hasEscape: token.hasEscape)
            else { throw invalid }
            parsed = raw.isEmpty ? nil : Double(raw)
          } else {
            throw invalid
          }
          if role == .reps {
            row.reps = parsed ?? 0
            row.hasReps = parsed != nil
          } else {
            row.seconds = parsed ?? 0
            row.hasSeconds = parsed != nil
          }
        case .sets:
          if peek == 45 || (peek >= 48 && peek <= 57) {
            guard let num = Self.scanNumberToken(bytes, &cursor, count, parseDouble: true) else {
              throw invalid
            }
            if num.2, let intValue = num.1 {
              row.sets = intValue
            } else if let doubleValue = num.0, doubleValue.rounded() == doubleValue,
              let exact = Int(exactly: doubleValue)
            {
              row.sets = exact
            } else {
              throw invalidRow
            }
            row.hasSets = true
          } else if peek == 110 {
            guard Self.skipNull(bytes, &cursor, count) else { throw invalid }
            throw invalidRow
          } else if peek == 34 {
            guard let token = Self.scanStringToken(bytes, &cursor, count),
              let raw = Self.decodeStringToken(
                bytes, start: token.start, end: token.end, hasEscape: token.hasEscape),
              let intValue = Int(raw)
            else { throw invalidRow }
            row.sets = intValue
            row.hasSets = true
          } else {
            throw invalid
          }
        }
        seenKeys += 1
        Self.skipWhitespace(bytes, &cursor, count)
        guard cursor < count else { throw invalid }
        if bytes[cursor] == 44 {
          cursor += 1
          continue
        }
        guard bytes[cursor] == 125 else { throw invalid }
        cursor += 1
        break
      }
    }
    Self.skipWhitespace(bytes, &cursor, count)
    guard cursor == count else { throw invalid }
    guard seenKeys == schema.count else {
      throw DatabaseError(errorDescription: "Inconsistent JSON columns.")
    }
    if let capturedOrder, capturedOrder.count == schema.count {
      schema.expectedOrder = capturedOrder
    }
    return row
  }

  private var invalid: DatabaseError {
    DatabaseError(
      errorDescription: "Expected complete Move workouts or flat JSON rows with matching fields.")
  }

  private var invalidRow: DatabaseError {
    DatabaseError(
      errorDescription:
        "Check CSV dates, duration, weight and reps. Only strength and timed sets are supported.")
  }
}
