import ActivityKit
import AlarmKit
import SwiftUI
import WidgetKit

private enum RestDisplay {
  case running(AlarmPresentationState.Mode.Countdown)
  case paused(AlarmPresentationState.Mode.Paused)
  case ringing

  init(_ mode: AlarmPresentationState.Mode) {
    switch mode {
    case .countdown(let countdown): self = .running(countdown)
    case .paused(let paused): self = .paused(paused)
    default: self = .ringing
    }
  }

  var isPaused: Bool {
    if case .paused = self { return true }
    return false
  }

  var isRinging: Bool {
    if case .ringing = self { return true }
    return false
  }

  var iconName: String {
    switch self {
    case .running: "timer"
    case .paused: "pause.fill"
    case .ringing: "bell.fill"
    }
  }

  var statusLabel: String {
    switch self {
    case .running: "REST"
    case .paused: "PAUSED"
    case .ringing: "DONE"
    }
  }

  var accessibilityStatus: String {
    switch self {
    case .running: "Rest timer"
    case .paused: "Rest paused"
    case .ringing: "Rest complete"
    }
  }

  var accentColor: Color {
    switch self {
    case .running, .ringing: .restEmber
    case .paused: .green
    }
  }

  var timerColor: Color {
    switch self {
    case .running, .ringing: .restEmber
    case .paused: .white.opacity(0.62)
    }
  }
}

private extension Color {
  static let restEmber = Color(red: 1, green: 0.47, blue: 0.23)
}

private struct RestDisplayTime: View {
  let display: RestDisplay
  var trailing = false

  private func sizingTemplate(for interval: ClosedRange<Date>) -> String {
    let duration = interval.upperBound.timeIntervalSince(interval.lowerBound)
    if duration >= 3600 { return "8:88:88" }
    if duration >= 600 { return "88:88" }
    return "8:88"
  }

  var body: some View {
    Group {
      switch display {
      case .running(let countdown):
        if countdown.fireDate > countdown.startDate {
          Text(sizingTemplate(for: countdown.startDate...countdown.fireDate))
            .hidden()
            .accessibilityHidden(true)
            .overlay(alignment: trailing ? .trailing : .leading) {
              Text(timerInterval: countdown.startDate...countdown.fireDate, countsDown: true)
                .multilineTextAlignment(trailing ? .trailing : .leading)
            }
        } else {
          Text("0:00")
        }
      case .paused(let paused):
        let remaining = max(0, paused.totalCountdownDuration - paused.previouslyElapsedDuration)
        if remaining >= 3600 {
          Text(Duration.seconds(remaining.rounded(.up)), format: .time(pattern: .hourMinuteSecond))
        } else {
          Text(Duration.seconds(remaining.rounded(.up)), format: .time(pattern: .minuteSecond))
        }
      case .ringing:
        Text("0:00")
      }
    }
    .monospacedDigit()
    .lineLimit(1)
    .minimumScaleFactor(0.65)
  }
}

private struct RestProgressBar: View {
  let display: RestDisplay

  var body: some View {
    switch display {
    case .running(let countdown):
      let origin = countdown.startDate.addingTimeInterval(-countdown.previouslyElapsedDuration)
      if countdown.fireDate > origin {
        ProgressView(timerInterval: origin...countdown.fireDate, countsDown: true) {
          EmptyView()
        } currentValueLabel: {
          EmptyView()
        }
        .progressViewStyle(.linear)
        .tint(Color.restEmber)
        .frame(height: 4)
        .clipShape(Capsule())
      } else {
        Capsule().fill(Color.white.opacity(0.14)).frame(height: 4)
      }
    case .paused(let paused):
      let remaining = max(0, paused.totalCountdownDuration - paused.previouslyElapsedDuration)
      let fraction =
        paused.totalCountdownDuration > 0
        ? max(0, min(1, remaining / paused.totalCountdownDuration)) : 0
      ProgressView(value: fraction)
        .progressViewStyle(.linear)
        .tint(.white.opacity(0.45))
        .frame(height: 4)
        .clipShape(Capsule())
    case .ringing:
      Capsule().fill(Color.white.opacity(0.14)).frame(height: 4)
    }
  }
}

private struct RestControls: View {
  let alarmID: UUID
  let display: RestDisplay

