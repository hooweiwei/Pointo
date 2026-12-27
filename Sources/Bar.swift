import SwiftUI

enum ToolbarImages {
  private static var cache: [String: NSImage] = [:]
  static func load(_ name: String) -> NSImage {
    if let image = cache[name] { return image }
    #if CHECKS
      let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("Resources")
    #else
      let base = Bundle.main.resourceURL!
    #endif
    let family = name == "arrow-up-right" ? "Kubai" : "Tabler"
    let url = base.appendingPathComponent("\(family)/\(name).svg")
    guard let image = NSImage(contentsOf: url) else {
      assertionFailure("Missing toolbar image " + name)
      return NSImage(named: NSImage.cautionName)!
    }
    image.isTemplate = true
    cache[name] = image
    return image
  }
}
struct Bar: View {
  @ObservedObject var editor: Editor
  @ObservedObject var prefs = Preferences.shared
  @ObservedObject var flows = Flows.shared
  @State var number = ""
  @FocusState var focused: Bool
  var style: Style { editor.style }
  var kind: Tool { editor.kind }
  var compact: Bool { editor.screenRect.width < 630 }
  var body: some View {
    VStack(spacing: 6) {
      if compact {
        row {
          drawing
          history
        }
        row {
          commands
          exports
        }
      } else {
        row {
          drawing
          separator
          history
          separator
          commands
          separator
          exports
        }
      }
      if kind != .select && (kind != .picker || editor.sampled != nil) { row { options } }
    }.padding(2).preferredColorScheme(.dark).environment(\.colorScheme, .dark)
  }
  func row<V: View>(@ViewBuilder _ content: () -> V) -> some View {
    HStack(spacing: 0) { content() }.padding(5).background(
      Color(red: 0.125, green: 0.13, blue: 0.15).opacity(0.985)
    ).clipShape(RoundedRectangle(cornerRadius: 11)).overlay(
      RoundedRectangle(cornerRadius: 11).stroke(.white.opacity(0.16))
    ).foregroundStyle(.white).fixedSize()
  }
  var separator: some View {
    Rectangle().fill(.white.opacity(0.19)).frame(width: 1, height: 18).padding(.horizontal, 4)
  }
  func icon(
    _ symbol: String, _ label: String, _ key: String = "", _ active: Bool = false,
    _ enabled: Bool = true, run: @escaping () -> Void
  ) -> some View {
    Button(action: run) {
      Image(nsImage: ToolbarImages.load(symbol)).renderingMode(.template).resizable()
        .frame(width: 18, height: 18)
        .frame(width: 27, height: 29).contentShape(Rectangle())
    }.buttonStyle(Pill(active: active)).disabled(!enabled).opacity(enabled ? 1 : 0.35).help(
      label + (key.isEmpty ? "" : "  " + key)
    ).accessibilityLabel(label)
  }
  func command(_ label: String, _ symbol: String, _ key: String = "", enabled: Bool = true)
    -> some View
  {
    icon(symbol, label, prefs.keys[label] ?? key, false, enabled) { editor.action(label) }
  }
  func tool(_ t: Tool, group: Bool = false) -> some View {
    icon(t.symbol, t.rawValue, prefs.keys[t.rawValue] ?? "", editor.tool == t) { editor.choose(t) }
      .overlay(alignment: .bottomTrailing) {
        if group {
          Image(nsImage: ToolbarImages.load("chevron-down")).resizable().frame(width: 6, height: 6)
            .padding(1)
            .allowsHitTesting(false)
        }
      }
  }
  @ViewBuilder var drawing: some View {
    tool(.select)
    tool(.pen)
    tool(editor.line, group: true)
    tool(editor.shape, group: true)
    tool(.text)
    tool(.number)
    tool(.blur)
    tool(.picker)
    tool(.measure)
  }
  @ViewBuilder var history: some View {
    command("撤销", "arrow-back-up", "⌘Z", enabled: !editor.history.undo.isEmpty)
    command("重做", "arrow-forward-up", "⇧⌘Z", enabled: !editor.history.redo.isEmpty)
    command("清除所有标记", "eraser", enabled: !editor.sheet.marks.isEmpty)
  }
  @ViewBuilder var commands: some View {
    command("识别文字", "text-recognition")
    command("翻译", "language")
    command(
      "快捷指令", flows.running == nil ? "stack-2" : "hourglass-high",
      enabled: flows.running == nil)
    ForEach(flows.items.filter { $0.pinned }) { item in
      Button {
        flows.run(item, editor)
      } label: {
        Group {
          if prefs.native, let img = flows.icons[item.id] {
            Image(nsImage: img).resizable().scaledToFit().frame(width: 18, height: 18)
          } else {
            Text(String(item.name.prefix(2))).font(.system(size: 10, weight: .medium))
          }
        }.frame(width: 27, height: 29)
      }.buttonStyle(Pill(active: false)).help(item.name).accessibilityLabel(item.name)
    }
  }
  @ViewBuilder var exports: some View {
    command("固定", "pin")
    command("保存", "download", "⌘S")
    command("拷贝并关闭", "copy", "↩")
    command("关闭", "x", "Esc")
  }
  func chip(_ name: String, _ on: Bool = false, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(name).font(.system(size: 12)).padding(.horizontal, 6).frame(height: 26)
    }.buttonStyle(Pill(active: on))
  }
  @ViewBuilder var options: some View {
    if kind == .picker, let rgb = editor.sampled {
      Button {
        let next = editor.last
        editor.choose(next)
        editor.apply { $0.color = rgb.hex }
      } label: {
        dot(rgb.hex, false)
      }.buttonStyle(.plain).help("用作绘制色")
      chip(rgb.value(editor.format)) { copyString(rgb.value(editor.format)) }.help("点击复制色值")
      ForEach(["HEX", "RGB", "HSL", "CMYK"], id: \.self) { f in
        separator
        chip(f, editor.format == f) {
          editor.format = f
          editor.refresh()
        }
      }
    } else if kind == .blur {
      ForEach(1...3, id: \.self) { i in
        chip(["弱", "中", "强"][i - 1], style.strength == i) { editor.apply { $0.strength = i } }
      }
      Image(nsImage: ToolbarImages.load("alert-circle")).resizable().frame(width: 16, height: 16)
        .padding(.horizontal, 6).help("模糊后内容仍可能可辨。敏感信息请用实心矩形覆盖。")
    } else {
      if kind == .number && editor.selection == nil {
        Text("从").padding(.leading, 4)
        TextField("", text: $number).frame(width: 50).focused($focused).padding(.horizontal, 5)
          .onAppear { number = String(editor.sheet.next) }
          .onChange(of: editor.sheet.next) { _, n in number = String(n) }
          .onChange(of: number) { _, s in
            if let n = Int(s), (1...99999).contains(n) { editor.sheet.next = n }
          }
          .onSubmit {
            number = String(editor.sheet.next)
            editor.window.makeKeyAndOrderFront(nil)
          }
        Text("开始编号")
        chip("重新编号") {
          if let n = Int(number), (1...99999).contains(n) {
            editor.mutate { $0.renumber(from: n) }
            number = String(editor.sheet.next)
            editor.window.makeKeyAndOrderFront(nil)
          }
        }
        separator
      }
      if editor.selection == nil && (kind.isLine && kind != .measure || Tool.shapes.contains(kind))
      {
        ForEach(Tool.lines.contains(kind) ? Tool.lines : Tool.shapes, id: \.self) { t in tool(t) }
        separator
      }
      ForEach(palette, id: \.self) { c in
        Button {
          editor.apply { $0.color = c }
        } label: {
          dot(c, style.color == c)
        }.buttonStyle(.plain).help(c).accessibilityLabel(c)
      }
      Button {
        editor.customColor()
      } label: {
        Circle().fill(
          AngularGradient(
            colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center)
        ).frame(width: 16, height: 16).frame(width: 27, height: 26)
      }.buttonStyle(.plain).help("自定义颜色").accessibilityLabel("自定义颜色")
      separator
      if kind == .text || kind == .number {
        ForEach(kind == .text ? [16, 24, 36] : [24, 32, 48], id: \.self) { n in
          chip(String(n), Int(style.size) == n) { editor.apply { $0.size = CGFloat(n) } }
        }
        if kind == .text {
          icon("bold", "粗体", "", style.bold) { editor.apply { $0.bold.toggle() } }
          chip("描边", style.outline) { editor.apply { $0.outline.toggle() } }
        }
      } else {
        if !kind.isShape || !style.fill {
          ForEach([2, 4, 8], id: \.self) { n in
            Button {
              editor.apply { $0.width = CGFloat(n) }
            } label: {
              Capsule().frame(width: 17, height: CGFloat(n) * 0.8).frame(width: 27, height: 26)
            }.buttonStyle(Pill(active: Int(style.width) == n)).help("\(n) px").accessibilityLabel(
              "线宽 \(n)")
          }
        }
        if kind.isShape { chip("填充", style.fill) { editor.apply { $0.fill.toggle() } } }
      }
    }
    if editor.selection != nil {
      separator
      icon("trash", "删除", "Delete") { editor.remove() }
    }
  }
  func dot(_ hex: String, _ active: Bool) -> some View {
    Circle().fill(Color(nsColor: RGB(hex).color)).frame(width: 16, height: 16).overlay(
      Circle().stroke(Color.white.opacity(0.25))
    ).padding(2).overlay(Circle().stroke(active ? Color.white : .clear, lineWidth: 1.5)).frame(
      width: 26, height: 26)
  }
}
struct Pill: ButtonStyle {
  let active: Bool
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.background(
      RoundedRectangle(cornerRadius: 6).fill(
        active
          ? Color(nsColor: ScreenshotOutline.color)
          : Color.white.opacity(configuration.isPressed ? 0.24 : 0.001)))
  }
}
