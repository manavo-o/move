import HealthKit
import SwiftUI

@MainActor @Observable final class HealthExport {
  @ObservationIgnored private lazy var health = HKHealthStore()
  @ObservationIgnored private lazy var type = HKObjectType.workoutType()
  private(set) var busy = false
  private(set) var issue: String?

  func enable(_ store: Store) async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    do {
      try await health.requestAuthorization(toShare: [type], read: [])
      try checkPermission()
      store.healthQueue = []
      issue = nil
    } catch { issue = error.localizedDescription }
  }

  private func checkPermission() throws {
    guard health.authorizationStatus(for: type) == .sharingAuthorized else {
      throw DatabaseError(errorDescription: "Allow Move to write Workouts in Health settings.")
    }
  }

  func disable(_ store: Store) {
    store.healthQueue = nil
    issue = nil
  }

  func flush(_ store: Store) {
    guard !busy, store.healthQueue?.first != nil else { return }
    busy = true
    Task {
      defer { busy = false }
      await flushPending(store, check: checkPermission, write: write)
    }
  }

  func flushPending(
    _ store: Store,
    check: () throws -> Void,
    write: (UUID, Date, Date) async throws -> Void
  ) async {
    guard store.healthQueue?.first != nil else { return }
    issue = nil
    do {
      try check()
      try await Self.drain(store, write: write)
    } catch { issue = error.localizedDescription }
  }

  static func drain(
    _ store: Store, chunkSize: Int = 50, write: (UUID, Date, Date) async throws -> Void
  ) async throws {
    guard let pending = store.healthQueue, !pending.isEmpty else { return }
    var seen = Set<UUID>()
    var ordered = [UUID]()
    ordered.reserveCapacity(pending.count)
    for id in pending where seen.insert(id).inserted {
      ordered.append(id)
    }
    let size = max(1, chunkSize)
    var processed = Set<UUID>()
    var failure: Error?
    var start = 0
    while start < ordered.count && failure == nil {
      guard store.healthQueue?.first != nil else { break }
      let end = min(start + size, ordered.count)
      let chunk = Array(ordered[start..<end])
      let bounds = try await store.read { try $0.sessionBounds(ids: chunk) }
      guard store.healthQueue?.first != nil else { break }
      for id in chunk {
        if let interval = bounds[id] {
          do {
            try await write(id, interval.started, interval.ended)
          } catch {
            failure = error
            break
          }
        }
        processed.insert(id)
      }
      if !processed.isEmpty {
        store.healthQueue?.removeAll { processed.contains($0) }
        processed.removeAll(keepingCapacity: true)
      }
      start = end
    }
    if let failure { throw failure }
  }

  private func write(_ id: UUID, start: Date, end: Date) async throws {
    try checkPermission()
    let config = HKWorkoutConfiguration()
    config.activityType = .traditionalStrengthTraining
    let builder = HKWorkoutBuilder(healthStore: health, configuration: config, device: nil)
    do {
      try await builder.beginCollection(at: start)
      try await builder.addMetadata([
        HKMetadataKeySyncIdentifier: id.uuidString, HKMetadataKeySyncVersion: 1,
      ])
      try await builder.endCollection(at: end)
      _ = try await builder.finishWorkout()
    } catch {
      builder.discardWorkout()
      throw error
    }
  }
}

struct HealthSettings: View {
  let rowBackground: Color
  @Environment(Store.self) private var store
  @Environment(HealthExport.self) private var health

  var body: some View {
    if HKHealthStore.isHealthDataAvailable() {
      Section {
        Toggle(
          isOn: Binding(
            get: { store.healthQueue != nil },
            set: { enabled in
              if enabled { Task { await health.enable(store) } } else { health.disable(store) }
            }
          )
        ) {
          Label("Save to Apple Health", systemImage: "heart.fill")
        }.disabled(health.busy)
        if let issue = health.issue {
          Text(issue).font(.footnote).foregroundStyle(.secondary)
        }
        if let queue = store.healthQueue, !queue.isEmpty {
          Button("Retry Pending Workouts (\(queue.count))") { health.flush(store) }
            .disabled(health.busy)
        }
      } footer: {
        Text(
          "Saves new strength workouts with start and end times only. Move never reads Health data. Deleting a workout in Move keeps its Health copy. Turning this off clears pending exports."
        )
      }
      .listRowBackground(rowBackground)
    }
  }
}
