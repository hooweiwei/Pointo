import SwiftUI

struct InterfaceTheme: Codable, Equatable {
  static let presets = [
    ("雾蓝", "#7791A5"), ("海蓝", "#007AFF"), ("薰衣草", "#8E72C7"), ("蔷薇", "#D56892"),
    ("珊瑚", "#E36860"), ("琥珀", "#D99038"), ("松绿", "#479B78"), ("石墨", "#85858B"),
  ]
  var followsSystem = false
  var hex = presets[0].1
  var color: NSColor { followsSystem ? .controlAccentColor : RGB(hex).color }
  var tint: Color { Color(nsColor: color) }
  var foreground: Color {
    let rgb = RGB(color)
    return 299 * rgb.r + 587 * rgb.g + 114 * rgb.b > 165000 ? .black : .white
  }
  var name: String {
    followsSystem ? "跟随系统" : Self.presets.first { $0.1 == hex }?.0 ?? "自定义"
  }
  static func load() -> Self {
    guard let data = defaults.data(forKey: "interfaceTheme"),
      let theme = try? JSONDecoder().decode(Self.self, from: data),
      theme.hex.count == 7, theme.hex.first == "#", UInt32(theme.hex.dropFirst(), radix: 16) != nil
    else { return Self() }
    return theme
  }
}

struct ThemeControls: View {
  @ObservedObject var prefs = Preferences.shared
  private var theme: InterfaceTheme { prefs.theme }

  private var swatches: some View {
    HStack(spacing: 8) {
      ForEach(InterfaceTheme.presets, id: \.1) { name, hex in
        let selected = !theme.followsSystem && hex == theme.hex
        let color = Color(nsColor: RGB(hex).color)
        Button {
          prefs.theme.hex = hex
        } label: {
          Circle().fill(color).frame(width: 23, height: 23)
            .overlay {
              if selected {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold))
                  .foregroundStyle(.white)
              }
            }
            .padding(3).overlay(Circle().stroke(selected ? color : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain).help(name).accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
      }
    }
  }
  private var custom: some View {
    HStack(spacing: 6) {
      Text("自定义")
      ColorPicker(
        "自定义",
        selection: Binding(
          get: { Color(nsColor: RGB(theme.hex).color) },
          set: { prefs.theme.hex = RGB(NSColor($0)).hex }
        ), supportsOpacity: false
      ).labelsHidden()
    }.fixedSize()
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("自定义强调色")
        Text(theme.name).foregroundStyle(.secondary)
        Spacer()
        Button("恢复默认") { prefs.theme = InterfaceTheme() }.controlSize(.small)
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 14) {
          swatches
          Divider().frame(height: 20)
          custom
        }.fixedSize()
        VStack(alignment: .leading, spacing: 8) {
          swatches
          custom
        }
      }.disabled(theme.followsSystem)
      Text("用于截图选区边框和标注工具栏，不影响画笔颜色。").font(.caption).foregroundStyle(.secondary)
    }.padding(.vertical, 3)
  }
}
