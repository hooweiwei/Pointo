import SwiftUI
import Vision

class KeyWindow: NSWindow {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }
}
final class ToolPanel: NSPanel { override var canBecomeKey: Bool { true } }
final class InlineText: NSTextView {
  var finish: ((Bool) -> Void)?
  override func keyDown(with e: NSEvent) {
    if !hasMarkedText() {
      if e.keyCode == 53 {
        finish?(false)
        return
      }
      if [36, 76].contains(e.keyCode), !e.modifierFlags.contains(.shift) {
        finish?(true)
        return
      }
    }
    super.keyDown(with: e)
  }
}
// Keep the screenshot chrome in screen points and out of the image renderer.
final class ScreenshotOutline: NSView {
  static let margin: CGFloat = 6
  static let color = RGB("#7791A5").color
  var border: CGRect { bounds.insetBy(dx: Self.margin - 1, dy: Self.margin - 1) }
  var nodes: [CGPoint] {
    let r = border
    return [r.minX, r.midX, r.maxX].flatMap { x in
      [r.minY, r.midY, r.maxY].compactMap { y in
        x == r.midX && y == r.midY ? nil : CGPoint(x: x, y: y)
      }
    }
  }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func draw(_ dirtyRect: NSRect) {
    Self.color.setStroke()
    let edge = NSBezierPath(rect: border)
    edge.lineWidth = 2
    edge.stroke()
    NSColor.white.setFill()
    for center in nodes {
      let dot = NSBezierPath(
        ovalIn: CGRect(origin: center, size: .zero).insetBy(dx: -3.5, dy: -3.5))
      dot.lineWidth = 1.5
      dot.fill()
      dot.stroke()
    }
  }
}
final class Canvas: NSView {
  weak var owner: Editor?
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func draw(_ dirtyRect: NSRect) {
    guard let o = owner, let ctx = NSGraphicsContext.current?.cgContext else { return }
    NSColor.windowBackgroundColor.setFill()
    dirtyRect.fill()
    ctx.saveGState()
    ctx.scaleBy(x: o.scale, y: o.scale)
    o.renderer.paint(
      o.sheet.marks.enumerated().compactMap { idx, m in idx == o.editingIndex ? nil : m })
    if let i = o.selection, o.sheet.marks.indices.contains(i) {
      let mark = o.sheet.marks[i]
      let r = mark.box.insetBy(dx: -3 / o.scale, dy: -3 / o.scale)
      NSColor.systemBlue.setStroke()
      let border = NSBezierPath(rect: r)
      border.lineWidth = 1 / o.scale
      border.setLineDash([4 / o.scale, 3 / o.scale], count: 2, phase: 0)
      border.stroke()
      for point in mark.handles {
        let p = NSBezierPath(
          ovalIn: CGRect(origin: point, size: .zero).insetBy(dx: -4 / o.scale, dy: -4 / o.scale))
        NSColor.white.setFill()
        p.fill()
        p.lineWidth = 1 / o.scale
        p.stroke()
      }
    }
    ctx.restoreGState()
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(
      NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseMoved, .mouseEnteredAndExited],
        owner: self))
  }
  override func resetCursorRects() {
    addCursorRect(
      bounds, cursor: owner?.tool == .select ? .arrow : owner?.tool == .text ? .iBeam : .crosshair)
  }
  func point(_ e: NSEvent) -> CGPoint {
    let p = convert(e.locationInWindow, from: nil)
    let s = owner?.scale ?? 1
    return CGPoint(x: min(max(0, p.x), bounds.width) / s, y: min(max(0, p.y), bounds.height) / s)
  }
  override func mouseMoved(with e: NSEvent) {
    if owner?.tool == .picker { owner?.sample(point(e), lock: false) }
  }
  override func mouseExited(with e: NSEvent) { owner?.loupe.orderOut(nil) }
  override func mouseDown(with e: NSEvent) { owner?.down(point(e), double: e.clickCount > 1) }
  override func mouseDragged(with e: NSEvent) {
    owner?.drag(point(e), shift: e.modifierFlags.contains(.shift))
  }
  override func mouseUp(with e: NSEvent) { owner?.endDrag() }
  override func keyDown(with e: NSEvent) { if owner?.handle(e) != true { super.keyDown(with: e) } }
}
private struct ColorPreview: View {
  let rgb: RGB
  var body: some View {
    HStack {
      Circle().fill(Color(nsColor: rgb.color)).frame(width: 14, height: 14)
      Text(rgb.hex).bold()
    }.padding(7).background(Color(white: 0.13)).clipShape(RoundedRectangle(cornerRadius: 8))
  }
}

