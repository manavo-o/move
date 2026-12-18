import FoundationModels
import SwiftUI

extension Workout {
  mutating func swapRemaining(_ id: UUID, to name: String, matchingHistory: String? = nil) {
    guard let index = exercises.firstIndex(where: { $0.id == id }) else { return }
    let old = exercises[index]
    let pending = old.sets.filter { !$0.done }
    var replacement = Exercise(
      name: name, sets: [], historyName: matchingHistory == name ? nil : matchingHistory)
    replacement.priorNames = (old.priorNames ?? []) + [old.identity]
    let restored = replacement.restoreName(name)
    guard !pending.isEmpty, replacement.timed == old.timed,
      name != old.name, restored || name != old.historyKey
    else { return }
    replacement.sets = pending.map { $0.unlogged() }
    if let existing = exercises.firstIndex(where: { $0.id == replacement.id }) {
      exercises[existing].sets.append(contentsOf: replacement.sets)
      if old.completed.isEmpty {
        exercises.remove(at: index)
      } else {
        exercises[index].sets = old.completed
      }
    } else if old.completed.isEmpty {
      exercises[index] = replacement
    } else {
      exercises[index].sets = old.completed
      exercises.insert(replacement, at: index + 1)
    }
  }
}

enum Substitutions {
  static func candidates(for original: Exercise, known: [String: Int], query: String) -> [String] {
    let key = ExerciseSearch.canonical(original.historyKey) ?? original.historyKey
    let matches = ExerciseSearch.suggestions(query, known: known).filter {
      $0 != key && $0 != original.name && $0 != original.historyKey
        && $0.localizedCaseInsensitiveContains("plank") == original.timed
    }
    guard query.isEmpty, let group = Catalog.exercises[key] else { return matches }
    let words = Set(ExerciseSearch.normalize(key).split(separator: " "))
    return matches.filter { Catalog.exercises[$0] == group }.map { name in
      (name, words.intersection(ExerciseSearch.normalize(name).split(separator: " ")).count)
    }.sorted { $0.1 > $1.1 }.map(\.0)
  }

  static func suggestion(for original: Exercise, from names: [String]) async -> String? {
    guard SystemLanguageModel.default.isAvailable, !names.isEmpty,
      let key = ExerciseSearch.canonical(original.historyKey)
    else { return nil }
    let choice = DynamicGenerationSchema(name: "Movement", anyOf: names)
    let root = DynamicGenerationSchema(name: "Substitute", properties: [
      .init(name: "name", schema: choice)
    ])
    let session = LanguageModelSession(instructions: """
      Choose a replacement exercise matching the movement pattern and primary muscles
      of the given exercise, preferably using different equipment.
      """)
    do {
      let schema = try GenerationSchema(root: root, dependencies: [])
      let result = try await session.respond(to: key, schema: schema)
      let name = try result.content.value(String.self, forProperty: "name")
      return names.contains(name) ? name : nil
    } catch { return nil }
  }
}

struct SwapPicker: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  @State private var suggested: String?
  let original: Exercise
  let select: (String) -> Void

  var body: some View {
    let names = Substitutions.candidates(for: original, known: store.totals, query: query)
    NavigationStack {
      List {
        Section {
          Text(
            "Only unchecked sets will move. Targets stay the same. Enter weight and results again."
          )
          .font(.subheadline).foregroundStyle(.secondary)
        } header: {
          Text(original.name)
        }
        if query.isEmpty, let suggested {
          Section("Apple Intelligence Suggestion") { choice(suggested) }
        }
        Section(query.isEmpty ? "Alternatives" : "Search Results") {
          ForEach(names.filter { !query.isEmpty || $0 != suggested }, id: \.self) { choice($0) }
          if names.isEmpty {
            if query.isEmpty {
              ContentUnavailableView("No alternatives", systemImage: "arrow.triangle.2.circlepath",
                description: Text("Search for another exercise to swap in."))
            } else {
              ContentUnavailableView.search(text: query)
            }
          }
        }
      }
      .navigationTitle("Swap Exercise").navigationBarTitleDisplayMode(.inline)
      .searchable(
        text: $query, prompt: original.timed ? "Search timed exercises" : "Search exercises"
      )
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
      .task(id: query.isEmpty) {
        guard query.isEmpty, suggested == nil else { return }
        let result = await Substitutions.suggestion(for: original, from: Array(names.prefix(24)))
        if !Task.isCancelled { suggested = result }
      }
    }
  }

  private func choice(_ name: String) -> some View {
    Button(name) {
      select(name)
      dismiss()
    }
  }
}
