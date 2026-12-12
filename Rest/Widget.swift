import ActivityKit
import SwiftUI
import WidgetKit

struct Countdown: View {
  let date: Date
  var body: some View {
    Text(timerInterval: Date.distantPast...date, countsDown: true)
      .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).multilineTextAlignment(.trailing)
  }
}

struct Controls: View {
  var body: some View {
    HStack {
      Button("+30s", intent: ExtendRest())
      Button("Skip", intent: SkipRest())
    }.buttonStyle(.bordered).controlSize(.large).tint(.orange)
  }
}

@main struct RestWidget: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: RestTimer.self) { context in
      VStack(spacing: 8) {
        HStack {
          VStack(alignment: .leading) {
            Text(context.isStale ? "Rest complete" : "Rest").font(.headline)
            Text(context.attributes.name).font(.caption).lineLimit(1)
          }
          Spacer()
          if !context.isStale {
            Countdown(date: context.state.end).font(.title2.bold()).frame(width: 78)
          }
        }
        if !context.isStale { Controls() }
      }.padding()
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          Text(context.isStale ? "Rest complete" : "Rest").padding(.leading, 10)
        }
        DynamicIslandExpandedRegion(.trailing) {
          if !context.isStale {
            Countdown(date: context.state.end).font(.headline).frame(width: 72).padding(
              .trailing, 10)
          }
        }
        DynamicIslandExpandedRegion(.bottom) {
          VStack(spacing: 8) {
            Text(context.attributes.name).font(.subheadline).lineLimit(1)
            if !context.isStale { Controls() }
          }
        }
      } compactLeading: {
        Image(systemName: "timer").foregroundStyle(.orange)
      } compactTrailing: {
        if context.isStale {
          Image(systemName: "checkmark").foregroundStyle(.green).accessibilityLabel("Rest complete")
        } else {
          Countdown(date: context.state.end).font(.subheadline.weight(.semibold)).frame(width: 46)
        }
      } minimal: {
        Image(systemName: context.isStale ? "checkmark" : "timer")
      }
    }
  }
}
