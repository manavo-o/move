import ActivityKit
import AlarmKit
import AppIntents
import SwiftUI

extension Color {
  static let ember = Color(
    uiColor: UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? UIColor(red: 1, green: 0.47, blue: 0.23, alpha: 1)
        : UIColor(red: 0.76, green: 0.24, blue: 0.04, alpha: 1)
    })
}

struct RestMetadata: AlarmMetadata {
  let name: String
}

typealias RestAttributes = AlarmAttributes<RestMetadata>

struct RestTimer: Codable, Equatable {
  enum Phase: Codable, Equatable {
    case running(Date)
    case paused(TimeInterval)
    case ringing

    var deadline: Date? {
      if case .running(let end) = self { return end }
      return nil
    }

    func remaining(at now: Date) -> TimeInterval {
      switch self {
      case .running(let end): max(0, end.timeIntervalSince(now))
      case .paused(let seconds): seconds
      case .ringing: 0
      }
    }
  }

  let id: UUID
  let name: String
  let duration: TimeInterval
  var phase: Phase
  var usesAlarm: Bool

  mutating func synchronize(
    with state: Alarm.State, mode: AlarmPresentationState.Mode?, at now: Date
  ) {
    switch state {
    case .alerting: phase = .ringing
    case .paused:
      if case .paused(let paused) = mode {
        phase = .paused(max(0, paused.totalCountdownDuration - paused.previouslyElapsedDuration))
      } else if case .running = phase {
        phase = .paused(phase.remaining(at: now))
      }
    case .countdown:
      if case .countdown(let countdown) = mode, countdown.fireDate > now {
        phase = .running(countdown.fireDate)
      } else if case .paused(let remaining) = phase {
        phase = .running(now.addingTimeInterval(remaining))
      } else if phase == .ringing {
        phase = .running(now.addingTimeInterval(duration))
      }
    default: break
    }
  }

  var attributes: RestAttributes {
    let presentation = AlarmPresentation(
      alert: .init(
        title: "Rest Timer",
        secondaryButton: .init(text: "Repeat", textColor: .white, systemImageName: "repeat"),
        secondaryButtonBehavior: .countdown),
      countdown: .init(
        title: "Rest",
        pauseButton: .init(text: "Pause", textColor: .orange, systemImageName: "pause.fill")),
      paused: .init(
        title: "Rest",
        resumeButton: .init(text: "Resume", textColor: .green, systemImageName: "play.fill")))
    return RestAttributes(
      presentation: presentation, metadata: RestMetadata(name: name), tintColor: .orange)
  }
}

@MainActor @Observable final class TimerControl {
  static let shared = TimerControl()
  private let manager = AlarmManager.shared
  private var generation = 0
  private static let key = "restTimer"
  private(set) var timer: RestTimer? {
    didSet {
      UserDefaults.standard.set(timer.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.key)
    }
  }

  private init() {
    if let data = UserDefaults.standard.data(forKey: Self.key) {
      timer = try? JSONDecoder().decode(RestTimer.self, from: data)
    }
  }

  private var canRequestAlarm: Bool {
    #if DEBUG
      if UserDefaults.standard.string(forKey: "testJournal") != nil {
        return UserDefaults.standard.bool(forKey: "testAlarms")
      }
    #endif
    return true
  }

  func start(_ seconds: Int, name: String) {
    stop()
    guard seconds > 0 else { return }
    let request = generation
    Task {
      guard request == generation else { return }
      if canRequestAlarm, manager.authorizationState == .notDetermined {
        _ = try? await manager.requestAuthorization()
      }
      guard request == generation else { return }
      await schedule(remaining: Double(seconds), duration: Double(seconds), name: name)
    }
  }

  private func schedule(remaining: TimeInterval, duration: TimeInterval, name: String) async {
    let request = generation
    let id = UUID()
    var next = RestTimer(
      id: id, name: name, duration: duration, phase: .running(.now.addingTimeInterval(remaining)),
      usesAlarm: false)
    if canRequestAlarm, manager.authorizationState == .authorized {
      let configuration = AlarmManager.AlarmConfiguration(
        countdownDuration: .init(preAlert: remaining, postAlert: duration),
        attributes: next.attributes, sound: .default)
      do {
        _ = try await manager.schedule(id: id, configuration: configuration)
        guard request == generation else {
          try? manager.cancel(id: id)
          return
        }
        next.usesAlarm = true
      } catch {
        guard request == generation else { return }
      }
    }
    timer = next
  }

  func extend() async {
    guard let current = timer, case .running = current.phase else { return }
    let remaining = current.phase.remaining(at: .now)
    guard remaining > 0 else { return }
    stop()
    await schedule(remaining: remaining + 30, duration: current.duration + 30, name: current.name)
  }

  func togglePause() {
    guard let current = timer else { return }
    let now = Date.now
    do {
      switch current.phase {
      case .running(let end) where end > now:
        if current.usesAlarm { try manager.pause(id: current.id) }
        timer?.phase = .paused(end.timeIntervalSince(now))
      case .paused(let remaining):
        if current.usesAlarm { try manager.resume(id: current.id) }
        timer?.phase = .running(now.addingTimeInterval(remaining))
      default: break
      }
    } catch {
      refresh()
    }
  }

  func stop() {
    generation += 1
    if let current = timer, current.usesAlarm {
      do { try manager.cancel(id: current.id) } catch { try? manager.stop(id: current.id) }
    }
    timer = nil
  }

  func observe() async {
    refresh()
    for await _ in manager.alarmUpdates {
      guard !Task.isCancelled else { return }
      refresh()
    }
  }

  func refresh() {
    guard var current = timer, current.usesAlarm,
      let alarms = try? manager.alarms else { return }
    guard let alarm = alarms.first(where: { $0.id == current.id }) else {
      timer = nil
      return
    }
    let mode = Activity<RestAttributes>.activities.first {
      $0.content.state.alarmID == current.id
    }?.content.state.mode
    current.synchronize(with: alarm.state, mode: mode, at: .now)
    if current != timer { timer = current }
  }
}

enum RestAction: String, AppEnum {
  case toggle, extend, skip
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Rest Action"
  static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
    .toggle: "Pause or Resume", .extend: "Add 30 Seconds", .skip: "Skip",
  ]
}

struct ControlRest: LiveActivityIntent {
  static var title: LocalizedStringResource = "Control Rest Timer"
  static var isDiscoverable: Bool = false
  @Parameter(title: "Timer") var timerID: String
  @Parameter(title: "Action") var action: RestAction

  init() {}
  init(_ action: RestAction, id: UUID) {
    self.action = action
    timerID = id.uuidString
  }

  @MainActor func perform() async throws -> some IntentResult {
    let control = TimerControl.shared
    guard control.timer?.id.uuidString == timerID else {
      if action == .skip, let id = UUID(uuidString: timerID) {
        do { try AlarmManager.shared.cancel(id: id) } catch { try? AlarmManager.shared.stop(id: id) }
      }
      return .result()
    }
    switch action {
    case .toggle: control.togglePause()
    case .extend: await control.extend()
    case .skip: control.stop()
    }
    return .result()
  }
}

struct RestTime: View {
  let phase: RestTimer.Phase

  var body: some View {
    Group {
      switch phase {
      case .running(let end):
        Text(timerInterval: Date.distantPast...end)
      case .paused(let remaining):
        Text(Duration.seconds(remaining.rounded(.up)), format: .time(pattern: .minuteSecond))
      case .ringing:
        Text("0:00")
      }
    }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
  }
}
