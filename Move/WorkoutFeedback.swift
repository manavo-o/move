import SwiftUI

struct WorkoutFeedback: ViewModifier {
  let finishedCount: Int
  @AppStorage("restDeadline") private var deadline = 0.0
  @AppStorage("haptics") private var enabled = true
  @Environment(\.scenePhase) private var phase
  @State private var restCompletions = 0

  func body(content: Content) -> some View {
    content
      .sensoryFeedback(.success, trigger: finishedCount) { old, new in enabled && new > old }
      .sensoryFeedback(.impact(weight: .heavy), trigger: restCompletions) { _, _ in enabled }
      .task(id: deadline) {
        guard deadline > 0 else { return }
        let target = Date(timeIntervalSince1970: deadline)
        let delay = target.timeIntervalSinceNow
        if delay > 0 {
          do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
        guard !Task.isCancelled, TimerControl.end == target else { return }
        // Don't replay an expired cue when the app returns from suspension.
        if delay > 0, phase == .active, target.timeIntervalSinceNow > -1 {
          restCompletions += 1
        }
        await TimerControl.stop()
      }
  }
}
