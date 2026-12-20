import Foundation

enum ExerciseSearch {
  private static let posix = Locale(identifier: "en_US_POSIX")

  private static func normalizeUnicode(_ value: String) -> String {
    value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: posix)
      .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
  }

  private static func normalizeWithASCII(_ value: String) -> (String, Bool) {
    var bytes = [UInt8]()
    bytes.reserveCapacity(value.utf8.count)
    var pendingSpace = false
    for byte in value.utf8 {
      if byte >= 0x80 {
        let normalized = normalizeUnicode(value)
        return (normalized, normalized.utf8.allSatisfy { $0 < 0x80 })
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
    return (String(decoding: bytes, as: UTF8.self), true)
  }

  static func normalize(_ value: String) -> String {
    normalizeWithASCII(value).0
  }

  static let index: [(String, [String])] = Catalog.exercises.keys.sorted().map { name in
    (name, ([name] + (Catalog.aliases[name] ?? [])).map(normalize))
  }

  private struct IndexedTerm {
    let value: String
    let isASCII: Bool
  }

  private struct IndexedEntry {
    let name: String
    let terms: [IndexedTerm]
  }

  private static let indexMeta: [IndexedEntry] = index.map { name, terms in
    IndexedEntry(
      name: name,
      terms: terms.map { IndexedTerm(value: $0, isASCII: $0.utf8.allSatisfy { $0 < 0x80 }) }
    )
  }

  static let catalogNames: [String] = index.map(\.0)

  private static let catalogSectionMap: [String: [String]] = {
    var buckets = [String: [String]]()
    for name in catalogNames {
      if let group = Catalog.exercises[name] {
        buckets[group, default: []].append(name)
      }
    }
    return buckets
  }()

  static let catalogSections: [(group: String, names: [String])] = {
    Catalog.groups.compactMap { group in
      guard let names = catalogSectionMap[group], !names.isEmpty else { return nil }
      return (group: group, names: names)
    }
  }()

  static let catalogEmptySections: [(group: String, items: [String])] =
    catalogSections.map { (group: $0.group, items: $0.names) }

  static func catalogSectionNames(for group: String) -> [String] {
    catalogSectionMap[group] ?? []
  }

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

  private static func asciiBufferContains(
    _ haystack: UnsafeBufferPointer<UInt8>, _ needle: UnsafeBufferPointer<UInt8>
  ) -> Bool {
    let needleCount = needle.count
    if needleCount == 0 { return true }
    let haystackCount = haystack.count
    if needleCount > haystackCount { return false }
    let first = needle[0]
    let limit = haystackCount - needleCount
    var i = 0
    while i <= limit {
      if haystack[i] == first {
        var j = 1
        while j < needleCount && haystack[i + j] == needle[j] {
          j += 1
        }
        if j == needleCount { return true }
      }
      i += 1
    }
    return false
  }

  private static func containsAllWords(
    _ words: [Substring], in term: String, termIsASCII: Bool, keyIsASCII: Bool
  ) -> Bool {
    if keyIsASCII && termIsASCII {
      if let matched = term.utf8.withContiguousStorageIfAvailable({ haystack -> Bool in
        for word in words {
          if let found = word.utf8.withContiguousStorageIfAvailable({ needle in
            asciiBufferContains(haystack, needle)
          }) {
            if !found { return false }
          } else if !term.contains(word) {
            return false
          }
        }
        return true
      }) {
        return matched
      }
    }
    return words.allSatisfy { term.contains($0) }
  }

  private static func rank(
    key: String, keyIsASCII: Bool, words: [Substring], terms: [IndexedTerm]
  ) -> Int? {
    var best = Int.max
    for i in terms.indices {
      let term = terms[i]
      if term.value == key { return 0 }
      if term.value.hasPrefix(key) {
        let candidate = i == 0 ? 1 : 2
        if candidate < best { best = candidate }
      } else if best > 3,
        containsAllWords(words, in: term.value, termIsASCII: term.isASCII, keyIsASCII: keyIsASCII)
      {
        best = 3
      }
    }
    return best == Int.max ? nil : best
  }

  private static func rank(
    key: String, keyIsASCII: Bool, words: [Substring], term: String, termIsASCII: Bool
  ) -> Int? {
    if term == key { return 0 }
    if term.hasPrefix(key) { return 1 }
    if containsAllWords(words, in: term, termIsASCII: termIsASCII, keyIsASCII: keyIsASCII) {
      return 3
    }
    return nil
  }

  static func allSorted(known: [String: Int]) -> [String] {
    var all = catalogNames
    all.reserveCapacity(catalogNames.count + known.count)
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

  struct CustomEntry {
    let name: String
    let normalized: String
    let isASCII: Bool
    let count: Int
  }

  struct Prepared {
    let known: [String: Int]
    let customEntries: [CustomEntry]
    let customNormalized: Set<String>
    let frequent: [String]
    let emptySections: [(group: String, items: [String])]
    let emptySorted: [String]

    init(known: [String: Int], includeEmptyListings: Bool = true) {
      self.known = known
      var customNames = known.keys.filter { Catalog.exercises[$0] == nil }
      if includeEmptyListings {
        customNames.sort()
      }
      var entries = [CustomEntry]()
      entries.reserveCapacity(customNames.count)
      var normalizedSet = Set<String>(minimumCapacity: customNames.count)
      for name in customNames {
        let (normalized, isASCII) = ExerciseSearch.normalizeWithASCII(name)
        entries.append(
          CustomEntry(
            name: name, normalized: normalized, isASCII: isASCII, count: known[name, default: 0]))
        normalizedSet.insert(normalized)
      }
      customEntries = entries
      customNormalized = normalizedSet

      guard includeEmptyListings else {
        emptySorted = []
        frequent = []
        emptySections = []
        return
      }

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

      var sections = ExerciseSearch.catalogEmptySections
      if !customNames.isEmpty {
        sections.append((group: "Custom", items: customNames))
      }
      emptySections = sections
    }

    func suggestions(normalizedKey key: String) -> [String] {
      if key.isEmpty {
        return emptySorted.isEmpty ? ExerciseSearch.allSorted(known: known) : emptySorted
      }
      let keyIsASCII = key.utf8.allSatisfy { $0 < 0x80 }
      let words = key.split(separator: " ")
      var matches = [(String, Int)]()
      for entry in ExerciseSearch.indexMeta {
        if let value = ExerciseSearch.rank(
          key: key, keyIsASCII: keyIsASCII, words: words, terms: entry.terms)
        {
          matches.append((entry.name, value))
        }
      }
      for entry in customEntries {
        if let value = ExerciseSearch.rank(
          key: key, keyIsASCII: keyIsASCII, words: words, term: entry.normalized,
          termIsASCII: entry.isASCII)
        {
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
      return allSorted(known: known)
    }
    let keyIsASCII = key.utf8.allSatisfy { $0 < 0x80 }
    let words = key.split(separator: " ")
    var matches = [(String, Int)]()
    for entry in indexMeta {
      if let value = rank(key: key, keyIsASCII: keyIsASCII, words: words, terms: entry.terms) {
        matches.append((entry.name, value))
      }
    }
    for name in known.keys where Catalog.exercises[name] == nil {
      let (normalized, isASCII) = normalizeWithASCII(name)
      if let value = rank(
        key: key, keyIsASCII: keyIsASCII, words: words, term: normalized, termIsASCII: isASCII)
      {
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
