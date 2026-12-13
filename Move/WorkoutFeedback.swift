import AudioToolbox
import SwiftUI

struct WorkoutFeedback: ViewModifier {
  private static let chime: SystemSoundID? = {
    guard let url = Bundle.main.url(forResource: "RestComplete", withExtension: "wav")
    else { return nil }
    var sound = SystemSoundID()
    guard AudioServicesCreateSystemSoundID(url as CFURL, &sound) == noErr else { return nil }
    return sound
  }()

  let finishedCount: Int
  @AppStorage("restDeadline") private var deadline = 0.0
  @AppStorage("haptics") private var enabled = true
  @Environment(\.scenePhase) private var phase
  @State private var restCompletions = 0

  func body(content: Content) -> some View {
    content
      .sensoryFeedback(.success, trigger: finishedCount) { old, new in enabled && new > old }
      .sensoryFeedback(.impact(weight: .heavy), trigger: restCompletions) { _, _ in enabled }
      .task(id: phase == .background ? 0 : deadline) {
        guard phase != .background, deadline > 0 else { return }
        let target = Date(timeIntervalSince1970: deadline)
        let delay = target.timeIntervalSinceNow
        if delay > 0 {
          do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
        guard !Task.isCancelled, TimerControl.end == target else { return }
        if delay > 0, target.timeIntervalSinceNow > -1 {
          if let chime = Self.chime { AudioServicesPlaySystemSound(chime) }
          restCompletions += 1
        }
        await TimerControl.stop()
      }
  }
}
