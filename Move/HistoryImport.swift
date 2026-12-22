import SwiftUI
import UniformTypeIdentifiers

struct HistoryRecord: Codable, Equatable {
  static let byteLimit = 256 * 1024
  struct Lift: Codable, Equatable {
    struct SetValue: Codable, Equatable {
      let kg: Double
      let reps: Int
      var target: RepTarget?
    }
    let name: String
    var sets: [SetValue]
    var historyName: String?
    var historyStartReferenceSeconds: Double?
  }
  let id: UUID
  let name: String
  let started: Date
  let ended: Date
  let exercises: [Lift]

  var startedReferenceSeconds: Double?
  var endedReferenceSeconds: Double?
  var gym: Gym?

  static func from(_ workout: Workout) throws -> Self {
    guard let end = workout.ended, workout.started <= end else {
      throw DatabaseError(errorDescription: "Check the workout start and end times.")
    }
    return Self(
      id: workout.id, name: workout.name,
      started: Date(
        timeIntervalSinceReferenceDate: floor(workout.started.timeIntervalSinceReferenceDate)),
      ended: Date(timeIntervalSinceReferenceDate: floor(end.timeIntervalSinceReferenceDate)),
      exercises: workout.exercises.map { lift in
        Lift(
          name: lift.name,
          sets: lift.sets.map { .init(kg: $0.weight, reps: $0.reps, target: $0.target) },
          historyName: lift.historyName,
          historyStartReferenceSeconds: lift.historyStart?.timeIntervalSinceReferenceDate)
      }, startedReferenceSeconds: workout.started.timeIntervalSinceReferenceDate,
      endedReferenceSeconds: end.timeIntervalSinceReferenceDate, gym: workout.gym)
  }

  private func restoredDate(_ date: Date, _ exact: Double?) throws -> Date {
    guard let exact else { return date }
    guard floor(exact) == floor(date.timeIntervalSinceReferenceDate) else {
      throw DatabaseError(errorDescription: "Conflicting workout timestamps.")
    }
    return Date(timeIntervalSinceReferenceDate: exact)
  }

  func matches(_ workout: Workout) throws -> Bool {
    guard let existingEnd = workout.ended, workout.started <= existingEnd else {
      throw DatabaseError(errorDescription: "Check the workout start and end times.")
    }
    guard gym == workout.gym, id == workout.id, name == workout.name, exercises.count == workout.exercises.count else {
      return false
    }
    let expectedStart = try restoredDate(started, startedReferenceSeconds)
    let expectedEnd = try restoredDate(ended, endedReferenceSeconds)
    guard expectedStart == workout.started, expectedEnd == existingEnd else {
      return false
    }
    for (lift, existingLift) in zip(exercises, workout.exercises) {
      guard lift.name == existingLift.name,
        lift.historyName == existingLift.historyName,
        lift.historyStartReferenceSeconds == existingLift.historyStart?.timeIntervalSinceReferenceDate,
        lift.sets.count == existingLift.sets.count
      else { return false }
      for (set, existingSet) in zip(lift.sets, existingLift.sets) {
        guard set.kg == existingSet.weight, set.reps == existingSet.reps,
          set.target == existingSet.target
        else { return false }
      }
    }
    return true
  }

  static func workoutsMatch(_ lhs: Workout, _ rhs: Workout) throws -> Bool {
    guard let lhsEnd = lhs.ended, lhs.started <= lhsEnd,
      let rhsEnd = rhs.ended, rhs.started <= rhsEnd
    else {
      throw DatabaseError(errorDescription: "Check the workout start and end times.")
    }
    guard lhs.gym == rhs.gym, lhs.id == rhs.id, lhs.name == rhs.name,
      lhs.started.timeIntervalSinceReferenceDate == rhs.started.timeIntervalSinceReferenceDate,
      lhsEnd.timeIntervalSinceReferenceDate == rhsEnd.timeIntervalSinceReferenceDate,
      lhs.exercises.count == rhs.exercises.count
    else { return false }
    for index in lhs.exercises.indices {
      let lhsLift = lhs.exercises[index]
      let rhsLift = rhs.exercises[index]
      guard lhsLift.name == rhsLift.name,
        lhsLift.historyName == rhsLift.historyName,
        lhsLift.historyStart?.timeIntervalSinceReferenceDate
          == rhsLift.historyStart?.timeIntervalSinceReferenceDate,
        lhsLift.sets.count == rhsLift.sets.count
      else { return false }
      for setIndex in lhsLift.sets.indices {
        let lhsSet = lhsLift.sets[setIndex]
        let rhsSet = rhsLift.sets[setIndex]
        guard lhsSet.weight == rhsSet.weight, lhsSet.reps == rhsSet.reps,
          lhsSet.target == rhsSet.target
        else { return false }
      }
    }
    return true
  }

