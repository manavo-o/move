import SwiftUI

extension Store {
  @MainActor func replaceSession(_ workout: Workout) async throws {
    try await perform { database in
      let record = try HistoryRecord.from(workout)
      try record.validate()
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      guard try encoder.encode(record).count <= HistoryRecord.byteLimit,
        workout.exercises.allSatisfy({ $0.sets.allSatisfy(\.done) })
      else { throw DatabaseError(errorDescription: "Check the completed sets and workout size.") }
      let id = workout.id.uuidString
      try database.transaction {
        guard let saved = try database.workout(id: id), saved.started == workout.started,
          saved.ended == workout.ended
        else { throw DatabaseError(errorDescription: "The original session is unavailable.") }
        try database.delete(id)
        try database.insert(workout)
      }
    }
    await refresh()
  }
}

struct HistoryEditor: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var typeSize
  @State var draft: Workout
  @State private var error: String?
  @State private var saving = false
  @State private var adding = false
  @FocusState private var editing: WorkoutField?
  let saved: (Workout) -> Void

  var body: some View {
    let stacked = typeSize >= .xxLarge
    let scale = store.scale
    let unit = store.unit
    NavigationStack {
      Form {
        TextField("Workout name", text: $draft.name).focused($editing, equals: .name)
        ForEach(draft.exercises.enumerated(), id: \.element.id) { exerciseIndex, lift in
          let timed = lift.timed
          Section {
            HStack {
              Text(lift.name).font(.headline)
              Spacer()
              RemoveHistoryExercise(name: lift.name) {
                editing = nil
                draft.exercises.removeAll { $0.id == lift.id }
              }
            }.listRowInsets(.vertical, 2)
            ForEach(lift.sets.enumerated(), id: \.element.id) { setIndex, item in
              HistorySetRow(
                snapshot: item,
                editing: $editing,
                exerciseIndex: exerciseIndex,
                setIndex: setIndex,
                entry: $draft.exercises[exerciseIndex].sets[setIndex],
                timed: timed,
                stacked: stacked,
                scale: scale,
                unit: unit
              ).equatable()
                .listRowInsets(.vertical, stacked ? 8 : 5)
            }.onDelete { indices in
              guard let i = draft.exercises.firstIndex(where: { $0.id == lift.id }) else { return }
              draft.exercises[i].sets.remove(atOffsets: indices)
            }
            Button("Add Set", systemImage: "plus") {
              guard let i = draft.exercises.firstIndex(where: { $0.id == lift.id }) else { return }
              var next = draft.exercises[i].sets.last ?? Entry(done: true)
              next.id = UUID()
              draft.exercises[i].sets.append(next)
            }.disabled(lift.sets.count >= 50)
              .listRowSeparator(.hidden, edges: .bottom)
          }.listSectionSeparator(.hidden, edges: .bottom)
        }
        Button("Add Exercise", systemImage: "plus") { adding = true }
          .disabled(draft.exercises.count >= 80)
      }
      .listSectionSpacing(12)
      .contentMargins(.top, 8, for: .scrollContent)
      .navigationTitle("Edit Workout").navigationBarTitleDisplayMode(.inline)
      .scrollDismissesKeyboard(.interactively)
      .gesture(DismissKeyboardTap())
      .safeAreaBar(edge: .bottom, spacing: 0) {
        WorkoutKeyboard(workout: draft, editing: $editing)
      }
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") {
            saving = true
            Task {
              defer { saving = false }
              do {
                try await store.replaceSession(draft)
                saved(draft)
                dismiss()
              } catch { self.error = error.localizedDescription }
            }
          }.disabled(draft.exercises.isEmpty || draft.exercises.contains { $0.sets.isEmpty })
        }
      }
      .disabled(saving).interactiveDismissDisabled(saving)
      .sheet(isPresented: $adding) {
        ExercisePicker { name in
          draft.exercises.append(Exercise(name: name, sets: [Entry(reps: 0, done: true)]))
        }
      }
      .alert(
        "Couldn’t Save", isPresented: Binding(get: { error != nil }, set: { _ in error = nil })
      ) {
        Button("OK") {}
      } message: {
        Text(error ?? "")
      }
    }
  }
}

private struct RemoveHistoryExercise: View {
  let name: String
  let remove: () -> Void
  @State private var confirming = false

  var body: some View {
    Button(role: .destructive) {
      confirming = true
    } label: {
      Label("Remove \(name)", systemImage: "trash")
        .labelStyle(.iconOnly).frame(width: 44, height: 44).contentShape(Rectangle())
    }
    .confirmationDialog("Remove \(name) and all its sets?", isPresented: $confirming, titleVisibility: .visible) {
      Button("Remove Exercise", role: .destructive, action: remove)
      Button("Keep Exercise") {}
    }
  }
}

private struct HistorySetRow: View, Equatable {
  let snapshot: Entry
  var editing: FocusState<WorkoutField?>.Binding
  let exerciseIndex: Int
  let setIndex: Int
  @Binding var entry: Entry
  let timed: Bool
  let stacked: Bool
  let scale: Double
  let unit: String

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.snapshot == rhs.snapshot && lhs.exerciseIndex == rhs.exerciseIndex
      && lhs.setIndex == rhs.setIndex && lhs.timed == rhs.timed
      && lhs.stacked == rhs.stacked && lhs.scale == rhs.scale && lhs.unit == rhs.unit
  }

  var body: some View {
    if stacked {
      VStack { fields }
    } else {
      HStack(spacing: 16) { fields }
    }
  }

  @ViewBuilder private var fields: some View {
    HStack {
      Text(unit).accessibilityHidden(true)
      Spacer(minLength: 4)
      TextField(
        "0",
        value: Binding<Double?>(
          get: { snapshot.weight * scale },
          set: { entry.weight = ($0 ?? 0) / scale }
        ), format: .number.precision(.fractionLength(0...2))
      ).keyboardType(.decimalPad)
        .focused(editing, equals: .weight(snapshot.id))
        .accessibilityLabel("Set \(setIndex + 1) weight in \(unit)")
        .multilineTextAlignment(.trailing).monospacedDigit()
        .padding(.horizontal, 10).frame(minWidth: 70, maxWidth: 100, minHeight: 44)
        .workoutFieldHitArea(.weight(snapshot.id), editing: editing)
        .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 10))
    }
    HStack {
      Text(timed ? "Seconds" : "Reps").accessibilityHidden(true)
      Spacer(minLength: 4)
      TextField(
        "0",
        value: Binding<Int?>(
          get: { snapshot.reps },
          set: { entry.reps = $0 ?? 0 }
        ), format: .number.grouping(.never)
      ).keyboardType(.numberPad)
        .focused(editing, equals: .amount(snapshot.id))
        .accessibilityLabel(timed ? "Set \(setIndex + 1) seconds" : "Set \(setIndex + 1) repetitions")
        .multilineTextAlignment(.trailing).monospacedDigit()
        .padding(.horizontal, 10).frame(minWidth: 70, maxWidth: 100, minHeight: 44)
        .workoutFieldHitArea(.amount(snapshot.id), editing: editing)
        .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 10))
    }
  }
}
