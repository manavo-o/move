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

  private struct Schema {
    let roles: [String: (index: Int, role: Role)]
    let count: Int
    let hasReps: Bool
    let hasSeconds: Bool
    let hasSets: Bool
  }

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
      let wrapped = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes.baseAddress!), count: bytes.count, deallocator: .none)
      if let record = try? decoder.decode(HistoryRecord.self, from: wrapped) {
        native = true
        try save(record)
        return
      }
      guard native != true else { throw invalid }
    }
    if schema == nil {
      let wrapped = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes.baseAddress!), count: bytes.count, deallocator: .none)
      guard let object = try JSONSerialization.jsonObject(with: wrapped) as? [String: Any],
        object["exercises"] == nil
      else { throw invalid }
      native = false
      let names = object.keys.sorted()
      let csv = try WorkoutCSV(labels: names, delimiter: "\t", defaultPounds: pounds)
      var roleMap = [String: (index: Int, role: Role)]()
      roleMap.reserveCapacity(names.count)
      for (idx, name) in names.enumerated() {
        let normalized = name.lowercased().filter { $0.isLetter || $0.isNumber }
        roleMap[name] = (idx, Self.role(for: normalized))
      }
      table = csv
      schema = Schema(
        roles: roleMap,
        count: names.count,
        hasReps: csv.columns["reps"] != nil,
        hasSeconds: csv.columns["seconds"] != nil,
        hasSets: csv.columns["sets"] != nil)
    }
    guard let schema, let table else { throw invalid }
    let row = try parseFlatRow(bytes, schema: schema)
    let repsAmount: Double
    if row.hasReps && row.reps != 0 {
      repsAmount = row.reps
    } else if schema.hasSeconds && row.hasSeconds {
      repsAmount = row.seconds
    } else if row.hasReps {
      repsAmount = row.reps
    } else {
      throw invalidRow
    }
    guard (1...9999).contains(repsAmount), repsAmount.rounded() == repsAmount else {
      throw invalidRow
    }
    let copies = schema.hasSets ? row.sets : 1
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

  private func parseFlatRow(_ bytes: UnsafeBufferPointer<UInt8>, schema: Schema) throws -> FlatRow {
    var cursor = 0
    let count = bytes.count
    func skipWhitespace() {
      while cursor < count {
        let b = bytes[cursor]
        if b == 32 || b == 9 || b == 10 || b == 13 { cursor += 1 } else { break }
      }
    }
    func decodeString(decode: Bool) throws -> String {
      guard cursor < count, bytes[cursor] == 34 else { throw invalid }
      cursor += 1
      let start = cursor
      var hasEscape = false
      while cursor < count {
        let b = bytes[cursor]
        if b == 34 {
          let end = cursor
          cursor += 1
          guard decode else { return "" }
          if !hasEscape {
            let slice = UnsafeBufferPointer(rebasing: bytes[start..<end])
            guard let text = String(bytes: slice, encoding: .utf8) else { throw invalid }
            return text
          }
          var out = [UInt8]()
          out.reserveCapacity(end - start)
          var pos = start
          while pos < end {
            let c = bytes[pos]
            if c == 92 {
              pos += 1
              guard pos < end else { throw invalid }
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
                guard let unit = parseHex4(bytes, at: pos, limit: end) else { throw invalid }
                pos += 4
                let scalar: Unicode.Scalar
                if (0xD800...0xDBFF).contains(unit) {
                  guard pos + 6 <= end, bytes[pos] == 92, bytes[pos + 1] == 117,
                    let low = parseHex4(bytes, at: pos + 2, limit: end),
                    (0xDC00...0xDFFF).contains(low)
                  else { throw invalid }
                  pos += 6
                  let codePoint = 0x10000 + ((UInt32(unit - 0xD800) << 10) | UInt32(low - 0xDC00))
                  guard let s = Unicode.Scalar(codePoint) else { throw invalid }
                  scalar = s
                } else {
                  guard let s = Unicode.Scalar(unit) else { throw invalid }
                  scalar = s
                }
                for u in String(scalar).utf8 { out.append(u) }
              default:
                throw invalid
              }
            } else {
              out.append(c)
              pos += 1
            }
          }
          guard let text = String(bytes: out, encoding: .utf8) else { throw invalid }
          return text
        } else if b == 92 {
          hasEscape = true
          cursor += 2
        } else if b < 0x20 {
          throw invalid
        } else {
          cursor += 1
        }
      }
      throw invalid
    }
    func parseHex4(_ bytes: UnsafeBufferPointer<UInt8>, at pos: Int, limit: Int) -> UInt16? {
      guard pos + 4 <= limit else { return nil }
      var value: UInt16 = 0
      for i in 0..<4 {
        let b = bytes[pos + i]
        let d: UInt16
        if b >= 48 && b <= 57 {
          d = UInt16(b - 48)
        } else if b >= 65 && b <= 70 {
          d = UInt16(b - 55)
        } else if b >= 97 && b <= 102 {
          d = UInt16(b - 87)
        } else {
          return nil
        }
        value = (value << 4) | d
      }
      return value
    }
    func scanNumber(parseDouble: Bool) throws -> (Double?, Int?, Bool) {
      let start = cursor
      var negative = false
      if cursor < count && bytes[cursor] == 45 {
        negative = true
        cursor += 1
      }
      let intStart = cursor
      var intValue = 0
      var intOverflow = false
      while cursor < count {
        let b = bytes[cursor]
        if b >= 48 && b <= 57 {
          if !intOverflow {
            let d = Int(b - 48)
            let (m, mo) = intValue.multipliedReportingOverflow(by: 10)
            let (a, ao) = m.addingReportingOverflow(d)
            if mo || ao { intOverflow = true } else { intValue = a }
          }
          cursor += 1
        } else {
          break
        }
      }
      guard cursor > intStart else { throw invalid }
      if cursor - intStart > 1 && bytes[intStart] == 48 { throw invalid }
      var isInteger = true
      if cursor < count && bytes[cursor] == 46 {
        isInteger = false
        cursor += 1
        let fracStart = cursor
        while cursor < count && bytes[cursor] >= 48 && bytes[cursor] <= 57 { cursor += 1 }
        guard cursor > fracStart else { throw invalid }
      }
      if cursor < count && (bytes[cursor] == 101 || bytes[cursor] == 69) {
        isInteger = false
        cursor += 1
        if cursor < count && (bytes[cursor] == 43 || bytes[cursor] == 45) { cursor += 1 }
        let expStart = cursor
        while cursor < count && bytes[cursor] >= 48 && bytes[cursor] <= 57 { cursor += 1 }
        guard cursor > expStart else { throw invalid }
      }
      guard parseDouble else { return (nil, nil, isInteger) }
      if isInteger && !intOverflow {
        let signed = negative ? -intValue : intValue
        return (Double(signed), signed, true)
      }
      let slice = UnsafeBufferPointer(rebasing: bytes[start..<cursor])
      guard let text = String(bytes: slice, encoding: .utf8), let number = Double(text),
        number.isFinite
      else { throw invalid }
      return (number, nil, false)
    }
    func skipNull() throws {
      guard cursor + 4 <= count, bytes[cursor] == 110, bytes[cursor + 1] == 117,
        bytes[cursor + 2] == 108, bytes[cursor + 3] == 108
      else { throw invalid }
      cursor += 4
    }

    skipWhitespace()
    guard cursor < count, bytes[cursor] == 123 else { throw invalid }
    cursor += 1
    skipWhitespace()
    var row = FlatRow()
    var seenKeys = 0
    var seenMask: UInt64 = 0
    var seenOverflow: Set<Int>?
    if cursor < count && bytes[cursor] == 125 {
      cursor += 1
    } else {
      while true {
        skipWhitespace()
        let key = try decodeString(decode: true)
        guard let entry = schema.roles[key] else {
          throw DatabaseError(errorDescription: "Inconsistent JSON columns.")
        }
        if entry.index < 64 {
          let bit = UInt64(1) << entry.index
          guard seenMask & bit == 0 else {
            throw DatabaseError(errorDescription: "Inconsistent JSON columns.")
          }
          seenMask |= bit
        } else {
          if seenOverflow == nil { seenOverflow = Set<Int>() }
          guard seenOverflow!.insert(entry.index).inserted else {
            throw DatabaseError(errorDescription: "Inconsistent JSON columns.")
          }
        }
        let role = entry.role
        skipWhitespace()
        guard cursor < count, bytes[cursor] == 58 else { throw invalid }
        cursor += 1
        skipWhitespace()
        guard cursor < count else { throw invalid }
        let peek = bytes[cursor]
        switch role {
        case .ignored:
          if peek == 34 {
            _ = try decodeString(decode: false)
          } else if peek == 110 {
            try skipNull()
          } else if peek == 45 || (peek >= 48 && peek <= 57) {
            _ = try scanNumber(parseDouble: false)
          } else {
            throw invalid
          }
        case .date, .endTime, .duration, .workout, .exercise, .unit:
          let text: String
          if peek == 34 {
            text = try decodeString(decode: true)
          } else if peek == 110 {
            try skipNull()
            text = ""
          } else if peek == 45 || (peek >= 48 && peek <= 57) {
            let startNum = cursor
            _ = try scanNumber(parseDouble: false)
            guard
              let str = String(
                bytes: UnsafeBufferPointer(rebasing: bytes[startNum..<cursor]), encoding: .utf8)
            else { throw invalid }
            text = str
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
            let (value, _, _) = try scanNumber(parseDouble: true)
            guard let value else { throw invalid }
            row.weight = value
            row.hasWeight = true
          } else if peek == 110 {
            try skipNull()
            row.weight = 0
            row.hasWeight = true
          } else if peek == 34 {
            let raw = try decodeString(decode: true)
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
            let (value, _, _) = try scanNumber(parseDouble: true)
            parsed = value
          } else if peek == 110 {
            try skipNull()
            parsed = nil
          } else if peek == 34 {
            let raw = try decodeString(decode: true)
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
            let (doubleValue, intValue, isInteger) = try scanNumber(parseDouble: true)
            if isInteger, let intValue {
              row.sets = intValue
            } else if let doubleValue, doubleValue.rounded() == doubleValue,
              let exact = Int(exactly: doubleValue)
            {
              row.sets = exact
            } else {
              throw invalidRow
            }
            row.hasSets = true
          } else if peek == 110 {
            try skipNull()
            throw invalidRow
          } else if peek == 34 {
            let raw = try decodeString(decode: true)
            guard let intValue = Int(raw) else { throw invalidRow }
            row.sets = intValue
            row.hasSets = true
          } else {
            throw invalid
          }
        }
        seenKeys += 1
        skipWhitespace()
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
    skipWhitespace()
    guard cursor == count else { throw invalid }
    guard seenKeys == schema.count else {
      throw DatabaseError(errorDescription: "Inconsistent JSON columns.")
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
