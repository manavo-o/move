import CryptoKit
import Foundation
import Network
import Observation

@Observable final class CompanionSession {
  private(set) var code: String?
  private(set) var error: String?
  private(set) var requests = 0
  private(set) var running = false
  @ObservationIgnored private let queue = DispatchQueue(label: "Move.companion", qos: .userInitiated)
  @ObservationIgnored private var transport: Transport?
  @ObservationIgnored private var generation: UInt64 = 0

  func stop() {
    generation &+= 1
    let previous = transport
    transport = nil
    running = false
    code = nil
    previous?.stop()
  }

  func start(address: String, store: Store, writable: Bool) {
    stop()
    requests = 0
    error = nil
    running = true
    let token = generation
    let key = SymmetricKey(size: .bits256)
    let next = Transport(
      address: address,
      key: key,
      store: store,
      writable: writable,
      queue: queue,
      onReady: { [weak self] code in
        DispatchQueue.main.async {
          guard let self, self.generation == token else { return }
          self.code = code
        }
      },
      onFailure: { [weak self] message in
        DispatchQueue.main.async {
          guard let self, self.generation == token else { return }
          self.stop()
          self.error = message
        }
      },
      onRequest: { [weak self] in
        DispatchQueue.main.async {
          guard let self, self.generation == token else { return }
          self.requests += 1
        }
      })
    transport = next
    next.start()
  }

  private final class PeerState: @unchecked Sendable {
    let connection: NWConnection
    let challenge: Data
    var seq: UInt64 = 0
    var timeoutWork: DispatchWorkItem?
    var activeTask: Task<Void, Never>?
    var activeIsWrite = false
    var closed = false

    init(connection: NWConnection, challenge: Data) {
      self.connection = connection
      self.challenge = challenge
    }
  }

  private final class Transport: @unchecked Sendable {
    private static let readyFrame = Data([0x00])
    private static let busyFrame = Data([0x01])
    private static let maxPeers = 8
    private static let maxBusySends = 8
    private static let maxRequestsPerConnection: UInt64 = 1_000_000
    private static let handshakeTimeout: TimeInterval = 10
    private static let idleTimeout: TimeInterval = 45
    private static let busyTimeout: TimeInterval = 1
    private static let requestPrefix = Data("Move1 request".utf8)
    private static let responsePrefix = Data("Move1 response".utf8)

    private let address: String
    private let key: SymmetricKey
    private let store: Store
    private let writable: Bool
    private let queue: DispatchQueue
    private let onReady: (String) -> Void
    private let onFailure: (String) -> Void
    private let onRequest: () -> Void

    private var listener: NWListener?
    private var peers = [ObjectIdentifier: PeerState]()
    private var busySends = 0
    private var stopped = false

    init(
      address: String,
      key: SymmetricKey,
      store: Store,
      writable: Bool,
      queue: DispatchQueue,
      onReady: @escaping (String) -> Void,
      onFailure: @escaping (String) -> Void,
      onRequest: @escaping () -> Void
    ) {
      self.address = address
      self.key = key
      self.store = store
      self.writable = writable
      self.queue = queue
      self.onReady = onReady
      self.onFailure = onFailure
      self.onRequest = onRequest
    }

    func start() {
      queue.async { [self] in
        guard !stopped else { return }
        do {
          let tcp = NWProtocolTCP.Options()
          tcp.noDelay = true
          let parameters = NWParameters(tls: nil, tcp: tcp)
          parameters.requiredLocalEndpoint = .hostPort(host: .init(address), port: .any)
          let server = try NWListener(using: parameters)
          listener = server
          server.stateUpdateHandler = { [weak self, weak server] state in
            guard let self, let server, !self.stopped, self.listener === server else { return }
            switch state {
            case .ready:
              guard let port = server.port else {
                self.fail("Couldn’t start sharing.")
                return
              }
              let secret = self.key.withUnsafeBytes { Data($0).base64EncodedString() }
              self.onReady("\(self.address):\(port.rawValue):\(secret)")
            case .failed, .waiting:
              self.fail("Check Wi-Fi and local network access, then try again.")
            default:
              break
            }
          }
          server.newConnectionHandler = { [weak self, weak server] peer in
            guard let self, let server, !self.stopped, self.listener === server else {
              peer.cancel()
              return
            }
            self.accept(peer)
          }
          server.start(queue: queue)
        } catch {
          fail("Couldn’t start sharing.")
        }
      }
    }

    func stop() {
      queue.async { [self] in
        shutdown()
      }
    }

    private func fail(_ message: String) {
      shutdown()
      onFailure(message)
    }

    private func shutdown() {
      stopped = true
      listener?.cancel()
      listener = nil
      let current = Array(peers.values)
      peers.removeAll()
      for state in current {
        close(state)
      }
    }

    private func accept(_ peer: NWConnection) {
      guard peers.count < Self.maxPeers else {
        rejectBusy(peer)
        return
      }
      let challenge = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
      let state = PeerState(connection: peer, challenge: challenge)
      peers[ObjectIdentifier(peer)] = state
      peer.start(queue: queue)
      armTimeout(state, seconds: Self.handshakeTimeout)
      var greeting = Data(capacity: 33)
      greeting.append(contentsOf: Self.readyFrame)
      greeting.append(challenge)
      peer.send(content: greeting, completion: .contentProcessed { _ in })
      readHeader(state)
    }