  var body: some View {
    HStack(spacing: 10) {
      if display.isRinging {
        Button(intent: ControlRest(.skip, id: alarmID)) {
          Label("Done", systemImage: "checkmark")
            .font(.subheadline.weight(.bold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(.black)
            .padding(.horizontal, 20)
            .frame(height: 44)
            .background(Color.restEmber, in: Capsule())
            .contentShape(Capsule())
        }
      } else {
        Button(intent: ControlRest(.toggle, id: alarmID)) {
          Image(systemName: display.isPaused ? "play.fill" : "pause.fill")
            .font(.body.weight(.bold))
            .foregroundStyle(display.accentColor)
            .frame(width: 44, height: 44)
            .background(display.accentColor.opacity(0.24), in: Circle())
            .contentShape(Circle())
        }
        .accessibilityLabel(display.isPaused ? "Resume" : "Pause")
        if !display.isPaused {
          Button(intent: ControlRest(.extend, id: alarmID)) {
            Text("+30s")
              .font(.subheadline.weight(.semibold))
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
              .foregroundStyle(.white)
              .padding(.horizontal, 15)
              .frame(height: 44)
              .background(Color(white: 0.18), in: Capsule())
              .contentShape(Capsule())
          }
          .accessibilityLabel("Add 30 seconds")
        }
        Button(intent: ControlRest(.skip, id: alarmID)) {
          Image(systemName: "xmark")
            .font(.subheadline.weight(.bold))
            .foregroundStyle(.white.opacity(0.9))
            .frame(width: 44, height: 44)
            .background(Color(white: 0.18), in: Circle())
            .contentShape(Circle())
        }
        .accessibilityLabel("Skip")
      }
    }
    .fixedSize(horizontal: true, vertical: false)
    .buttonStyle(.plain)
  }
}

private struct RestLockScreenView: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  let name: String
  let alarmID: UUID
  let display: RestDisplay

  var body: some View {
    VStack(spacing: 12) {
      HStack(spacing: 7) {
        Image(systemName: display.iconName)
          .font(.caption.weight(.bold))
          .foregroundStyle(display.accentColor)
          .accessibilityHidden(true)
        Text(name)
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(.white)
          .lineLimit(1)
        Spacer(minLength: 8)
        Text(display.statusLabel)
          .font(.caption2.weight(.bold))
          .tracking(0.8)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
          .layoutPriority(1)
          .foregroundStyle(display.isRinging ? Color.restEmber : .white.opacity(0.55))
      }
      if typeSize.isAccessibilitySize {
        HStack(alignment: .center, spacing: 10) {
          RestControls(alarmID: alarmID, display: display)
            .layoutPriority(1)
          Spacer(minLength: 6)
          RestDisplayTime(display: display, trailing: true)
            .font(.system(.title, design: .rounded, weight: .semibold))
            .foregroundStyle(display.timerColor)
            .multilineTextAlignment(.trailing)
        }
      } else {
        HStack(alignment: .center, spacing: 12) {
          RestControls(alarmID: alarmID, display: display)
            .layoutPriority(1)
          Spacer(minLength: 8)
          RestDisplayTime(display: display, trailing: true)
            .font(.system(.largeTitle, design: .rounded, weight: .semibold))
            .foregroundStyle(display.timerColor)
            .multilineTextAlignment(.trailing)
        }
      }
      RestProgressBar(display: display)
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 14)
    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    .environment(\.colorScheme, .dark)
  }
}

@main struct RestWidget: Widget {
  private let surface = Color(red: 0.055, green: 0.055, blue: 0.065)

  var body: some WidgetConfiguration {
    ActivityConfiguration(for: RestAttributes.self) { context in
      let display = RestDisplay(context.state.mode)
      RestLockScreenView(
        name: context.attributes.metadata?.name ?? "Rest",
        alarmID: context.state.alarmID,
        display: display
      )
      .activityBackgroundTint(surface)
      .activitySystemActionForegroundColor(.white)
    } dynamicIsland: { context in
      let display = RestDisplay(context.state.mode)
      let name = context.attributes.metadata?.name ?? "Rest"
      return DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          HStack(spacing: 6) {
            Image(systemName: display.iconName)
              .font(.caption.weight(.bold))
              .foregroundStyle(display.accentColor)
              .accessibilityHidden(true)
            Text(name)
              .font(.headline)
              .foregroundStyle(.white)
              .lineLimit(1)
          }
          .padding(.leading, 12)
          .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
          .environment(\.colorScheme, .dark)
        }
        DynamicIslandExpandedRegion(.trailing) {
          RestDisplayTime(display: display, trailing: true)
            .font(.system(.title2, design: .rounded, weight: .semibold))
            .foregroundStyle(display.timerColor)
            .padding(.trailing, 12)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .environment(\.colorScheme, .dark)
        }
        DynamicIslandExpandedRegion(.bottom) {
          VStack(spacing: 10) {
            RestControls(alarmID: context.state.alarmID, display: display)
            RestProgressBar(display: display)
          }
          .padding(.horizontal, 12)
          .padding(.top, 4)
          .padding(.bottom, 10)
          .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
          .environment(\.colorScheme, .dark)
        }
      } compactLeading: {
        Image(systemName: display.iconName)
          .foregroundStyle(display.accentColor)
          .accessibilityLabel(display.accessibilityStatus)
      } compactTrailing: {
        if display.isRinging {
          Text("Done")
            .font(.caption.weight(.bold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(Color.restEmber)
            .frame(minWidth: 38, alignment: .trailing)
        } else {
          RestDisplayTime(display: display, trailing: true)
            .font(.system(.subheadline, design: .rounded, weight: .semibold))
            .foregroundStyle(display.timerColor)
            .frame(minWidth: 38, maxWidth: 60, alignment: .trailing)
        }
      } minimal: {
        Image(systemName: display.iconName)
          .foregroundStyle(display.accentColor)
          .accessibilityLabel(display.accessibilityStatus)
      }
      .keylineTint(.restEmber)
    }
  }
}