  private static func mix64(_ value: UInt64) -> UInt64 {
    var x = value
    x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
    x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
    return x ^ (x >> 31)
  }

  private static func permute56(_ value: UInt64) -> UInt64 {
    let mask: UInt64 = 0x00ff_ffff_ffff_ffff
    var x = value & mask
    x = (x ^ (x >> 28)) &* 0x00a2_b9c7_d3e5_f123 & mask
    return (x ^ (x >> 28)) & mask
  }

  private static func derivedUUID(from base: UUID, exercise: Int, set: Int?) -> UUID {
    let tag: UInt64
    if let set {
      tag = (UInt64(set) << 8) | (UInt64(exercise) << 1)
    } else {
      tag = (UInt64(exercise) << 1) | 1
    }
    var source = base.uuid
    return withUnsafeBytes(of: &source) { raw -> UUID in
      let lo = raw.loadUnaligned(fromByteOffset: 0, as: UInt64.self)
      let hi = raw.loadUnaligned(fromByteOffset: 8, as: UInt64.self)
      let a = mix64(lo ^ tag)
      let p = permute56(hi ^ tag)
      let b = (mix64(hi ^ (tag &* 0x9e37_79b9_7f4a_7c15) ^ a) & 0xff00_0000_0000_0000) | p
      let out: uuid_t = (
        UInt8(truncatingIfNeeded: a >> 56),
        UInt8(truncatingIfNeeded: a >> 48),
        UInt8(truncatingIfNeeded: a >> 40),
        UInt8(truncatingIfNeeded: a >> 32),
        UInt8(truncatingIfNeeded: a >> 24),
        UInt8(truncatingIfNeeded: a >> 16),
        (UInt8(truncatingIfNeeded: a >> 8) & 0x0f) | 0x80,
        UInt8(truncatingIfNeeded: a),
        (UInt8(truncatingIfNeeded: b >> 56) & 0x3f) | 0x80,
        UInt8(truncatingIfNeeded: b >> 48),
        UInt8(truncatingIfNeeded: b >> 40),
        UInt8(truncatingIfNeeded: b >> 32),
        UInt8(truncatingIfNeeded: b >> 24),
        UInt8(truncatingIfNeeded: b >> 16),
        UInt8(truncatingIfNeeded: b >> 8),
        UInt8(truncatingIfNeeded: b)
      )
      return UUID(uuid: out)
    }
  }

  func workout() throws -> Workout {
    let started = try restoredDate(self.started, startedReferenceSeconds)
    let ended = try restoredDate(self.ended, endedReferenceSeconds)
    try validate()
    guard started <= ended else { throw DatabaseError(errorDescription: "Check workout dates.") }
    return Workout(
      id: id, name: name,
      exercises: exercises.enumerated().map { exerciseIndex, lift in
        Exercise(
          id: Self.derivedUUID(from: id, exercise: exerciseIndex, set: nil),
          name: lift.name,
          sets: lift.sets.enumerated().map { setIndex, set in
            Entry(
              id: Self.derivedUUID(from: id, exercise: exerciseIndex, set: setIndex),
              weight: set.kg, reps: set.reps, done: true, target: set.target)
          },
          historyName: lift.historyName,
          historyStart: lift.historyStartReferenceSeconds.map(
            Date.init(timeIntervalSinceReferenceDate:))
        )
      }, started: started, ended: ended, gym: gym)
  }

