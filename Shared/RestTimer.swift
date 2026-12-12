import ActivityKit
import AppIntents
import Foundation

struct RestTimer: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    var end: Date
  }
  var name: String
}

struct SkipRest: LiveActivityIntent {
  static var title: LocalizedStringResource = "Skip Rest"
  func perform() async throws -> some IntentResult {
    await TimerControl.stop()
    return .result()
  }
}

struct ExtendRest: LiveActivityIntent {
  static var title: LocalizedStringResource = "Add 30 Seconds"
  func perform() async throws -> some IntentResult {
    await TimerControl.extend()
    return .result()
  }
}

@MainActor enum TimerControl {
  static var end: Date? {
    get {
      let value = UserDefaults.standard.double(forKey: "restDeadline")
      return value > 0 ? Date(timeIntervalSince1970: value) : nil
    }
    set { UserDefaults.standard.set(newValue?.timeIntervalSince1970 ?? 0, forKey: "restDeadline") }
  }
  static func start(_ seconds: Int, name: String) async {
    await stop()
    guard seconds > 0 else { return }
    let date = Date.now.addingTimeInterval(Double(seconds))
    end = date
    guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
    _ = try? Activity.request(
      attributes: RestTimer(name: name),
      content: ActivityContent(state: .init(end: date), staleDate: date))
  }
  static func extend() async {
    let activities = Activity<RestTimer>.activities
    guard let old = activities.map({ $0.content.state.end }).max() ?? end, old > .now else {
      return
    }
    let date = old.addingTimeInterval(30)
    end = date
    for activity in activities {
      await activity.update(ActivityContent(state: .init(end: date), staleDate: date))
    }
  }
  static func stop() async {
    end = nil
    for activity in Activity<RestTimer>.activities {
      await activity.end(nil, dismissalPolicy: .immediate)
    }
  }
}
