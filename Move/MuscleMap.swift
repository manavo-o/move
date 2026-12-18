import SwiftUI

struct MuscleMap: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let totals: [String: Int]
  @Binding var group: String
  @State private var back = false

  var body: some View {
    let counts = totals.reduce(into: [String: Int]()) { result, pair in
      if let group = Catalog.exercises[pair.key] { result[group, default: 0] += pair.value }
    }
    VStack {
      Picker("View", selection: $back) {
        Text("Front").tag(false)
        Text("Back").tag(true)
      }.pickerStyle(.segmented)
        .onChange(of: back) {
          if back && ["Core", "Chest"].contains(group) || !back && group == "Back" { group = "" }
        }
      let layout = typeSize >= .xxLarge ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
      layout {
        ZStack {
          Circle().fill(.secondary.opacity(0.25)).frame(width: 26, height: 26).offset(y: -109)
          ForEach([false, true], id: \.self) { mirror in
            ZStack {
              region(
                "Shoulders",
                [50, 22, 53, 19, 55, 24, 66, 28, 71, 32, 73, 41, 65, 39, 62, 32, 50, 28], counts)
              region(back ? "Back" : "Chest", [51, 30, 61, 33, 65, 42, 62, 50, 52, 48], counts)
              region(
                "Arms",
                [
                  66, 41, 73, 43, 76, 57, 80, 66, 83, 83, 86, 91, 81, 96, 78, 86, 71, 70, 68, 60,
                  64, 51,
                ], counts)
              region(back ? "Back" : "Core", [51, 50, 63, 52, 60, 67, 62, 76, 51, 83], counts)
              region(
                "Legs", [51, 85, 63, 78, 66, 91, 64, 106, 62, 119, 62, 125, 55, 125, 51, 102],
                counts)
              region(
                "Legs", [55, 127, 62, 127, 65, 139, 61, 159, 66, 166, 55, 166, 56, 158, 53, 141],
                counts)
            }.scaleEffect(x: mirror ? -1 : 1)
          }
        }.frame(width: 145, height: 245)
          .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: group)
          .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: back)
        VStack(spacing: 0) {
          ForEach(Catalog.groups, id: \.self) { name in
            Button {
              group = group == name ? "" : name
              guard !group.isEmpty else { return }
              if name == "Back" { back = true }
              if ["Chest", "Core"].contains(name) { back = false }
            } label: {
              let count = counts[name, default: 0]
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

  func region(_ name: String, _ points: [CGFloat], _ counts: [String: Int]) -> some View {
    let amount = Double(counts[name, default: 0]) / Double(max(1, counts.values.max() ?? 1))
    let shape = Path { path in
      for i in stride(from: 0, to: points.count, by: 2) {
        let point = CGPoint(x: points[i] * 1.45, y: points[i + 1] * 1.45)
        if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
      }
      path.closeSubpath()
    }
    return shape.fill(
      amount > 0 ? Color.ember.opacity(0.28 + 0.72 * pow(amount, 0.75)) : Color.secondary.opacity(0.22)
    )
    .overlay {
      if name == group {
        shape.stroke(amount > 0 ? Color.primary : Color.ember, lineWidth: 1.5)
      }
    }
    .contentShape(shape).onTapGesture { group = group == name ? "" : name }.accessibilityHidden(
      true)
  }
}
