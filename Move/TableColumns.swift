import SwiftUI

struct TableColumns {
  let file: URL
  let labels: [String]

  static func read(_ file: URL) throws -> Self {
    let access = file.startAccessingSecurityScopedResource()
    defer { if access { file.stopAccessingSecurityScopedResource() } }
    let input = try FileHandle(forReadingFrom: file)
    defer { try? input.close() }
    let data = try input.read(upToCount: 65536) ?? Data()
    guard let first = data.split(separator: 10, maxSplits: 1).first,
      let header = String(data: first, encoding: .utf8)
    else {
      throw DatabaseError(
        errorDescription: "Choose UTF-8 text with column names on the first line.")
    }
    let delimiter = WorkoutCSV.separator(header)
    let labels = try WorkoutCSV.fields(header, delimiter: delimiter)
    guard labels.count >= 3 else {
      throw DatabaseError(errorDescription: "Use comma, tab, semicolon or pipe separators.")
    }
    return Self(file: file, labels: labels)
  }
}

struct ColumnPicker: View {
  let columns: TableColumns
  let finish: ([String]?) -> Void
  @State private var choices = [String: Int]()
  private let fields = [
    "Date", "Exercise", "Reps", "Seconds", "Workout", "Weight", "Unit", "Sets", "Duration",
    "End time",
  ]

  var body: some View {
    Section {
      ForEach(fields, id: \.self) { field in
        Picker(
          field,
          selection: Binding(
            get: { choices[field] ?? -1 },
            set: { index in
              choices[field] = index < 0 ? nil : index
            })
        ) {
          Text("None").tag(-1)
          ForEach(columns.labels.indices, id: \.self) { index in
            Text("\(index + 1). \(columns.labels[index])").tag(index)
          }
        }
      }
    } header: {
      Text(columns.file.lastPathComponent)
    } footer: {
      Text(
        "Choose date, exercise and either reps or seconds. Use each column once. Weight follows your selected unit unless there’s a unit column."
      )
    }
    Button("Review Workouts") {
      var mapping = Array(repeating: "", count: columns.labels.count)
      for (key, index) in choices { mapping[index] = key }
      finish(mapping)
    }
    .disabled(
      choices["Date"] == nil || choices["Exercise"] == nil
        || (choices["Reps"] == nil && choices["Seconds"] == nil)
        || Set(choices.values).count != choices.count)
    Button("Cancel", role: .cancel) { finish(nil) }
  }
}