    private func rejectBusy(_ peer: NWConnection) {
      guard busySends < Self.maxBusySends else {
        peer.cancel()
        return
      }
      busySends += 1
      peer.start(queue: queue)
      var done = false
      let timer = DispatchWorkItem { [weak self, weak peer] in
        guard let self, !done else { return }
        done = true
        self.busySends = max(0, self.busySends - 1)
        peer?.cancel()
      }
      queue.asyncAfter(deadline: .now() + Self.busyTimeout, execute: timer)
      peer.send(
        content: Self.busyFrame,
        completion: .contentProcessed { [weak self, weak peer] _ in
          guard let self, !done else { return }
          done = true
          timer.cancel()
          self.busySends = max(0, self.busySends - 1)
          peer?.cancel()
        })
    }

    private func armTimeout(_ state: PeerState, seconds: TimeInterval) {
      state.timeoutWork?.cancel()
      let work = DispatchWorkItem { [weak self, weak state] in
        guard let self, let state else { return }
        self.close(state)
      }
      state.timeoutWork = work
      queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func close(_ state: PeerState) {
      guard !state.closed else { return }
      state.closed = true
      state.timeoutWork?.cancel()
      state.timeoutWork = nil
      if !state.activeIsWrite {
        state.activeTask?.cancel()
      }
      state.activeTask = nil
      peers.removeValue(forKey: ObjectIdentifier(state.connection))
      state.connection.cancel()
    }

    private func readHeader(_ state: PeerState) {
      guard !state.closed else { return }
      state.connection.receive(minimumIncompleteLength: 4, maximumLength: 4) {
        [weak self, weak state] header, _, _, error in
        guard let self, let state, !state.closed else { return }
        guard error == nil, let header, header.count == 4 else {
          self.close(state)
          return
        }
        let length = header.reduce(0) { $0 * 256 + Int($1) }
        guard (28...65536).contains(length) else {
          self.close(state)
          return
        }
        self.armTimeout(state, seconds: Self.handshakeTimeout)
        self.readBody(state, length: length)
      }
    }

    private func readBody(_ state: PeerState, length: Int) {
      guard !state.closed else { return }
      state.connection.receive(minimumIncompleteLength: length, maximumLength: length) {
        [weak self, weak state] data, _, _, error in
        guard let self, let state, !state.closed else { return }
        guard error == nil, let data, data.count == length else {
          self.close(state)
          return
        }
        let currentSeq = state.seq
        guard currentSeq < Self.maxRequestsPerConnection else {
          self.close(state)
          return
        }
        do {
          let box = try AES.GCM.SealedBox(combined: data)
          let requestData = try AES.GCM.open(
            box, using: self.key, authenticating: Self.requestAAD(challenge: state.challenge, seq: currentSeq))
          let request = CompanionAPI.decode(requestData)
          let isWrite = request?.isWrite ?? false
          self.onRequest()
          state.activeIsWrite = isWrite
          state.activeTask = Task.detached(priority: .userInitiated) { [weak self, weak state] in
            guard let self, let state else { return }
            let response = await CompanionAPI.reply(to: request, store: self.store, writable: self.writable)
            self.queue.async { [weak self, weak state] in
              guard let self, let state else { return }
              state.activeTask = nil
              state.activeIsWrite = false
              guard !state.closed else { return }
              do {
                try self.send(response, to: state, seq: currentSeq, tag: box.tag)
              } catch {
                self.close(state)
              }
            }
          }
        } catch {
          self.close(state)
        }
      }
    }

    private func send(_ result: Data, to state: PeerState, seq: UInt64, tag: Data) throws {
      let response = result.count > 2_000_000 ? Data(#"{"error":"Result too large"}"#.utf8) : result
      let aad = Self.responseAAD(challenge: state.challenge, seq: seq, tag: tag)
      let sealed = try AES.GCM.seal(response, using: key, authenticating: aad)
      let bodySize = 12 + sealed.ciphertext.count + 16
      let prefix = withUnsafeBytes(of: UInt32(bodySize).bigEndian) { Data($0) }
      let nonce = Data(sealed.nonce)
      let peer = state.connection
      peer.batch {
        peer.send(content: prefix, completion: .contentProcessed { _ in })
        peer.send(content: nonce, completion: .contentProcessed { _ in })
        peer.send(content: sealed.ciphertext, completion: .contentProcessed { _ in })
        peer.send(
          content: sealed.tag,
          completion: .contentProcessed { [weak self, weak state] error in
            guard let self, let state, !state.closed else { return }
            guard error == nil, seq + 1 < Self.maxRequestsPerConnection else {
              self.close(state)
              return
            }
            state.seq = seq + 1
            self.armTimeout(state, seconds: Self.idleTimeout)
            self.readHeader(state)
          })
      }
    }

    private static func requestAAD(challenge: Data, seq: UInt64) -> Data {
      var aad = Data(capacity: requestPrefix.count + challenge.count + 8)
      aad.append(requestPrefix)
      aad.append(challenge)
      withUnsafeBytes(of: seq.bigEndian) { aad.append(contentsOf: $0) }
      return aad
    }

    private static func responseAAD(challenge: Data, seq: UInt64, tag: Data) -> Data {
      var aad = Data(capacity: responsePrefix.count + challenge.count + 8 + tag.count)
      aad.append(responsePrefix)
      aad.append(challenge)
      withUnsafeBytes(of: seq.bigEndian) { aad.append(contentsOf: $0) }
      aad.append(tag)
      return aad
    }
  }
}
