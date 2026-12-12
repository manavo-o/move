// macOS loopback fixture using the same listener and database as the iPhone.
import Foundation

let store = Store(url: URL(fileURLWithPath: CommandLine.arguments[1]))
store.start(store.journal.routines[0])
store.journal.active?.exercises[0].sets[0].done = true
store.finish()
let session = CompanionSession()
session.start(address: "127.0.0.1", store: store, writable: true)
Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { timer in
  if let code = session.code {
    print(code)
    fflush(stdout)
    timer.invalidate()
  } else if session.error != nil { exit(1) }
}
RunLoop.main.run()
