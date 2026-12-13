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
  private var keys: [String]?
  private var table: WorkoutCSV?
  private var native: Bool?
  private let decoder: JSONDecoder = {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }()

  mutating func read(_ chunk: Data, pounds: Bool, save: (HistoryRecord) throws -> Void) throws {
    var start = chunk.startIndex
    for index in chunk.indices {
      let byte = chunk[index]
      if byte == 10 { line += 1 }
      if depth == 0 {
        if byte == 9 || byte == 10 || byte == 13 || byte == 32 { continue }
        guard !finished else { throw invalid }
        if !started {
          started = true
          if byte == 91 {
            array = true
            continue
          }
        }
        if array && byte == 93 && !afterComma {
          finished = true
          continue
        }
        if array && needsComma {
          guard byte == 44 else { throw invalid }
          needsComma = false
          afterComma = true
          continue
        }
        guard byte == 123 else { throw invalid }
        start = index
        afterComma = false
      }
      if escaped {
        escaped = false
        continue
      }
      if quoted && byte == 92 {
        escaped = true
        continue
      }
      if byte == 34 {
        quoted.toggle()
        continue
      }
      if quoted { continue }
      if byte == 123 { depth += 1 }
      if byte == 125 { depth -= 1 }
      if depth == 0 {
        try Task.checkCancellation()
        try append(chunk[start...index])
        if native != false, let record = try? decoder.decode(HistoryRecord.self, from: data) {
          native = true
          try save(record)
        } else {
          guard native != true,
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            object["exercises"] == nil
          else { throw invalid }
          native = false
          if keys == nil {
            let names = object.keys.sorted()
            keys = names
            table = try WorkoutCSV(header: names.joined(separator: "\t"), defaultPounds: pounds)
          }
          guard let names = keys, names.count == object.count else {
            throw DatabaseError(errorDescription: "Inconsistent JSON columns.")
          }
          let values = try names.map { key -> String in
            guard let field = object[key] else {
              throw DatabaseError(errorDescription: "Inconsistent JSON columns.")
            }
            if let value = field as? String { return value }
            if let number = field as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
              return number.stringValue
            }
            if field is NSNull { return "" }
            throw invalid
          }
          if let record = try table?.append(fields: values) { try save(record) }
        }
        needsComma = true
        data.removeAll(keepingCapacity: true)
      }
    }
    if depth > 0 { try append(chunk[start...]) }
  }

  private mutating func append(_ bytes: Data) throws {
    guard data.count + bytes.count <= HistoryRecord.byteLimit else {
      throw DatabaseError(errorDescription: "JSON object exceeds 256 KiB.")
    }
    data.append(bytes)
  }

  func finish() throws -> HistoryRecord? {
    guard depth == 0, !array || finished else { throw invalid }
    return table?.session()
  }

  private var invalid: DatabaseError {
    DatabaseError(
      errorDescription: "Expected complete Move workouts or flat JSON rows with matching fields.")
  }
}
