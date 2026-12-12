import SwiftUI

struct RoutineSheet: View {
  @State var original: Workout
  var body: some View { WorkoutEditor(workout: $original, live: false) }
}

struct WorkoutEditor: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @Binding var workout: Workout
  var live: Bool
  @State private var lastWorkout: Workout?
  @State private var priorSets = [String: [Entry]]()
  @State private var editingTarget: Entry?
  @State private var picking = false
  @State private var discard = false
  @State private var finish = false
  @FocusState private var editing: Bool

  var valid: Bool {
    !workout.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !workout.exercises.isEmpty
      && workout.exercises.flatMap(\.sets).allSatisfy {
        (live && !$0.done) || $0.isValid
      }
  }

  var body: some View {
    NavigationStack {
      List {
        Section {
          TextField("Workout name", text: $workout.name, axis: .vertical).lineLimit(1...3).font(
            .title2.bold()
          ).frame(minHeight: 44).focused($editing)
          if live {
            HStack {
              Text(workout.started, style: .timer).monospacedDigit()
              Spacer()
              Text(
                workout.completed.count == 1 ? "1 set done" : "\(workout.completed.count) sets done"
              ).foregroundStyle(.secondary)
            }
          } else if store.journal.active == nil {
            Button("Start Workout", systemImage: "play.fill") {
              save()
              store.pendingStart = workout
              dismiss()
            }.disabled(!valid)
          }
          if let lastWorkout { PreviousWorkout(previous: lastWorkout) }
        }
        ForEach($workout.exercises) { $exercise in
          ExerciseSection(
            exercise: $exercise, live: live, editing: $editing,
            previous: priorSets[exercise.name] ?? [], editingTarget: $editingTarget
          ) {
            workout.exercises.removeAll { $0.id == exercise.id }
          }
        }.onMove { workout.exercises.move(fromOffsets: $0, toOffset: $1) }
        Button("Add Exercise", systemImage: "plus") { picking = true }
        if live {
          Button("Discard Workout", role: .destructive) { discard = true }
        }
      }
      .task(id: workout.exercises.map(\.name)) {
        guard let url = store.database?.url else { return }
        let name = workout.name
        let names = Set(workout.exercises.map(\.name))
        let task = Task.detached(priority: .userInitiated) {
          let reader = try Database(url, reader: true)
          let last = try reader.workout(routine: name)
          var results = [String: [Entry]]()
          for lift in names {
            try Task.checkCancellation()
            if let session = try reader.workout(lift: lift) {
              results[lift] = session.exercises.filter { $0.name == lift }.flatMap(\.sets)
            }
          }
          return (last, results)
        }
        let result = await withTaskCancellationHandler {
          try? await task.value
        } onCancel: {
          task.cancel()
        }
        if let result, !Task.isCancelled {
          lastWorkout = result.0
          priorSets = result.1
        }
      }
      .sheet(item: $editingTarget) { item in
        if let index = workout.exercises.firstIndex(where: { $0.sets.contains { $0.id == item.id } }
        ) {
          let lift = workout.exercises[index]
          TargetEditor(
            goal: item.goal, timed: lift.name.localizedCaseInsensitiveContains("plank"),
            multiple: lift.sets.count > 1
          ) { target, all in
            var sets = lift.sets
            for i in sets.indices where all || sets[i].id == item.id {
              sets[i].target = target
              if !live { sets[i].reps = target.lower }
            }
            workout.exercises[index].sets = sets
          }
        }
      }
      .scrollDismissesKeyboard(.interactively)
      .onReceive(
        NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)
      ) { note in
        guard let field = note.object as? UITextField,
          field.keyboardType == .decimalPad || field.keyboardType == .numberPad
        else { return }
        // Defer until the tap gesture has finished positioning the insertion point.
        DispatchQueue.main.async {
          if field.isFirstResponder { field.selectAll(nil) }
        }
      }
      .navigationTitle(live ? "Workout" : "Routine")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(live ? "Minimize" : "Cancel", systemImage: live ? "chevron.down" : "xmark") {
            dismiss()
          }
        }
        ToolbarItem(placement: .confirmationAction) {
          if editing {
            Button("Done") { editing = false }
          } else {
            Button(live ? "Finish" : "Save") {
              if live {
                finish = true
              } else {
                save()
                dismiss()
              }
            }.disabled(!valid || (live && workout.completed.isEmpty))
          }
        }
      }
      .safeAreaInset(edge: .bottom) { if live && !editing { RestBar() } }
      .sheet(isPresented: $picking) {
        ExercisePicker { name in
          var lift = Exercise(name: name)
          if !name.localizedCaseInsensitiveContains("plank") {
            for i in lift.sets.indices { lift.sets[i].target = RepTarget(lower: 8, upper: 12) }
          }
          if live { lift.sets = lift.sets.map { $0.unlogged() } }
          workout.exercises.append(lift)
        }
      }
      .confirmationDialog("Discard this workout?", isPresented: $discard, titleVisibility: .visible)
      {
        Button("Discard", role: .destructive) { close(save: false) }
      }
      .confirmationDialog(
        "Save \(workout.completed.count) completed sets?", isPresented: $finish,
        titleVisibility: .visible
      ) {
        Button("Finish Workout") { close(save: true) }
      } message: {
        Text("Unchecked sets will be left out.")
      }
    }
  }

  func close(save: Bool) {
    dismiss()
    if save { store.finish() } else { store.journal.active = nil }
    Task { await TimerControl.stop() }
  }

  func save() {
    if let i = store.journal.routines.firstIndex(where: { $0.id == workout.id }) {
      store.journal.routines[i] = workout
    } else {
      store.journal.routines.append(workout)
    }
  }
}

