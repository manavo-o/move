import Foundation

let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
let file = root.appending(path: "sets.csv")
var fixture = "Date,Workout Name,Exercise Name,Weight,Reps,Notes\n"
for session in 0..<10000 {
  for _ in 0..<10 {
    fixture += "2025-01-01 10:00:00,\"Day, \(session)\",Développé,80.5,8,\"one \"\"two\"\"\"\n"
  }
}
try Data(fixture.utf8).write(to: file)
fixture = ""
let database = try Database(root.appending(path: "journal.sqlite"))
let duration = try ContinuousClock().measure {
  let result = try HistoryImport.run(file: file, database: database)
  precondition(result.added == 10000 && result.skipped == 0)
}
var count = 0
try database.forEachWorkout { session in
  precondition(session.volume == 6440 && session.exercises.first?.name == "Développé")
  count += 1
}
precondition(count == 10000)
print(duration)
