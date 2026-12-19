import Foundation

enum ExerciseSearch {
  private static let posix = Locale(identifier: "en_US_POSIX")

  private static func normalizeUnicode(_ value: String) -> String {
    value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: posix)
      .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
  }

  static func normalize(_ value: String) -> String {
    var bytes = [UInt8]()
    bytes.reserveCapacity(value.utf8.count)
    var pendingSpace = false
    for byte in value.utf8 {
      if byte >= 0x80 {
        return normalizeUnicode(value)
      }
      if (byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57) {
        if pendingSpace && !bytes.isEmpty { bytes.append(32) }
        pendingSpace = false
        bytes.append(byte)
      } else if byte >= 65 && byte <= 90 {
        if pendingSpace && !bytes.isEmpty { bytes.append(32) }
        pendingSpace = false
        bytes.append(byte + 32)
      } else {
        pendingSpace = true
      }
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  static let index: [(String, [String])] = Catalog.exercises.keys.sorted().map { name in
    (name, ([name] + (Catalog.aliases[name] ?? [])).map(normalize))
  }

  static let catalogNames: [String] = index.map(\.0)

  static let catalogSections: [(group: String, names: [String])] = {
    var buckets = [String: [String]]()
    for name in catalogNames {
      if let group = Catalog.exercises[name] {
        buckets[group, default: []].append(name)
      }
    }
    return Catalog.groups.compactMap { group in
      guard let names = buckets[group], !names.isEmpty else { return nil }
      return (group: group, names: names)
    }
  }()

  private static let catalogWords: [String: Set<Substring>] = {
    var map = [String: Set<Substring>](minimumCapacity: index.count)
    for (name, terms) in index {
      map[name] = Set(terms[0].split(separator: " "))
    }
    return map
  }()

  private static let canonicalNames: [String: String] = {
    var names = [String: String](minimumCapacity: index.count * 2)
    for (name, terms) in index where names[terms[0]] == nil { names[terms[0]] = name }
    for (name, terms) in index {
      for alias in terms.dropFirst() where names[alias] == nil { names[alias] = name }
    }
    return names
  }()

  static func canonical(normalizedKey key: String) -> String? {
    canonicalNames[key]
  }

  static func canonical(_ text: String) -> String? {
    canonicalNames[normalize(text)]
  }

  static func words(ofCatalogName name: String) -> Set<Substring>? {
    catalogWords[name]
  }

  private static func rank(key: String, words: [Substring], terms: [String]) -> Int? {
    var best = Int.max
    for i in terms.indices {
      let term = terms[i]
      if term == key { return 0 }
      if term.hasPrefix(key) {
        let candidate = i == 0 ? 1 : 2
        if candidate < best { best = candidate }
      } else if best > 3, words.allSatisfy({ term.contains($0) }) {
        best = 3
      }
    }
    return best == Int.max ? nil : best
  }

  private static func rank(key: String, words: [Substring], term: String) -> Int? {
    if term == key { return 0 }
    if term.hasPrefix(key) { return 1 }
    if words.allSatisfy({ term.contains($0) }) { return 3 }
    return nil
  }

  struct CustomEntry {
    let name: String
    let normalized: String
    let count: Int
  }

  struct Prepared {
    let known: [String: Int]
    let customEntries: [CustomEntry]
    let customNormalized: Set<String>
    let frequent: [String]
    let emptySections: [(group: String, items: [String])]
    let emptySorted: [String]

    init(known: [String: Int]) {
      self.known = known
      let customNames = known.keys.filter { Catalog.exercises[$0] == nil }.sorted()
      var entries = [CustomEntry]()
      entries.reserveCapacity(customNames.count)
      var normalizedSet = Set<String>(minimumCapacity: customNames.count)
      for name in customNames {
        let normalized = ExerciseSearch.normalize(name)
        entries.append(
          CustomEntry(name: name, normalized: normalized, count: known[name, default: 0]))
        normalizedSet.insert(normalized)
      }
      customEntries = entries
      customNormalized = normalizedSet

      var allSorted = ExerciseSearch.catalogNames
      allSorted.reserveCapacity(ExerciseSearch.catalogNames.count + customNames.count)
      allSorted.append(contentsOf: customNames)
      allSorted.sort {
        let a = known[$0, default: 0]
        let b = known[$1, default: 0]
        return a == b ? $0 < $1 : a > b
      }
      emptySorted = allSorted
      frequent = Array(allSorted.lazy.filter { known[$0, default: 0] > 0 }.prefix(5))

      var sections = ExerciseSearch.catalogSections.map { (group: $0.group, items: $0.names) }
      if !customNames.isEmpty {
        sections.append((group: "Custom", items: customNames))
      }
      emptySections = sections
    }

    func suggestions(normalizedKey key: String) -> [String] {
      if key.isEmpty { return emptySorted }
      let words = key.split(separator: " ")
      var matches = [(String, Int)]()
      for (name, terms) in ExerciseSearch.index {
        if let value = ExerciseSearch.rank(key: key, words: words, terms: terms) {
          matches.append((name, value))
        }
      }
      for entry in customEntries {
        if let value = ExerciseSearch.rank(key: key, words: words, term: entry.normalized) {
          matches.append((entry.name, value))
        }
      }
      matches.sort {
        if $0.1 != $1.1 { return $0.1 < $1.1 }
        let a = known[$0.0, default: 0]
        let b = known[$1.0, default: 0]
        return a == b ? $0.0 < $1.0 : a > b
      }
      return matches.map(\.0)
    }

    func suggestions(_ query: String) -> [String] {
      suggestions(normalizedKey: ExerciseSearch.normalize(query))
    }

    func hasCustom(normalizedKey key: String) -> Bool {
      customNormalized.contains(key)
    }
  }

  static func suggestions(_ query: String, known: [String: Int]) -> [String] {
    let key = normalize(query)
    if key.isEmpty {
      var all = catalogNames
      for name in known.keys where Catalog.exercises[name] == nil {
        all.append(name)
      }
      all.sort {
        let a = known[$0, default: 0]
        let b = known[$1, default: 0]
        return a == b ? $0 < $1 : a > b
      }
      return all
    }
    let words = key.split(separator: " ")
    var matches = [(String, Int)]()
    for (name, terms) in index {
      if let value = rank(key: key, words: words, terms: terms) {
        matches.append((name, value))
      }
    }
    for name in known.keys where Catalog.exercises[name] == nil {
      if let value = rank(key: key, words: words, term: normalize(name)) {
        matches.append((name, value))
      }
    }
    matches.sort {
      if $0.1 != $1.1 { return $0.1 < $1.1 }
      let a = known[$0.0, default: 0]
      let b = known[$1.0, default: 0]
      return a == b ? $0.0 < $1.0 : a > b
    }
    return matches.map(\.0)
  }
}
