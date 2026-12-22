import SwiftUI

final class HistoryExport: Sendable {
  let file: URL
  let count: Int

  private init(file: URL, count: Int) {
    self.file = file
    self.count = count
  }

  deinit {
    try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
  }

  private static let hexDigits: [UInt8] = Array("0123456789ABCDEF".utf8)
  private static let idKey = Array("{\"id\":\"".utf8)
  private static let nameKey = Array("\",\"name\":".utf8)
  private static let startedKey = Array(",\"started\":\"".utf8)
  private static let endedKey = Array("\",\"ended\":\"".utf8)
  private static let exercisesKey = Array("\",\"exercises\":[".utf8)
  private static let liftNameKey = Array("{\"name\":".utf8)
  private static let setsKey = Array(",\"sets\":[".utf8)
  private static let kgKey = Array("{\"kg\":".utf8)
  private static let repsKey = Array(",\"reps\":".utf8)
  private static let targetLowerKey = Array(",\"target\":{\"lower\":".utf8)
  private static let targetUpperKey = Array(",\"upper\":".utf8)
  private static let historyNameKey = Array(",\"historyName\":".utf8)
  private static let historyStartKey = Array(",\"historyStartReferenceSeconds\":".utf8)
  private static let startedRefKey = Array("],\"startedReferenceSeconds\":".utf8)
  private static let endedRefKey = Array(",\"endedReferenceSeconds\":".utf8)

  private static func appendUUID(_ uuid: UUID, into out: inout [UInt8]) {
    var bytes = uuid.uuid
    withUnsafeBytes(of: &bytes) { raw in
      hexDigits.withUnsafeBufferPointer { hex in
        for i in 0..<16 {
          if i == 4 || i == 6 || i == 8 || i == 10 { out.append(45) }
          let b = Int(raw[i])
          out.append(hex[b >> 4])
          out.append(hex[b & 0x0f])
        }
      }
    }
  }

  private static func appendJSONString(_ value: String, into out: inout [UInt8]) {
    out.append(34)
    var s = value
    s.withUTF8 { utf8 in
      var segmentStart = 0
      let count = utf8.count
      for i in 0..<count {
        let b = utf8[i]
        if b == 34 || b == 92 {
          if i > segmentStart {
            out.append(contentsOf: UnsafeBufferPointer(rebasing: utf8[segmentStart..<i]))
          }
          out.append(92)
          out.append(b)
          segmentStart = i + 1
        }
      }
      if segmentStart < count {
        out.append(contentsOf: UnsafeBufferPointer(rebasing: utf8[segmentStart..<count]))
      }
    }
    out.append(34)
  }

