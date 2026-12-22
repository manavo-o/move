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
      name != old.name, restored || name != old.movementKey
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

    init(
      originalName: String,
      originalHistoryKey: String,
      timed: Bool,
      known: [String: Int],
      precomputedEmpty: [String]? = nil
    ) {
      let rawKey = ExerciseSearch.normalize(originalHistoryKey)
      let canonicalKey = ExerciseSearch.canonical(normalizedKey: rawKey) ?? originalHistoryKey
      self.originalName = originalName
      self.originalHistoryKey = originalHistoryKey
      self.canonicalKey = canonicalKey
      self.timed = timed
      let normalizedCanonical =
        canonicalKey == originalHistoryKey ? rawKey : ExerciseSearch.normalize(canonicalKey)
      if let precomputedEmpty {
        prepared = ExerciseSearch.Prepared(known: known, includeEmptyListings: false)
        emptyCandidates = precomputedEmpty
      } else if let group = Catalog.exercises[canonicalKey] {
        prepared = ExerciseSearch.Prepared(known: known, includeEmptyListings: false)
        emptyCandidates = Substitutions.rankSingleGroup(
          group: group,
          canonicalKey: canonicalKey,
          originalName: originalName,
          originalHistoryKey: originalHistoryKey,
          timed: timed,
          normalizedKey: normalizedCanonical,
          known: known
        )
      } else {
        let built = ExerciseSearch.Prepared(known: known, includeEmptyListings: true)
        prepared = built
        emptyCandidates = built.emptySorted.filter {
          $0 != canonicalKey && $0 != originalName && $0 != originalHistoryKey
            && $0.localizedCaseInsensitiveContains("plank") == timed
        }
      }
    }

    init(original: Exercise, known: [String: Int]) {
      self.init(
        originalName: original.name,
        originalHistoryKey: original.movementKey,
        timed: original.timed,
        known: known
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

  private static func rankSingleGroup(
    group: String,
    canonicalKey: String,
    originalName: String,
    originalHistoryKey: String,
    timed: Bool,
    normalizedKey: String,
    known: [String: Int]
  ) -> [String] {
    let words =
      ExerciseSearch.words(ofCatalogName: canonicalKey)
      ?? Set(normalizedKey.split(separator: " "))
    let groupNames = ExerciseSearch.catalogSectionNames(for: group)
    var scored = [(name: String, overlap: Int, count: Int)]()
    scored.reserveCapacity(groupNames.count)
    for name in groupNames {
      guard name != canonicalKey && name != originalName && name != originalHistoryKey
        && name.localizedCaseInsensitiveContains("plank") == timed
      else { continue }
      let otherWords =
        ExerciseSearch.words(ofCatalogName: name)
        ?? Set(ExerciseSearch.normalize(name).split(separator: " "))
      scored.append((name, words.intersection(otherWords).count, known[name, default: 0]))
    }
    scored.sort {
      if $0.overlap != $1.overlap { return $0.overlap > $1.overlap }
      if $0.count != $1.count { return $0.count > $1.count }
      return $0.name < $1.name
    }
    return scored.map(\.name)
  }

  static func quickEmptyCandidates(
    originalName: String,
    originalHistoryKey: String,
    timed: Bool,
    known: [String: Int]
  ) -> [String]? {
    let rawKey = ExerciseSearch.normalize(originalHistoryKey)
    let canonicalKey = ExerciseSearch.canonical(normalizedKey: rawKey) ?? originalHistoryKey
    guard let group = Catalog.exercises[canonicalKey] else { return nil }
    let normalizedCanonical =
      canonicalKey == originalHistoryKey ? rawKey : ExerciseSearch.normalize(canonicalKey)
    return rankSingleGroup(
      group: group,
      canonicalKey: canonicalKey,
      originalName: originalName,
      originalHistoryKey: originalHistoryKey,
      timed: timed,
      normalizedKey: normalizedCanonical,
      known: known
    )
  }

  static func fallbackCandidates(for original: Exercise) -> [String] {
    quickEmptyCandidates(
      originalName: original.name,
      originalHistoryKey: original.movementKey,
      timed: original.timed,
      known: [:]
    ) ?? []
  }

  static func candidates(for original: Exercise, known: [String: Int], query: String) -> [String] {
    if query.isEmpty,
      let quick = quickEmptyCandidates(
        originalName: original.name,
        originalHistoryKey: original.movementKey,
        timed: original.timed,
        known: known
      )
    {
      return quick
    }
    let rawKey = ExerciseSearch.normalize(original.movementKey)
    let key = ExerciseSearch.canonical(normalizedKey: rawKey) ?? original.movementKey
    return ExerciseSearch.suggestions(query, known: known).filter {
      $0 != key && $0 != original.name && $0 != original.movementKey
        && $0.localizedCaseInsensitiveContains("plank") == original.timed
    }
  }

  static func suggestion(forHistoryKey historyKey: String, from names: [String]) async -> String? {
    guard SystemLanguageModel.default.isAvailable, !names.isEmpty,
      let key = ExerciseSearch.canonical(historyKey)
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

  static func suggestion(for original: Exercise, from names: [String]) async -> String? {
    await suggestion(forHistoryKey: original.movementKey, from: names)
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

  private struct VersionedCandidateIndex {
    let key: SourceKey
    let index: Substitutions.CandidateIndex
  }

  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  @State private var suggested: String?
  @State private var candidateState: VersionedCandidateIndex?
  @State private var emptySource: SourceKey?
  @State private var emptyCandidates = [String]()
  @State private var emptyReady = false
  @State private var displayedQuery = ""
  @State private var displayedNames = [String]()
  @State private var filteredAlternatives = [String]()
  let original: Exercise
  let select: (String) -> Void

  private static func runDetached<T>(
    priority: TaskPriority = .userInitiated,
    _ operation: @escaping @Sendable () -> T
  ) async -> T {
    let work = Task.detached(priority: priority, operation: operation)
    return await withTaskCancellationHandler {
      await work.value
    } onCancel: {
      work.cancel()
    }
  }

  private static func filterAlternatives(
    _ names: [String], displayedQuery: String, suggested: String?
  ) -> [String] {
    guard displayedQuery.isEmpty, let suggested else { return names }
    return names.filter { $0 != suggested }
  }

  private func updateDisplayed(_ names: [String], forQuery nextQuery: String) {
    displayedQuery = nextQuery
    displayedNames = names
    filteredAlternatives = Self.filterAlternatives(
      names, displayedQuery: nextQuery, suggested: suggested)
  }

  var body: some View {
    let sourceKey = SourceKey(
      revision: store.revision,
      id: original.id,
      name: original.name,
      historyKey: original.movementKey
    )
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
          if !emptyReady && displayedQuery.isEmpty {
            ProgressView()
          } else {
            ForEach(filteredAlternatives, id: \.self) { choice($0) }
            if displayedNames.isEmpty {
              if displayedQuery.isEmpty {
                ContentUnavailableView("No alternatives", systemImage: "arrow.triangle.2.circlepath",
                  description: Text("Search for another exercise to swap in."))
              } else {
                ContentUnavailableView.search(text: displayedQuery)
              }
            }
          }
        }
      }
      .navigationTitle("Swap Exercise").navigationBarTitleDisplayMode(.inline)
      .searchable(
        text: $query, prompt: original.timed ? "Search timed exercises" : "Search exercises"
      )
      .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
      .onChange(of: original.movementKey) {
        suggested = nil
        emptyReady = false
        emptySource = nil
        emptyCandidates = []
        candidateState = nil
        updateDisplayed([], forQuery: "")
      }
      .task(id: sourceKey) {
        let currentSource = sourceKey
        let snapshotKnown = store.totals
        let originalName = original.name
        let originalHistoryKey = original.movementKey
        let timed = original.timed
        let firstPass = await Self.runDetached {
          () -> ([String], Substitutions.CandidateIndex?)? in
          guard !Task.isCancelled else { return nil }
          if let quick = Substitutions.quickEmptyCandidates(
            originalName: originalName,
            originalHistoryKey: originalHistoryKey,
            timed: timed,
            known: snapshotKnown
          ) {
            return (quick, nil)
          }
          let index = Substitutions.CandidateIndex(
            originalName: originalName,
            originalHistoryKey: originalHistoryKey,
            timed: timed,
            known: snapshotKnown
          )
          guard !Task.isCancelled else { return nil }
          return (index.emptyCandidates, index)
        }
        guard !Task.isCancelled, let (empty, readyIndex) = firstPass else { return }
        emptyCandidates = empty
        emptySource = currentSource
        emptyReady = true
        if query.isEmpty {
          updateDisplayed(empty, forQuery: "")
        }
        let resolvedIndex: Substitutions.CandidateIndex
        if let readyIndex {
          resolvedIndex = readyIndex
        } else {
          let built = await Self.runDetached { () -> Substitutions.CandidateIndex? in
            guard !Task.isCancelled else { return nil }
            let index = Substitutions.CandidateIndex(
              originalName: originalName,
              originalHistoryKey: originalHistoryKey,
              timed: timed,
              known: snapshotKnown,
              precomputedEmpty: empty
            )
            return Task.isCancelled ? nil : index
          }
          guard !Task.isCancelled, let built else { return }
          resolvedIndex = built
        }
        candidateState = VersionedCandidateIndex(key: currentSource, index: resolvedIndex)
        let currentQuery = query
        if currentQuery.isEmpty {
          if !displayedQuery.isEmpty {
            updateDisplayed(empty, forQuery: "")
          }
          return
        }
        let results = await Self.runDetached { () -> [String]? in
          guard !Task.isCancelled else { return nil }
          let matches = resolvedIndex.candidates(forQuery: currentQuery)
          return Task.isCancelled ? nil : matches
        }
        guard !Task.isCancelled, candidateState?.key == currentSource,
          let results, query == currentQuery
        else { return }
        updateDisplayed(results, forQuery: currentQuery)
      }
      .task(id: SearchKey(source: sourceKey, query: query)) {
        let searchSource = sourceKey
        let currentQuery = query
        if currentQuery.isEmpty {
          if emptyReady && emptySource == searchSource {
            updateDisplayed(emptyCandidates, forQuery: "")
          }
          return
        }
        guard let versioned = candidateState, versioned.key == searchSource else { return }
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled, let current = candidateState, current.key == searchSource else {
          return
        }
        let results = await Self.runDetached { () -> [String]? in
          guard !Task.isCancelled else { return nil }
          let matches = current.index.candidates(forQuery: currentQuery)
          return Task.isCancelled ? nil : matches
        }
        guard !Task.isCancelled, candidateState?.key == searchSource,
          let results, query == currentQuery
        else { return }
        updateDisplayed(results, forQuery: currentQuery)
      }
      .task(
        id: SuggestionKey(
          isEmpty: query.isEmpty,
          ready: emptyReady,
          historyKey: original.movementKey
        )
      ) {
        guard query.isEmpty, suggested == nil, emptyReady else { return }
        let candidates = Array(emptyCandidates.prefix(24))
        let historyKey = original.movementKey
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled, query.isEmpty, suggested == nil else { return }
        let result = await Substitutions.suggestion(forHistoryKey: historyKey, from: candidates)
        guard !Task.isCancelled, let result else { return }
        suggested = result
        filteredAlternatives = Self.filterAlternatives(
          displayedNames, displayedQuery: displayedQuery, suggested: result)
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
