import ActivityKit
import AppIntents
import Foundation
import UserNotifications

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
  private static var generation = 0
  private static let notificationID = "restComplete"

  private static func scheduleChime(at deadline: Date, requestPermission: Bool) async {
    #if DEBUG
      if UserDefaults.standard.string(forKey: "testJournal") != nil { return }
    #endif
    let center = UNUserNotificationCenter.current()
    if requestPermission {
      guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
    }
    guard end?.timeIntervalSince1970 == deadline.timeIntervalSince1970, deadline > .now
    else { return }
    let content = UNMutableNotificationContent()
    content.title = "Rest complete"
    content.body = "Time for your next set."
    content.sound = UNNotificationSound(named: .init("RestComplete.wav"))
    let trigger = UNTimeIntervalNotificationTrigger(
      timeInterval: max(0.1, deadline.timeIntervalSinceNow), repeats: false)
    try? await center.add(
      UNNotificationRequest(identifier: notificationID, content: content, trigger: trigger))
  }

  private static func cancelChime() {
    let center = UNUserNotificationCenter.current()
    center.removePendingNotificationRequests(withIdentifiers: [notificationID])
    center.removeDeliveredNotifications(withIdentifiers: [notificationID])
  }

  static var end: Date? {
    get {
      let value = UserDefaults.standard.double(forKey: "restDeadline")
      return value > 0 ? Date(timeIntervalSince1970: value) : nil
    }
    set { UserDefaults.standard.set(newValue?.timeIntervalSince1970 ?? 0, forKey: "restDeadline") }
  }
  static func start(_ seconds: Int, name: String) async {
    let next = generation + 1
    await stop()
    guard seconds > 0, generation == next else { return }
    let date = Date.now.addingTimeInterval(Double(seconds))
    end = date
    if ActivityAuthorizationInfo().areActivitiesEnabled {
      _ = try? Activity.request(
        attributes: RestTimer(name: name),
        content: ActivityContent(state: .init(end: date), staleDate: date))
    }
    await scheduleChime(at: date, requestPermission: true)
  }
  static func extend() async {
    let activities = Activity<RestTimer>.activities
    guard let old = end, old > .now else {
      return
    }
    let date = old.addingTimeInterval(30)
    end = date
    cancelChime()
    for activity in activities {
      await activity.update(ActivityContent(state: .init(end: date), staleDate: date))
    }
    await scheduleChime(at: date, requestPermission: false)
  }
  static func stop() async {
    generation += 1
    cancelChime()
    end = nil
    for activity in Activity<RestTimer>.activities {
      await activity.end(nil, dismissalPolicy: .immediate)
    }
  }
}
