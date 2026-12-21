import SwiftUI

struct CompanionView: View {
  @Environment(Store.self) private var store
  @Environment(\.scenePhase) private var phase
  @State private var session = CompanionSession()
  @State private var writable = false
  @State private var noAddress = false
  @State private var copied = false

  var body: some View {
    Form {
      Section {
        Toggle("Allow Journal Changes", isOn: $writable).disabled(session.running)
      } footer: {
        Text(
          "Anyone with the code can read your routines and workout history over Wi-Fi. With changes enabled, they can also add, edit and permanently delete workouts and routines, change your schedule and update training settings."
        )
      }
      Section {
        if session.running {
          if let code = session.code {
            LabeledContent("Requests", value: String(session.requests))
            Button(copied ? "Code Copied" : "Copy Pairing Code", systemImage: "doc.on.doc") {
              UIPasteboard.general.setItems(
                [["public.utf8-plain-text": code]],
                options: [.expirationDate: Date.now.addingTimeInterval(120)])
              copied = true
            }
            DisclosureGroup("Show Code") {
              Text(code).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
            }
          } else {
            ProgressView("Starting…")
          }
          Button("Stop Sharing", role: .destructive) { session.stop() }
        } else {
          Button("Start Sharing", systemImage: "wifi") {
            copied = false
            guard let address = Self.wifiAddress() else {
              noAddress = true
              return
            }
            noAddress = false
            session.start(address: address, store: store, writable: writable)
          }
          if noAddress {
            Label("Connect to a Wi-Fi network with IPv4 and try again.", systemImage: "wifi.slash")
          } else if let error = session.error {
            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.primary, .orange)
          }
        }
      } footer: {
        Text(
          "On your computer, run move-mcp --pair and paste the code. Keep this screen open. Leaving it or putting Move in the background ends sharing."
        )
      }
    }
    .navigationTitle("MCP Companion")
    .onDisappear { session.stop() }
    .onChange(of: phase) { _, value in if value == .background { session.stop() } }
  }

  private static func wifiAddress() -> String? {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let head else { return nil }
    defer { freeifaddrs(head) }
    var next: UnsafeMutablePointer<ifaddrs>? = head
    while let entry = next?.pointee {
      next = entry.ifa_next
      guard String(cString: entry.ifa_name) == "en0", let address = entry.ifa_addr,
        address.pointee.sa_family == AF_INET
      else { continue }
      var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      if getnameinfo(
        address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0,
        NI_NUMERICHOST) == 0
      {
        return String(cString: host)
      }
    }
    return nil
  }
}
