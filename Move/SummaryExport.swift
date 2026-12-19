import SwiftUI
import UniformTypeIdentifiers

struct SummaryDocument: FileDocument {
  static var readableContentTypes: [UTType] { [.json] }
  let data: Data

  init(data: Data) { self.data = data }
  init(configuration: ReadConfiguration) throws {
    guard let content = configuration.file.regularFileContents else {
      throw CocoaError(.fileReadCorruptFile)
    }
    data = content
  }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}

struct SummaryExport: View {
  let rowBackground: Color
  @Environment(Store.self) var store
  @State private var document: SummaryDocument?
  @State private var exporting = false
  @State private var busy = false
  @State private var error: String?
  var body: some View {
    Section {
      Button("Export Exercise Summary", systemImage: "square.and.arrow.up") {
        guard let url = store.database?.url else { return }
        busy = true
        Task {
          defer { busy = false }
          do {
            let data = try await Task.detached {
              let records = try Database(url, reader: true).summary()
              return try JSONEncoder().encode(records)
            }.value
            document = SummaryDocument(data: data)
            exporting = true
          } catch { self.error = error.localizedDescription }
        }
      }
      .disabled(busy || store.totals.isEmpty)
      .fileExporter(
        isPresented: $exporting, document: document, contentType: .json,
        defaultFilename: "Move Summary"
      ) { result in
        if case .failure(let failure) = result { error = failure.localizedDescription }
      }
      if let error { Text(error).foregroundStyle(.secondary) }
    } footer: {
      Text(
        "Saves exercise names, set and session counts, best weights in kg, and best reps or seconds to a JSON file. You can use it with the optional desktop MCP companion."
      )
    }
    .listRowBackground(rowBackground)
  }
}
