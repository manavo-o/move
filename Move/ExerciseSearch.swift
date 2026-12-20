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

  @Environment(\.dismiss) var dismiss
  @Environment(Store.self) var store
  @State private var query = ""
  @State private var prepared: ExerciseSearch.Prepared?
  @State private var displayedText = ""
  @State private var suggestions = [String]()
  @State private var showCreate = false
  let select: (String) -> Void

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
    select(name)
    dismiss()
  }

  private func refreshSearch(text: String, using index: ExerciseSearch.Prepared) async {
    if text.isEmpty {
      displayedText = ""
      suggestions = []
      showCreate = false
      return
    }
    let result = await Task.detached(priority: .userInitiated) {
      () -> ([String], Bool)? in
      guard !Task.isCancelled else { return nil }
      let key = ExerciseSearch.normalize(text)
      let items = index.suggestions(normalizedKey: key)
      guard !Task.isCancelled else { return nil }
      let canCreate =
        ExerciseSearch.canonical(normalizedKey: key) == nil
        && !index.hasCustom(normalizedKey: key)
      return (items, canCreate)
    }.value
    guard !Task.isCancelled, let (items, canCreate) = result else { return }
    displayedText = text
    suggestions = items
    showCreate = canCreate
  }

  var body: some View {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let sourceKey = SourceKey(
      revision: store.revision,
      routineFingerprint: Self.routineFingerprint(store.routines)
    )
    let sections = prepared?.emptySections ?? ExerciseSearch.catalogEmptySections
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
          return
        }
        let existing = prepared
        let snapshot: (totals: [String: Int], routineNames: [String]) =
          existing == nil ? snapshotKnownSource() : (totals: [:], routineNames: [])
        Task {
          let match = await Task.detached(priority: .userInitiated) { () -> String? in
            if let existing {
              return existing.suggestions(normalizedKey: ExerciseSearch.normalize(text)).first
            }
            let known = Self.buildKnown(totals: snapshot.totals, routineNames: snapshot.routineNames)
            return ExerciseSearch.suggestions(text, known: known).first
          }.value
          choose(match ?? text)
        }
      }
      .task(id: sourceKey) {
        let snapshot = snapshotKnownSource()
        let next = await Task.detached(priority: .userInitiated) {
          () -> ExerciseSearch.Prepared? in
          guard !Task.isCancelled else { return nil }
          let known = Self.buildKnown(totals: snapshot.totals, routineNames: snapshot.routineNames)
          guard !Task.isCancelled else { return nil }
          let built = ExerciseSearch.Prepared(known: known)
          return Task.isCancelled ? nil : built
        }.value
        guard !Task.isCancelled, let next else { return }
        prepared = next
        if text.isEmpty || displayedText == text {
          await refreshSearch(text: text, using: next)
        }
      }
      .task(id: SearchKey(source: sourceKey, query: text)) {
        guard let index = prepared else { return }
        if text.isEmpty {
          await refreshSearch(text: "", using: index)
          return
        }
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        await refreshSearch(text: text, using: index)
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