struct ExerciseSection: View {
  @Environment(Store.self) private var store
  @Environment(\.dynamicTypeSize) private var typeSize
  @Binding var exercise: Exercise
  let live: Bool
  var editing: FocusState<Bool>.Binding
  let previous: [Entry]
  @Binding var editingTarget: Entry?
  let remove: () -> Void
  @AppStorage("haptics") private var haptics = true
  private var timed: Bool { exercise.name.localizedCaseInsensitiveContains("plank") }
  private var large: Bool { typeSize >= .xxLarge }
  private var sharedGoal: RepTarget? {
    guard let first = exercise.sets.first?.goal, exercise.sets.allSatisfy({ $0.goal == first })
    else { return nil }
    return first
  }

  private func previousResult(_ entry: Entry) -> String {
    if entry.weight == 0 { return "\(entry.reps) " + (timed ? "sec" : "reps") }
    let load = (entry.weight * store.journal.scale).formatted(
      .number.precision(.fractionLength(0...2)))
    return "\(load) \(store.journal.unit) × \(entry.reps)"
  }

  var body: some View {
    let scale = store.journal.scale
    let common = sharedGoal
    let numberWidth: CGFloat = live && common == nil ? 66 : 28
    Section {
      if !large {
        HStack(spacing: 6) {
          Text("Set").frame(width: numberWidth, alignment: .leading)
          if !previous.isEmpty { Text("Previous").frame(maxWidth: .infinity) }
          if live {
            Text(store.journal.unit).frame(maxWidth: .infinity)
            Text(timed ? "Seconds" : "Reps").frame(maxWidth: .infinity)
            Text("Done").frame(width: 44)
          } else {
            Text("Target").frame(maxWidth: .infinity, alignment: .trailing)
          }
        }.font(.subheadline.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
          .minimumScaleFactor(0.75)
      }
      ForEach($exercise.sets) { entry in
        let item = entry.wrappedValue
        let offset = exercise.sets.firstIndex(where: { $0.id == item.id }) ?? 0
        let index = offset + 1
        let prior = previous.indices.contains(offset) ? previousResult(previous[offset]) : nil
        let layout =
          large
          ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
          : AnyLayout(HStackLayout(spacing: 6))
        layout {
          if large {
            Text("Set \(index)").font(.headline)
            if let prior { Text("Previous  \(prior)").foregroundStyle(.secondary) }
            if live && common == nil {
              Text("Target  \(item.goal.label) " + (timed ? "sec" : "reps"))
            }
          } else {
            HStack(spacing: 4) {
              Text("\(index)")
              if live && common == nil {
                Text(item.goal.label).font(.caption).foregroundStyle(Color.secondary).padding(
                  .horizontal, 4
                ).padding(.vertical, 3).background(.quaternary, in: .capsule)
              }
            }.frame(width: numberWidth, alignment: .leading).lineLimit(1).minimumScaleFactor(0.65)
            if !previous.isEmpty {
              Text(prior ?? "—").font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.65).frame(maxWidth: .infinity)
                .accessibilityLabel("Set \(index) previous \(prior ?? "none")")
            }
          }
          if !live {
            Button {
              editing.wrappedValue = false
              editingTarget = item
            } label: {
              HStack(spacing: 5) {
                Text(item.goal.label + (timed ? " sec" : " reps"))
                Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold))
              }.frame(maxWidth: .infinity, minHeight: 44, alignment: large ? .leading : .trailing)
                .contentShape(Rectangle())
            }.buttonStyle(.borderless)
              .accessibilityLabel("Set \(index) target").accessibilityValue(item.goal.label)
          } else {
            if large { Text("Weight (\(store.journal.unit))") }
            TextField(
              "",
              value: Binding<Double?>(
                get: { item.weight == 0 ? nil : item.weight * scale },
                set: { entry.wrappedValue.weight = ($0 ?? 0) / scale }),
              format: .number.precision(.fractionLength(0...2))
            )
            .keyboardType(.decimalPad).frame(maxWidth: .infinity, minHeight: 44)
            .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 10))
            .accessibilityLabel("Set \(index) weight")
            if large { Text(timed ? "Seconds" : "Reps") }
            TextField(
              "",
              value: Binding<Int?>(
                get: { item.reps == 0 ? nil : item.reps },
                set: { entry.wrappedValue.reps = $0 ?? 0 }), format: .number.grouping(.never)
            )
            .keyboardType(.numberPad).frame(maxWidth: .infinity, minHeight: 44)
            .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 10))
            .accessibilityLabel("Set \(index) repetitions or seconds")
            .accessibilityHint("Target \(item.goal.label)")
            Button {
              editing.wrappedValue = false
              entry.wrappedValue.toggleCompletion()
              if entry.wrappedValue.done {
                let name = exercise.name
                Task { await TimerControl.start(store.journal.rest, name: name) }
              }
            } label: {
              HStack {
                Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                  .font(.title2).foregroundStyle(item.done ? Color.green : Color.secondary)
                  .frame(width: 44, height: 44).contentShape(Rectangle())
                if typeSize.isAccessibilitySize {
                  Text(item.done ? "Undo" : "Complete").font(.body.weight(.medium))
                }
              }.contentShape(Rectangle())
            }.buttonStyle(.plain)
              .disabled(!item.canComplete && !item.done)
              .sensoryFeedback(trigger: item.done) { _, completed in
                guard haptics, completed else { return nil }
                return exercise.sets.allSatisfy(\.done)
                  ? .impact(weight: .medium) : .impact(weight: .light)
              }
              .accessibilityLabel(item.done ? "Undo set \(index)" : "Complete set \(index)")
          }
        }.multilineTextAlignment(.center).textFieldStyle(.plain).monospacedDigit().focused(editing)
        if (item.done || !live) && !item.isValid {
          Text("Set \(index) needs a nonnegative weight and at least one rep or second.")
            .font(.footnote).foregroundStyle(.red)
        }
      }.onDelete { indices in
        if indices.count == exercise.sets.count {
          remove()
        } else {
          exercise.sets.remove(atOffsets: indices)
        }
      }
      Button("Add Set", systemImage: "plus") {
        let last = exercise.sets.last ?? Entry()
        exercise.sets.append(
          live ? last.unlogged() : Entry(reps: last.goal.lower, target: last.goal))
      }
    } header: {
      HStack {
        Text(exercise.name).font(.headline).foregroundStyle(Color.primary)
        if live, let common {
          Text(common.label + (timed ? " sec" : " reps")).font(.subheadline.weight(.medium))
            .foregroundStyle(Color.secondary)
        }
        Spacer()
        Menu {
          if let first = exercise.sets.first {
            Button("Edit Targets", systemImage: "target") { editingTarget = first }
          }
          Button("Remove Exercise", systemImage: "trash", role: .destructive, action: remove)
        } label: {
          Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }.accessibilityLabel("Options for \(exercise.name)")
      }.textCase(nil)
    }
  }
}

