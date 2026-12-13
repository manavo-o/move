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

  static func canonical(_ text: String) -> String? {
    let key = normalize(text)
    return index.first { $0.1.first == key }?.0 ?? index.first { $0.1.contains(key) }?.0
  }

  static func suggestions(_ query: String, known: [String: Int]) -> [String] {
    let key = normalize(query)
    let words = key.split(separator: " ")
    let custom = known.keys.filter { Catalog.exercises[$0] == nil }.map { ($0, [normalize($0)]) }
    var matches = [(String, Int)]()
    for (name, terms) in index + custom {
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
        continue
      }
      matches.append((name, rank))
    }
    return matches.sorted {
      if $0.1 != $1.1 { return $0.1 < $1.1 }
      let a = known[$0.0, default: 0]
      let b = known[$1.0, default: 0]
      return a == b ? $0.0 < $1.0 : a > b
    }.map(\.0)
  }
}
