import SwiftUI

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

struct ExercisePicker: View {
  @Environment(\.dismiss) var dismiss
  @Environment(Store.self) var store
  @State private var query = ""
  let select: (String) -> Void
  var known: [String: Int] {
    var names = store.totals
    for exercise in store.journal.routines.flatMap(\.exercises) where names[exercise.name] == nil {
      names[exercise.name] = 0
    }
    return names
  }

  func choose(_ name: String) {
    select(name)
    dismiss()
  }

  var body: some View {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let names = known
    let suggestions = ExerciseSearch.suggestions(text, known: names)
    NavigationStack {
      List {
        if text.isEmpty {
          let frequent = Array(suggestions.filter { names[$0, default: 0] > 0 }.prefix(5))
          if !frequent.isEmpty {
            Section("Frequently Used") {
              ForEach(frequent, id: \.self) { name in Button(name) { choose(name) } }
            }
          }
          ForEach(Catalog.groups + ["Custom"], id: \.self) { group in
            let items = suggestions.filter { (Catalog.exercises[$0] ?? "Custom") == group }.sorted()
            if !items.isEmpty {
              Section(group) {
                ForEach(items, id: \.self) { name in
                  Button(name) { choose(name) }.foregroundStyle(.primary)
                }
              }
            }
          }
        } else {
          ForEach(suggestions, id: \.self) { name in
            Button {
              choose(name)
            } label: {
              LabeledContent(name, value: Catalog.exercises[name] ?? "Custom")
            }.foregroundStyle(.primary)
          }
          if !suggestions.contains(where: {
            ExerciseSearch.normalize($0) == ExerciseSearch.normalize(text)
          }),
            ExerciseSearch.canonical(text) == nil
          {
            Button("Create “\(text)”", systemImage: "plus") { choose(text) }
          }
        }
      }
      .searchable(text: $query, prompt: "Exercise, abbreviation or custom name")
      .onSubmit(of: .search) {
        guard !text.isEmpty else { return }
        choose(suggestions.first ?? text)
      }
      .navigationTitle("Exercises")
      .toolbar { Button("Cancel") { dismiss() } }
    }
  }
}

struct PreviousWorkout: View {
  @Environment(Store.self) private var store
  let previous: Workout
  var body: some View {
    Group {
      if let date = previous.ended {
        NavigationLink {
          WorkoutDetail(workout: previous, allowRepeat: false)
        } label: {
          VStack(alignment: .leading, spacing: 4) {
            Text("Last workout · \(date.formatted(date: .abbreviated, time: .omitted))").font(
              .subheadline.weight(.medium))
            let volume = (previous.volume * store.journal.scale).formatted(
              .number.precision(.fractionLength(0...1)))
            let duration = Duration.seconds(previous.duration).formatted(
              .time(pattern: previous.duration >= 3600 ? .hourMinuteSecond : .minuteSecond))
            Text(
              "\(previous.completed.count) \(previous.completed.count == 1 ? "set" : "sets") · \(duration) · \(volume) \(store.journal.unit)"
            )
            .font(.subheadline).foregroundStyle(.secondary)
          }
        }
      }
    }.accessibilityIdentifier("previousWorkout")
  }
}
