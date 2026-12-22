import SwiftUI

struct WorkoutFeedback: ViewModifier {
  let finishedCount: Int
  let active: Bool
  @AppStorage("haptics") private var enabled = true
  @Environment(\.scenePhase) private var phase
  @State private var restCompletions = 0
  private let control = TimerControl.shared

  func body(content: Content) -> some View {
    let fallback = control.timer.flatMap { $0.usesAlarm ? nil : $0.phase.deadline }
    content
      .sensoryFeedback(.impact(weight: .medium), trigger: active) { _, started in enabled && started }
      .sensoryFeedback(.success, trigger: finishedCount) { old, new in enabled && new > old }
      .sensoryFeedback(.impact(weight: .heavy), trigger: restCompletions) { _, _ in enabled }
      .task { await control.observe() }
      .onChange(of: phase) { _, phase in
        if phase == .active { control.refresh() }
      }
      .task(id: phase == .background ? nil : fallback) {
        guard phase != .background, let fallback else { return }
        let delay = fallback.timeIntervalSinceNow
        if delay > 0 {
          do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
        guard !Task.isCancelled, control.timer?.phase.deadline == fallback else { return }
        if delay > 0, fallback.timeIntervalSinceNow > -1 { restCompletions += 1 }
        control.stop()
      }
  }
}

@MainActor
enum MoveHaptics {
  static var enabled: Bool { UserDefaults.standard.object(forKey: "haptics") as? Bool ?? true }

  static func selection() {
    if enabled { UISelectionFeedbackGenerator().selectionChanged() }
  }

  static func impact() {
    if enabled { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
  }
}