  static func isValidName(_ value: String) -> Bool {
    let utf8 = value.utf8
    if utf8.isEmpty { return false }
    var hasNonWhitespace = false
    var hasNonASCII = false
    for byte in utf8 {
      if byte < 0x20 || byte == 0x7F { return false }
      if byte >= 0x80 {
        hasNonASCII = true
      } else if byte > 0x20 {
        hasNonWhitespace = true
      }
    }
    if !hasNonASCII {
      return hasNonWhitespace && utf8.count <= 200
    }
    return (1...200).contains(value.count)
      && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && value.rangeOfCharacter(from: .controlCharacters) == nil
  }

  static func validate(_ workout: Workout) throws {
    guard let end = workout.ended, workout.started <= end else {
      throw DatabaseError(errorDescription: "Check the workout start and end times.")
    }
    guard isValidName(workout.name), (1...80).contains(workout.exercises.count),
      workout.exercises.allSatisfy({ lift in
        isValidName(lift.name) && (lift.historyName.map(isValidName) ?? true)
          && (1...50).contains(lift.sets.count)
          && lift.sets.allSatisfy {
            (0...100_000).contains($0.weight) && (1...9999).contains($0.reps)
              && ($0.target?.isValid ?? true)
          }
      })
    else { throw DatabaseError(errorDescription: "Check names, dates, sets, weights and reps.") }
  }

  func validate() throws {
    guard gym.map({ Self.isValidName($0.name) }) ?? true, Self.isValidName(name), started <= ended, (1...80).contains(exercises.count),
      exercises.allSatisfy({ lift in
        Self.isValidName(lift.name) && (lift.historyName.map(Self.isValidName) ?? true)
          && (1...50).contains(lift.sets.count)
          && lift.sets.allSatisfy {
            (0...100_000).contains($0.kg) && (1...9999).contains($0.reps)
              && ($0.target?.isValid ?? true)
          }
      })
    else { throw DatabaseError(errorDescription: "Check names, dates, sets, weights and reps.") }
  }
}

struct HistoryImport {
  var added = 0
  var skipped = 0

  mutating func merge(
    _ record: HistoryRecord, into database: Database, seen: inout Set<UUID>?,
    progress: (Int) -> Void
  ) throws {
    if seen != nil {
      if seen!.insert(record.id).inserted {
        try database.insert(record.workout())
        added += 1
      } else if let existing = try database.workout(id: record.id.uuidString) {
        guard try record.matches(existing) else {
          throw DatabaseError(errorDescription: "A different workout already uses this ID.")
        }
        skipped += 1
      } else {
        try database.insert(record.workout())
        added += 1
      }
    } else if let existing = try database.workout(id: record.id.uuidString) {
      guard try record.matches(existing) else {
        throw DatabaseError(errorDescription: "A different workout already uses this ID.")
      }
      skipped += 1
    } else {
      try database.insert(record.workout())
      added += 1
    }
    if (added + skipped).isMultiple(of: 250) {
      progress(added + skipped)
    }
  }

