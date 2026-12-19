import SwiftUI

struct ExercisePicker: View {
  private struct SourceKey: Equatable {
    let revision: Int
    let routineNames: [[String]]
  }

  private struct SearchKey: Equatable {
    let source: SourceKey
    let query: String
  }

  @Environment(\.dismiss) var dismiss
  @Environment(Store.self) var store
  @State private var query = ""
  @State private var prepared: ExerciseSearch.Prepared?
  @State private var displayedText = ""
  @State private var suggestions = [String]()
  @State private var showCreate = false
  let select: (String) -> Void

  private func buildKnown() -> [String: Int] {
    var names = store.totals
    for routine in store.routines {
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

  private func refreshSearch(text: String, using index: ExerciseSearch.Prepared) {
    if text.isEmpty {
      displayedText = ""
      suggestions = []
      showCreate = false
      return
    }
    let key = ExerciseSearch.normalize(text)
    displayedText = text
    suggestions = index.suggestions(normalizedKey: key)
    showCreate = ExerciseSearch.canonical(normalizedKey: key) == nil
      && !index.hasCustom(normalizedKey: key)
  }

  var body: some View {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let sourceKey = SourceKey(
      revision: store.revision,
      routineNames: store.routines.map { $0.exercises.map(\.name) }
    )
    let sections = prepared?.emptySections
      ?? ExerciseSearch.catalogSections.map { (group: $0.group, items: $0.names) }
    let frequent = prepared?.frequent ?? []
    NavigationStack {
      List {
        if displayedText.isEmpty {
          if !frequent.isEmpty {
            Section("Frequently Used") {
              ForEach(frequent, id: \.self) { name in Button(name) { choose(name) } }
            }
          }
          ForEach(sections, id: \.group) { section in
            Section(section.group) {
              ForEach(section.items, id: \.self) { name in
                Button(name) { choose(name) }.foregroundStyle(.primary)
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
          if showCreate {
            Button("Create “\(displayedText)”", systemImage: "plus") { choose(displayedText) }
          }
        }
      }
      .searchable(text: $query, prompt: "Exercise, abbreviation or custom name")
      .onSubmit(of: .search) {
        guard !text.isEmpty else { return }
        if displayedText == text {
          choose(suggestions.first ?? text)
        } else {
          let index = prepared ?? ExerciseSearch.Prepared(known: buildKnown())
          let key = ExerciseSearch.normalize(text)
          choose(index.suggestions(normalizedKey: key).first ?? text)
        }
      }
      .task(id: sourceKey) {
        let next = ExerciseSearch.Prepared(known: buildKnown())
        prepared = next
        if text.isEmpty || displayedText == text {
          refreshSearch(text: text, using: next)
        }
      }
      .task(id: SearchKey(source: sourceKey, query: text)) {
        guard let index = prepared else { return }
        if text.isEmpty {
          refreshSearch(text: "", using: index)
          return
        }
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        refreshSearch(text: text, using: index)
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
            let volume = (previous.volume * store.scale).formatted(
              .number.precision(.fractionLength(0...1)))
            let duration = Duration.seconds(previous.duration).formatted(
              .time(pattern: previous.duration >= 3600 ? .hourMinuteSecond : .minuteSecond))
            Text(
              "\(previous.completedCount) \(previous.completedCount == 1 ? "set" : "sets") · \(duration) · \(volume) \(store.unit)"
            )
            .font(.subheadline).foregroundStyle(.secondary)
          }
        }
      }
    }.accessibilityIdentifier("previousWorkout")
  }
}
