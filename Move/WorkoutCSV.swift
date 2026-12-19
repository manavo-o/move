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
  private var fieldRanges = [(Int, Int)]()
  private var fieldValues = [String]()
  private var lastDate = ""
  private var lastWorkout = ""
  private var sessionEnd = ""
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

  private func parseFastASCII(_ text: String) -> Date? {
    text.utf8.withContiguousStorageIfAvailable { buffer -> Date? in
      let count = buffer.count
      guard count == 10 || count == 16 || count == 19 || count == 20 || count == 22 || count == 24
        || count == 25
      else { return nil }
      guard buffer[4] == 45, buffer[7] == 45,
        let year = Self.parse4(buffer, 0), (1900...2100).contains(year),
        let month = Self.parse2(buffer, 5), (1...12).contains(month),
        let day = Self.parse2(buffer, 8), (1...Self.daysInMonth(year, month)).contains(day)
      else { return nil }
      if count == 10 {
        return resolveLocalDate(year: year, month: month, day: day, hour: 0, minute: 0, second: 0)
      }
      let separator = buffer[10]
      guard buffer[13] == 58,
        let hour = Self.parse2(buffer, 11), (0...23).contains(hour),
        let minute = Self.parse2(buffer, 14), (0...59).contains(minute)
      else { return nil }
      if count == 16 {
        guard separator == 32 else { return nil }
        return resolveLocalDate(
          year: year, month: month, day: day, hour: hour, minute: minute, second: 0)
      }
      guard buffer[16] == 58,
        let second = Self.parse2(buffer, 17), (0...59).contains(second)
      else { return nil }
      if count == 19 {
        guard separator == 32 else { return nil }
        return resolveLocalDate(
          year: year, month: month, day: day, hour: hour, minute: minute, second: second)
      }
      guard separator == 84 else { return nil }
      let utcSeconds =
        Double(Self.daysFromCivil(year: year, month: month, day: day) * 86400)
        + Double(hour * 3600 + minute * 60 + second)
      if count == 20 {
        guard buffer[19] == 90 else { return nil }
        return Date(timeIntervalSince1970: utcSeconds)
      }
      let signByte = buffer[19]
      guard signByte == 43 || signByte == 45,
        let tzHour = Self.parse2(buffer, 20), (0...14).contains(tzHour)
      else { return nil }
      let tzMinute: Int
      if count == 22 {
        tzMinute = 0
      } else if count == 24 {
        guard let m = Self.parse2(buffer, 22), (0...59).contains(m) else { return nil }
        tzMinute = m
      } else {
        guard buffer[22] == 58,
          let m = Self.parse2(buffer, 23), (0...59).contains(m)
        else { return nil }
        tzMinute = m
      }
      let offsetSeconds = Double(tzHour * 3600 + tzMinute * 60) * (signByte == 43 ? 1 : -1)
      return Date(timeIntervalSince1970: utcSeconds - offsetSeconds)
    } ?? nil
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

  func append(utf8 input: UnsafeBufferPointer<UInt8>) throws -> HistoryRecord? {
    var endOffset = input.count
    while endOffset > 0 && (input[endOffset - 1] == 10 || input[endOffset - 1] == 13) {
      endOffset -= 1
    }
    rowBytes.removeAll(keepingCapacity: true)
    if rowBytes.capacity < endOffset { rowBytes.reserveCapacity(endOffset) }
    fieldRanges.removeAll(keepingCapacity: true)
    var quoted = false
    var fieldStart = 0
    var index = 0
    var currentHasNonASCII = false
    var fieldIndex = 0
    while index < endOffset {
      let byte = input[index]
      index += 1
      if byte == 34 {
        if quoted && index < endOffset && input[index] == 34 {
          index += 1
        } else {
          quoted.toggle()
          continue
        }
      } else if byte == separatorByte && !quoted {
        let fieldEnd = rowBytes.count
        if fieldIndex < requiredFields && !usedColumns[fieldIndex] && currentHasNonASCII {
          guard
            rowBytes[fieldStart..<fieldEnd].withUnsafeBufferPointer({
              String(bytes: $0, encoding: .utf8) != nil
            })
          else {
            throw DatabaseError(errorDescription: "Use UTF-8 text.")
          }
        } else if fieldIndex >= requiredFields && currentHasNonASCII {
          guard
            rowBytes[fieldStart..<fieldEnd].withUnsafeBufferPointer({
              String(bytes: $0, encoding: .utf8) != nil
            })
          else {
            throw DatabaseError(errorDescription: "Use UTF-8 text.")
          }
        }
        fieldRanges.append((fieldStart, fieldEnd))
        fieldStart = fieldEnd
        currentHasNonASCII = false
        fieldIndex += 1
        continue
      }
      if byte >= 128 { currentHasNonASCII = true }
      rowBytes.append(byte)
    }
    guard !quoted else { throw DatabaseError(errorDescription: "Unclosed CSV quote.") }
    let finalEnd = rowBytes.count
    if (fieldIndex >= requiredFields || !usedColumns[fieldIndex]) && currentHasNonASCII {
      guard
        rowBytes[fieldStart..<finalEnd].withUnsafeBufferPointer({
          String(bytes: $0, encoding: .utf8) != nil
        })
      else {
        throw DatabaseError(errorDescription: "Use UTF-8 text.")
      }
    }
    fieldRanges.append((fieldStart, finalEnd))
    guard fieldRanges.count >= requiredFields else { throw Self.invalidRow }
    try rowBytes.withUnsafeBufferPointer { buffer in
      for i in 0..<requiredFields where usedColumns[i] {
        let (s, e) = fieldRanges[i]
        if s == e {
          fieldValues[i] = ""
          continue
        }
        let slice = UnsafeBufferPointer(rebasing: buffer[s..<e])
        guard let decoded = String(bytes: slice, encoding: .utf8) else {
          throw DatabaseError(errorDescription: "Use UTF-8 text.")
        }
        let first = buffer[s]
        let last = buffer[e - 1]
        if first <= 32 || last <= 32 || first >= 128 || last >= 128 {
          fieldValues[i] = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
          fieldValues[i] = decoded
        }
      }
    }
    return try append(fields: fieldValues)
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
      lastWorkout = name
      sessionEnd = boundary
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
    }
    guard lifts[lifts.count - 1].sets.count + copies <= 50 else { throw Self.invalidRow }
    lifts[lifts.count - 1].sets.append(contentsOf: repeatElement(entry, count: copies))
    return finished
  }

  static func seconds(_ duration: String) -> Double? {
    if let match = duration.wholeMatch(
      of: /(?:([0-9]{1,3})h\s*)?(?:([0-9]{1,3})m\s*)?(?:([0-9]{1,3})s)?/), !duration.isEmpty
    {
      return Double(match.1 ?? "0")! * 3600 + Double(match.2 ?? "0")! * 60 + Double(match.3 ?? "0")!
    }
    if let match = duration.wholeMatch(of: /([0-9]{1,3}):([0-5][0-9]):([0-5][0-9])/) {
      return Double(match.1)! * 3600 + Double(match.2)! * 60 + Double(match.3)!
    }
    return nil
  }

  private static let invalidRow = DatabaseError(
    errorDescription:
      "Check CSV dates, duration, weight and reps. Only strength and timed sets are supported.")
}
