import CryptoKit
import Foundation

final class WorkoutCSV {
  let delimiter: Character
  let columns: [String: Int]
  let hevy: Bool
  let pounds: Bool
  private let requiredFields: Int
  private let separatorByte: UInt8
  private let dateIndex: Int
  private let endTimeIndex: Int?
  private let durationIndex: Int?
  private let workoutIndex: Int?
  private let exerciseIndex: Int
  private let weightIndex: Int?
  private let repsIndex: Int?
  private let secondsIndex: Int?
  private let unitIndex: Int?
  private let setsIndex: Int?
  private let usedColumns: [Bool]
  private let usesRawWeight: Bool
  private let localTimeZone: TimeZone

  private static let formatPatterns = [
    "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "d MMM yyyy, HH:mm",
    "d MMM yyyy, HH:mm:ss", "d MMM yyyy, h:mm a", "yyyy-MM-dd'T'HH:mm:ssXXXXX", "yyyy-MM-dd",
    "M/d/yyyy", "M/d/yyyy H:mm",
  ]
  private var lazyFormats: [DateFormatter?]
  private var dates = [String: Date]()
  private var preferredFormatIndex: Int?
  private var dstWindowStart = Double.infinity
  private var dstWindowEnd = -Double.infinity
  private var dstWindowOffset = 0.0
  private var cachedDayKey = -1
  private var cachedDayBase = 0.0

  private var rowBytes = [UInt8]()
  private var fieldRanges = [(start: Int, end: Int, inRowBytes: Bool)]()
  private var fieldValues = [String]()
  private var lastDate = ""
  private var lastDateBytes = [UInt8]()
  private var lastWorkout = ""
  private var lastWorkoutBytes = [UInt8]()
  private var sessionEnd = ""
  private var sessionEndBytes = [UInt8]()
  private var lastExercise = ""
  private var lastExerciseBytes = [UInt8]()
  private static let defaultWorkoutBytes = Array("Workout".utf8)
  private var lifts = [HistoryRecord.Lift]()
  private var start = Date()
  private var end = Date()
  private var title = ""

