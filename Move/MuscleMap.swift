import SwiftUI

struct MuscleMap: View, Equatable {
  private static func makePath(_ points: [CGFloat]) -> Path {
    Path { path in
      for i in stride(from: 0, to: points.count, by: 2) {
        let point = CGPoint(x: points[i] * 1.45, y: points[i + 1] * 1.45)
        if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
      }
      path.closeSubpath()
    }
  }

  private static let shouldersPath = makePath([
    50, 22, 53, 19, 55, 24, 66, 28, 71, 32, 73, 41, 65, 39, 62, 32, 50, 28,
  ])
  private static let upperTorsoPath = makePath([51, 30, 61, 33, 65, 42, 62, 50, 52, 48])
  private static let armsPath = makePath([
    66, 41, 73, 43, 76, 57, 80, 66, 83, 83, 86, 91, 81, 96, 78, 86, 71, 70, 68, 60, 64, 51,
  ])
  private static let lowerTorsoPath = makePath([51, 50, 63, 52, 60, 67, 62, 76, 51, 83])
  private static let upperLegsPath = makePath([
    51, 85, 63, 78, 66, 91, 64, 106, 62, 119, 62, 125, 55, 125, 51, 102,
  ])
  private static let lowerLegsPath = makePath([
    55, 127, 62, 127, 65, 139, 61, 159, 66, 166, 55, 166, 56, 158, 53, 141,
  ])

  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let groupCounts: [String: Int]
  let maxCount: Int
  @Binding var group: String
  @State private var back = false

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.groupCounts == rhs.groupCounts && lhs.maxCount == rhs.maxCount && lhs.group == rhs.group
  }

  static func summary(from totals: [String: Int]) -> (counts: [String: Int], maxCount: Int) {
    let counts = totals.reduce(into: [String: Int]()) { result, pair in
      if let group = Catalog.exercises[pair.key] { result[group, default: 0] += pair.value }
    }
    return (counts, max(1, counts.values.max() ?? 1))
  }

  private static func fillColor(for count: Int, maxCount: Int) -> Color {
    let amount = Double(count) / Double(max(1, maxCount))
    return amount > 0
      ? Color.ember.opacity(0.28 + 0.72 * pow(amount, 0.75)) : Color.secondary.opacity(0.22)
  }

  var body: some View {
    let upperTorsoGroup = back ? "Back" : "Chest"
    let lowerTorsoGroup = back ? "Back" : "Core"
    let shouldersCount = groupCounts["Shoulders", default: 0]
    let upperTorsoCount = groupCounts[upperTorsoGroup, default: 0]
    let armsCount = groupCounts["Arms", default: 0]
    let lowerTorsoCount = groupCounts[lowerTorsoGroup, default: 0]
    let legsCount = groupCounts["Legs", default: 0]
    let shouldersFill = Self.fillColor(for: shouldersCount, maxCount: maxCount)
    let upperTorsoFill = Self.fillColor(for: upperTorsoCount, maxCount: maxCount)
    let armsFill = Self.fillColor(for: armsCount, maxCount: maxCount)
    let lowerTorsoFill =
      lowerTorsoGroup == upperTorsoGroup
      ? upperTorsoFill : Self.fillColor(for: lowerTorsoCount, maxCount: maxCount)
    let legsFill = Self.fillColor(for: legsCount, maxCount: maxCount)
    VStack {
      Picker("View", selection: $back) {
        Text("Front").tag(false)
        Text("Back").tag(true)
      }.pickerStyle(.segmented)
        .onChange(of: back) {
          if (back && (group == "Core" || group == "Chest")) || (!back && group == "Back") {
            group = ""
          }
        }
      let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
      layout {
        ZStack {
          Circle().fill(.secondary.opacity(0.25)).frame(width: 26, height: 26).offset(y: -109)
          ForEach([false, true], id: \.self) { mirror in
            ZStack {
              region(
                "Shoulders", Self.shouldersPath, fill: shouldersFill, hasCount: shouldersCount > 0)
              region(
                upperTorsoGroup, Self.upperTorsoPath, fill: upperTorsoFill,
                hasCount: upperTorsoCount > 0)
              region("Arms", Self.armsPath, fill: armsFill, hasCount: armsCount > 0)
              region(
                lowerTorsoGroup, Self.lowerTorsoPath, fill: lowerTorsoFill,
                hasCount: lowerTorsoCount > 0)
              region("Legs", Self.upperLegsPath, fill: legsFill, hasCount: legsCount > 0)
              region("Legs", Self.lowerLegsPath, fill: legsFill, hasCount: legsCount > 0)
            }.scaleEffect(x: mirror ? -1 : 1)
          }
        }.frame(width: 145, height: 245)
          .onChange(of: group) { MoveHaptics.selection() }
          .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: group)
          .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: back)
        VStack(spacing: 0) {
          ForEach(Catalog.groups, id: \.self) { name in
            Button {
              group = group == name ? "" : name
              guard !group.isEmpty else { return }
              if name == "Back" { back = true }
              if name == "Chest" || name == "Core" { back = false }
            } label: {
              let count = groupCounts[name, default: 0]
              HStack {
                Text(name)
                if group == name {
                  Image(systemName: "checkmark").font(.caption.bold()).accessibilityHidden(true)
                }
                Spacer()
                Text("\(count)").monospacedDigit().fontWeight(.semibold)
              }.font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
            }.foregroundStyle(group == name ? Color.ember : .primary).buttonStyle(.plain)
              .accessibilityAddTraits(group == name ? .isSelected : [])
          }
        }
      }
    }
  }

  private func region(_ name: String, _ shape: Path, fill: Color, hasCount: Bool) -> some View {
    shape.fill(fill)
      .overlay {
        if name == group {
          shape.stroke(hasCount ? Color.primary : Color.ember, lineWidth: 1.5)
        }
      }
      .contentShape(shape)
      .onTapGesture { group = group == name ? "" : name }
      .accessibilityHidden(true)
  }
}
