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
  struct CandidateIndex {
    let prepared: ExerciseSearch.Prepared
    let originalName: String
    let originalHistoryKey: String
    let canonicalKey: String
    let timed: Bool
    let emptyCandidates: [String]

    init(original: Exercise, known: [String: Int]) {
      let prepared = ExerciseSearch.Prepared(known: known)
      let rawKey = ExerciseSearch.normalize(original.historyKey)
      let canonicalKey = ExerciseSearch.canonical(normalizedKey: rawKey) ?? original.historyKey
      self.prepared = prepared
      self.originalName = original.name
      self.originalHistoryKey = original.historyKey
      self.canonicalKey = canonicalKey
      self.timed = original.timed
      self.emptyCandidates = Substitutions.rankEmpty(
        base: prepared.emptySorted,
        canonicalKey: canonicalKey,
        originalName: original.name,
        originalHistoryKey: original.historyKey,
        timed: original.timed,
        normalizedKey: canonicalKey == original.historyKey ? rawKey : ExerciseSearch.normalize(canonicalKey)
      )
    }

    func candidates(forQuery query: String) -> [String] {
      let queryKey = ExerciseSearch.normalize(query)
      guard !queryKey.isEmpty else { return emptyCandidates }
      return prepared.suggestions(normalizedKey: queryKey).filter {
        $0 != canonicalKey && $0 != originalName && $0 != originalHistoryKey
          && $0.localizedCaseInsensitiveContains("plank") == timed
      }
    }
  }

  private static func rankEmpty(
    base: [String],
    canonicalKey: String,
    originalName: String,
    originalHistoryKey: String,
    timed: Bool,
    normalizedKey: String
  ) -> [String] {
    let matches = base.filter {
      $0 != canonicalKey && $0 != originalName && $0 != originalHistoryKey
        && $0.localizedCaseInsensitiveContains("plank") == timed
    }
    guard let group = Catalog.exercises[canonicalKey] else { return matches }
    let words = ExerciseSearch.words(ofCatalogName: canonicalKey)
      ?? Set(normalizedKey.split(separator: " "))
    return matches.compactMap { name -> (String, Int)? in
      guard Catalog.exercises[name] == group else { return nil }
      let otherWords = ExerciseSearch.words(ofCatalogName: name)
        ?? Set(ExerciseSearch.normalize(name).split(separator: " "))
      return (name, words.intersection(otherWords).count)
    }.sorted { $0.1 > $1.1 }.map(\.0)
  }

  static func fallbackCandidates(for original: Exercise) -> [String] {
    let rawKey = ExerciseSearch.normalize(original.historyKey)
    let key = ExerciseSearch.canonical(normalizedKey: rawKey) ?? original.historyKey
    guard let group = Catalog.exercises[key],
      let section = ExerciseSearch.catalogSections.first(where: { $0.group == group })
    else { return [] }
    return rankEmpty(
      base: section.names,
      canonicalKey: key,
      originalName: original.name,
      originalHistoryKey: original.historyKey,
      timed: original.timed,
      normalizedKey: key == original.historyKey ? rawKey : ExerciseSearch.normalize(key)
    )
  }

  static func candidates(for original: Exercise, known: [String: Int], query: String) -> [String] {
    let rawKey = ExerciseSearch.normalize(original.historyKey)
    let key = ExerciseSearch.canonical(normalizedKey: rawKey) ?? original.historyKey
    let matches = ExerciseSearch.suggestions(query, known: known).filter {
      $0 != key && $0 != original.name && $0 != original.historyKey
        && $0.localizedCaseInsensitiveContains("plank") == original.timed
    }
    guard query.isEmpty, let group = Catalog.exercises[key] else { return matches }
    let words = ExerciseSearch.words(ofCatalogName: key)
      ?? Set((key == original.historyKey ? rawKey : ExerciseSearch.normalize(key)).split(separator: " "))
    return matches.compactMap { name -> (String, Int)? in
      guard Catalog.exercises[name] == group else { return nil }
      let otherWords = ExerciseSearch.words(ofCatalogName: name)
        ?? Set(ExerciseSearch.normalize(name).split(separator: " "))
      return (name, words.intersection(otherWords).count)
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
  private struct SourceKey: Equatable {
    let revision: Int
    let id: UUID
    let name: String
    let historyKey: String
  }

  private struct SearchKey: Equatable {
    let source: SourceKey
    let query: String
  }

  private struct SuggestionKey: Equatable {
    let isEmpty: Bool
    let ready: Bool
    let historyKey: String
  }

  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  @State private var suggested: String?
  @State private var candidateIndex: Substitutions.CandidateIndex?
  @State private var displayedQuery = ""
  @State private var displayedNames = [String]()
  let original: Exercise
  let select: (String) -> Void

  var body: some View {
    let sourceKey = SourceKey(
      revision: store.revision,
      id: original.id,
      name: original.name,
      historyKey: original.historyKey
    )
    let names = candidateIndex == nil && displayedQuery.isEmpty
      ? Substitutions.fallbackCandidates(for: original)
      : displayedNames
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
        if displayedQuery.isEmpty, let suggested {
          Section("Apple Intelligence Suggestion") { choice(suggested) }
        }
        Section(displayedQuery.isEmpty ? "Alternatives" : "Search Results") {
          ForEach(names.filter { !displayedQuery.isEmpty || $0 != suggested }, id: \.self) {
            choice($0)
          }
          if names.isEmpty {
            if displayedQuery.isEmpty {
              ContentUnavailableView("No alternatives", systemImage: "arrow.triangle.2.circlepath",
                description: Text("Search for another exercise to swap in."))
            } else {
              ContentUnavailableView.search(text: displayedQuery)
            }
          }
        }
      }
      .navigationTitle("Swap Exercise").navigationBarTitleDisplayMode(.inline)
      .searchable(
        text: $query, prompt: original.timed ? "Search timed exercises" : "Search exercises"
      )
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
      .task(id: sourceKey) {
        let index = Substitutions.CandidateIndex(original: original, known: store.totals)
        candidateIndex = index
        if query.isEmpty {
          displayedQuery = ""
          displayedNames = index.emptyCandidates
        } else if displayedQuery == query {
          displayedNames = index.candidates(forQuery: query)
        }
      }
      .task(id: SearchKey(source: sourceKey, query: query)) {
        guard let index = candidateIndex else { return }
        if query.isEmpty {
          displayedQuery = ""
          displayedNames = index.emptyCandidates
          return
        }
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        let results = index.candidates(forQuery: query)
        displayedQuery = query
        displayedNames = results
      }
      .task(
        id: SuggestionKey(
          isEmpty: query.isEmpty,
          ready: candidateIndex != nil,
          historyKey: original.historyKey
        )
      ) {
        guard query.isEmpty, suggested == nil, let index = candidateIndex else { return }
        let result = await Substitutions.suggestion(
          for: original, from: Array(index.emptyCandidates.prefix(24)))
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
