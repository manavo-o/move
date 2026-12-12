import SwiftUI

/// The list owns the outside corners. Only the contents and action move.
struct SwipeDeleteRow<ID: Hashable, Label: View>: View {
  let id: ID
  @Binding var open: ID?
  var iconSpace: CGFloat = 0
  let activate: () -> Void
  let requestDelete: () -> Void
  @ViewBuilder let label: (CGFloat) -> Label

  @Environment(\.layoutDirection) private var direction
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var drag: CGFloat?
  @State private var openedAt: CGFloat?
  private let width: CGFloat = 76
  private var sign: CGFloat { direction == .leftToRight ? 1 : -1 }
  private var revealed: CGFloat { drag ?? (open == id ? width : 0) }
  private var progress: CGFloat { min(1, revealed / width) }

  var body: some View {
    Button {
      if open != nil { settle(false) } else { activate() }
    } label: {
      HStack(spacing: 8) {
        label(progress)
        Spacer(minLength: 0)
        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
          .opacity(1 - min(1, revealed / 24)).accessibilityHidden(true)
      }
      .padding(.horizontal, 20).padding(.vertical, 15)
      .frame(maxWidth: .infinity, alignment: .leading)
      .offset(x: -sign * iconSpace * progress)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAction(named: "Delete") { confirm() }
    .overlay(alignment: .trailing) {
      VStack(spacing: 3) {
        Image(systemName: "trash").font(.title3.weight(.medium))
        Text("Delete").font(.caption.weight(.medium))
      }
      .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
      .foregroundStyle(.white)
      .frame(width: max(width, revealed)).frame(maxHeight: .infinity)
      .background(Color.red).accessibilityHidden(true)
      .offset(x: sign * max(0, width - revealed))
      .allowsHitTesting(false)
      if open == id {
        Button(role: .destructive, action: confirm) {
          Color.clear.frame(width: width).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("Delete")
      }
    }
    .clipped()
    .gesture(
      HorizontalPan { pan in
        let start = open == id ? width : 0
        let distance = start - sign * pan.translation(in: pan.view).x
        switch pan.state {
        case .began, .changed:
          if let open, open != id { settle(false) }
          // Follow the finger until the action is visible, then ease into overdrag.
          let extra = max(0, distance - width)
          drag = min(width, max(0, distance)) + 32 * extra / (extra + 80)
        case .ended:
          let velocity = -sign * pan.velocity(in: pan.view).x
          // Bound momentum so a short drag cannot expose a destructive action.
          let projection = min(10, max(-10, velocity * 0.06))
          settle(distance + projection > width / 2)
        default:
          settle(open == id)
        }
      }
    )
    .onGeometryChange(for: CGFloat?.self) { proxy in
      open == id ? proxy.frame(in: .global).minY : nil
    } action: { current in
      // Ignore fractional layout changes as the action settles.
      if let current, let openedAt, abs(current - openedAt) > 2, open == id {
        settle(false)
      } else if current == nil || openedAt == nil {
        openedAt = current
      }
    }
    .onDisappear {
      drag = nil
      if open == id { open = nil }
    }
    .listRowInsets(EdgeInsets())
  }

  private func settle(_ show: Bool) {
    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22, extraBounce: 0)) {
      open = show ? id : nil
      drag = nil
    }
  }

  private func confirm() {
    settle(false)
    requestDelete()
  }
}

private struct HorizontalPan: UIGestureRecognizerRepresentable {
  let handle: (UIPanGestureRecognizer) -> Void

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
      guard let pan = gesture as? UIPanGestureRecognizer else { return false }
      let velocity = pan.velocity(in: pan.view)
      return abs(velocity.x) > abs(velocity.y)
    }
  }

  func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

  func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
    let pan = UIPanGestureRecognizer()
    pan.maximumNumberOfTouches = 1
    pan.delegate = context.coordinator
    return pan
  }

  func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
    handle(recognizer)
  }
}
