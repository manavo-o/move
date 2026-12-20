import SwiftUI

struct ExercisePicker: View {
  private struct SourceKey: Equatable {
    let revision: Int
    let routineFingerprint: Int
  }

  private struct SearchKey: Equatable {
    let source: SourceKey
    let query: String
  }

  private struct VersionedPrepared {
    let key: SourceKey
    let prepared: ExerciseSearch.Prepared
  }

  @Environment(\.dismiss) var dismiss
  @Environment(Store.self) var store
  @State private var query = ""
  @State private var preparedState: VersionedPrepared?
  @State private var displayedSource: SourceKey?
  @State private var displayedText = ""
  @State private var suggestions = [String]()
  @State private var showCreate = false
  @State private var submitTask: Task<Void, Never>?
  @State private var didSelect = false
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

  private static func routineFingerprint(_ routines: [Workout]) -> Int {
    var hasher = Hasher()
    hasher.combine(routines.count)
    for routine in routines {
      hasher.combine(routine.id)
      hasher.combine(routine.exercises.count)
      for exercise in routine.exercises {
        hasher.combine(exercise.name)
      }
    }
    return hasher.finalize()
  }

  private func snapshotKnownSource() -> (totals: [String: Int], routineNames: [String]) {
    var routineNames = [String]()
    for routine in store.routines {
      for exercise in routine.exercises {
        routineNames.append(exercise.name)
      }
    }
    return (store.totals, routineNames)
  }

  nonisolated private static func buildKnown(totals: [String: Int], routineNames: [String])
    -> [String: Int]
  {
    var names = totals
    for name in routineNames where names[name] == nil {
      names[name] = 0
    }
    return names
  }

  func choose(_ name: String) {
    guard !didSelect else { return }
    didSelect = true
    submitTask?.cancel()
    submitTask = nil
    select(name)
    dismiss()
  }

  private func cancelAndDismiss() {
    didSelect = true
    submitTask?.cancel()
    submitTask = nil
    dismiss()
  }

  private func refreshSearch(
    text: String, source: SourceKey, using index: ExerciseSearch.Prepared
  ) async {
    if text.isEmpty {
      guard preparedState?.key == source else { return }
      displayedText = ""
      displayedSource = source
      suggestions = []
      showCreate = false
      return
    }
    let result = await Self.runDetached { () -> ([String], Bool)? in
      guard !Task.isCancelled else { return nil }
      let key = ExerciseSearch.normalize(text)
      let items = index.suggestions(normalizedKey: key)
      guard !Task.isCancelled else { return nil }
      let canCreate =
        ExerciseSearch.canonical(normalizedKey: key) == nil
        && !index.hasCustom(normalizedKey: key)
      return (items, canCreate)
    }
    guard !Task.isCancelled, preparedState?.key == source, let (items, canCreate) = result else {
      return
    }
    displayedText = text
    displayedSource = source
    suggestions = items
    showCreate = canCreate
  }

  var body: some View {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let sourceKey = SourceKey(
      revision: store.revision,
      routineFingerprint: Self.routineFingerprint(store.routines)
    )
    let sections = preparedState?.prepared.emptySections ?? ExerciseSearch.catalogEmptySections
    let frequent = preparedState?.prepared.frequent ?? []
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
        guard !text.isEmpty, !didSelect else { return }
        submitTask?.cancel()
        submitTask = nil
        if displayedText == text, displayedSource == sourceKey, preparedState?.key == sourceKey {
          choose(suggestions.first ?? text)
          return
        }
        let matchingPrepared = preparedState?.key == sourceKey ? preparedState?.prepared : nil
        let snapshot: (totals: [String: Int], routineNames: [String]) =
          matchingPrepared == nil ? snapshotKnownSource() : (totals: [:], routineNames: [])
        let submittedText = text
        submitTask = Task {
          let match = await Self.runDetached { () -> String? in
            guard !Task.isCancelled else { return nil }
            if let matchingPrepared {
              return matchingPrepared.suggestions(
                normalizedKey: ExerciseSearch.normalize(submittedText)
              ).first
            }
            let known = Self.buildKnown(totals: snapshot.totals, routineNames: snapshot.routineNames)
            guard !Task.isCancelled else { return nil }
            return ExerciseSearch.suggestions(submittedText, known: known).first
          }
          guard !Task.isCancelled else { return }
          submitTask = nil
          choose(match ?? submittedText)
        }
      }
      .onDisappear {
        submitTask?.cancel()
        submitTask = nil
      }
      .task(id: sourceKey) {
        let snapshot = snapshotKnownSource()
        let currentSource = sourceKey
        let next = await Self.runDetached { () -> ExerciseSearch.Prepared? in
          guard !Task.isCancelled else { return nil }
          let known = Self.buildKnown(totals: snapshot.totals, routineNames: snapshot.routineNames)
          guard !Task.isCancelled else { return nil }
          let built = ExerciseSearch.Prepared(known: known)
          return Task.isCancelled ? nil : built
        }
        guard !Task.isCancelled, let next else { return }
        preparedState = VersionedPrepared(key: currentSource, prepared: next)
        let latestText = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if latestText.isEmpty || displayedText == latestText || displayedSource != currentSource {
          await refreshSearch(text: latestText, source: currentSource, using: next)
        }
      }
      .task(id: SearchKey(source: sourceKey, query: text)) {
        let searchSource = sourceKey
        let searchText = text
        guard let versioned = preparedState, versioned.key == searchSource else { return }
        if searchText.isEmpty {
          await refreshSearch(text: "", source: searchSource, using: versioned.prepared)
          return
        }
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled, let current = preparedState, current.key == searchSource else {
          return
        }
        await refreshSearch(text: searchText, source: searchSource, using: current.prepared)
      }
      .navigationTitle("Exercises")
      .toolbar { Button("Cancel") { cancelAndDismiss() } }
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
