import CryptoKit
import Foundation

final class WorkoutCSV {
  let delimiter: Character
  let columns: [String: Int]
  let hevy: Bool
  let pounds: Bool
  let formats: [DateFormatter]
  private let requiredFields: Int
  private let weightIndex: Int?
  private var dates = [String: Date]()
  private var preferredFormat: DateFormatter?

  private func parseDate(_ text: String) -> Date? {
    if let date = dates[text] { return date }
    if let date = preferredFormat?.date(from: text) {
      if dates.count >= 64 { dates.removeAll(keepingCapacity: true) }
      if text.utf8.count <= 64 { dates[text] = date }
      return date
    }
    for format in formats where format !== preferredFormat {
      if let date = format.date(from: text) {
        preferredFormat = format
        dates.removeAll(keepingCapacity: true)
        if text.utf8.count <= 64 { dates[text] = date }
        return date
      }
    }
    return nil
  }

  private var sessionEnd = ""
  private var lastKey = ""
  private var lifts = [HistoryRecord.Lift]()
  private var start = Date()
  private var end = Date()
  private var title = ""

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

  init(header: String, defaultPounds: Bool, mapping: [String]? = nil) throws {
    let separator = Self.separator(header)
    delimiter = separator
    let labels = try Self.fields(header, delimiter: separator)
    guard mapping == nil || mapping?.count == labels.count else {
      throw DatabaseError(errorDescription: "The file columns changed. Choose the file again.")
    }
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
    requiredFields = (map.values.max() ?? 0) + 1
    hevy = isHevy
    let weights = ["weightkg", "weightlbs", "weightlb", "weight"].filter { map[$0] != nil }
    guard map["date"] != nil, map["exercisename"] != nil,
      map["reps"] != nil || map["seconds"] != nil, weights.count <= 1
    else {
      throw DatabaseError(
        errorDescription: "Use date, exercise and reps or seconds columns, or try Read as Notes.")
    }
    weightIndex = weights.first.flatMap { map[$0] }
    pounds =
      weights.first == "weight"
      ? defaultPounds : weights.first == "weightlb" || weights.first == "weightlbs"
    formats = [
      "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "d MMM yyyy, HH:mm",
      "d MMM yyyy, HH:mm:ss", "d MMM yyyy, h:mm a", "yyyy-MM-dd'T'HH:mm:ssXXXXX", "yyyy-MM-dd",
      "M/d/yyyy", "M/d/yyyy H:mm",
    ].map {
      let format = DateFormatter()
      format.locale = Locale(identifier: "en_US_POSIX")
      format.timeZone = .current
      format.dateFormat = $0
      return format
    }
  }

  func session() -> HistoryRecord? {
    guard !lifts.isEmpty else { return nil }
    let bytes = Array(SHA256.hash(data: Data(lastKey.utf8)))
    let id = UUID(
      uuid: (
        bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
        bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
      ))
    return HistoryRecord(id: id, name: title, started: start, ended: end, exercises: lifts)
  }

  func append(_ line: String) throws -> HistoryRecord? {
    try append(fields: Self.fields(line, delimiter: delimiter))
  }

  func append(fields: [String]) throws -> HistoryRecord? {
    let invalid = DatabaseError(
      errorDescription:
        "Check CSV dates, duration, weight and reps. Only strength and timed sets are supported.")
    guard fields.count >= requiredFields else { throw invalid }
    func value(_ key: String) -> String { columns[key].map { fields[$0] } ?? "" }
    let name = value("workoutname").isEmpty ? "Workout" : value("workoutname")
    let date = value("date")
    let key = (hevy ? "hevy" : "strong") + "|" + date + "|" + name
    let boundary = columns["endtime"] != nil ? value("endtime") : value("duration")
    guard key != lastKey || boundary == sessionEnd else {
      throw DatabaseError(errorDescription: "Inconsistent workout end time or duration.")
    }
    var finished: HistoryRecord?
    if key != lastKey {
      finished = session()
      lastKey = key
      sessionEnd = boundary
      title = name
      lifts = []
      guard let parsed = parseDate(date) else {
        throw invalid
      }
      start = parsed
      if columns["endtime"] != nil {
        guard let parsedEnd = parseDate(value("endtime"))
        else { throw invalid }
        end = parsedEnd
      } else {
        let duration = value("duration")
        guard let seconds = columns["duration"] == nil ? 0 : Self.seconds(duration) else {
          throw invalid
        }
        end = start.addingTimeInterval(seconds)
      }
    }
    let exercise = value("exercisename")
    let raw = weightIndex.map { fields[$0] } ?? ""
    let weight = delimiter == "," || !raw.contains(",") ? raw : raw.replacingOccurrences(of: ",", with: ".")
    let reps = value("reps")
    let timed = value("seconds")
    let amount = reps.isEmpty || Double(reps) == 0 ? timed : reps
    guard let kg = Double(weight.isEmpty ? "0" : weight), (0...100_000).contains(kg), let count = Double(amount),
      (1...9999).contains(count),
      count.rounded() == count
    else { throw invalid }
    let unit = value("unit").lowercased()
    guard ["", "kg", "kgs", "lb", "lbs"].contains(unit),
      let copies = Int(columns["sets"] == nil ? "1" : value("sets")), (1...50).contains(copies)
    else { throw invalid }
    let usePounds = columns["weight"] != nil && !unit.isEmpty ? unit.hasPrefix("lb") : pounds
    let entry = HistoryRecord.Lift.SetValue(
      kg: kg / (usePounds ? 2.20462262185 : 1), reps: Int(count))
    if lifts.last?.name != exercise {
      guard lifts.count < 80 else { throw invalid }
      lifts.append(.init(name: exercise, sets: []))
    }
    guard lifts[lifts.count - 1].sets.count + copies <= 50 else { throw invalid }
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
}