  static func run(
    file: URL, database: Database, defaultPounds: Bool = false, mapping: [String]? = nil,
    freshDatabase: Bool = false, progress: (Int) -> Void = { _ in }
  ) throws -> Self {
    let stream = try FileHandle(forReadingFrom: file)
    defer { try? stream.close() }
    var json = HistoryJSON()
    var isJSON = false
    var result = Self()
    var seen: Set<UUID>? = freshDatabase ? Set<UUID>() : nil
    var line = Data()
    var number = 0
    var scanned = 0
    var quoted = false
    var csv: WorkoutCSV?
    var detected = false
    func save(_ record: HistoryRecord) throws {
      try result.merge(record, into: database, seen: &seen, progress: progress)
    }
    func consume(atEOF: Bool = false) throws {
      if number & 255 == 0 { try Task.checkCancellation() }
      if csv != nil && !atEOF {
        line.withUnsafeBytes { raw in
          guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
          for i in scanned..<raw.count where base[i] == 34 { quoted.toggle() }
        }
        if quoted {
          line.append(10)
          scanned = line.count
          return
        }
      }
      number += 1
      scanned = 0
      defer { line.removeAll(keepingCapacity: true) }
      if detected {
        var allASCIIWhitespace = true
        line.withUnsafeBytes { raw in
          guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
          for i in 0..<raw.count {
            let b = base[i]
            if b != 9 && b != 13 && b != 32 {
              allASCIIWhitespace = false
              break
            }
          }
        }
        if allASCIIWhitespace { return }
        let session = try line.withUnsafeBytes { raw in
          try csv?.append(utf8: raw.bindMemory(to: UInt8.self))
        }
        if let session { try save(session) }
        return
      }
      guard let text = String(data: line, encoding: .utf8) else {
        throw DatabaseError(errorDescription: "Use UTF-8 text.")
      }
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return }
      detected = true
      csv = try WorkoutCSV(header: trimmed, defaultPounds: defaultPounds, mapping: mapping)
    }
    do {
      try database.transaction {
        var firstChunk = true
        var formatKnown = false
        while var chunk = try stream.read(upToCount: 65536), !chunk.isEmpty {
          try Task.checkCancellation()
          if firstChunk && chunk.starts(with: [0xef, 0xbb, 0xbf]) { chunk.removeFirst(3) }
          firstChunk = false
          if !formatKnown {
            guard let first = chunk.first(where: { ![9, 10, 13, 32].contains($0) }) else {
              continue
            }
            formatKnown = true
            isJSON = first == 123 || first == 91
          }
          if isJSON {
            try autoreleasepool { try json.read(chunk, pounds: defaultPounds, save: save) }
            continue
          }
          try autoreleasepool {
            try chunk.withUnsafeBytes { raw in
              guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
              var pos = 0
              let total = raw.count
              while pos < total {
                guard let offset = memchr(base + pos, 10, total - pos) else {
                  let remaining = total - pos
                  line.append(base + pos, count: remaining)
                  guard line.count <= HistoryRecord.byteLimit else {
                    number += 1
                    throw DatabaseError(errorDescription: "Record exceeds 256 KiB.")
                  }
                  break
                }
                let end = base.distance(to: offset.assumingMemoryBound(to: UInt8.self))
                let sliceLen = end - pos
                if line.isEmpty && !quoted && detected {
                  guard sliceLen <= HistoryRecord.byteLimit else {
                    number += 1
                    throw DatabaseError(errorDescription: "Record exceeds 256 KiB.")
                  }
                  if number & 255 == 0 { try Task.checkCancellation() }
                  var lineQuoted = false
                  var allASCIIWhitespace = true
                  var i = pos
                  while i < end {
                    let b = base[i]
                    if b == 34 {
                      lineQuoted.toggle()
                      allASCIIWhitespace = false
                    } else if b != 9 && b != 13 && b != 32 {
                      allASCIIWhitespace = false
                    }
                    i += 1
                  }
                  if lineQuoted {
                    line.append(base + pos, count: sliceLen)
                    line.append(10)
                    quoted = true
                    scanned = line.count
                  } else {
                    number += 1
                    if !allASCIIWhitespace {
                      let slice = UnsafeBufferPointer(start: base + pos, count: sliceLen)
                      if let session = try csv?.append(utf8: slice) {
                        try save(session)
                      }
                    }
                  }
                  pos = end + 1
                  continue
                }
                if sliceLen > 0 { line.append(base + pos, count: sliceLen) }
                guard line.count <= HistoryRecord.byteLimit else {
                  number += 1
                  throw DatabaseError(errorDescription: "Record exceeds 256 KiB.")
                }
                try consume()
                pos = end + 1
              }
            }
          }
        }
        if !line.isEmpty { try consume(atEOF: true) }
        if let session = try json.finish() { try save(session) }
        if let session = csv?.session() { try save(session) }
        guard result.added + result.skipped > 0 else {
          throw DatabaseError(errorDescription: "Empty history.")
        }
        try Task.checkCancellation()
      }
    } catch is CancellationError { throw CancellationError() } catch {
      throw DatabaseError(
        errorDescription:
          "Line \(isJSON ? json.line : number): \(error.localizedDescription) No changes saved.")
    }
    return result
  }
}