final class Editor: NSObject, ObservableObject, NSWindowDelegate {
  let renderer: Renderer, canvas = Canvas()
  let window: KeyWindow
  let paletteWindow = ToolPanel(
    contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered,
    defer: false)
  let dimensions = NSPanel(
    contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered,
    defer: false)
  let loupe = NSPanel(
    contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered,
    defer: false)
  let source: URL?, name: String
  let scale: CGFloat
  var history = History()
  var sheet: Sheet {
    get { history.sheet }
    set { history.sheet = newValue }
  }
  var saved: [Mark] = []
  var tool: Tool = .arrow, last: Tool = .arrow, line: Tool = .arrow, shape: Tool = .round
  var selection: Int?, editingIndex: Int?
  var start: CGPoint = .zero, before: Sheet?, handleIndex: Int?
  var typing: InlineText?
  var sampled: RGB?, format = "HEX", pixels: CGImage?
  private var sampleRect = CGRect.zero
  var styles: [String: Style] = [:], ink = palette[0]
  var ocr = TextService()
  var refreshQueued = false
  var hosting: NSHostingView<Bar>?
  var screenRect: CGRect { window.screen?.visibleFrame ?? NSScreen.main!.visibleFrame }
  var settings: Preferences { Preferences.shared }
  var dirty: Bool { sheet.marks != saved }
  var kind: Tool {
    if let i = selection, sheet.marks.indices.contains(i) { return sheet.marks[i].tool }
    return tool
  }
  var style: Style {
    if let i = selection, sheet.marks.indices.contains(i) { return sheet.marks[i].style }
    var st = styles[tool.rawValue] ?? Style()
    st.color = ink
    return st
  }
  init(_ cg: CGImage, source: URL? = nil, anchor: CGRect? = nil) {
    renderer = Renderer(cg)
    self.source = source
    name = makeName()
    let visible =
      (anchor.flatMap { r in
        NSScreen.screens.first { $0.frame.contains(CGPoint(x: r.midX, y: r.midY)) }
      } ?? activeScreen()).visibleFrame
    let size = renderer.bounds.size
    scale = min(
      anchor.map { $0.width / size.width } ?? 1, (visible.width - 32) / size.width,
      (visible.height - 140) / size.height)
    var frame = CGRect(
      origin: .zero, size: CGSize(width: size.width * scale, height: size.height * scale))
    frame.origin =
      anchor?.origin
      ?? CGPoint(x: visible.midX - frame.width / 2, y: visible.midY - frame.height / 2 + 50)
    let margin = ScreenshotOutline.margin
    frame = frame.insetBy(dx: -margin, dy: -margin)
    frame.origin.x = max(visible.minX, min(frame.minX, visible.maxX - frame.width))
    frame.origin.y = max(visible.minY, min(frame.minY, visible.maxY - frame.height))
    window = KeyWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    super.init()
    if settings.remember {
      ink = defaults.string(forKey: "ink") ?? ink
      if let data = defaults.data(forKey: "styles") {
        styles = (try? JSONDecoder().decode([String: Style].self, from: data)) ?? [:]
      }
    }
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.level = .floating
    window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
    window.acceptsMouseMovedEvents = true
    window.isOpaque = false
    window.backgroundColor = .clear
    let container = NSView(frame: CGRect(origin: .zero, size: window.frame.size))
    window.contentView = container
    canvas.frame = CGRect(
      x: margin, y: margin, width: size.width * scale, height: size.height * scale)
    canvas.owner = self
    // Share one backing surface for the image and the eight outline handles.
    container.wantsLayer = true
    container.canDrawSubviewsIntoLayer = true
    container.addSubview(canvas)
    container.addSubview(ScreenshotOutline(frame: canvas.frame.insetBy(dx: -margin, dy: -margin)))
    for p in [paletteWindow, loupe, dimensions] {
      p.isOpaque = false
      p.backgroundColor = .clear
      p.hasShadow = true
      p.hidesOnDeactivate = false
      p.isReleasedWhenClosed = false
      p.level = .floating
      p.appearance = NSAppearance(named: .darkAqua)
    }
    dimensions.ignoresMouseEvents = true
    let caption = String(cg.width) + " × " + String(cg.height) + " px"
    dimensions.contentView = NSHostingView(
      rootView: Text(verbatim: caption).font(.system(size: 12, weight: .semibold)).foregroundStyle(
        .white
      ).padding(.horizontal, 8).padding(.vertical, 4).background(Color.black.opacity(0.84))
        .cornerRadius(6))
    loupe.ignoresMouseEvents = true
    paletteWindow.becomesKeyOnlyIfNeeded = true
    hosting = NSHostingView(rootView: Bar(editor: self))
    paletteWindow.contentView = hosting
    choose(settings.initial)
  }
  func show() {
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(canvas)
    layout()
    window.addChildWindow(paletteWindow, ordered: .above)
    window.addChildWindow(dimensions, ordered: .above)
    refresh()
  }
  func layout() {
    guard let host = hosting else { return }
    let frame = window.frame
    let visible = screenRect
    let size = host.fittingSize
    if let tag = dimensions.contentView?.fittingSize {
      let left = max(visible.minX, min(frame.midX - tag.width / 2, visible.maxX - tag.width))
      let top = frame.maxY + 8
      let ypos =
        top + tag.height <= visible.maxY ? top : max(visible.minY, frame.minY - tag.height - 6)
      dimensions.setFrame(
        CGRect(x: left, y: ypos, width: tag.width, height: tag.height), display: true)
    }
    let x = max(visible.minX, min(visible.maxX - size.width, frame.midX - size.width / 2))
    let below = frame.minY - size.height - 12
    let y: CGFloat
    if below >= visible.minY && frame.maxY + 35 <= visible.maxY {
      y = below
    } else if frame.maxY + size.height + 45 <= visible.maxY {
      y = frame.maxY + 44
    } else {
      y = max(visible.minY, below - 30)
    }
    paletteWindow.setFrame(CGRect(origin: CGPoint(x: x, y: y), size: size), display: true)
  }
  func refresh() {
    canvas.needsDisplay = true
    window.invalidateCursorRects(for: canvas)
    guard !refreshQueued else { return }
    refreshQueued = true
    objectWillChange.send()
    DispatchQueue.main.async { [weak self] in
      self?.refreshQueued = false
      self?.layout()
    }
  }
  func changed() {
    pixels = nil
    sampled = nil
    ocr.invalidate()
    refresh()
  }
  func mutate(_ f: (inout Sheet) -> Void) {
    let old = sheet
    f(&history.sheet)
    history.commit(old)
    changed()
  }
  func apply(_ edit: (inout Style) -> Void) {
    if let i = selection {
      mutate { edit(&$0.marks[i].style) }
    } else {
      var st = style
      edit(&st)
      ink = st.color
      styles[tool.rawValue] = st
      if settings.remember {
        defaults.set(ink, forKey: "ink")
        defaults.set(try? JSONEncoder().encode(styles), forKey: "styles")
      }
      refresh()
    }
  }
  func customColor() {
    let p = NSColorPanel.shared
    p.showsAlpha = false
    p.color = RGB(style.color).color
    p.setTarget(self)
    p.setAction(#selector(customChanged(_:)))
    p.isContinuous = false
    p.orderFront(nil)
  }
  @objc func customChanged(_ panel: NSColorPanel) { apply { $0.color = RGB(panel.color).hex } }
  func choose(_ next: Tool) {
    finishText(true)
    endDrag()
    if tool != .picker { last = tool }
    selection = nil
    tool = next
    sampled = nil
    loupe.orderOut(nil)
    pixels = nil
    if Tool.lines.contains(next) { line = next }
    if Tool.shapes.contains(next) { shape = next }
    window.makeFirstResponder(canvas)
    refresh()
  }
  func sample(_ p: CGPoint, lock: Bool) {
    let x = min(max(0, Int(p.x)), renderer.image.width - 1)
    let y = min(max(0, Int(p.y)), renderer.image.height - 1)
    if pixels == nil || !sampleRect.contains(CGPoint(x: x, y: y)) {
      if sheet.marks.isEmpty {
        sampleRect = renderer.bounds
        pixels = renderer.image
      } else {
        sampleRect = CGRect(x: x - 64, y: y - 64, width: 128, height: 128).intersection(
          renderer.bounds)
        pixels = renderer.composite(sheet.marks, in: sampleRect)
      }
    }
    guard let bitmap = pixels,
      let rgb = sampleRGB(bitmap, x: x - Int(sampleRect.minX), y: y - Int(sampleRect.minY))
    else {
      loupe.orderOut(nil)
      if lock { notice("该像素透明") }
      return
    }
    if lock {
      sampled = rgb
      loupe.orderOut(nil)
      refresh()
      return
    }
    let view: NSHostingView<ColorPreview>
    if let current = loupe.contentView as? NSHostingView<ColorPreview> {
      view = current
      if current.rootView.rgb.hex != rgb.hex { current.rootView = ColorPreview(rgb: rgb) }
    } else {
      view = NSHostingView(rootView: ColorPreview(rgb: rgb))
      loupe.contentView = view
    }
    let location = NSEvent.mouseLocation
    let size = view.fittingSize
    loupe.setFrame(
      CGRect(
        x: min(screenRect.maxX - size.width, location.x + 15),
        y: min(screenRect.maxY - size.height, location.y + 15), width: size.width,
        height: size.height), display: true)
    if !loupe.isVisible { loupe.orderFrontRegardless() }
  }
  func down(_ p: CGPoint, double: Bool) {
    if before != nil { endDrag() }
    if typing != nil {
      finishText(true)
      return
    }
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(canvas)
    let hit = sheet.marks.indices.reversed().first { sheet.marks[$0].hit(p, 6 / scale) }
    start = p
    if tool == .picker {
      sample(p, lock: true)
      return
    }
    if let i = hit, sheet.marks[i].tool == .text, tool == .text || (tool == .select && double) {
      start = sheet.marks[i].a
      beginText(i)
      return
    }
    if tool == .select {
      handleIndex = selection.flatMap {
        sheet.marks[$0].handles.firstIndex { $0.distance(p) < 9 / scale }
      }
      if handleIndex == nil { selection = hit }
      if selection != nil { before = sheet }
      refresh()
      return
    }
    if tool == .text {
      beginText(nil)
      return
    }
    var mark = Mark(tool: tool, style: style, a: p, b: p)
    if tool == .number {
      mark.number = sheet.next
      if sheet.marks.contains(where: { $0.tool == .number && $0.number == mark.number }) {
        notice("已有编号 \(mark.number)")
      }
      mutate {
        $0.marks.append(mark)
        $0.next += 1
      }
      return
    }
    if tool == .pen { mark.points = [p] }
    before = sheet
    sheet.marks.append(mark)
    changed()
  }
  func drag(_ p: CGPoint, shift: Bool) {
    guard let original = before else { return }
    if let i = selection {
      var m = original.marks[i]
      if let h = handleIndex {
        m.reshape(h, p)
      } else {
        m.move(p.x - start.x, p.y - start.y, in: renderer.bounds)
      }
      history.sheet.marks[i] = m
    } else {
      let i = sheet.marks.count - 1
      var q = p
      if shift {
        let dx = p.x - start.x
        let dy = p.y - start.y
        if tool == .measure {
          if abs(dx) > abs(dy) { q.y = start.y } else { q.x = start.x }
        } else if tool.isLine {
          let angle = (atan2(dy, dx) * 4 / CGFloat.pi).rounded() * CGFloat.pi / 4
          let d = p.distance(start)
          q = start.offset(d * cos(angle), d * sin(angle))
        } else if tool.isShape {
          let d = min(abs(dx), abs(dy))
          q = start.offset(dx < 0 ? -d : d, dy < 0 ? -d : d)
        }
      }
      if tool == .pen { history.sheet.marks[i].points.append(q) }
      history.sheet.marks[i].b = q
    }
    // Dragging changes geometry without changing the toolbar layout.
    if !ocr.original.isEmpty || ocr.panel != nil { ocr.invalidate() }
    canvas.needsDisplay = true
  }
  func endDrag() {
    guard let old = before else { return }
    before = nil
    handleIndex = nil
    if let m = selection.map({ sheet.marks[$0] }) ?? sheet.marks.last,
      (m.tool.isLine && m.a.distance(m.b) < 1)
        || (m.tool.isShape && min(m.box.width, m.box.height) < 1)
    {
      sheet = old
    }
    history.commit(old)
    refresh()
  }
  func beginText(_ i: Int?) {
    selection = nil
    editingIndex = i
    let m = i.map { sheet.marks[$0] }
    let s = m?.style ?? style
    let editor = InlineText(frame: canvas.bounds)
    editor.isRichText = false
    editor.allowsUndo = true
    editor.font = .systemFont(ofSize: max(10, s.size * scale), weight: s.bold ? .bold : .regular)
    editor.textColor = RGB(s.color).color
    editor.backgroundColor = RGB(s.color).contrast.withAlphaComponent(0.85)
    editor.string = m?.text ?? ""
    editor.textContainer?.widthTracksTextView = true
    let w = min(380, canvas.bounds.width)
    let h = min(96, canvas.bounds.height)
    editor.frame = CGRect(
      x: min(start.x * scale, canvas.bounds.width - w),
      y: min(start.y * scale, canvas.bounds.height - h), width: w, height: h)
    editor.isVerticallyResizable = false
    editor.finish = { [weak self] save in self?.finishText(save) }
    typing = editor
    canvas.addSubview(editor)
    window.makeFirstResponder(editor)
    refresh()
  }
  func finishText(_ save: Bool) {
    guard let field = typing else { return }
    let str = field.string
    let i = editingIndex
    typing = nil
    editingIndex = nil
    field.removeFromSuperview()
    window.makeFirstResponder(canvas)
    if save, !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      if let i {
        mutate { $0.marks[i].text = str }
      } else {
        let m = Mark(tool: .text, style: style, a: start, b: start, text: str)
        mutate { $0.marks.append(m) }
      }
    } else {
      refresh()
    }
  }
  func remove() {
    guard let i = selection else { return }
    selection = nil
    mutate { $0.marks.remove(at: i) }
  }
  func action(_ n: String) {
    finishText(true)
    endDrag()
    switch n {
    case "撤销", "重做":
      selection = nil
      history.step(n == "重做")
      changed()
    case "清除所有标记":
      selection = nil
      mutate { $0 = Sheet() }
      notice("已清除所有标记 · ⌘Z 撤销")
    case "关闭": if confirm() { close() }
    case "拷贝并关闭": copy(true)
    case "拷贝图片": copy(false)
    case "保存": save()
    case "固定":
      if let image = output() {
        controller.pin(image, name)
        close()
      }
    case "识别文字", "翻译": ocr.begin(self, translate: n == "翻译")
    case "快捷指令": controller.workflowMenu(self)
    default: if let t = Tool(rawValue: n) { choose(t) }
    }
  }
  func handle(_ e: NSEvent) -> Bool {
    if e.isARepeat && ![123, 124, 125, 126].contains(Int(e.keyCode)) { return true }
    if before != nil && e.keyCode != 53 { return true }
    switch e.keyCode {
    case 53:
      if let old = before {
        before = nil
        sheet = old
        changed()
      } else if selection != nil {
        selection = nil
        refresh()
      } else if tool == .picker {
        choose(last)
      } else {
        action("关闭")
      }
    case 36, 76: action("拷贝并关闭")
    case 51, 117: remove()
    case 123...126:
      guard let i = selection else { return false }
      let delta: [CGPoint] = [
        CGPoint(x: -1, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 0, y: -1),
      ]
      let d = delta[Int(e.keyCode) - 123]
      mutate { $0.marks[i].move(d.x, d.y, in: renderer.bounds) }
    default:
      let k = chord(e)
      let fixed = ["⌘Z": "撤销", "⇧⌘Z": "重做", "⌘C": "拷贝图片", "⌘S": "保存", "⌘W": "关闭"]
      guard
        let n = fixed[k] ?? editorCommands.first(where: { !k.isEmpty && settings.keys[$0] == k })
      else { return false }
      action(n)
    }
    return true
  }
  func output() -> CGImage? {
    finishText(true)
    guard let cg = renderer.output(sheet.marks) else {
      pointoAlert("无法合成图片")
      return nil
    }
    return cg
  }
  #if CHECKS
    var testPasteboard: NSPasteboard?
  #endif
  func copy(_ done: Bool) {
    #if CHECKS
      guard let board = testPasteboard else {
        preconditionFailure("Tests require a private pasteboard")
      }
    #else
      let board = NSPasteboard.general
    #endif
    guard let cg = output(), deliver(cg, name, pasteboard: board) else { return }
    saved = sheet.marks
    if done { close() } else { notice("已拷贝图片") }
  }
  func save() {
    guard let cg = output() else { return }
    let current = sheet.marks
    if savePNG(cg, name, source) { saved = current }
  }
  func confirm() -> Bool {
    finishText(true)
    if !dirty { return true }
    switch pointoAlert("关闭这张标注？", "未输出的修改将丢失。", ["拷贝并关闭", "继续编辑", "放弃"]) {
    case 0:
      guard let image = output() else { return false }
      return deliver(image, name)
    case 2: return true
    default: return false
    }
  }
  func windowDidChangeScreen(_ notification: Notification) { layout() }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if confirm() { close() }
    return false
  }
  func close(restoreFocus: Bool = true) {
    if NSColorPanel.sharedColorPanelExists {
      NSColorPanel.shared.setTarget(nil)
      NSColorPanel.shared.orderOut(nil)
    }
    ocr.invalidate()
    loupe.orderOut(nil)
    paletteWindow.orderOut(nil)
    window.removeChildWindow(paletteWindow)
    window.removeChildWindow(dimensions)
    dimensions.orderOut(nil)
    paletteWindow.contentView = nil
    hosting = nil
    window.orderOut(nil)
    window.delegate = nil
    controller.editor = nil
    if restoreFocus { controller.restore() }
  }
}
