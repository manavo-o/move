import CryptoKit
import Foundation
import Network
import Observation

@Observable final class CompanionSession {
  private(set) var code: String?
  private(set) var error: String?
  private(set) var requests = 0
  private var listener: NWListener?
  private var peers = [NWConnection]()
  var running: Bool { listener != nil }

  func stop() {
    listener?.cancel()
    listener = nil
    code = nil
    for peer in peers { peer.cancel() }
    peers.removeAll()
  }

  func start(address: String, store: Store, writable: Bool) {
    stop()
    requests = 0
    error = nil
    let key = SymmetricKey(size: .bits256)
    do {
      let parameters = NWParameters.tcp
      parameters.requiredLocalEndpoint = .hostPort(host: .init(address), port: .any)
      let server = try NWListener(using: parameters)
      listener = server
      server.stateUpdateHandler = { [weak self, weak server] state in
        guard let self, let server, self.listener === server else { return }
        switch state {
        case .ready:
          guard let port = server.port else {
            self.stop()
            return
          }
          let secret = key.withUnsafeBytes { Data($0).base64EncodedString() }
          self.code = "\(address):\(port.rawValue):\(secret)"
        case .failed, .waiting:
          self.stop()
          self.error = "Check Wi-Fi and local network access, then try again."
        default: break
        }
      }
      server.newConnectionHandler = { [weak self, weak server] peer in
        guard let self, let server, self.listener === server, self.peers.count < 8 else {
          peer.cancel()
          return
        }
        self.serve(peer, key: key, store: store, writable: writable)
      }
      server.start(queue: .main)
    } catch { self.error = "Couldn’t start sharing." }
  }

  private func close(_ peer: NWConnection) {
    peers.removeAll { $0 === peer }
    peer.cancel()
  }

  private func serve(_ peer: NWConnection, key: SymmetricKey, store: Store, writable: Bool) {
    peers.append(peer)
    peer.start(queue: .main)
    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.close(peer) }
    let challenge = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    peer.send(content: challenge, completion: .idempotent)
    peer.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] header, _, _, _ in
      guard let self, self.peers.contains(where: { $0 === peer }) else { return }
      guard let header, header.count == 4 else {
        self.close(peer)
        return
      }
      let length = header.reduce(0) { $0 * 256 + Int($1) }
      guard (28...65536).contains(length) else {
        self.close(peer)
        return
      }
      peer.receive(minimumIncompleteLength: length, maximumLength: length) {
        [weak self] data, _, _, _ in
        guard let self, self.peers.contains(where: { $0 === peer }) else { return }
        do {
          guard let data, data.count == length else {
            self.close(peer)
            return
          }
          let box = try AES.GCM.SealedBox(combined: data)
          let request = try AES.GCM.open(
            box, using: key, authenticating: Data("Move1 request".utf8) + challenge)
          self.requests += 1
          Task { @MainActor in
            guard self.peers.contains(where: { $0 === peer }) else { return }
            do {
              let response = await CompanionAPI.reply(to: request, store: store, writable: writable)
              guard self.peers.contains(where: { $0 === peer }) else { return }
              try self.send(response, to: peer, key: key, challenge: challenge, tag: box.tag)
            } catch { self.close(peer) }
          }
        } catch { self.close(peer) }
      }
    }
  }

  private func send(
    _ result: Data, to peer: NWConnection, key: SymmetricKey, challenge: Data, tag: Data
  ) throws {
    var response = result
    if response.count > 2_000_000 { response = Data(#"{"error":"Result too large"}"#.utf8) }
    let aad = Data("Move1 response".utf8) + challenge + tag
    let sealed = try AES.GCM.seal(response, using: key, authenticating: aad)
    guard let body = sealed.combined else {
      self.close(peer)
      return
    }
    let prefix = withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) }
    peer.send(
      content: prefix + body,
      completion: .contentProcessed { [weak self] _ in self?.close(peer) })
  }
}