struct HistoryImporter: View {
  @Environment(Store.self) private var store
  @Environment(\.dismiss) private var dismiss
  @State private var pounds = false
  private enum Mode { case automatic, custom, notes }
  @State private var mode = Mode.automatic
  private var notes: Bool { mode == .notes }
  @State private var columns: TableColumns?
  @State private var keep = false
  @State private var choosing = false
  @State private var stage: HistoryStage?
  @State private var job: Task<Void, Never>?
  @State private var status = ""
  private enum Notice {
    case saved(String)
    case unchanged(String)
    case stopped
    case failed(String)
  }
  @State private var notice: Notice?
  @State private var archives = [URL]()

  var body: some View {
    NavigationStack {
      Form {
        if job != nil {
          ProgressView(status)
          Button("Stop Import", role: .destructive) { job?.cancel() }
        } else if let columns {
          ColumnPicker(columns: columns) { mapping in
            self.columns = nil
            if let mapping { run(file: columns.file, mapping: mapping) }
          }
        } else if let stage {
          Section {
            Text(stage.original.lastPathComponent)
            NavigationLink("Review \(stage.count) workouts") { ImportReview(stage: stage) }
            if stage.duplicates > 0 { Text("\(stage.duplicates) duplicates in file") }
            if notes {
              Label(
                "Check dates, sets and weights. Apple Intelligence may make mistakes. \(stage.ignored) lines marked unparsed.",
                systemImage: "exclamationmark.triangle")
              if stage.ignored > 0 {
                ShareLink(
                  "Save Unparsed Lines", item: stage.folder.appending(path: "Unparsed Notes.txt"))
              }
            }
            Toggle("Keep Original File", isOn: $keep)
          } footer: {
            Text(
              "History stores workouts and sets. Keep a private copy of the source to retain other fields such as notes, distances and RPE."
            )
          }
          Button("Import Workouts") { run(file: nil) }
          Button("Discard Preview", role: .destructive) {
            self.stage = nil
            keep = false
            notice = nil
          }
        } else {
          Section {
            Picker("Read as", selection: $mode) {
              Text("Table or JSON").tag(Mode.automatic)
              Text("Map Columns").tag(Mode.custom)
              Text("Notes").tag(Mode.notes)
            }
            Picker("Unlabeled weights", selection: $pounds) {
              Text("Kilograms").tag(false)
              Text("Pounds").tag(true)
            }
            Button("Choose History File", systemImage: "doc") { choosing = true }
              .disabled(store.database == nil || store.active != nil)
          } footer: {
            if store.active != nil {
              Text("Finish or discard your active workout before importing history.")
            } else if mode == .custom {
              Text(
                "Match the columns of a delimited text file once. Move applies your choices to every row without using Apple Intelligence."
              )
            } else if notes {
              Text(
                "Read dated text, PDFs or images in small batches with Apple Intelligence on this device. Review the results before saving."
              )
            } else {
              Text(
                "Choose Move JSON, Strong, Hevy or a table with date, exercise and reps or seconds. Group rows by workout. Missing names default to Workout and missing weights and durations to zero."
              )
            }
          }
          if !archives.isEmpty {
            Section("Original files") {
              ForEach(archives, id: \.self) { file in
                ShareLink(item: file) { Label(file.lastPathComponent, systemImage: "doc") }
                  .swipeActions(allowsFullSwipe: false) {
                    Button("Delete Copy", role: .destructive) {
                      do {
                        try FileManager.default.removeItem(at: file.deletingLastPathComponent())
                        archives.removeAll { $0 == file }
                      } catch { notice = .failed(error.localizedDescription) }
                    }
                  }
              }
            }
          }
        }
        switch notice {
        case .saved(let text):
          Label(text, systemImage: "checkmark.circle.fill").foregroundStyle(.primary, .green)
        case .unchanged(let text):
          Label(text, systemImage: "info.circle")
        case .stopped:
          Label("Import stopped. No changes saved.", systemImage: "pause.circle")
        case .failed(let text):
          Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.primary, .orange)
        case nil:
          EmptyView()
        }
      }
      .navigationTitle("Import History").navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("Done") { dismiss() }.disabled(job != nil) }
      .fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { result in
        do { run(file: try result.get()) } catch { notice = .failed(error.localizedDescription) }
      }
    }
    .task(id: store.revision) {
      guard let url = store.database?.url else { return }
      archives = await Task.detached {
        let manager = FileManager.default
        let folders =
          (try? manager.contentsOfDirectory(
            at: HistoryStage.archives(for: url), includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder in
          try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first
        }
      }.value
    }
    .onAppear { pounds = store.pounds }
    .interactiveDismissDisabled(job != nil)
  }

  private func run(file: URL?, mapping: [String]? = nil) {
    guard let url = store.database?.url, job == nil else { return }
    status = file == nil ? "Saving workouts…" : "Reading file…"
    notice = nil
    let update: @MainActor @Sendable (String) -> Void = { status = $0 }
    let preview = stage
    let saveFile = keep
    let useNotes = notes
    let usePounds = pounds
    job = Task {
      defer { job = nil }
      do {
        if let file, mode == .custom, mapping == nil {
          columns = try await Task.detached { try TableColumns.read(file) }.value
        } else if let file {
          let task = Task.detached(priority: .userInitiated) {
            try await HistoryStage.prepare(
              file: file, pounds: usePounds, notes: useNotes, mapping: mapping
            ) {
              value in
              Task { @MainActor in update(value) }
            }
          }
          stage = try await withTaskCancellationHandler {
            try await task.value
          } onCancel: {
            task.cancel()
          }
        } else if let preview {
          let task = Task.detached(priority: .userInitiated) {
            try preview.commit(to: url, keepOriginal: saveFile)
          }
          let result = try await withTaskCancellationHandler {
            try await task.value
          } onCancel: {
            task.cancel()
          }
          stage = nil
          keep = false
          await store.refresh()
          let workouts = result.added == 1 ? "workout" : "workouts"
          let duplicates = result.skipped == 1 ? "duplicate" : "duplicates"
          let skipped = result.skipped > 0 ? " Skipped \(result.skipped) \(duplicates)." : ""
          notice = result.added == 0
            ? .unchanged("No new workouts." + skipped)
            : .saved("Added \(result.added) \(workouts)." + skipped)
        }
      } catch is CancellationError { notice = .stopped } catch {
        notice = .failed(error.localizedDescription)
      }
    }
  }
}

