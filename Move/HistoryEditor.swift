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
  let saved: (Workout) -> Void

  var body: some View {
    let stacked = typeSize >= .xxLarge
    let scale = store.scale
    let unit = store.unit
    NavigationStack {
      Form {
        TextField("Workout name", text: $draft.name)
        ForEach(draft.exercises.enumerated(), id: \.element.id) { exerciseIndex, lift in
          let timed = lift.timed
          Section {
            ForEach(lift.sets.enumerated(), id: \.element.id) { setIndex, item in
              HistorySetRow(
                snapshot: item,
                exerciseIndex: exerciseIndex,
                setIndex: setIndex,
                entry: $draft.exercises[exerciseIndex].sets[setIndex],
                timed: timed,
                stacked: stacked,
                scale: scale,
                unit: unit
              ).equatable()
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
          } header: {
            HStack {
              Text(lift.name)
              Spacer()
              Button("Remove \(lift.name)", systemImage: "trash", role: .destructive) {
                draft.exercises.removeAll { $0.id == lift.id }
              }.labelStyle(.iconOnly).frame(minHeight: 44)
            }
          }.listSectionSeparator(.hidden, edges: .bottom)
        }
        Button("Add Exercise", systemImage: "plus") { adding = true }
          .disabled(draft.exercises.count >= 80)
      }
      .navigationTitle("Edit Workout").navigationBarTitleDisplayMode(.inline)
      .scrollDismissesKeyboard(.interactively)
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

private struct HistorySetRow: View, Equatable {
  let snapshot: Entry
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
    LabeledContent(unit) {
      TextField(
        "0",
        value: Binding<Double?>(
          get: { snapshot.weight * scale },
          set: { entry.weight = ($0 ?? 0) / scale }
        ), format: .number.precision(.fractionLength(0...2))
      ).keyboardType(.decimalPad)
        .multilineTextAlignment(.trailing).monospacedDigit()
        .padding(.horizontal, 10).frame(minWidth: 70, maxWidth: 100, minHeight: 44)
        .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 10))
    }
    LabeledContent(timed ? "Seconds" : "Reps") {
      TextField(
        "0",
        value: Binding<Int?>(
          get: { snapshot.reps },
          set: { entry.reps = $0 ?? 0 }
        ), format: .number.grouping(.never)
      ).keyboardType(.numberPad)
        .multilineTextAlignment(.trailing).monospacedDigit()
        .padding(.horizontal, 10).frame(minWidth: 70, maxWidth: 100, minHeight: 44)
        .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 10))
    }
  }
}
