import Foundation

final class HistoryStage: @unchecked Sendable {
  let folder: URL
  let original: URL
  let databaseURL: URL
  let count: Int
  let duplicates: Int
  let ignored: Int
  private let readerQueue = DispatchQueue(label: "Move.stageReader", qos: .userInitiated)
  private var reader: Database?

  private init(folder: URL, original: URL, result: HistoryImport, ignored: Int) {
    self.folder = folder
    self.original = original
    databaseURL = folder.appending(path: "preview.sqlite")
    count = result.added
    duplicates = result.skipped
    self.ignored = ignored
  }

  deinit {
    let temporary = folder
    let db = reader
    reader = nil
    readerQueue.async(flags: .barrier) {
      _ = db
      try? FileManager.default.removeItem(at: temporary)
    }
  }

  private func withReader<T>(_ operation: @escaping (Database) throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      readerQueue.async {
        let result = Result<T, Error> {
          let db: Database
          if let existing = self.reader {
            db = existing
          } else {
            let opened = try Database(self.databaseURL, reader: true)
            self.reader = opened
            db = opened
          }
          return try operation(db)
        }
        continuation.resume(with: result)
      }
    }
  }

  func readPage(after cursor: SessionRow?) async throws -> [SessionRow] {
    try await withReader { try $0.page(after: cursor) }
  }

  func readWorkout(id: String) async throws -> Workout? {
    try await withReader { try $0.workout(id: id) }
  }

  private static func copyChunked(_ file: URL, to destination: URL) throws {
    let input = try FileHandle(forReadingFrom: file)
    defer { try? input.close() }
    try Data().write(to: destination)
    let output = try FileHandle(forWritingTo: destination)
    do {
      while let block = try input.read(upToCount: 1024 * 1024), !block.isEmpty {
        try Task.checkCancellation()
        try output.write(contentsOf: block)
      }
      try output.close()
    } catch {
      try? output.close()
      try? FileManager.default.removeItem(at: destination)
      throw error
    }
  }

  private static func copySource(_ file: URL, to destination: URL) throws {
    let values = try? file.resourceValues(forKeys: [.isUbiquitousItemKey])
    if file.isFileURL && values?.isUbiquitousItem != true {
      do {
        try FileManager.default.copyItem(at: file, to: destination)
        return
      } catch {
        try? FileManager.default.removeItem(at: destination)
      }
    }
    try copyChunked(file, to: destination)
  }

  static func prepare(
    file: URL, pounds: Bool, notes: Bool, mapping: [String]? = nil,
    progress: @escaping @Sendable (String) -> Void
  ) async throws -> HistoryStage {
    let manager = FileManager.default
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
    let original = folder.appending(path: "source").appending(path: file.lastPathComponent)
    try manager.createDirectory(
      at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
    do {
      let access = file.startAccessingSecurityScopedResource()
      defer { if access { file.stopAccessingSecurityScopedResource() } }
      try copySource(file, to: original)
      try Task.checkCancellation()
      let input = notes ? folder.appending(path: "converted.tsv") : original
      let ignored =
        notes ? try await HistoryNotes.convert(original, to: input, progress: progress) : 0
      progress("Checking workouts…")
      let db = try Database(folder.appending(path: "preview.sqlite"), staging: true)
      let result = try HistoryImport.run(
        file: input, database: db, defaultPounds: pounds, mapping: mapping, freshDatabase: true
      ) {
        progress("Checked \($0) workouts…")
      }
      try db.finishStaging()
      return HistoryStage(folder: folder, original: original, result: result, ignored: ignored)
    } catch {
      try? manager.removeItem(at: folder)
      throw error
    }
  }

  static func archives(for database: URL) -> URL {
    database.deletingLastPathComponent().appending(path: "Import Originals")
  }

  func commit(to url: URL, keepOriginal: Bool) throws -> HistoryImport {
    try Task.checkCancellation()
    let target = try Database(url)
    let skipped = try target.mergePreview(databaseURL) {
      try HistoryRecord.workoutsMatch($0, $1)
    }
    if keepOriginal && FileManager.default.fileExists(atPath: original.path) {
      let manager = FileManager.default
      let archive = Self.archives(for: url).appending(path: UUID().uuidString)
      do {
        try manager.createDirectory(at: archive, withIntermediateDirectories: true)
        try manager.moveItem(at: original, to: archive.appending(path: original.lastPathComponent))
      } catch {
        try? manager.removeItem(at: archive)
        throw error
      }
    }
    return HistoryImport(added: count - skipped, skipped: skipped + duplicates)
  }
}
