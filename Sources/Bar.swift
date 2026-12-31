import SwiftUI

enum ToolbarImages {
  private static var cache: [String: NSImage] = [:]
  static func releaseCache() { cache.removeAll() }
  static func load(_ name: String) -> NSImage {
    load(name, family: name == "arrow-up-right" ? "Kubai" : "Tabler")
  }
  static func load(_ name: String, family: String) -> NSImage {
    let key = "\(family)/\(name).svg"
    if let image = cache[key] { return image }
    #if CHECKS
      let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("Resources")
    #else
      let base = Bundle.main.resourceURL!
    #endif
    let url = base.appendingPathComponent(key)
    guard let image = NSImage(contentsOf: url) else {
      assertionFailure("Missing toolbar image " + name)
      return NSImage(named: NSImage.cautionName)!
    }
    image.isTemplate = true
    cache[key] = image
    return image
  }
}
enum MainGlyph: String, CaseIterable {
  case select, pen, line, shape, text, number, mask, picker, measure
  case undo, redo, eraser, ocr, translate, command, pin, save, copy, close
  case chevron = "chevron-down"

  var grouped: Bool { self == .line || self == .shape || self == .mask }
  var image: NSImage { ToolbarImages.load(rawValue, family: "Hugeicons") }
}

enum SecondaryGlyph: String, CaseIterable {
  case arrow = "arrow-up-right"
  case masterLine = "master-line"
  case masterArrow = "master-arrow-up-right"
  case rectangle
  case round = "round-rectangle"
  case oval
  case lens = "zoom-in-area"
  case bold
  case alert = "alert-circle"
  case trash

  var image: NSImage { ToolbarImages.load(rawValue, family: "Hugeicons") }

  static func displaySize(for tool: Tool) -> CGFloat {
    // Match the 1.25 pt stroke of the 24-unit glyphs inside the same 20 pt slot.
    switch tool {
    case .line, .arrow: return (20 * 1.5 / 24) * 41 / 3.5
    default: return 20
    }
  }

  static func subtype(_ tool: Tool) -> NSImage? {
    switch tool {
    case .line: return masterLine.image
    case .arrow: return masterArrow.image
    case .rect: return rectangle.image
    case .round: return round.image
    case .oval: return oval.image
    case .lens: return lens.image
    default: return nil
    }
  }
}

private let toolbarInk = Color(red: 245 / 255, green: 246 / 255, blue: 248 / 255)

private struct ToolbarThemeKey: EnvironmentKey {
  static let defaultValue = InterfaceTheme()
}

extension EnvironmentValues {
  var toolbarTheme: InterfaceTheme {
    get { self[ToolbarThemeKey.self] }
    set { self[ToolbarThemeKey.self] = newValue }
  }
}

struct ToolbarButtonStyle: ButtonStyle {
  @Environment(\.toolbarTheme) private var theme
  let active: Bool
  var width: CGFloat = 32
  @Environment(\.isEnabled) private var enabled
  @State private var hovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .frame(width: width, height: 32)
      .contentShape(Rectangle())
      .background(
        RoundedRectangle(cornerRadius: 9, style: .circular).fill(
          active
            ? theme.tint.opacity(configuration.isPressed ? 0.6 : hovered ? 0.82 : 1)
            : toolbarInk.opacity(
              enabled && configuration.isPressed ? 0.24 : enabled && hovered ? 0.10 : 0))
      )
      .foregroundStyle(active ? theme.foreground : toolbarInk)
      .opacity(enabled ? 1 : 0.32)
      .onHover { hovered = $0 }
  }
}

func toolbarRow<V: View>(shadow: Bool = true, @ViewBuilder _ content: () -> V) -> some View {
  let shape = RoundedRectangle(cornerRadius: 14, style: .circular)
  return HStack(spacing: 0) { content() }.frame(minHeight: 32)
    .padding(6)
    .background(.regularMaterial, in: shape)
    .overlay(shape.strokeBorder(.primary.opacity(0.12)))
    .background(shape.fill(.black.opacity(shadow ? 0.32 : 0))
      .blur(radius: 10).offset(y: 6))
    .fixedSize()
}

var toolbarDivider: some View {
  Rectangle().fill(toolbarInk.opacity(0.18)).frame(width: 1, height: 18).padding(.horizontal, 4)
}