  private static func format(at index: Int, timeZone: TimeZone) -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = formatPatterns[index]
    return formatter
  }

  private func formatter(at index: Int) -> DateFormatter {
    if let existing = lazyFormats[index] { return existing }
    let created = Self.format(at: index, timeZone: localTimeZone)
    lazyFormats[index] = created
    return created
  }

  private static func digit(_ byte: UInt8) -> Int? {
    byte >= 48 && byte <= 57 ? Int(byte - 48) : nil
  }

  private static func parse2(_ bytes: UnsafeBufferPointer<UInt8>, _ offset: Int) -> Int? {
    guard let a = digit(bytes[offset]), let b = digit(bytes[offset + 1]) else { return nil }
    return a * 10 + b
  }

  private static func parse4(_ bytes: UnsafeBufferPointer<UInt8>, _ offset: Int) -> Int? {
    guard let a = parse2(bytes, offset), let b = parse2(bytes, offset + 2) else { return nil }
    return a * 100 + b
  }

  private static func isLeapYear(_ year: Int) -> Bool {
    (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
  }

  private static func daysInMonth(_ year: Int, _ month: Int) -> Int {
    switch month {
    case 1, 3, 5, 7, 8, 10, 12: return 31
    case 4, 6, 9, 11: return 30
    case 2: return isLeapYear(year) ? 29 : 28
    default: return 0
    }
  }

  private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
    let adjustedYear = month <= 2 ? year - 1 : year
    let era = (adjustedYear >= 0 ? adjustedYear : adjustedYear - 399) / 400
    let yearOfEra = adjustedYear - era * 400
    let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
    let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
    return era * 146097 + dayOfEra - 719468
  }

  private static func monthNumber(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8) -> Int? {
    let key = (UInt32(b0) << 16) | (UInt32(b1) << 8) | UInt32(b2)
    switch key {
    case 0x4a616e: return 1
    case 0x466562: return 2
    case 0x4d6172: return 3
    case 0x417072: return 4
    case 0x4d6179: return 5
    case 0x4a756e: return 6
    case 0x4a756c: return 7
    case 0x417567: return 8
    case 0x536570: return 9
    case 0x4f6374: return 10
    case 0x4e6f76: return 11
    case 0x446563: return 12
    default: return nil
    }
  }

  private static func parse1to2(_ buffer: UnsafeBufferPointer<UInt8>, _ pos: inout Int) -> Int? {
    guard pos < buffer.count, let first = digit(buffer[pos]) else { return nil }
    pos += 1
    if pos < buffer.count, let second = digit(buffer[pos]) {
      pos += 1
      return first * 10 + second
    }
    return first
  }

  static func parseISO8601(utf8 buffer: UnsafeBufferPointer<UInt8>) -> Date? {
    let count = buffer.count
    guard count == 20 || count == 22 || count == 24 || count == 25 else { return nil }
    guard buffer[4] == 45, buffer[7] == 45, buffer[10] == 84, buffer[13] == 58, buffer[16] == 58,
      let year = parse4(buffer, 0), (1900...2100).contains(year),
      let month = parse2(buffer, 5), (1...12).contains(month),
      let day = parse2(buffer, 8), (1...daysInMonth(year, month)).contains(day),
      let hour = parse2(buffer, 11), (0...23).contains(hour),
      let minute = parse2(buffer, 14), (0...59).contains(minute),
      let second = parse2(buffer, 17), (0...59).contains(second)
    else { return nil }
    let utcSeconds =
      Double(daysFromCivil(year: year, month: month, day: day) * 86400)
      + Double(hour * 3600 + minute * 60 + second)
    if count == 20 {
      guard buffer[19] == 90 else { return nil }
      return Date(timeIntervalSince1970: utcSeconds)
    }
    let signByte = buffer[19]
    guard signByte == 43 || signByte == 45,
      let tzHour = parse2(buffer, 20), (0...14).contains(tzHour)
    else { return nil }
    let tzMinute: Int
    if count == 22 {
      tzMinute = 0
    } else if count == 24 {
      guard let m = parse2(buffer, 22), (0...59).contains(m) else { return nil }
      tzMinute = m
    } else {
      guard buffer[22] == 58,
        let m = parse2(buffer, 23), (0...59).contains(m)
      else { return nil }
      tzMinute = m
    }
    let offsetSeconds = Double(tzHour * 3600 + tzMinute * 60) * (signByte == 43 ? 1 : -1)
    return Date(timeIntervalSince1970: utcSeconds - offsetSeconds)
  }

  private func resolveLocalDate(
    year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int
  ) -> Date? {
    let timeOfDay = Double(hour * 3600 + minute * 60 + second)
    let dayKey = year * 10000 + month * 100 + day
    if dayKey == cachedDayKey {
      return Date(timeIntervalSince1970: cachedDayBase + timeOfDay)
    }
    let dayUTC = Double(Self.daysFromCivil(year: year, month: month, day: day) * 86400)
    let cachedCandidate = dayUTC - dstWindowOffset
    if cachedCandidate >= dstWindowStart && cachedCandidate + 86400 <= dstWindowEnd {
      cachedDayKey = dayKey
      cachedDayBase = cachedCandidate
      return Date(timeIntervalSince1970: cachedCandidate + timeOfDay)
    }
    for backDays in [180.0, 1.0] {
      let probeStart = dayUTC - backDays * 86400
      let probeEnd = dayUTC + 172800
      let offsetStart = Double(
        localTimeZone.secondsFromGMT(for: Date(timeIntervalSince1970: probeStart)))
      let offsetEnd = Double(
        localTimeZone.secondsFromGMT(for: Date(timeIntervalSince1970: probeEnd)))
      guard offsetStart == offsetEnd else { continue }
      let next = localTimeZone.nextDaylightSavingTimeTransition(
        after: Date(timeIntervalSince1970: probeStart))
      let nextEpoch = next?.timeIntervalSince1970 ?? .infinity
      guard nextEpoch >= probeEnd else { continue }
      let windowStart = probeStart + 86400
      let windowEnd = nextEpoch == .infinity ? .infinity : nextEpoch - 86400
      let candidate = dayUTC - offsetStart
      if candidate >= windowStart && candidate + 86400 <= windowEnd {
        dstWindowStart = windowStart
        dstWindowEnd = windowEnd
        dstWindowOffset = offsetStart
        cachedDayKey = dayKey
        cachedDayBase = candidate
        return Date(timeIntervalSince1970: candidate + timeOfDay)
      }
    }
    return nil
  }

  private func parseFastASCII(utf8 buffer: UnsafeBufferPointer<UInt8>) -> Date? {
    let count = buffer.count
    guard count >= 8 else { return nil }
    if buffer[4] == 45 && count >= 10 && buffer[7] == 45 {
      guard count == 10 || count == 16 || count == 19 || count == 20 || count == 22 || count == 24
        || count == 25
      else { return nil }
      if count >= 20 { return Self.parseISO8601(utf8: buffer) }
      guard let year = Self.parse4(buffer, 0), (1900...2100).contains(year),
        let month = Self.parse2(buffer, 5), (1...12).contains(month),
        let day = Self.parse2(buffer, 8), (1...Self.daysInMonth(year, month)).contains(day)
      else { return nil }
      if count == 10 {
        return resolveLocalDate(year: year, month: month, day: day, hour: 0, minute: 0, second: 0)
      }
      guard buffer[10] == 32, buffer[13] == 58,
        let hour = Self.parse2(buffer, 11), (0...23).contains(hour),
        let minute = Self.parse2(buffer, 14), (0...59).contains(minute)
      else { return nil }
      if count == 16 {
        return resolveLocalDate(
          year: year, month: month, day: day, hour: hour, minute: minute, second: 0)
      }
      guard buffer[16] == 58,
        let second = Self.parse2(buffer, 17), (0...59).contains(second)
      else { return nil }
      return resolveLocalDate(
        year: year, month: month, day: day, hour: hour, minute: minute, second: second)
    }
    if buffer[1] == 32 || buffer[2] == 32 {
      var pos = 0
      guard let day = Self.parse1to2(buffer, &pos),
        pos + 11 <= count,
        buffer[pos] == 32,
        let month = Self.monthNumber(buffer[pos + 1], buffer[pos + 2], buffer[pos + 3]),
        buffer[pos + 4] == 32,
        let year = Self.parse4(buffer, pos + 5), (1900...2100).contains(year),
        (1...Self.daysInMonth(year, month)).contains(day),
        buffer[pos + 9] == 44, buffer[pos + 10] == 32
      else { return nil }
      pos += 11
      let rem = count - pos
      if rem == 5 && buffer[pos + 2] == 58 {
        guard let hour = Self.parse2(buffer, pos), (0...23).contains(hour),
          let minute = Self.parse2(buffer, pos + 3), (0...59).contains(minute)
        else { return nil }
        return resolveLocalDate(
          year: year, month: month, day: day, hour: hour, minute: minute, second: 0)
      }
      if rem == 8 && buffer[pos + 2] == 58 && buffer[pos + 5] == 58 {
        guard let hour = Self.parse2(buffer, pos), (0...23).contains(hour),
          let minute = Self.parse2(buffer, pos + 3), (0...59).contains(minute),
          let second = Self.parse2(buffer, pos + 6), (0...59).contains(second)
        else { return nil }
        return resolveLocalDate(
          year: year, month: month, day: day, hour: hour, minute: minute, second: second)
      }
      if rem == 7 || rem == 8 {
        guard let rawHour = Self.parse1to2(buffer, &pos), (1...12).contains(rawHour),
          pos + 6 == count,
          buffer[pos] == 58,
          let minute = Self.parse2(buffer, pos + 1), (0...59).contains(minute),
          buffer[pos + 3] == 32,
          buffer[pos + 5] == 77
        else { return nil }
        let mer = buffer[pos + 4]
        let hour: Int
        if mer == 65 {
          hour = rawHour == 12 ? 0 : rawHour
        } else if mer == 80 {
          hour = rawHour == 12 ? 12 : rawHour + 12
        } else {
          return nil
        }
        return resolveLocalDate(
          year: year, month: month, day: day, hour: hour, minute: minute, second: 0)
      }
      return nil
    }
    if buffer[1] == 47 || buffer[2] == 47 {
      var pos = 0
      guard let month = Self.parse1to2(buffer, &pos), (1...12).contains(month),
        pos < count, buffer[pos] == 47
      else { return nil }
      pos += 1
      guard let day = Self.parse1to2(buffer, &pos),
        pos + 5 <= count, buffer[pos] == 47,
        let year = Self.parse4(buffer, pos + 1), (1900...2100).contains(year),
        (1...Self.daysInMonth(year, month)).contains(day)
      else { return nil }
      pos += 5
      if pos == count {
        return resolveLocalDate(year: year, month: month, day: day, hour: 0, minute: 0, second: 0)
      }
      guard buffer[pos] == 32 else { return nil }
      pos += 1
      guard let hour = Self.parse1to2(buffer, &pos), (0...23).contains(hour),
        pos + 3 == count, buffer[pos] == 58,
        let minute = Self.parse2(buffer, pos + 1), (0...59).contains(minute)
      else { return nil }
      return resolveLocalDate(
        year: year, month: month, day: day, hour: hour, minute: minute, second: 0)
    }
    return nil
  }

  private func parseFastASCII(_ text: String) -> Date? {
    text.utf8.withContiguousStorageIfAvailable { parseFastASCII(utf8: $0) } ?? nil
  }

  private func parseDate(_ text: String) -> Date? {
    if let date = dates[text] { return date }
    if let fast = parseFastASCII(text) {
      if dates.count >= 64 { dates.removeAll(keepingCapacity: true) }
      if text.utf8.count <= 64 { dates[text] = fast }
      return fast
    }
    if let preferredFormatIndex, let date = formatter(at: preferredFormatIndex).date(from: text) {
      if dates.count >= 64 { dates.removeAll(keepingCapacity: true) }
      if text.utf8.count <= 64 { dates[text] = date }
      return date
    }
    for index in Self.formatPatterns.indices where index != preferredFormatIndex {
      if let date = formatter(at: index).date(from: text) {
        preferredFormatIndex = index
        dates.removeAll(keepingCapacity: true)
        if text.utf8.count <= 64 { dates[text] = date }
        return date
      }
    }
    return nil
  }

  static func fields(_ line: String, delimiter: Character) throws -> [String] {
    guard let separator = delimiter.asciiValue else {
      throw DatabaseError(errorDescription: "Unsupported CSV delimiter.")
    }
    var bytes = Array(line.utf8)
    var values = [String]()
    values.reserveCapacity(10)
    var start = 0
    var output = 0
    var quoted = false
    var index = 0
    while index < bytes.count {
      let byte = bytes[index]
      index += 1
      if byte == 34 {
        if quoted && index < bytes.count && bytes[index] == 34 {
          index += 1
        } else {
          quoted.toggle()
          continue
        }
      } else if byte == separator && !quoted {
        values.append(field(bytes[start..<output]))
        start = output
        continue
      }
      if output != index - 1 { bytes[output] = byte }
      output += 1
    }
    guard !quoted else { throw DatabaseError(errorDescription: "Unclosed CSV quote.") }
    values.append(field(bytes[start..<output]))
    return values
  }

  private static func field(_ bytes: ArraySlice<UInt8>) -> String {
    guard let first = bytes.first, let last = bytes.last else { return "" }
    let text = String(decoding: bytes, as: UTF8.self)
    if first <= 32 || last <= 32 || first >= 128 || last >= 128 {
      return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return text
  }

  static func separator(_ header: String) -> Character {
    header.contains("\t") ? "\t" : header.contains(";") ? ";" : header.contains("|") ? "|" : ","
  }

  convenience init(header: String, defaultPounds: Bool, mapping: [String]? = nil) throws {
    let separator = Self.separator(header)
    let labels = try Self.fields(header, delimiter: separator)
    try self.init(
      labels: labels, delimiter: separator, defaultPounds: defaultPounds, mapping: mapping)
  }

  init(
    labels: [String], delimiter: Character, defaultPounds: Bool, mapping: [String]? = nil
  ) throws {
    guard let sepByte = delimiter.asciiValue else {
      throw DatabaseError(errorDescription: "Unsupported CSV delimiter.")
    }
    guard mapping == nil || mapping?.count == labels.count else {
      throw DatabaseError(errorDescription: "The file columns changed. Choose the file again.")
    }
    self.delimiter = delimiter
    separatorByte = sepByte
    localTimeZone = .current
    lazyFormats = Array(repeating: nil, count: Self.formatPatterns.count)
    let names = (mapping ?? labels).map {
      $0.lowercased().filter { $0.isLetter || $0.isNumber }
    }
    let isHevy = names.contains("starttime") && names.contains("exercisetitle")
    let aliases = [
      "starttime": "date", "start": "date", "started": "date", "datetime": "date",
      "timestamp": "date", "workoutdate": "date", "day": "date",
      "end": "endtime", "ended": "endtime",
      "title": "workoutname", "workout": "workoutname", "session": "workoutname",
      "routine": "workoutname", "sessionname": "workoutname",
      "exercise": "exercisename", "exercisetitle": "exercisename", "movement": "exercisename",
      "lift": "exercisename", "repetitions": "reps", "repcount": "reps",
      "setcount": "sets", "kg": "weightkg", "lbs": "weightlbs", "lb": "weightlb",
      "load": "weight", "loadkg": "weightkg", "loadlbs": "weightlbs",
      "weightunit": "unit", "units": "unit", "durationseconds": "seconds",
    ]
    var map = [String: Int]()
    for (index, name) in names.enumerated() where !name.isEmpty {
      let key = aliases[name] ?? name
      guard map[key] == nil else {
        throw DatabaseError(errorDescription: "Duplicate column: " + name)
      }
      map[key] = index
    }
    columns = map
    let required = (map.values.max() ?? 0) + 1
    requiredFields = required
    hevy = isHevy
    let weights = ["weightkg", "weightlbs", "weightlb", "weight"].filter { map[$0] != nil }
    guard let dIndex = map["date"], let exIndex = map["exercisename"],
      map["reps"] != nil || map["seconds"] != nil, weights.count <= 1
    else {
      throw DatabaseError(
        errorDescription: "Use date, exercise and reps or seconds columns, or try Read as Notes.")
    }
    dateIndex = dIndex
    endTimeIndex = map["endtime"]
    durationIndex = map["duration"]
    workoutIndex = map["workoutname"]
    exerciseIndex = exIndex
    weightIndex = weights.first.flatMap { map[$0] }
    repsIndex = map["reps"]
    secondsIndex = map["seconds"]
    unitIndex = map["unit"]
    setsIndex = map["sets"]
    usesRawWeight = weights.first == "weight"
    pounds =
      weights.first == "weight"
      ? defaultPounds : weights.first == "weightlb" || weights.first == "weightlbs"
    var used = Array(repeating: false, count: required)
    for key in [
      "date", "endtime", "duration", "workoutname", "exercisename", "weightkg", "weightlbs",
      "weightlb", "weight", "reps", "seconds", "unit", "sets",
    ] {
      if let idx = map[key] { used[idx] = true }
    }
    usedColumns = used
    fieldRanges = Array(repeating: (start: 0, end: 0, inRowBytes: false), count: required)
    fieldValues = Array(repeating: "", count: required)
  }

  private func sessionKey() -> String {
    (hevy ? "hevy" : "strong") + "|" + lastDate + "|" + lastWorkout
  }

  func session() -> HistoryRecord? {
    guard !lifts.isEmpty else { return nil }
    var hasher = SHA256()
    var key = sessionKey()
    key.withUTF8 { buffer in
      hasher.update(bufferPointer: UnsafeRawBufferPointer(buffer))
    }
    let digest = hasher.finalize()
    var bytes = (
      UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0),
      UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0), UInt8(0)
    )
    withUnsafeMutableBytes(of: &bytes) { dest in
      digest.withUnsafeBytes { src in
        dest.copyMemory(from: UnsafeRawBufferPointer(rebasing: src.prefix(16)))
      }
    }
    return HistoryRecord(
      id: UUID(uuid: bytes), name: title, started: start, ended: end, exercises: lifts)
  }

  func append(_ line: String) throws -> HistoryRecord? {
    if let result = try line.utf8.withContiguousStorageIfAvailable({ try append(utf8: $0) }) {
      return result
    }
    var copy = line
    return try copy.withUTF8 { try append(utf8: $0) }
  }

  private static let pow10: [Double] = [
    1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11,
    1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22,
  ]

  private static func isASCIIWhitespace(_ b: UInt8) -> Bool {
    b == 32 || b == 9 || b == 10 || b == 11 || b == 12 || b == 13
  }

  private static func trimSlice(
    _ buffer: UnsafeBufferPointer<UInt8>, start: Int, end: Int
  ) -> (slice: UnsafeBufferPointer<UInt8>, needsUnicodeTrim: Bool) {
    var s = start
    var e = end
    while s < e && isASCIIWhitespace(buffer[s]) { s += 1 }
    while e > s && isASCIIWhitespace(buffer[e - 1]) { e -= 1 }
    if s == e {
      return (UnsafeBufferPointer(rebasing: buffer[s..<s]), false)
    }
    let first = buffer[s]
    let last = buffer[e - 1]
    let needsUnicode = (first < 32) || (last < 32) || first >= 128 || last >= 128
    return (UnsafeBufferPointer(rebasing: buffer[s..<e]), needsUnicode)
  }

  private static func bytesEqual(_ a: UnsafeBufferPointer<UInt8>, _ b: [UInt8]) -> Bool {
    guard a.count == b.count else { return false }
    if a.count == 0 { return true }
    return b.withUnsafeBufferPointer { bb in
      memcmp(a.baseAddress!, bb.baseAddress!, a.count) == 0
    }
  }

  private static func assignBytes(_ dst: inout [UInt8], from src: UnsafeBufferPointer<UInt8>) {
    dst.removeAll(keepingCapacity: true)
    if src.count > 0 { dst.append(contentsOf: src) }
  }

  private static func decodeTrimmed(_ slice: UnsafeBufferPointer<UInt8>, needsUnicodeTrim: Bool)
    throws -> String
  {
    if slice.count == 0 { return "" }
    guard let decoded = String(bytes: slice, encoding: .utf8) else {
      throw DatabaseError(errorDescription: "Use UTF-8 text.")
    }
    return needsUnicodeTrim ? decoded.trimmingCharacters(in: .whitespacesAndNewlines) : decoded
  }

  private static func validateUTF8(_ slice: UnsafeBufferPointer<UInt8>) throws {
    guard String(bytes: slice, encoding: .utf8) != nil else {
      throw DatabaseError(errorDescription: "Use UTF-8 text.")
    }
  }

  private static func parseDouble(
    _ slice: UnsafeBufferPointer<UInt8>, needsUnicodeTrim: Bool, allowCommaDecimal: Bool
  ) throws -> Double? {
    if slice.count == 0 { return 0 }
    if !needsUnicodeTrim {
      var mantissa: UInt64 = 0
      var digits = 0
      var fracDigits = 0
      var seenDot = false
      var asciiOnly = true
      var fastOK = true
      for i in 0..<slice.count {
        let b = slice[i]
        if b >= 128 {
          asciiOnly = false
          fastOK = false
          break
        }
        if b >= 48 && b <= 57 {
          if digits < 15 {
            mantissa = mantissa * 10 + UInt64(b - 48)
          } else {
            fastOK = false
          }
          digits += 1
          if seenDot { fracDigits += 1 }
        } else if (b == 46 || (allowCommaDecimal && b == 44)) && !seenDot {
          seenDot = true
        } else {
          fastOK = false
        }
      }
      if fastOK && digits > 0 && digits <= 15 && fracDigits <= 22 {
        return fracDigits == 0 ? Double(mantissa) : Double(mantissa) / pow10[fracDigits]
      }
      if !asciiOnly { try validateUTF8(slice) }
    }
    let text = try decodeTrimmed(slice, needsUnicodeTrim: needsUnicodeTrim)
    if text.isEmpty { return 0 }
    let normalized =
      allowCommaDecimal && text.contains(",") ? text.replacingOccurrences(of: ",", with: ".") : text
    return Double(normalized)
  }

  private static func parseOptionalDouble(
    _ slice: UnsafeBufferPointer<UInt8>, needsUnicodeTrim: Bool
  ) throws -> Double? {
    if slice.count == 0 { return nil }
    if needsUnicodeTrim {
      let text = try decodeTrimmed(slice, needsUnicodeTrim: true)
      return text.isEmpty ? nil : Double(text)
    }
    return try parseDouble(slice, needsUnicodeTrim: false, allowCommaDecimal: false)
  }

  private static func parseInt(
    _ slice: UnsafeBufferPointer<UInt8>, needsUnicodeTrim: Bool
  ) throws -> Int? {
    guard slice.count > 0 else { return nil }
    if !needsUnicodeTrim {
      var value = 0
      var ok = true
      var hasNonASCII = false
      for i in 0..<slice.count {
        let b = slice[i]
        if b >= 128 {
          hasNonASCII = true
          ok = false
          break
        }
        if b >= 48 && b <= 57 {
          let (m, mo) = value.multipliedReportingOverflow(by: 10)
          let (a, ao) = m.addingReportingOverflow(Int(b - 48))
          if mo || ao { ok = false } else { value = a }
        } else {
          ok = false
        }
      }
      if ok { return value }
      if hasNonASCII { try validateUTF8(slice) }
    }
    let text = try decodeTrimmed(slice, needsUnicodeTrim: needsUnicodeTrim)
    return Int(text)
  }

  private static func parseUnit(
    _ slice: UnsafeBufferPointer<UInt8>, needsUnicodeTrim: Bool, usesRawWeight: Bool, pounds: Bool
  ) throws -> Bool {
    guard slice.count > 0 else { return pounds }
    if !needsUnicodeTrim {
      for i in 0..<slice.count {
        if slice[i] >= 128 {
          try validateUTF8(slice)
          throw invalidRow
        }
      }
      func lower(_ b: UInt8) -> UInt8 { b >= 65 && b <= 90 ? b + 32 : b }
      switch slice.count {
      case 2:
        let a = lower(slice[0])
        let b = lower(slice[1])
        if a == 107 && b == 103 { return usesRawWeight ? false : pounds }
        if a == 108 && b == 98 { return usesRawWeight ? true : pounds }
      case 3:
        let a = lower(slice[0])
        let b = lower(slice[1])
        let c = lower(slice[2])
        if a == 107 && b == 103 && c == 115 { return usesRawWeight ? false : pounds }
        if a == 108 && b == 98 && c == 115 { return usesRawWeight ? true : pounds }
      default:
        break
      }
      throw invalidRow
    }
    let text = try decodeTrimmed(slice, needsUnicodeTrim: true)
    if text.isEmpty { return pounds }
    switch text.lowercased() {
    case "kg", "kgs": return usesRawWeight ? false : pounds
    case "lb", "lbs": return usesRawWeight ? true : pounds
    default: throw invalidRow
    }
  }

  private static func validateIgnoredQuotedField(
    _ input: UnsafeBufferPointer<UInt8>, start: Int, end: Int
  ) throws {
    var temp = [UInt8]()
    temp.reserveCapacity(end - start)
    var q = false
    var i = start
    while i < end {
      let b = input[i]
      i += 1
      if b == 34 {
        if q && i < end && input[i] == 34 {
          i += 1
        } else {
          q.toggle()
          continue
        }
      }
      temp.append(b)
    }
    guard temp.withUnsafeBufferPointer({ String(bytes: $0, encoding: .utf8) != nil }) else {
      throw DatabaseError(errorDescription: "Use UTF-8 text.")
    }
  }

  func append(utf8 input: UnsafeBufferPointer<UInt8>) throws -> HistoryRecord? {
    var endOffset = input.count
    while endOffset > 0 && (input[endOffset - 1] == 10 || input[endOffset - 1] == 13) {
      endOffset -= 1
    }
    var rowBytesDirty = false
    var quoted = false
    var rawStart = 0
    var unescapedStart = 0
    var fieldHasQuotes = false
    var currentHasNonASCII = false
    var fieldIndex = 0
    var index = 0
    let required = requiredFields
    while index < endOffset {
      let byte = input[index]
      index += 1
      if byte == 34 {
        let isUsed = fieldIndex < required && usedColumns[fieldIndex]
        if !fieldHasQuotes {
          fieldHasQuotes = true
          if isUsed {
            if !rowBytesDirty {
              rowBytes.removeAll(keepingCapacity: true)
              rowBytesDirty = true
            }
            unescapedStart = rowBytes.count
            let prefixEnd = index - 1
            if prefixEnd > rawStart {
              rowBytes.append(contentsOf: UnsafeBufferPointer(rebasing: input[rawStart..<prefixEnd]))
            }
          }
        }
        if quoted && index < endOffset && input[index] == 34 {
          index += 1
          if isUsed { rowBytes.append(34) }
        } else {
          quoted.toggle()
        }
        continue
      } else if byte == separatorByte && !quoted {
        let rawEnd = index - 1
        if fieldIndex < required && usedColumns[fieldIndex] {
          if fieldHasQuotes {
            fieldRanges[fieldIndex] = (unescapedStart, rowBytes.count, true)
          } else {
            fieldRanges[fieldIndex] = (rawStart, rawEnd, false)
          }
        } else if currentHasNonASCII {
          if fieldHasQuotes {
            try Self.validateIgnoredQuotedField(input, start: rawStart, end: rawEnd)
          } else {
            try Self.validateUTF8(UnsafeBufferPointer(rebasing: input[rawStart..<rawEnd]))
          }
        }
        rawStart = index
        fieldHasQuotes = false
        currentHasNonASCII = false
        fieldIndex += 1
        continue
      }
      if byte >= 128 { currentHasNonASCII = true }
      if fieldHasQuotes && fieldIndex < required && usedColumns[fieldIndex] {
        rowBytes.append(byte)
      }
    }
    guard !quoted else { throw DatabaseError(errorDescription: "Unclosed CSV quote.") }
    if fieldIndex < required && usedColumns[fieldIndex] {
      if fieldHasQuotes {
        fieldRanges[fieldIndex] = (unescapedStart, rowBytes.count, true)
      } else {
        fieldRanges[fieldIndex] = (rawStart, endOffset, false)
      }
    } else if currentHasNonASCII {
      if fieldHasQuotes {
        try Self.validateIgnoredQuotedField(input, start: rawStart, end: endOffset)
      } else {
        try Self.validateUTF8(UnsafeBufferPointer(rebasing: input[rawStart..<endOffset]))
      }
    }
    guard fieldIndex + 1 >= required else { throw Self.invalidRow }

    return try rowBytes.withUnsafeBufferPointer { rowBuf in
      func sliceFor(_ column: Int) -> (slice: UnsafeBufferPointer<UInt8>, needsUnicodeTrim: Bool) {
        let range = fieldRanges[column]
        let source = range.inRowBytes ? rowBuf : input
        return Self.trimSlice(source, start: range.start, end: range.end)
      }

      let allowCommaDecimal = delimiter != ","
      let kg: Double
      if let weightIndex {
        let w = sliceFor(weightIndex)
        guard
          let parsedWeight = try Self.parseDouble(
            w.slice, needsUnicodeTrim: w.needsUnicodeTrim, allowCommaDecimal: allowCommaDecimal),
          (0...100_000).contains(parsedWeight)
        else { throw Self.invalidRow }
        kg = parsedWeight
      } else {
        kg = 0
      }

      let repsParsed: Double?
      if let repsIndex {
        let r = sliceFor(repsIndex)
        repsParsed = try Self.parseOptionalDouble(r.slice, needsUnicodeTrim: r.needsUnicodeTrim)
      } else {
        repsParsed = nil
      }
      let amount: Double?
      if let repsParsed, repsParsed != 0 {
        amount = repsParsed
      } else if let secondsIndex {
        let s = sliceFor(secondsIndex)
        amount = try Self.parseOptionalDouble(s.slice, needsUnicodeTrim: s.needsUnicodeTrim)
      } else {
        amount = repsParsed
      }
      guard let count = amount, (1...9999).contains(count), count.rounded() == count else {
        throw Self.invalidRow
      }

      let copies: Int
      if let setsIndex {
        let st = sliceFor(setsIndex)
        guard let parsedSets = try Self.parseInt(st.slice, needsUnicodeTrim: st.needsUnicodeTrim)
        else { throw Self.invalidRow }
        copies = parsedSets
      } else {
        copies = 1
      }
      guard (1...50).contains(copies) else { throw Self.invalidRow }

      let usePounds: Bool
      if let unitIndex {
        let u = sliceFor(unitIndex)
        usePounds = try Self.parseUnit(
          u.slice, needsUnicodeTrim: u.needsUnicodeTrim, usesRawWeight: usesRawWeight,
          pounds: pounds)
      } else {
        usePounds = pounds
      }

      let d = sliceFor(dateIndex)
      let rawDateMatch = !lastDate.isEmpty && Self.bytesEqual(d.slice, lastDateBytes)
      let decodedDate: String?
      let dateMatchesCache: Bool
      if rawDateMatch {
        decodedDate = lastDate
        dateMatchesCache = true
      } else if d.needsUnicodeTrim {
        let trimmed = try Self.decodeTrimmed(d.slice, needsUnicodeTrim: true)
        decodedDate = trimmed
        dateMatchesCache = !lastDate.isEmpty && trimmed == lastDate
      } else {
        decodedDate = nil
        dateMatchesCache = false
      }
      let sameDate = !lifts.isEmpty && dateMatchesCache

      let wField = workoutIndex.map { sliceFor($0) }
      let decodedWorkout: String?
      let workoutMatchesCache: Bool
      if let wField {
        if wField.slice.count == 0 {
          decodedWorkout = "Workout"
          workoutMatchesCache = lastWorkoutBytes == Self.defaultWorkoutBytes
        } else if !lastWorkout.isEmpty && Self.bytesEqual(wField.slice, lastWorkoutBytes) {
          decodedWorkout = lastWorkout
          workoutMatchesCache = true
        } else if wField.needsUnicodeTrim {
          let raw = try Self.decodeTrimmed(wField.slice, needsUnicodeTrim: true)
          let resolved = raw.isEmpty ? "Workout" : raw
          decodedWorkout = resolved
          workoutMatchesCache =
            raw.isEmpty
            ? lastWorkoutBytes == Self.defaultWorkoutBytes
            : (!lastWorkout.isEmpty && resolved == lastWorkout)
        } else {
          decodedWorkout = nil
          workoutMatchesCache = false
        }
      } else {
        decodedWorkout = "Workout"
        workoutMatchesCache = lastWorkoutBytes == Self.defaultWorkoutBytes
      }
      let sameWorkout = !lifts.isEmpty && workoutMatchesCache
      let sameSession = sameDate && sameWorkout && !lifts.isEmpty

      let boundaryColumn = endTimeIndex ?? durationIndex
      let bField = boundaryColumn.map { sliceFor($0) }
      if sameSession {
        if let bField {
          if !Self.bytesEqual(bField.slice, sessionEndBytes) {
            if bField.needsUnicodeTrim {
              let boundaryText = try Self.decodeTrimmed(bField.slice, needsUnicodeTrim: true)
              guard boundaryText == sessionEnd else {
                throw DatabaseError(errorDescription: "Inconsistent workout end time or duration.")
              }
            } else {
              throw DatabaseError(errorDescription: "Inconsistent workout end time or duration.")
            }
          }
        } else if !sessionEndBytes.isEmpty {
          throw DatabaseError(errorDescription: "Inconsistent workout end time or duration.")
        }
      }

      var finished: HistoryRecord?
      if !sameSession {
        let dateString: String
        if let decodedDate {
          dateString = decodedDate
        } else {
          dateString = try Self.decodeTrimmed(d.slice, needsUnicodeTrim: d.needsUnicodeTrim)
        }
        let workoutString: String
        if let decodedWorkout {
          workoutString = decodedWorkout
        } else if let wField {
          let decoded = try Self.decodeTrimmed(
            wField.slice, needsUnicodeTrim: wField.needsUnicodeTrim)
          workoutString = decoded.isEmpty ? "Workout" : decoded
        } else {
          workoutString = "Workout"
        }
        let boundaryString: String
        let boundaryMatchesCache: Bool
        if let bField {
          if Self.bytesEqual(bField.slice, sessionEndBytes) {
            boundaryMatchesCache = true
            boundaryString = sessionEnd
          } else {
            boundaryMatchesCache = false
            boundaryString = try Self.decodeTrimmed(
              bField.slice, needsUnicodeTrim: bField.needsUnicodeTrim)
          }
        } else {
          boundaryMatchesCache = sessionEndBytes.isEmpty
          boundaryString = ""
        }
        let parsedStart: Date
        if dateMatchesCache && !lastDate.isEmpty {
          parsedStart = start
        } else if let s = parseDate(dateString) {
          parsedStart = s
        } else {
          throw Self.invalidRow
        }
        let parsedEnd: Date
        if endTimeIndex != nil {
          if let e = parseDate(boundaryString) {
            parsedEnd = e
          } else {
            throw Self.invalidRow
          }
        } else if durationIndex == nil {
          parsedEnd = parsedStart
        } else {
          let sec: Double?
          if !bField!.needsUnicodeTrim {
            sec = Self.seconds(utf8: bField!.slice)
          } else {
            sec = Self.seconds(boundaryString)
          }
          guard let sec else { throw Self.invalidRow }
          parsedEnd = parsedStart.addingTimeInterval(sec)
        }
        finished = session()
        if !dateMatchesCache || lastDate.isEmpty {
          lastDate = dateString
          lastDateBytes.removeAll(keepingCapacity: true)
          if d.needsUnicodeTrim {
            lastDateBytes.append(contentsOf: dateString.utf8)
          } else {
            lastDateBytes.append(contentsOf: d.slice)
          }
        }
        if !workoutMatchesCache || lastWorkout.isEmpty {
          lastWorkout = workoutString
          lastWorkoutBytes.removeAll(keepingCapacity: true)
          if let wField, !wField.needsUnicodeTrim && !wField.slice.isEmpty {
            lastWorkoutBytes.append(contentsOf: wField.slice)
          } else {
            lastWorkoutBytes.append(contentsOf: workoutString.utf8)
          }
        }
        if !boundaryMatchesCache {
          sessionEnd = boundaryString
          sessionEndBytes.removeAll(keepingCapacity: true)
          if let bField, !bField.needsUnicodeTrim {
            sessionEndBytes.append(contentsOf: bField.slice)
          } else {
            sessionEndBytes.append(contentsOf: boundaryString.utf8)
          }
        }
        title = workoutString
        start = parsedStart
        end = parsedEnd
        lifts.removeAll(keepingCapacity: true)
      }

      let ex = sliceFor(exerciseIndex)
      let exerciseName: String
      if !lastExerciseBytes.isEmpty && Self.bytesEqual(ex.slice, lastExerciseBytes) {
        exerciseName = lastExercise
      } else {
        exerciseName = try Self.decodeTrimmed(ex.slice, needsUnicodeTrim: ex.needsUnicodeTrim)
        lastExercise = exerciseName
        lastExerciseBytes.removeAll(keepingCapacity: true)
        if ex.needsUnicodeTrim {
          lastExerciseBytes.append(contentsOf: exerciseName.utf8)
        } else {
          lastExerciseBytes.append(contentsOf: ex.slice)
        }
      }
      let entry = HistoryRecord.Lift.SetValue(
        kg: kg / (usePounds ? 2.20462262185 : 1), reps: Int(count))
      if lifts.last?.name != exerciseName {
        guard lifts.count < 80 else { throw Self.invalidRow }
        lifts.append(.init(name: exerciseName, sets: []))
      }
      guard lifts[lifts.count - 1].sets.count + copies <= 50 else { throw Self.invalidRow }
      lifts[lifts.count - 1].sets.append(contentsOf: repeatElement(entry, count: copies))
      return finished
    }
  }

  func append(fields: [String]) throws -> HistoryRecord? {
    guard fields.count >= requiredFields else { throw Self.invalidRow }
    let rawWeight = weightIndex.map { fields[$0] } ?? ""
    let weightText =
      delimiter == "," || !rawWeight.contains(",")
      ? rawWeight : rawWeight.replacingOccurrences(of: ",", with: ".")
    guard let kg = Double(weightText.isEmpty ? "0" : weightText), (0...100_000).contains(kg) else {
      throw Self.invalidRow
    }
    let repsText = repsIndex.map { fields[$0] } ?? ""
    let repsParsed = repsText.isEmpty ? nil : Double(repsText)
    let amount: Double?
    if let repsParsed, repsParsed != 0 {
      amount = repsParsed
    } else if let secondsIndex {
      amount = Double(fields[secondsIndex])
    } else {
      amount = repsParsed
    }
    guard let count = amount, (1...9999).contains(count), count.rounded() == count else {
      throw Self.invalidRow
    }
    let copies: Int
    if let setsIndex {
      guard let parsedSets = Int(fields[setsIndex]) else { throw Self.invalidRow }
      copies = parsedSets
    } else {
      copies = 1
    }
    let rawWorkout = workoutIndex.map { fields[$0] } ?? ""
    return try appendParsed(
      date: fields[dateIndex],
      workout: rawWorkout,
      endTime: endTimeIndex.map { fields[$0] } ?? "",
      duration: durationIndex.map { fields[$0] } ?? "",
      exercise: fields[exerciseIndex],
      weight: kg,
      reps: Int(count),
      unit: unitIndex.map { fields[$0] } ?? "",
      copies: copies)
  }

  func appendParsed(
    date: String, workout: String, endTime: String, duration: String,
    exercise: String, weight: Double, reps: Int, unit: String, copies: Int
  ) throws -> HistoryRecord? {
    let name = workout.isEmpty ? "Workout" : workout
    let boundary = endTimeIndex != nil ? endTime : duration
    let sameSession = date == lastDate && name == lastWorkout && !lifts.isEmpty
    guard !sameSession || boundary == sessionEnd else {
      throw DatabaseError(errorDescription: "Inconsistent workout end time or duration.")
    }
    guard (0...100_000).contains(weight), (1...9999).contains(reps), (1...50).contains(copies) else {
      throw Self.invalidRow
    }
    let usePounds: Bool
    if unit.isEmpty {
      usePounds = pounds
    } else {
      let lowered = unit.lowercased()
      switch lowered {
      case "kg", "kgs": usePounds = usesRawWeight ? false : pounds
      case "lb", "lbs": usePounds = usesRawWeight ? true : pounds
      default: throw Self.invalidRow
      }
    }
    var finished: HistoryRecord?
    if !sameSession {
      finished = session()
      lastDate = date
      lastDateBytes.removeAll(keepingCapacity: true)
      lastDateBytes.append(contentsOf: date.utf8)
      lastWorkout = name
      lastWorkoutBytes.removeAll(keepingCapacity: true)
      lastWorkoutBytes.append(contentsOf: name.utf8)
      sessionEnd = boundary
      sessionEndBytes.removeAll(keepingCapacity: true)
      sessionEndBytes.append(contentsOf: boundary.utf8)
      title = name
      lifts.removeAll(keepingCapacity: true)
      guard let parsed = parseDate(date) else { throw Self.invalidRow }
      start = parsed
      if endTimeIndex != nil {
        guard let parsedEnd = parseDate(endTime) else { throw Self.invalidRow }
        end = parsedEnd
      } else {
        guard let seconds = durationIndex == nil ? 0 : Self.seconds(duration) else {
          throw Self.invalidRow
        }
        end = start.addingTimeInterval(seconds)
      }
    }
    let entry = HistoryRecord.Lift.SetValue(
      kg: weight / (usePounds ? 2.20462262185 : 1), reps: reps)
    if lifts.last?.name != exercise {
      guard lifts.count < 80 else { throw Self.invalidRow }
      lifts.append(.init(name: exercise, sets: []))
      lastExercise = exercise
      lastExerciseBytes.removeAll(keepingCapacity: true)
      lastExerciseBytes.append(contentsOf: exercise.utf8)
    }
    guard lifts[lifts.count - 1].sets.count + copies <= 50 else { throw Self.invalidRow }
    lifts[lifts.count - 1].sets.append(contentsOf: repeatElement(entry, count: copies))
    return finished
  }

  static func seconds(utf8 bytes: UnsafeBufferPointer<UInt8>) -> Double? {
    let count = bytes.count
    guard count > 0 else { return nil }
    func parse1to3Digits(_ pos: inout Int) -> Int? {
      var value = 0
      var digits = 0
      while pos < count && digits < 3 {
        let b = bytes[pos]
        guard b >= 48 && b <= 57 else { break }
        value = value * 10 + Int(b - 48)
        digits += 1
        pos += 1
      }
      return digits > 0 ? value : nil
    }
    var pos = 0
    var hours = 0
    var minutes = 0
    var secs = 0
    if let h = parse1to3Digits(&pos), pos < count, bytes[pos] == 104 {
      hours = h
      pos += 1
      while pos < count && isASCIIWhitespace(bytes[pos]) { pos += 1 }
    } else {
      pos = 0
    }
    let mStart = pos
    if let m = parse1to3Digits(&pos), pos < count, bytes[pos] == 109 {
      minutes = m
      pos += 1
      while pos < count && isASCIIWhitespace(bytes[pos]) { pos += 1 }
    } else {
      pos = mStart
    }
    let sStart = pos
    if let s = parse1to3Digits(&pos), pos < count, bytes[pos] == 115 {
      secs = s
      pos += 1
    } else {
      pos = sStart
    }
    if pos == count {
      return Double(hours * 3600 + minutes * 60 + secs)
    }
    pos = 0
    if let h = parse1to3Digits(&pos),
      pos + 6 == count,
      bytes[pos] == 58,
      bytes[pos + 1] >= 48 && bytes[pos + 1] <= 53,
      bytes[pos + 2] >= 48 && bytes[pos + 2] <= 57,
      bytes[pos + 3] == 58,
      bytes[pos + 4] >= 48 && bytes[pos + 4] <= 53,
      bytes[pos + 5] >= 48 && bytes[pos + 5] <= 57
    {
      let m = Int(bytes[pos + 1] - 48) * 10 + Int(bytes[pos + 2] - 48)
      let s = Int(bytes[pos + 4] - 48) * 10 + Int(bytes[pos + 5] - 48)
      return Double(h * 3600 + m * 60 + s)
    }
    var hasNonASCII = false
    for i in 0..<count where bytes[i] >= 0x80 {
      hasNonASCII = true
      break
    }
    if hasNonASCII, let text = String(bytes: bytes, encoding: .utf8) {
      return secondsUnicode(text)
    }
    return nil
  }

  private static func secondsUnicode(_ duration: String) -> Double? {
    let scalars = Array(duration.unicodeScalars)
    let count = scalars.count
    guard count > 0 else { return nil }
    func parse1to3Digits(_ pos: inout Int) -> Int? {
      var value = 0
      var digits = 0
      while pos < count && digits < 3 {
        let v = scalars[pos].value
        guard v >= 48 && v <= 57 else { break }
        value = value * 10 + Int(v - 48)
        digits += 1
        pos += 1
      }
      return digits > 0 ? value : nil
    }
    var pos = 0
    var hours = 0
    var minutes = 0
    var secs = 0
    if let h = parse1to3Digits(&pos), pos < count, scalars[pos].value == 104 {
      hours = h
      pos += 1
      while pos < count && scalars[pos].properties.isWhitespace { pos += 1 }
    } else {
      pos = 0
    }
    let mStart = pos
    if let m = parse1to3Digits(&pos), pos < count, scalars[pos].value == 109 {
      minutes = m
      pos += 1
      while pos < count && scalars[pos].properties.isWhitespace { pos += 1 }
    } else {
      pos = mStart
    }
    let sStart = pos
    if let s = parse1to3Digits(&pos), pos < count, scalars[pos].value == 115 {
      secs = s
      pos += 1
    } else {
      pos = sStart
    }
    guard pos == count else { return nil }
    return Double(hours * 3600 + minutes * 60 + secs)
  }

  static func seconds(_ duration: String) -> Double? {
    if let result = duration.utf8.withContiguousStorageIfAvailable({ seconds(utf8: $0) }) {
      return result
    }
    var copy = duration
    return copy.withUTF8 { seconds(utf8: $0) }
  }

  private static let invalidRow = DatabaseError(
    errorDescription:
      "Check CSV dates, duration, weight and reps. Only strength and timed sets are supported.")
}
