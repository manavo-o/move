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
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      let flushThreshold = 128 * 1024
      var buffer = Data()
      buffer.reserveCapacity(flushThreshold)
      var count = 0
      do {
        try database.forEachWorkout { workout in
          do {
            let record = try HistoryRecord.from(workout)
            try record.validate()
            let data = try encoder.encode(record)
            guard data.count <= HistoryRecord.byteLimit else {
              throw DatabaseError(errorDescription: "Record exceeds 256 KiB.")
            }
            buffer.append(data)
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