  private static func appendUInt(_ value: Int, into out: inout [UInt8]) {
    if value < 10 {
      out.append(UInt8(48 + value))
      return
    }
    var n = value
    var digits: (
      UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
      UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
    ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    var len = 0
    withUnsafeMutableBytes(of: &digits) { buf in
      while n > 0 {
        let q = n / 10
        buf[len] = UInt8(48 + (n - q * 10))
        len += 1
        n = q
      }
      var i = len
      while i > 0 {
        i -= 1
        out.append(buf[i])
      }
    }
  }

  private static func appendTwoDigits(_ value: Int, into out: inout [UInt8]) {
    let q = value / 10
    out.append(UInt8(48 + q))
    out.append(UInt8(48 + (value - q * 10)))
  }

  private static func appendFourDigits(_ value: Int, into out: inout [UInt8]) {
    let hi = value / 100
    appendTwoDigits(hi, into: &out)
    appendTwoDigits(value - hi * 100, into: &out)
  }

  private static func appendISO8601UTC(referenceSeconds: Double, into out: inout [UInt8]) -> Bool {
    guard referenceSeconds.isFinite,
      let floored = Int64(exactly: floor(referenceSeconds))
    else { return false }
    let (unixSeconds, overflow) = floored.addingReportingOverflow(978_307_200)
    guard !overflow else { return false }
    let days = unixSeconds >= 0 ? unixSeconds / 86400 : (unixSeconds - 86399) / 86400
    let secsOfDay = Int(unixSeconds - days * 86400)
    let z = days + 719_468
    let era = (z >= 0 ? z : z - 146_096) / 146_097
    let doe = z - era * 146_097
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
    let y = yoe + era * 400
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    let mp = (5 * doy + 2) / 153
    let d = Int(doy - (153 * mp + 2) / 5 + 1)
    let m = Int(mp + (mp < 10 ? 3 : -9))
    let year = y + (m <= 2 ? 1 : 0)
    guard (1583...9999).contains(year) else { return false }
    let hour = secsOfDay / 3600
    let rem = secsOfDay - hour * 3600
    let minute = rem / 60
    let second = rem - minute * 60
    appendFourDigits(Int(year), into: &out)
    out.append(45)
    appendTwoDigits(m, into: &out)
    out.append(45)
    appendTwoDigits(d, into: &out)
    out.append(84)
    appendTwoDigits(hour, into: &out)
    out.append(58)
    appendTwoDigits(minute, into: &out)
    out.append(58)
    appendTwoDigits(second, into: &out)
    out.append(90)
    return true
  }

  private static func appendWeight(_ value: Double, into out: inout [UInt8]) {
    let whole = Int(value)
    if Double(whole) == value {
      appendUInt(whole, into: &out)
      return
    }
    let scaled = value * 4
    let quarters = Int(scaled)
    if Double(quarters) == scaled {
      appendUInt(quarters >> 2, into: &out)
      out.append(46)
      switch quarters & 3 {
      case 1:
        out.append(50)
        out.append(53)
      case 2:
        out.append(53)
      default:
        out.append(55)
        out.append(53)
      }
      return
    }
    out.append(contentsOf: String(value).utf8)
  }

  private static func appendEncodedWorkout(
    _ workout: Workout, end: Date, into out: inout [UInt8]
  ) -> Bool {
    let startedRef = workout.started.timeIntervalSinceReferenceDate
    let endedRef = end.timeIntervalSinceReferenceDate
    guard startedRef.isFinite, endedRef.isFinite else { return false }
    let startOffset = out.count
    out.append(contentsOf: idKey)
    appendUUID(workout.id, into: &out)
    out.append(contentsOf: nameKey)
    appendJSONString(workout.name, into: &out)
    out.append(contentsOf: startedKey)
    guard appendISO8601UTC(referenceSeconds: startedRef, into: &out) else {
      out.removeSubrange(startOffset...)
      return false
    }
    out.append(contentsOf: endedKey)
    guard appendISO8601UTC(referenceSeconds: endedRef, into: &out) else {
      out.removeSubrange(startOffset...)
      return false
    }
    out.append(contentsOf: exercisesKey)
    for liftIndex in workout.exercises.indices {
      if liftIndex > 0 { out.append(44) }
      let lift = workout.exercises[liftIndex]
      out.append(contentsOf: liftNameKey)
      appendJSONString(lift.name, into: &out)
      out.append(contentsOf: setsKey)
      for setIndex in lift.sets.indices {
        if setIndex > 0 { out.append(44) }
        let entry = lift.sets[setIndex]
        out.append(contentsOf: kgKey)
        appendWeight(entry.weight, into: &out)
        out.append(contentsOf: repsKey)
        appendUInt(entry.reps, into: &out)
        if let target = entry.target {
          out.append(contentsOf: targetLowerKey)
          appendUInt(target.lower, into: &out)
          out.append(contentsOf: targetUpperKey)
          appendUInt(target.upper, into: &out)
          out.append(125)
        }
        out.append(125)
      }
      out.append(93)
      if let historyName = lift.historyName {
        out.append(contentsOf: historyNameKey)
        appendJSONString(historyName, into: &out)
      }
      if let historyStart = lift.historyStart {
        let ref = historyStart.timeIntervalSinceReferenceDate
        guard ref.isFinite else {
          out.removeSubrange(startOffset...)
          return false
        }
        out.append(contentsOf: historyStartKey)
        out.append(contentsOf: String(ref).utf8)
      }
      out.append(125)
    }
    out.append(contentsOf: startedRefKey)
    out.append(contentsOf: String(startedRef).utf8)
    out.append(contentsOf: endedRefKey)
    out.append(contentsOf: String(endedRef).utf8)
    out.append(125)
    return true
  }

  static func prepare(
    databaseURL: URL, progress: (Int) -> Void = { _ in }
  ) throws -> Self {
    let database = try Database(databaseURL, reader: true)
    let id = UUID()
    let folder = URL.temporaryDirectory.appending(path: id.uuidString)
    let file = folder.appending(path: "Move History.jsonl")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    do {
      try Data().write(to: file)
      let stream = try FileHandle(forWritingTo: file)
      var fallbackEncoder: JSONEncoder?
      let flushThreshold = 128 * 1024
      var buffer = [UInt8]()
      buffer.reserveCapacity(flushThreshold + 4096)
      var count = 0
      do {
        try database.forEachWorkout { workout in
          do {
            try HistoryRecord.validate(workout)
            let end = workout.ended!
            let recordStart = buffer.count
            if workout.gym != nil || !appendEncodedWorkout(workout, end: end, into: &buffer) {
              let encoder: JSONEncoder
              if let existing = fallbackEncoder {
                encoder = existing
              } else {
                let created = JSONEncoder()
                created.dateEncodingStrategy = .iso8601
                fallbackEncoder = created
                encoder = created
              }
              let data = try encoder.encode(try HistoryRecord.from(workout))
              buffer.append(contentsOf: data)
            }
            guard buffer.count - recordStart <= HistoryRecord.byteLimit else {
              buffer.removeSubrange(recordStart...)
              throw DatabaseError(errorDescription: "Record exceeds 256 KiB.")
            }
            buffer.append(10)
            if buffer.count >= flushThreshold {
              try stream.write(contentsOf: buffer)
              buffer.removeAll(keepingCapacity: true)
            }
          } catch {
            throw DatabaseError(
              errorDescription: "Couldn’t export “\(workout.name)”. \(error.localizedDescription)")
          }
          count += 1
          if count.isMultiple(of: 250) { progress(count) }
        }
        if !buffer.isEmpty { try stream.write(contentsOf: buffer) }
        try stream.close()
      } catch {
        try? stream.close()
        throw error
      }
      try Task.checkCancellation()
      guard count > 0 else { throw DatabaseError(errorDescription: "No workouts to export.") }
      return Self(file: file, count: count)
    } catch {
      try? FileManager.default.removeItem(at: folder)
      throw error
    }
  }
}

struct HistoryExportButton: View {
  @Environment(Store.self) private var store
  @State private var showing = false