private struct ImportReview: View {
  let stage: HistoryStage
  @State private var rows = [SessionRow]()
  @State private var cursors = [SessionRow]()
  @State private var message = ""
  @State private var selected: Workout?
  var body: some View {
    List {
      if !message.isEmpty { Text(message) }
      ForEach(rows) { row in
        Button {
          Task {
            do {
              selected = try await stage.readWorkout(id: row.id)
            } catch { message = error.localizedDescription }
          }
        } label: {
          VStack(alignment: .leading) {
            Text(row.name)
            Text("\(row.end.formatted()) · \(row.sets) sets").font(.caption).foregroundStyle(
              .secondary)
          }
        }.tint(.primary)
      }
    }
    .id(cursors.count)
    .navigationTitle("Review Workouts")
    .sheet(item: $selected) { workout in
      NavigationStack {
        WorkoutDetail(workout: workout, allowRepeat: false)
          .toolbar { Button("Done") { selected = nil } }
      }
    }
    .safeAreaInset(edge: .bottom) {
      HStack {
        Button("Previous") { cursors.removeLast() }.disabled(cursors.isEmpty)
        Spacer()
        Text("\(cursors.count + 1) / \((stage.count + 39) / 40)").monospacedDigit()
        Spacer()
        Button("Next") { if let last = rows.last { cursors.append(last) } }
          .disabled(rows.isEmpty || (cursors.count + 1) * 40 >= stage.count)
      }.padding().background(.bar)
    }
    .task(id: cursors.count) {
      rows = []
      let cursor = cursors.last
      do {
        let page = try await stage.readPage(after: cursor)
        guard !Task.isCancelled else { return }
        rows = page
      } catch is CancellationError {} catch { message = error.localizedDescription }
    }
  }
}
