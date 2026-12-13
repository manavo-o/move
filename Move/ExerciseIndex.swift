import Foundation

enum ExerciseSearch {
  static func normalize(_ value: String) -> String {
    value.folding(
      options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")
    )
    .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
  }

  static let index = Catalog.exercises.keys.sorted().map { name in
    (name, ([name] + (Catalog.aliases[name] ?? [])).map(normalize))
  }

  private static let canonicalNames: [String: String] = {
    var names = [String: String]()
    for (name, terms) in index where names[terms[0]] == nil { names[terms[0]] = name }
    for (name, terms) in index {
      for alias in terms.dropFirst() where names[alias] == nil { names[alias] = name }
    }
    return names
  }()

  static func canonical(_ text: String) -> String? {
    canonicalNames[normalize(text)]
  }

  static func suggestions(_ query: String, known: [String: Int]) -> [String] {
    let key = normalize(query)
    let words = key.split(separator: " ")
    let custom = known.keys.filter { Catalog.exercises[$0] == nil }
    if key.isEmpty {
      return (index.map { $0.0 } + custom).sorted {
        let a = known[$0, default: 0]
        let b = known[$1, default: 0]
        return a == b ? $0 < $1 : a > b
      }
    }
    var matches = [(String, Int)]()
    func match(_ name: String, _ terms: [String]) {
      let rank: Int
      if terms.contains(key) {
        rank = 0
      } else if terms[0].hasPrefix(key) {
        rank = 1
      } else if terms.contains(where: { $0.hasPrefix(key) }) {
        rank = 2
      } else if terms.contains(where: { term in words.allSatisfy { term.contains($0) } }) {
        rank = 3
      } else {
        return
      }
      matches.append((name, rank))
    }
    for (name, terms) in index { match(name, terms) }
    for name in custom { match(name, [normalize(name)]) }
    return matches.sorted {
      if $0.1 != $1.1 { return $0.1 < $1.1 }
      let a = known[$0.0, default: 0]
      let b = known[$1.0, default: 0]
      return a == b ? $0.0 < $1.0 : a > b
    }.map(\.0)
  }
}