struct RestBar: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  @AppStorage("restDeadline") private var deadline = 0.0
  var body: some View {
    let now = Date.now
    let end = Date(timeIntervalSince1970: deadline)
    if end > now {
      let layout =
        typeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout(spacing: 14))
      layout {
        HStack {
          Image(systemName: "timer").foregroundStyle(Color.ember)
          Text(timerInterval: now...end).monospacedDigit().font(.title3.bold()).fixedSize()
            .accessibilityIdentifier("restCountdown")
        }
        if !typeSize.isAccessibilitySize { Spacer() }
        HStack(spacing: 14) {
          Button {
            Task { await TimerControl.extend() }
          } label: {
            Text("+30s").frame(minWidth: 44, minHeight: 44)
          }
          Button {
            Task { await TimerControl.stop() }
          } label: {
            Text("Skip").frame(minWidth: 44, minHeight: 44)
          }
        }
      }.buttonStyle(.borderless).padding(.horizontal, 20).padding(.vertical, 6)
        .background(.regularMaterial, in: .rect(cornerRadius: 28)).padding(.horizontal)
    }
  }
}

// Keep bindings valid through the sheet dismissal animation after the journal
// moves the active workout to history.
struct ActiveEditor: View {
  @Environment(Store.self) var store
  @State var session: Workout
  var body: some View {
    WorkoutEditor(
      workout: Binding(
        get: { session },
        set: { value in
          session = value
          if store.journal.active?.id == value.id { store.journal.active = value }
        }), live: true)
  }
}

