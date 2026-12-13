import SwiftUI

struct ExercisePicker: View {
  @Environment(\.dismiss) var dismiss
  @Environment(Store.self) var store
  @State private var query = ""
  let select: (String) -> Void
  var known: [String: Int] {
    var names = store.totals
    for routine in store.journal.routines {
      for exercise in routine.exercises where names[exercise.name] == nil {
        names[exercise.name] = 0
      }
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
          let groups = Dictionary(grouping: suggestions) { Catalog.exercises[$0] ?? "Custom" }
          let frequent = Array(suggestions.lazy.filter { names[$0, default: 0] > 0 }.prefix(5))
          if !frequent.isEmpty {
            Section("Frequently Used") {
              ForEach(frequent, id: \.self) { name in Button(name) { choose(name) } }
            }
          }
          ForEach(Catalog.groups + ["Custom"], id: \.self) { group in
            let items = groups[group, default: []].sorted()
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
          let key = ExerciseSearch.normalize(text)
          if ExerciseSearch.canonical(text) == nil,
            !suggestions.contains(where: {
              Catalog.exercises[$0] == nil && ExerciseSearch.normalize($0) == key
            })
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
              "\(previous.completedCount) \(previous.completedCount == 1 ? "set" : "sets") · \(duration) · \(volume) \(store.journal.unit)"
            )
            .font(.subheadline).foregroundStyle(.secondary)
          }
        }
      }
    }.accessibilityIdentifier("previousWorkout")
  }
}
