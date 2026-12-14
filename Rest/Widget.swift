import ActivityKit
import AlarmKit
import SwiftUI
import WidgetKit

private extension AlarmPresentationState {
  var phase: RestTimer.Phase {
    switch mode {
    case .countdown(let countdown): .running(countdown.fireDate)
    case .paused(let paused):
      .paused(max(0, paused.totalCountdownDuration - paused.previouslyElapsedDuration))
    default: .ringing
    }
  }

  var paused: Bool {
    if case .paused = mode { return true }
    return false
  }
}

private struct Controls: View {
  let state: AlarmPresentationState

  var body: some View {
    HStack {
      Button(intent: ControlRest(.toggle, id: state.alarmID)) {
        Label(state.paused ? "Resume" : "Pause", systemImage: state.paused ? "play.fill" : "pause.fill")
          .labelStyle(.iconOnly)
      }.tint(state.paused ? .green : .orange)
      if !state.paused {
        Button("+30s", intent: ControlRest(.extend, id: state.alarmID))
      }
      Button(intent: ControlRest(.skip, id: state.alarmID)) {
        Label("Skip", systemImage: "xmark").labelStyle(.iconOnly)
      }
    }.buttonStyle(.bordered).controlSize(.large)
  }
}

@main struct RestWidget: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: RestAttributes.self) { context in
      VStack(alignment: .leading, spacing: 8) {
        Text(context.attributes.metadata?.name ?? "Rest").font(.headline).lineLimit(1)
        ViewThatFits {
          HStack {
            Controls(state: context.state)
            Spacer()
            RestTime(phase: context.state.phase).font(.largeTitle).fixedSize()
          }
          VStack(alignment: .leading) {
            RestTime(phase: context.state.phase).font(.title)
            Controls(state: context.state)
          }
        }
      }.foregroundStyle(.orange).padding()
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          Text(context.attributes.metadata?.name ?? "Rest").font(.headline).lineLimit(1)
            .padding(.leading, 8)
        }
        DynamicIslandExpandedRegion(.trailing) {
          RestTime(phase: context.state.phase).font(.title).foregroundStyle(.orange).fixedSize()
        }
        DynamicIslandExpandedRegion(.bottom) {
          Controls(state: context.state)
        }
      } compactLeading: {
        Image(systemName: context.state.paused ? "pause.fill" : "timer").foregroundStyle(.orange)
      } compactTrailing: {
        RestTime(phase: context.state.phase).font(.subheadline.weight(.semibold))
          .foregroundStyle(.orange).frame(width: 46)
      } minimal: {
        Image(systemName: context.state.paused ? "pause.fill" : "timer").foregroundStyle(.orange)
      }
    }
  }
}