private struct TargetEditor: View {
  @Environment(\.dismiss) private var dismiss
  @State var goal: RepTarget
  let timed: Bool
  let multiple: Bool
  let apply: (RepTarget, Bool) -> Void
  @State private var all = false
  @State private var range = false

  var body: some View {
    NavigationStack {
      Form {
        Picker("Target type", selection: $range) {
          Text("Fixed").tag(false)
          Text("Range").tag(true)
        }.pickerStyle(.segmented)
        Section {
          Stepper(value: $goal.lower, in: 1...(range ? 9998 : 9999)) {
            LabeledContent(range ? "Minimum" : (timed ? "Seconds" : "Reps"), value: "\(goal.lower)")
          }.onChange(of: goal.lower) { _, value in
            if range && value >= goal.upper { goal.upper = value + 1 }
          }
          if range {
            Stepper(value: $goal.upper, in: min(9999, goal.lower + 1)...9999) {
              LabeledContent("Maximum", value: "\(goal.upper)")
            }
          }
        }
        if multiple { Toggle("Apply to All Sets", isOn: $all) }
      }
      .monospacedDigit()
      .navigationTitle(timed ? "Time Target" : "Rep Target")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("Apply") {
            apply(RepTarget(lower: goal.lower, upper: range ? goal.upper : goal.lower), all)
            dismiss()
          }
        }
      }
    }
    .presentationDetents([.medium, .large])
    .onAppear { range = goal.isRange }
    .onChange(of: range) { _, enabled in
      if enabled {
        goal.lower = min(9998, goal.lower)
        if goal.upper <= goal.lower { goal.upper = min(9999, goal.lower + (timed ? 15 : 4)) }
      }
    }
  }
}
