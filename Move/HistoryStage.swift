import Foundation

// Only the file URLs cross actors. Review and commit each use their own connection.
final class HistoryStage: Sendable {
  let folder: URL
  let original: URL
  let databaseURL: URL
  let count: Int
  let duplicates: Int
  let ignored: Int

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
    Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: temporary) }
  }

  // A provider may require a full download. Hold at most one block during the copy.
  private static func copySource(_ file: URL, to destination: URL) throws {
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
      throw error
    }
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
      let db = try Database(folder.appending(path: "preview.sqlite"))
      let result = try HistoryImport.run(
        file: input, database: db, defaultPounds: pounds, mapping: mapping
      ) {
        progress("Checked \($0) workouts…")
      }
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
    let archive = Self.archives(for: url).appending(path: UUID().uuidString)
    do {
      if keepOriginal {
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
          at: original, to: archive.appending(path: original.lastPathComponent))
      }
      let skipped = try target.mergePreview(databaseURL) {
        try HistoryRecord.from($0) == HistoryRecord.from($1)
      }
      return HistoryImport(added: count - skipped, skipped: skipped + duplicates)
    } catch {
      if keepOriginal { try? FileManager.default.removeItem(at: archive) }
      throw error
    }
  }
}