  var body: some View {
    Button("Export History", systemImage: "square.and.arrow.up") { showing = true }
      .disabled(store.latest == nil)
      .sheet(isPresented: $showing) {
        if let url = store.database?.url {
          HistoryExporter(databaseURL: url)
            .presentationDetents([.medium, .large])
        }
      }
  }
}

private struct HistoryExporter: View {
  let databaseURL: URL
  @Environment(\.dismiss) private var dismiss
  @State private var prepared: HistoryExport?
  @State private var saving = false
  @State private var processed = 0
  @State private var failure: String?

  var body: some View {
    NavigationStack {
      Form {
        Section {
          if let failure {
            Label(failure, systemImage: "exclamationmark.triangle")
          } else if let prepared {
            LabeledContent("Completed workouts", value: prepared.count.formatted())
            Button("Save to Files", systemImage: "folder") { saving = true }
          } else {
            ProgressView("Preparing history…")
            if processed > 0 { Text("Processed \(processed) workouts") }
          }
        } footer: {
          Text(
            "Includes all completed workouts, dates, exercises and sets in kilograms. Routines, settings and active workouts stay on this device. Restore the JSON Lines file with Import History."
          )
        }
      }
      .navigationTitle("Export History").navigationBarTitleDisplayMode(.inline)
      .toolbar { Button(prepared == nil && failure == nil ? "Cancel" : "Done") { dismiss() } }
      .sheet(isPresented: $saving) {
        if let prepared { HistoryFilePicker(export: prepared).ignoresSafeArea() }
      }
    }
    .task {
      guard prepared == nil else { return }
      let url = databaseURL
      let update: @MainActor @Sendable (Int) -> Void = { processed = $0 }
      let task = Task.detached(priority: .userInitiated) {
        try HistoryExport.prepare(databaseURL: url) { count in
          Task { @MainActor in update(count) }
        }
      }
      do {
        let result = try await withTaskCancellationHandler {
          try await task.value
        } onCancel: {
          task.cancel()
        }
        try Task.checkCancellation()
        prepared = result
      } catch is CancellationError {
      } catch { failure = error.localizedDescription }
    }
  }
}

private struct HistoryFilePicker: UIViewControllerRepresentable {
  let export: HistoryExport
  func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
    UIDocumentPickerViewController(forExporting: [export.file], asCopy: true)
  }
  func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}