struct Bar: View {
  @ObservedObject var editor: Editor
  @ObservedObject var prefs = Preferences.shared
  @ObservedObject var flows = Flows.shared
  @State var number = ""
  @FocusState var focused: Bool
  var style: Style { editor.style }
  var kind: Tool { editor.kind }
  var pinned: [Flow] { flows.items.filter { $0.pinned } }
  static func compact(width: CGFloat, pinned: Int) -> Bool {
    // 16 pt grip, 19 actions, three separators, border + padding and room for the shadow.
    width < 16 + CGFloat(19 + pinned) * 32 + 3 * 9 + 12 + 52
  }
  var body: some View {
    let hasOptions = kind != .picker || editor.sampled != nil
    VStack(spacing: 6) {
      if Self.compact(width: editor.screenRect.width, pinned: flows.pinnedCount) {
        row {
          grip
          drawing
          divider
          history
        }
        row {
          commands
          divider
          exports
        }
      } else {
        row {
          grip
          drawing
          divider
          history
          divider
          commands
          divider
          exports
        }
      }
      if hasOptions {
        row(shadow: false) { options.foregroundStyle(.white) }
      }
    }
    .environment(\.toolbarTheme, prefs.theme)
    // Leave transparent space inside the borderless panel for the main row shadow.
    .padding(.horizontal, 26).padding(.top, AnnotationLayout.topPadding).padding(
      .bottom, hasOptions ? 2 : 10
    )
    .preferredColorScheme(.dark).environment(\.colorScheme, .dark)
    .onHover { inside in
      if inside { editor.desktopPicker?.pause() }
    }
    .onChange(of: flows.pinnedCount) { _, _ in
      DispatchQueue.main.async { [weak editor] in editor?.layout() }
    }
  }
  private var grip: some View {
    ToolbarGrip(position: editor.toolbarPosition) { [weak editor] in editor?.layout() }
      .frame(width: 16, height: 32)
  }
  func row<V: View>(shadow: Bool = true, @ViewBuilder _ content: () -> V) -> some View {
    toolbarRow(shadow: shadow, content)
  }
  var divider: some View { toolbarDivider }
  func icon(
    _ image: NSImage, _ label: String, _ key: String = "", grouped: Bool = false,
    displaySize: CGFloat = 20, active: Bool = false,
    enabled: Bool = true, run: @escaping () -> Void
  ) -> some View {
    Button(action: run) {
      Image(nsImage: image).renderingMode(.template).resizable()
        .frame(width: displaySize, height: displaySize)
        .frame(width: 20, height: 20)
        .frame(width: 32, height: 32)
        .overlay(alignment: .bottomTrailing) {
          if grouped {
            Image(nsImage: MainGlyph.chevron.image).renderingMode(.template).resizable()
              .frame(width: 6, height: 6).padding(3).allowsHitTesting(false).accessibilityHidden(
                true)
          }
        }
    }.buttonStyle(ToolbarButtonStyle(active: active)).disabled(!enabled)
      .help(label + (key.isEmpty ? "" : "  " + key)).accessibilityLabel(label)
  }
  func command(_ label: String, _ glyph: MainGlyph, _ key: String = "", enabled: Bool = true)
    -> some View
  {
    icon(glyph.image, label, prefs.keys[label] ?? key, enabled: enabled) { editor.action(label) }
  }
  func tool(_ t: Tool, _ glyph: MainGlyph) -> some View {
    icon(
      glyph.image, t == .select ? "选择 · 拖动边框节点裁剪，双击边框还原"
        : t == .picker ? "全屏取色" : t.rawValue, prefs.keys[t.rawValue] ?? "",
      grouped: glyph.grouped, active: editor.tool == t || (t == .number && editor.numbering)
    ) {
      if t == .number, editor.tool.supportsNumbering, NSEvent.modifierFlags.contains(.shift) {
        editor.toggleNumbering()
      } else if t == .picker {
        editor.action(t.rawValue)
      } else {
        editor.choose(t)
      }
    }
  }
  @ViewBuilder var drawing: some View {
    tool(.select, .select)
    tool(editor.pen, .pen)
    tool(editor.line, .line)
    tool(editor.shape, .shape)
    tool(.text, .text)
    tool(.number, .number)
    tool(editor.mask, .mask)
    tool(.picker, .picker)
    tool(.measure, .measure)
  }
  @ViewBuilder var history: some View {
    command("撤销", .undo, "⌘Z", enabled: !editor.history.undo.isEmpty)
    command("重做", .redo, "⇧⌘Z", enabled: !editor.history.redo.isEmpty)
    command("清除所有标记", .eraser, enabled: !editor.sheet.marks.isEmpty)
  }
  @ViewBuilder var commands: some View {
    command("识别文字", .ocr)
    command("翻译", .translate)
    command("快捷指令", .command, enabled: flows.running == nil)
    ForEach(pinned) { item in
      Button {
        flows.run(item, editor)
      } label: {
        Group {
          if prefs.native, let img = flows.icons[item.id] {
            Image(nsImage: img).resizable().scaledToFit().frame(width: 20, height: 20)
          } else {
            Text(String(item.name.prefix(2))).font(.system(size: 10, weight: .medium))
          }
        }
      }.buttonStyle(ToolbarButtonStyle(active: false)).help(item.name).accessibilityLabel(item.name)
    }
  }
  @ViewBuilder var exports: some View {
    command("固定", .pin)
    command("保存", .save, "⌘S")
    command("拷贝并关闭", .copy, "↩")
    command("关闭", .close, "Esc")
  }
  func chip(_ name: String, _ on: Bool = false, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(name).font(.system(size: 12)).padding(.horizontal, 6).frame(height: 26)
    }.buttonStyle(Pill(active: on)).help(name)
  }
  @ViewBuilder var options: some View {
    if editor.selected.count > 1 {
      Text("已选 \(editor.selected.count) 项").font(.system(size: 12)).padding(.horizontal, 6)
      if editor.selected.contains(where: { !editor.sheet.marks[$0].tool.isMask }) {
        divider
        ForEach(palette, id: \.self) { c in
          Button {
            editor.apply { $0.color = c }
          } label: {
            dot(c, false)
          }.buttonStyle(.plain).help("批量修改颜色")
        }
      }
    } else if kind == .picker, let rgb = editor.sampled {
      Button {
        let next = editor.last
        editor.choose(next)
        editor.apply { $0.color = rgb.hex }
      } label: {
        dot(rgb.hex, false)
      }.buttonStyle(.plain).help("用作绘制色")
      chip(rgb.value(editor.format)) { copyString(rgb.value(editor.format), on: editor) }.help("点击复制色值")
      ForEach(["HEX", "RGB", "HSL", "CMYK"], id: \.self) { f in
        divider
        chip(f, editor.format == f) {
          editor.format = f
          editor.refreshToolbar()
        }
      }
    } else if kind == .select {
      if editor.isDocument {
        chip("适宽") { editor.fitWidth() }.help("适应宽度，上下滚动查看")
        if editor.zoom == 1 {
          chip("原图") { editor.setZoom(1 / editor.fitScale) }.help("原图尺寸 ⌘1")
        }
      } else {
        chip("−") { editor.setZoom(editor.zoom / 1.25) }.help("缩小 ⌘−")
        chip("\(editor.zoomPercent)%") { editor.setZoom(1) }.help("适应画布 ⌘0")
        chip("＋") { editor.setZoom(editor.zoom * 1.25) }.help("放大 ⌘+")
      }
      divider
      if editor.expanded {
        Text("扩展区").font(.system(size: 11))
        ForEach(["#FFFFFF", "#000000"], id: \.self) { hex in
          Button { editor.changeFill(.solid(hex)) } label: {
            dot(hex, editor.canvasFill == .solid(hex))
          }.buttonStyle(.plain).help(hex == "#FFFFFF" ? "白色" : "黑色")
        }
        chip("透明", editor.canvasFill == .transparent) { editor.changeFill(.transparent) }.help("将扩展区域设为透明")
        rainbowButton("自定义扩展区域颜色") { editor.chooseMarginColor() }
      } else if editor.isDocument {
        Text(editor.zoom == 1 ? "双击空白处放大 · 拖动移动窗口" : "滚动浏览 · 双击空白处查看全图").font(.system(size: 11))
      } else {
        Text("向外拖手柄扩展画布 · 拖空白处移动窗口 · ⇧ 多选").font(.system(size: 11)).padding(.horizontal, 6)
      }
      if editor.sheet.crop != nil {
        divider
        chip(editor.expanded ? "恢复原图范围" : "还原裁剪") { editor.setCrop(editor.renderer.bounds) }
      }
    } else if kind.isMask {
      ForEach([Tool.blur, .mosaic, .redact], id: \.self) { t in
        chip(t.rawValue, kind == t) {
          if let i = editor.selection {
            let color = editor.redactionStyle.color
            editor.mutate {
              if t == .redact && $0.marks[i].tool != t { $0.marks[i].style.color = color }
              $0.marks[i].tool = t
            }
          } else {
            editor.choose(t)
          }
        }
      }
      divider
      chip(editor.privacyTask == nil ? "一键隐私遮挡" : "取消识别") { editor.scanPrivacy() }
        .help("在本机识别邮箱、长号码、人脸和条码，生成可编辑的实色遮挡。分享前请检查遗漏。")
      divider
      if kind == .redact {
        colors
      } else {
        ForEach(1...3, id: \.self) { i in
          chip(["弱", "中", "强"][i - 1], style.strength == i) { editor.apply { $0.strength = i } }.help("调整遮挡强度")
        }
        Image(nsImage: SecondaryGlyph.alert.image).renderingMode(.template).resizable().frame(
          width: 20, height: 20
        ).foregroundStyle(.white)
          .padding(.horizontal, 6).help("模糊和马赛克仍可能泄露信息。敏感内容请用实色遮挡。")
      }
    } else {
      if kind.isPen && editor.selection == nil {
        chip("画笔", kind == .pen) { editor.choose(.pen) }
        chip("荧光笔", kind == .highlight) { editor.choose(.highlight) }
        divider
      }
      if kind == .number && editor.selection == nil {
        Text("从").padding(.leading, 4)
        TextField("", text: $number).frame(width: 50).focused($focused).padding(.horizontal, 5).help("输入起始编号")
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
        divider
      }
      if editor.selection == nil && (kind.isLine && kind != .measure || Tool.shapes.contains(kind))
      {
        ForEach(Tool.lines.contains(kind) ? Tool.lines : Tool.shapes, id: \.self) { t in
          if let image = SecondaryGlyph.subtype(t) {
            icon(
              image, t.rawValue, t == .lens ? "" : prefs.keys[t.rawValue] ?? "",
              displaySize: SecondaryGlyph.displaySize(for: t), active: editor.tool == t
            ) {
              editor.choose(t)
            }
          }
        }
        divider
      }
      colors
      divider
      if kind == .lens {
        ForEach(2...4, id: \.self) { n in
          chip("\(n)×", style.strength == n) { editor.apply { $0.strength = n } }.help("放大 \(n) 倍")
        }
      } else if kind == .highlight {
        ForEach([12, 22, 36], id: \.self) { n in
          chip(String(n), Int(style.width) == n) { editor.apply { $0.width = CGFloat(n) } }.help("荧光笔宽度 \(n) px")
        }
        divider
        ForEach([25, 38, 55], id: \.self) { n in
          chip("\(n)%", Int(((style.opacity ?? 0.38) * 100).rounded()) == n) {
            editor.apply { $0.opacity = CGFloat(n) / 100 }
          }.help("不透明度 \(n)%")
        }
      } else if kind == .text || kind == .number {
        ForEach(kind == .text ? [16, 24, 36] : [24, 32, 48], id: \.self) { n in
          chip(String(n), Int(style.size) == n) { editor.apply { $0.size = CGFloat(n) } }.help("字号 \(n) px")
        }
        if kind == .text {
          icon(SecondaryGlyph.bold.image, "粗体", active: style.bold) {
            editor.apply { $0.bold.toggle() }
          }
          chip("描边", style.outline) { editor.apply { $0.outline.toggle() } }
        }
      } else {
        if !kind.isShape || !style.fill {
          ForEach([2, 4, 8], id: \.self) { n in
            Button {
              editor.apply { $0.width = CGFloat(n) }
            } label: {
              Capsule().frame(width: 17, height: CGFloat(n) * 0.8).frame(width: 27, height: 26)
            }.buttonStyle(Pill(active: Int(style.width) == n)).help("线宽 \(n) px").accessibilityLabel(
              "线宽 \(n)")
          }
        }
        if kind.isShape { chip("填充", style.fill) { editor.apply { $0.fill.toggle() } } }
      }
    }
    if kind.supportsNumbering && editor.selection == nil {
      divider
      chip(editor.numbering ? "联动编号 · \(editor.sheet.next)" : "联动编号", editor.numbering) {
        editor.toggleNumbering()
      }.help("在每个新标记的起点自动编号。也可按住 ⇧ 点编号切换。")
    }
    if editor.selection != nil {
      divider
      icon(SecondaryGlyph.trash.image, "删除", "Delete") { editor.remove() }
    }
  }
  @ViewBuilder var colors: some View {
    ForEach(
      kind == .highlight ? ["#FFE44D", "#80F58A", "#53DCFF", "#FF88BE"] : palette, id: \.self
    ) { c in
      Button {
        editor.apply { $0.color = c }
      } label: {
        dot(c, style.color == c)
      }.buttonStyle(.plain).help("选择颜色 " + c).accessibilityLabel(c)
    }
    rainbowButton("自定义颜色") { editor.customColor() }
  }
  func rainbowButton(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Circle().fill(
        AngularGradient(
          colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center)
      ).frame(width: 16, height: 16).frame(width: 27, height: 26)
    }.buttonStyle(.plain).help(title).accessibilityLabel(title)
  }
  func dot(_ hex: String, _ active: Bool) -> some View {
    Circle().fill(Color(nsColor: RGB(hex).color)).frame(width: 16, height: 16).overlay(
      Circle().stroke(Color.white.opacity(0.25))
    ).padding(2).overlay(Circle().stroke(active ? Color.white : .clear, lineWidth: 1.5)).frame(
      width: 26, height: 26)
  }
}
struct Pill: ButtonStyle {
  @Environment(\.toolbarTheme) private var theme
  let active: Bool
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.foregroundStyle(active ? theme.foreground : .white).background(
      RoundedRectangle(cornerRadius: 6).fill(
        active
          ? theme.tint
          : Color.white.opacity(configuration.isPressed ? 0.24 : 0.001)))
  }
}
