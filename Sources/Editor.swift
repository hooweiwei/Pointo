import SwiftUI
import Vision

class KeyWindow: NSWindow {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }
}
final class ToolPanel: NSPanel { override var canBecomeKey: Bool { true } }
final class InlineText: NSTextView {
  var finish: ((Bool) -> Void)?
  var relayout: (() -> Void)?
  var resize: ((CGFloat) -> Void)?
  private var resizing = false
  override func didChangeText() {
    super.didChangeText()
    relayout?()
  }
  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(
      CGRect(x: bounds.maxX - 7, y: 0, width: 7, height: bounds.height), cursor: .resizeLeftRight)
  }
  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    ScreenshotOutline.color.setFill()
    NSBezierPath(
      roundedRect: CGRect(x: bounds.maxX - 4, y: bounds.midY - 6, width: 3, height: 12),
      xRadius: 1.5, yRadius: 1.5
    ).fill()
  }
  override func mouseDown(with event: NSEvent) {
    resizing = convert(event.locationInWindow, from: nil).x >= bounds.maxX - 7
    if !resizing { super.mouseDown(with: event) }
  }
  override func mouseDragged(with event: NSEvent) {
    if resizing {
      resize?(convert(event.locationInWindow, from: nil).x)
    } else {
      super.mouseDragged(with: event)
    }
  }
  override func mouseUp(with event: NSEvent) {
    if resizing { resizing = false } else { super.mouseUp(with: event) }
  }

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
  static var color: NSColor { Preferences.shared.theme.color }
  weak var owner: Editor?
  override var isFlipped: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  private var drag: (point: CGPoint, rect: CGRect, handle: Int, scale: CGFloat)?
  var cropping: Bool { drag != nil }

  var border: CGRect {
    guard let o = owner else { return bounds }
    return o.cropRect.applying(CGAffineTransform(scaleX: o.scale, y: o.scale))
      .offsetBy(dx: Self.margin + o.pan.x, dy: Self.margin + o.pan.y).insetBy(dx: -1, dy: -1)
  }
  var nodes: [CGPoint] {
    let r = border
    return [r.minX, r.midX, r.maxX].flatMap { x in
      [r.minY, r.midY, r.maxY].compactMap { y in
        x == r.midX && y == r.midY ? nil : CGPoint(x: x, y: y)
      }
    }
  }
  private func handle(_ p: CGPoint) -> Int? {
    if let i = nodes.firstIndex(where: { $0.distance(p) <= 5.5 }) { return i }
    if border.insetBy(dx: -3, dy: -3).contains(p) && !border.insetBy(dx: 3, dy: 3).contains(p) {
      return 8
    }
    return nil
  }
  override func hitTest(_ point: NSPoint) -> NSView? {
    let p = convert(point, from: superview)
    // A fitted text box may end exactly on the crop edge. Give its active
    // resize grips priority while editing; the remaining edge still crops.
    if let o = owner, border.contains(p) {
      let local = o.canvas.convert(point, from: superview)
      if let field = o.typing, field.frame.contains(local), local.x >= field.frame.maxX - 7 {
        return nil
      }
      if o.tool == .select, o.selected.count == 1, let i = o.selection,
        o.sheet.marks.indices.contains(i), o.sheet.marks[i].tool == .text,
        o.sheet.marks[i].handles.contains(where: { $0.distance(o.imagePoint(local)) <= 6 / o.scale }
        )
      {
        return nil
      }
    }
    return handle(p) != nil || !border.contains(p) ? self : nil
  }
  override func resetCursorRects() {
    for (i, pt) in nodes.enumerated() {
      let cursor: NSCursor =
        [1, 6].contains(i) ? .resizeLeftRight : [3, 4].contains(i) ? .resizeUpDown : .crosshair
      addCursorRect(CGRect(origin: pt, size: .zero).insetBy(dx: -5, dy: -5), cursor: cursor)
    }
  }
  static func adjusted(_ rect: CGRect, handle: Int, dx: CGFloat, dy: CGFloat, within limit: CGRect)
    -> CGRect
  {
    if handle == 8 {
      return rect.offsetBy(
        dx: max(limit.minX - rect.minX, min(dx, limit.maxX - rect.maxX)),
        dy: max(limit.minY - rect.minY, min(dy, limit.maxY - rect.maxY)))
    }
    var left = rect.minX
    var right = rect.maxX
    var top = rect.minY
    var bottom = rect.maxY
    let w = min(4, limit.width)
    let h = min(4, limit.height)
    if handle <= 2 { left = max(limit.minX, min(left + dx, right - w)) }
    if handle >= 5 { right = min(limit.maxX, max(right + dx, left + w)) }
    if [0, 3, 5].contains(handle) { top = max(limit.minY, min(top + dy, bottom - h)) }
    if [2, 4, 7].contains(handle) { bottom = min(limit.maxY, max(bottom + dy, top + h)) }
    return CGRect(x: left, y: top, width: right - left, height: bottom - top)
  }
  override func mouseDown(with event: NSEvent) {
    let p = convert(event.locationInWindow, from: nil)
    guard let owner, let i = handle(p) else { return }
    owner.finishZoom()
    owner.finishText(true)
    owner.endDrag()
    owner.selection = nil
    window?.makeFirstResponder(owner.canvas)
    if event.clickCount == 2 {
      owner.setCrop(owner.renderer.bounds)
      return
    }
    drag = (owner.window.convertPoint(toScreen: event.locationInWindow), owner.cropRect, i, owner.scale)
    owner.refresh()
  }
  override func mouseDragged(with event: NSEvent) {
    guard let owner, let drag else { return }
    // The window moves as its top and left edges grow. Measure in screen coordinates.
    let p = owner.window.convertPoint(toScreen: event.locationInWindow)
    let rect = owner.resizedCrop(
      drag.rect, handle: drag.handle, dx: ((p.x - drag.point.x) / drag.scale).rounded(),
      dy: ((drag.point.y - p.y) / drag.scale).rounded())
    if rect != owner.cropRect {
      owner.history.sheet.crop = rect == owner.renderer.bounds ? nil : rect
      owner.fitCanvasExtent()
      owner.canvas.needsDisplay = true
      owner.updateDimensions()
      needsDisplay = true
    }
  }
  func finishCrop(cancel: Bool) {
    guard let owner, let drag else { return }
    self.drag = nil
    let final = owner.cropRect
    owner.history.sheet.crop = drag.rect == owner.renderer.bounds ? nil : drag.rect
    if cancel || final == drag.rect {
      owner.fitCanvasExtent()
      owner.updateDimensions()
      owner.refresh()
      needsDisplay = true
    } else {
      owner.setCrop(final)
    }
  }
  override func mouseUp(with event: NSEvent) { finishCrop(cancel: false) }
  // A transparent bitmap the size of a Retina screen is expensive even when
  // only eight grips are visible. Keep the chrome as simple composited shapes.
  private let shade = CAShapeLayer()
  private let frames = [CALayer(), CALayer()]
  private let grips = (0..<8).map { _ in CALayer() }
  override var wantsUpdateLayer: Bool { true }
  override func updateLayer() {
    guard let layer else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    if shade.superlayer == nil {
      layer.masksToBounds = true
      shade.fillColor = NSColor.black.withAlphaComponent(0.55).cgColor
      shade.fillRule = .evenOdd
      layer.addSublayer(shade)
      frames[0].borderWidth = 3.2
      frames[1].borderWidth = 1
      for frame in frames { layer.addSublayer(frame) }
      for (i, grip) in grips.enumerated() {
        let side = i == 1 || i == 6
        let middle = side || i == 3 || i == 4
        grip.bounds.size = CGSize(width: side ? 4 : 8, height: middle && !side ? 4 : 8)
        grip.cornerRadius = middle ? 2 : 4
        grip.backgroundColor = RGB(middle ? "#EAF2F7" : "#F7FAFC").color.cgColor
        grip.borderWidth = 1
        layer.addSublayer(grip)
      }
    }
    let tint = Self.color
    frames[0].borderColor = tint.withAlphaComponent(0.16).cgColor
    frames[1].borderColor = tint.withAlphaComponent(0.94).cgColor
    for grip in grips { grip.borderColor = tint.cgColor }
    if owner?.sheet.crop != nil {
      let image = bounds.insetBy(dx: Self.margin, dy: Self.margin)
      let path = CGMutablePath()
      path.addRoundedRect(in: image, cornerWidth: 8, cornerHeight: 8)
      let crop = border.intersection(image)
      if !crop.isEmpty { path.addRect(crop) }
      shade.frame = bounds
      shade.path = path
    } else {
      shade.path = nil
    }
    for frame in frames {
      let offset = -frame.borderWidth / 2
      frame.frame = border.insetBy(dx: offset, dy: offset)
    }
    for (grip, point) in zip(grips, nodes) { grip.position = point }
  }

}
final class Canvas: NSView {
  weak var owner: Editor?
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func draw(_ dirtyRect: NSRect) {
    guard let o = owner, let ctx = NSGraphicsContext.current?.cgContext else { return }
    ctx.saveGState()
    let offscreen = NSGraphicsContext.current?.isDrawingToScreen != true
    if offscreen { NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).addClip() }
    ctx.saveGState()
    ctx.translateBy(x: o.pan.x, y: o.pan.y)
    ctx.scaleBy(x: o.scale, y: o.scale)
    var marks = o.sheet.marks
    if let editing = o.editingIndex, marks.indices.contains(editing) { marks.remove(at: editing) }
    o.renderer.paintMargins(o.cropRect, fill: o.canvasFill, preview: true)
    o.renderer.paint(marks, canvas: o.canvasExtent)
    for i in o.selected where o.sheet.marks.indices.contains(i) {
      let mark = o.sheet.marks[i]
      let r = mark.selectionFrame(scale: o.scale)
      ScreenshotOutline.color.setStroke()
      let border = NSBezierPath(rect: r)
      border.lineWidth = 1 / o.scale
      border.setLineDash([4 / o.scale, 3 / o.scale], count: 2, phase: 0)
      border.stroke()
      for point in o.selected.count == 1 ? mark.handles : [] {
        let p = NSBezierPath(
          ovalIn: CGRect(origin: point, size: .zero).insetBy(dx: -4 / o.scale, dy: -4 / o.scale))
        NSColor.white.setFill()
        p.fill()
        p.lineWidth = 1 / o.scale
        p.stroke()
      }
    }
    ctx.restoreGState()
    if o.isDocument && !offscreen {
      let height = o.canvasExtent.height * o.scale
      if height > bounds.height + 1 {
        let track = bounds.height - 16
        let thumb = max(24, track * bounds.height / height)
        let progress = -(o.pan.y + o.canvasExtent.minY * o.scale) / (height - bounds.height)
        let rect = CGRect(x: bounds.maxX - 8, y: 8 + progress * (track - thumb), width: 5, height: thumb)
        let path = NSBezierPath(roundedRect: rect, xRadius: 2.5, yRadius: 2.5)
        NSColor.black.withAlphaComponent(0.45).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.7).setStroke()
        path.stroke()
      }
    }
    if offscreen {
      let highlight = NSBezierPath(
        roundedRect: bounds.insetBy(dx: 0.3, dy: 0.3), xRadius: 7.7, yRadius: 7.7)
      highlight.lineWidth = 0.6
      NSColor.white.withAlphaComponent(0.06).setStroke()
      highlight.stroke()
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
    guard let owner else { return .zero }
    return owner.imagePoint(
      CGPoint(x: max(0, min(bounds.width, p.x)), y: max(0, min(bounds.height, p.y))))
  }
  override func mouseMoved(with e: NSEvent) {
    if owner?.tool == .picker { owner?.sample(point(e), lock: false) }
  }
  override func mouseExited(with e: NSEvent) { owner?.loupe?.orderOut(nil) }
  var hand = false
  // Defer the first mark until a drag is intentional. A click only changes the viewport.
  private var overviewPress: (point: CGPoint, tool: Tool)?
  private var windowGrip: CGPoint?
  private var panStart: CGPoint?
  override func keyUp(with e: NSEvent) {
    if e.keyCode == 49 { hand = false } else { super.keyUp(with: e) }
  }
  override func resignFirstResponder() -> Bool {
    hand = false
    return super.resignFirstResponder()
  }
  override func magnify(with e: NSEvent) {
    guard let owner else { return }
    owner.setZoom(owner.zoom * (1 + e.magnification), at: convert(e.locationInWindow, from: nil))
  }
  override func scrollWheel(with e: NSEvent) {
    guard let owner else { return }
    owner.finishZoom()
    if e.modifierFlags.contains(.command) {
      owner.setZoom(
        owner.zoom * exp(e.scrollingDeltaY * 0.015), at: convert(e.locationInWindow, from: nil))
    } else if owner.zoom > 1 {
      let unit: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 32
      owner.moveView(owner.pan.offset(e.scrollingDeltaX * unit, e.scrollingDeltaY * unit))
    }
  }
  override func menu(for event: NSEvent) -> NSMenu? { owner?.markMenu(at: point(event)) }
  override func mouseDown(with e: NSEvent) {
    overviewPress = nil
    owner?.finishZoom()
    windowGrip = nil
    panStart = nil
    if hand, let owner, owner.zoom > 1 {
      panStart = convert(e.locationInWindow, from: nil).offset(-owner.pan.x, -owner.pan.y)
      return
    }
    guard let owner else { return }
    let additive = e.modifierFlags.contains(.shift)
    if hand {
      windowGrip = e.locationInWindow
      return
    }
    let wasTyping = owner.typing != nil
    let p = point(e)
    if owner.isDocument, !wasTyping, !additive, !e.modifierFlags.contains(.option),
      owner.tool != .picker, owner.before == nil {
      if owner.tool == .select {
        let hit = owner.sheet.topMark(at: p, tolerance: 6 / owner.scale)
        if hit == nil, e.clickCount == 2 {
          if owner.zoom > 1 { owner.showOverview() } else { owner.focusDocument(at: p) }
          return
        }
        if hit != nil, owner.zoom == 1, e.clickCount == 1 {
          overviewPress = (p, .select)
        }
      } else if owner.zoom == 1 {
        overviewPress = (p, owner.tool)
        return
      }
    }
    owner.down(p, double: e.clickCount > 1, additive: additive,
               copying: e.modifierFlags.contains(.option))
    if owner.tool == .select, !wasTyping, !additive, owner.selection == nil, owner.typing == nil {
      windowGrip = e.locationInWindow
    }
  }
  override func mouseDragged(with e: NSEvent) {
    if let windowGrip, let window {
      let p = window.convertPoint(toScreen: e.locationInWindow)
      window.setFrameOrigin(p.offset(-windowGrip.x, -windowGrip.y))
      owner?.layout()
      return
    }
    if let panStart {
      owner?.moveView(convert(e.locationInWindow, from: nil).offset(-panStart.x, -panStart.y))
      return
    }
    if let press = overviewPress, let owner {
      guard point(e).distance(press.point) * owner.scale >= 3 else { return }
      overviewPress = nil
      guard owner.tool == press.tool else { return }
      if press.tool != .select { owner.down(press.point, double: false) }
    }
    owner?.drag(point(e), shift: e.modifierFlags.contains(.shift))
  }
  override func mouseUp(with e: NSEvent) {
    windowGrip = nil
    panStart = nil
    let press = overviewPress
    overviewPress = nil
    owner?.endDrag()
    guard let press, let owner, press.tool == owner.tool, owner.zoom == 1 else { return }
    if press.tool == .number { owner.down(press.point, double: false) }
    owner.focusDocument(at: press.point, editText: press.tool == .text)
  }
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
  let glow = NSPanel(
    contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
    backing: .buffered, defer: false)
  let toolbarPosition = ToolbarPosition()
  let paletteWindow = ToolPanel(
    contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered,
    defer: false)
  var recaptureID: UUID?
  let switches = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
    backing: .buffered, defer: false)
  let dimensions = NSPanel(
    contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered,
    defer: false)
  private(set) var loupe: NSPanel?
  private func colorPreviewPanel() -> NSPanel {
    if let loupe { return loupe }
    let panel = NSPanel(
      contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
      backing: .buffered, defer: false)
    configurePanel(panel)
    panel.ignoresMouseEvents = true
    loupe = panel
    return panel
  }
  let source: URL?, name: String
  private let initialScale: CGFloat
  let isDocument: Bool
  var zoomPercent: Int { Int(((isDocument ? scale : zoom) * 100).rounded()) }
  private var overviewFocus: CGPoint?
  private var documentWidth: CGFloat {
    Self.readingWidth(canvasExtent.width, on: screenRect)
  }
  private static func readingWidth(_ width: CGFloat, on screen: CGRect) -> CGFloat {
    min(width, screen.width * 0.85)
  }

  private var pendingTextPoint: CGPoint?
  private(set) var zoomAnimation: Timer?
  private var finalZoom: (value: CGFloat, focus: CGPoint)?

  func showOverview() {
    finishZoom()
    finishText(true)
    guard isDocument, zoom > 1, before == nil, !outline.cropping else { return }
    let focus = imagePoint(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
    overviewFocus = focus
    animateZoom(to: 1, focus: focus)
  }

  func focusDocument(at point: CGPoint, editText: Bool = false) {
    guard isDocument, zoom == 1, before == nil, typing == nil, !outline.cropping,
      zoomAnimation == nil else { return }
    overviewFocus = nil
    if editText { pendingTextPoint = point }
    animateZoom(to: documentWidth / canvasExtent.width / fitScale, focus: point)
  }

  private func animateZoom(to target: CGFloat, focus: CGPoint) {
    let initial = zoom
    let initialY = focus.y * scale + pan.y
    let started = ProcessInfo.processInfo.systemUptime
    finalZoom = (target, focus)
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, window.isVisible else {
      finishZoom()
      return
    }
    let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
      guard let self else { timer.invalidate(); return }
      let t = (ProcessInfo.processInfo.systemUptime - started) / 0.22
      if t >= 1 { finishZoom(); return }
      let progress = CGFloat(1 - pow(1 - t, 3))
      let y = initialY + (canvas.bounds.midY - initialY) * progress
      applyZoom(initial + (target - initial) * progress, focus: focus,
        anchor: CGPoint(x: canvas.bounds.midX, y: y))
    }
    zoomAnimation = timer
    RunLoop.main.add(timer, forMode: .common)
    layout()
  }

  func finishZoom() {
    guard let target = finalZoom else { return }
    zoomAnimation?.invalidate()
    zoomAnimation = nil
    finalZoom = nil
    applyZoom(target.value, focus: target.focus,
      anchor: CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
    if let point = pendingTextPoint {
      pendingTextPoint = nil
      down(point, double: false)
    }
    layout()
  }

  func fitWidth() {
    setZoom(documentWidth / canvasExtent.width / fitScale)
  }

  // Keep the window as tall as the overview. Only its width grows with zoom.
  private func resizeDocument() {
    let width = min(documentWidth, canvasExtent.width * scale)
    let delta = width - canvas.frame.width
    guard abs(delta) > 0.001 else { return }
    var frame = window.frame
    frame.size.width += delta
    let visible = screenRect
    frame.origin.x = max(visible.minX, min(frame.minX - delta / 2, visible.maxX - frame.width))
    window.setFrame(frame, display: false)
    canvas.setFrameSize(CGSize(width: width, height: canvas.frame.height))
    outline.frame = window.contentView!.bounds
  }
  private var displayedExtent: CGRect
  private(set) var fitScale: CGFloat
  private(set) var zoom: CGFloat = 1
  private(set) var pan: CGPoint = .zero
  var scale: CGFloat { fitScale * zoom }
  func imagePoint(_ p: CGPoint) -> CGPoint {
    CGPoint(x: (p.x - pan.x) / scale, y: (p.y - pan.y) / scale)
  }
  func moveView(_ point: CGPoint) {
    guard before == nil, !outline.cropping, typing == nil else { return }
    let b = canvas.bounds
    let image = cropRect.applying(CGAffineTransform(scaleX: scale, y: scale))
    let extent = canvasExtent.applying(CGAffineTransform(scaleX: scale, y: scale))
    pan = CGPoint(
      x: min(-extent.minX, b.width - image.minX - 1, max(point.x, b.width - extent.maxX, 1 - image.maxX)),
      y: min(-extent.minY, b.height - image.minY - 1, max(point.y, b.height - extent.maxY, 1 - image.maxY)))
    canvas.needsDisplay = true
    outline.needsDisplay = true
    window.invalidateCursorRects(for: outline)
    loupe?.orderOut(nil)
  }
  func setZoom(_ value: CGFloat, at point: CGPoint? = nil) {
    finishZoom()
    guard before == nil, !outline.cropping, typing == nil else { return }
    let p = point ?? CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
    var focus = imagePoint(p)
    if isDocument {
      if value <= 1 && zoom > 1 {
        overviewFocus = imagePoint(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
      } else if value > 1 {
        if zoom == 1, point == nil, let overviewFocus { focus = overviewFocus }
        overviewFocus = nil
      }
    }
    applyZoom(value, focus: focus, anchor: p)
  }

  private func applyZoom(_ value: CGFloat, focus: CGPoint, anchor p: CGPoint) {
    let oldWidth = canvas.bounds.width
    zoom = min(isDocument ? max(16, 4 / fitScale) : 16, max(1, value))
    if isDocument { resizeDocument() }
    let x = p.x + (canvas.bounds.width - oldWidth) / 2
    moveView(CGPoint(x: x - focus.x * scale, y: p.y - focus.y * scale))
    if zoomAnimation == nil {
      updateDimensions()
      refresh()
    } else {
      layout()
    }
  }
  var history = History()
  var sheet: Sheet {
    get { history.sheet }
    set { history.sheet = newValue }
  }
  var saved = Sheet()
  var captureArea: RepeatArea?
  private var lastAppliedArea: RepeatArea?
  var pen: Tool = .pen, mask: Tool = .blur
  @Published private(set) var linkedNumbers = false
  var numbering: Bool { linkedNumbers && tool.supportsNumbering }
  func toggleNumbering() {
    guard tool.supportsNumbering, before == nil else { return }
    finishText(true)
    linkedNumbers.toggle()
    window.makeFirstResponder(canvas)
    refreshToolbar()
  }

  private func badge(at point: CGPoint) -> Mark {
    var style = styles[Tool.number.rawValue] ?? Style()
    style.color = ink
    var badge = Mark(tool: .number, style: style, a: point, b: point, number: sheet.next)
    let box = badge.box
    let area = cropRect
    badge.a.x = max(area.minX + box.width / 2, min(point.x, area.maxX - box.width / 2))
    badge.a.y = max(area.minY + box.height / 2, min(point.y, area.maxY - box.height / 2))
    badge.b = badge.a
    return badge
  }
  let outline = ScreenshotOutline()
  var cropRect: CGRect { sheet.crop ?? renderer.bounds }
  var tool: Tool = .arrow, last: Tool = .arrow, line: Tool = .arrow, shape: Tool = .round
  var selected = [Int]()
  var selection: Int? {
    get { selected.last }
    set { selected = newValue.map { [$0] } ?? [] }
  }
  var editingIndex: Int?
  var start: CGPoint = .zero, before: Sheet?, handleIndex: Int?
  var typing: InlineText?
  var sampled: RGB?, format = "HEX", pixels: CGImage?
  var desktopPicker: DesktopPicker?
  private var sampleRect = CGRect.zero
  var styles: [String: Style] = [:], ink = palette[0]
  var privacyTask: Task<Void, Never>?
  private(set) var ocr: TextService?
  func invalidateText() {
    ocr?.invalidate()
    ocr = nil
  }
  var refreshQueued = false
  var hosting: NSHostingView<Bar>?
  var screenRect: CGRect { window.screen?.visibleFrame ?? NSScreen.main!.visibleFrame }
  var settings: Preferences { Preferences.shared }
  var dirty: Bool { sheet.marks != saved.marks || sheet.crop != saved.crop || sheet.marginFill != saved.marginFill }
  var kind: Tool {
    if textDraft != nil { return .text }
    if let i = selection, sheet.marks.indices.contains(i) { return sheet.marks[i].tool }
    return tool
  }
  var redactionStyle: Style { styles[Tool.redact.rawValue] ?? Style(color: "#333333") }
  var style: Style {
    if let textDraft { return textDraft.style }
    if let i = selection, sheet.marks.indices.contains(i) { return sheet.marks[i].style }
    if tool == .redact { return redactionStyle }
    if tool == .highlight {
      return styles[tool.rawValue] ?? Style(color: "#FFE44D", width: 22)
    }
    var st = styles[tool.rawValue] ?? Style()
    st.color = ink
    return st
  }
  private func configurePanel(_ p: NSPanel) {
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = true
    p.hidesOnDeactivate = false
    p.isReleasedWhenClosed = false
    p.level = .floating
    p.appearance = NSAppearance(named: .darkAqua)
  }

  init(_ cg: CGImage, source: URL? = nil, anchor: CGRect? = nil, name: String? = nil) {
    renderer = Renderer(cg)
    self.source = source
    self.name = name ?? makeName()
    let screen =
      (anchor.flatMap { r in
        NSScreen.screens.first { $0.frame.contains(CGPoint(x: r.midX, y: r.midY)) }
      } ?? activeScreen())
    let visible = screen.visibleFrame
    let compact = Bar.compact(
      width: visible.width, pinned: Flows.shared.items.filter { $0.pinned }.count)
    let size = renderer.bounds.size
    let (frame, scale) = AnnotationLayout(screen: visible, compact: compact)
      .preview(pixels: size, anchor: anchor)
    isDocument = anchor == nil && size.height >= 2 * size.width
      && scale < Self.readingWidth(size.width, on: visible) / size.width
    initialScale = scale
    displayedExtent = renderer.bounds
    fitScale = scale
    let margin = ScreenshotOutline.margin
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
    window.hasShadow = false
    window.isOpaque = false
    window.backgroundColor = .clear
    let container = NSView(frame: CGRect(origin: .zero, size: window.frame.size))
    window.contentView = container
    canvas.frame = CGRect(
      x: margin, y: margin, width: size.width * scale, height: size.height * scale)
    canvas.owner = self
    // Composite the rounded image and glint without per-redraw bitmap masks.
    container.wantsLayer = true
    canvas.wantsLayer = true
    canvas.layer?.masksToBounds = true
    canvas.layer?.cornerRadius = 8
    canvas.layer?.borderWidth = 0.6
    canvas.layer?.borderColor = NSColor.white.withAlphaComponent(0.06).cgColor
    container.addSubview(canvas)
    outline.wantsLayer = true
    outline.frame = container.bounds
    outline.owner = self
    container.addSubview(outline)
    for p in [paletteWindow, dimensions, switches, glow] { configurePanel(p) }
    glow.hasShadow = false
    glow.ignoresMouseEvents = true
    glow.contentView = AnnotationGlow(image: cg)
    paletteWindow.hasShadow = false
    paletteWindow.acceptsMouseMovedEvents = true
    dimensions.contentView = ExportBadge(owner: self)
    updateDimensions()
    switches.becomesKeyOnlyIfNeeded = true
    paletteWindow.becomesKeyOnlyIfNeeded = true
    hosting = NSHostingView(rootView: Bar(editor: self))
    paletteWindow.contentView = hosting
    choose(settings.initial)
  }
  // Preserve the on-screen position of the original's upper left pixel where possible.
  func fitCanvasExtent() {
    let extent = canvasExtent
    guard extent != displayedExtent else { return }
    let old = window.frame
    let margin = ScreenshotOutline.margin
    let visible = screenRect
    let compact = Bar.compact(width: visible.width, pinned: Flows.shared.items.filter { $0.pinned }.count)
    let layout = AnnotationLayout(screen: visible, compact: compact)
    let maxHeight = visible.height - layout.belowSpace - AnnotationLayout.tagSpace - 2 * margin - 2
    let next = min(initialScale, (visible.width - 2 * margin) / extent.width, max(1, maxHeight) / extent.height)
    let reading = isDocument && zoom > 1
    let previousScale = scale
    let previousExtent = displayedExtent
    displayedExtent = extent
    fitScale = next
    zoom = reading ? max(1, previousScale / next) : 1
    let size = CGSize(
      width: reading ? min(documentWidth, extent.width * scale) : extent.width * next,
      height: extent.height * next)
    var offset = CGPoint(x: -extent.minX * scale, y: -extent.minY * scale)
    if reading {
      // Keep the visible edge attached to the handle during a margin drag.
      func adjusted(_ value: CGFloat, _ start: CGFloat, _ end: CGFloat,
        _ oldStart: CGFloat, _ oldEnd: CGFloat, _ length: CGFloat, _ oldLength: CGFloat) -> CGFloat {
        if abs(value + oldStart * previousScale) < 1 { return -start * scale }
        if abs(value + oldEnd * previousScale - oldLength) < 1 { return length - end * scale }
        return min(-start * scale, max(value, length - end * scale))
      }
      offset.x = adjusted(pan.x, extent.minX, extent.maxX, previousExtent.minX,
        previousExtent.maxX, size.width, canvas.bounds.width)
      offset.y = adjusted(pan.y, extent.minY, extent.maxY, previousExtent.minY,
        previousExtent.maxY, size.height, canvas.bounds.height)
    }
    let frame = CGRect(x: old.minX + pan.x - offset.x,
      y: old.maxY - pan.y + offset.y - size.height - 2 * margin,
      width: size.width + 2 * margin, height: size.height + 2 * margin)
    pan = offset
    window.setFrame(layout.position(frame).frame, display: false)
    canvas.frame = CGRect(origin: CGPoint(x: margin, y: margin), size: size)
    outline.frame = window.contentView!.bounds
    canvas.needsDisplay = true
    outline.needsDisplay = true
    self.layout()
  }

  func setCrop(_ rect: CGRect) {
    let next = rect.integral
    guard !next.isEmpty, next.intersects(renderer.bounds) else { return }
    selection = nil
    finishText(true)
    mutate { sheet in
      sheet.crop = next == renderer.bounds ? nil : next
      if renderer.bounds.contains(next) { sheet.marginFill = nil }
      for i in sheet.marks.indices
      where sheet.marks[i].tool == .text && next.intersects(sheet.marks[i].box) {
        sheet.marks[i].fitText(in: next)
      }
    }
    cropChanged()
  }
  func cropChanged() {
    fitCanvasExtent()
    moveView(pan)
    outline.needsDisplay = true
    window.invalidateCursorRects(for: outline)
    updateDimensions()
    if let captureArea, RepeatArea.last == (lastAppliedArea ?? captureArea) {
      let realPixels = cropRect.intersection(renderer.bounds)
      guard !realPixels.isEmpty else { return }
      let updated = captureArea.cropped(realPixels, pixels: renderer.bounds.size)
      if updated != RepeatArea.last {
        lastAppliedArea = updated
        RepeatArea.last = updated
      }
    }
  }
  func updateDimensions() {
    let caption = String(Int(cropRect.width)) + " × " + String(Int(cropRect.height)) + " px"
    if let badge = dimensions.contentView as? ExportBadge {
      badge.stringValue = "⠿  " + caption + (zoom > 1 && !isDocument ? "   \(zoomPercent)%" : "")
      badge.invalidateIntrinsicContentSize()
    }
  }
  func show() {
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(canvas)
    layout()
    window.addChildWindow(glow, ordered: .below)
    window.addChildWindow(paletteWindow, ordered: .above)
    window.addChildWindow(dimensions, ordered: .above)
    refresh()
  }
  private var positioning = false
  func layout() {
    guard !positioning, let host = hosting else { return }
    positioning = true
    defer { positioning = false }
    let visible = screenRect
    let compact = Bar.compact(
      width: visible.width, pinned: Flows.shared.items.filter { $0.pinned }.count)
    let placement = AnnotationLayout(screen: visible, compact: compact)
      .position(window.frame, preferBelow: captureArea != nil)
    if placement.frame.origin != window.frame.origin {
      window.setFrameOrigin(placement.frame.origin)
    }
    let frame = window.frame
    Notice.shared.follow(self)
    let image = window.convertToScreen(canvas.frame)
    let halo = image.insetBy(dx: -AnnotationGlow.reach, dy: -AnnotationGlow.reach)
    if glow.frame != halo { glow.setFrame(halo, display: true) }
    let size = host.fittingSize
    func left(_ width: CGFloat) -> CGFloat {
      max(visible.minX, min(frame.midX - width / 2, visible.maxX - width))
    }
    if let tag = dimensions.contentView?.fittingSize {
      let y = placement.below ? frame.maxY + 5 : frame.minY - tag.height - 5
      let x = max(visible.minX, min(image.minX, visible.maxX - tag.width - (captureArea == nil ? 0 : 65)))
      let badge = CGRect(origin: CGPoint(x: x, y: y), size: tag)
      dimensions.setFrame(badge, display: true)
      if isDocument {
        layoutDocumentZoom(image: image, badge: badge, visible: visible)
      } else {
        layoutRecapture(image: image, badge: badge, visible: visible)
      }
    }
    let y =
      placement.below
      ? image.minY - AnnotationLayout.gap + AnnotationLayout.topPadding - size.height
      : image.maxY + AnnotationLayout.gap - (kind == .picker && sampled == nil ? 10 : 2)
    let automatic = CGRect(origin: CGPoint(x: left(size.width), y: y), size: size)
    paletteWindow.setFrame(toolbarPosition.frame(default: automatic), display: true)
  }
  func refresh() {
    canvas.needsDisplay = true
    refreshToolbar()
  }
  func refreshToolbar() {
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
    invalidateText()
    refresh()
  }
  func mutate(_ f: (inout Sheet) -> Void) {
    let old = sheet
    f(&history.sheet)
    history.commit(old)
    changed()
  }
  func apply(_ edit: (inout Style) -> Void) {
    if var draft = textDraft {
      edit(&draft.style)
      textDraft = draft
      layoutText()
      refresh()
    } else if selection != nil {
      let indices = selected
      let bounds = cropRect
      mutate { sheet in
        for i in indices {
          edit(&sheet.marks[i].style)
          if sheet.marks[i].tool == .text { sheet.marks[i].fitText(in: bounds) }
        }
      }
    } else {
      var st = style
      edit(&st)
      if tool != .highlight && tool != .redact { ink = st.color }
      styles[tool.rawValue] = st
      if settings.remember {
        defaults.set(ink, forKey: "ink")
        defaults.set(try? JSONEncoder().encode(styles), forKey: "styles")
      }
      refreshToolbar()
    }
  }
  func customColor() {
    let p = NSColorPanel.shared
    p.setTarget(nil)
    p.showsAlpha = false
    p.color = RGB(style.color).color
    p.setTarget(self)
    p.setAction(#selector(customChanged(_:)))
    p.isContinuous = false
    p.orderFront(nil)
  }
  @objc func customChanged(_ panel: NSColorPanel) { apply { $0.color = RGB(panel.color).hex } }
  func choose(_ next: Tool) {
    finishZoom()
    desktopPicker?.stop()
    finishText(true)
    endDrag()
    if selection != nil { canvas.needsDisplay = true }
    if tool != .picker { last = tool }
    selection = nil
    tool = next
    if next == .number && linkedNumbers { linkedNumbers = false }
    sampled = nil
    loupe?.orderOut(nil)
    pixels = nil
    if next.isPen { pen = next }
    if next.isMask { mask = next }
    if Tool.lines.contains(next) { line = next }
    if Tool.shapes.contains(next) { shape = next }
    window.makeFirstResponder(canvas)
    refreshToolbar()
  }
  private func pickScreenColor() {
    guard desktopPicker == nil else { return }
    let previous = tool
    if tool != .picker { choose(.picker) }
    loupe?.orderOut(nil)
    desktopPicker = DesktopPicker(self, previous: previous)
    desktopPicker?.start()
  }
  func sample(_ p: CGPoint, lock: Bool) {
    let x = min(max(Int(canvasExtent.minX), Int(floor(p.x))), Int(canvasExtent.maxX) - 1)
    let y = min(max(Int(canvasExtent.minY), Int(floor(p.y))), Int(canvasExtent.maxY) - 1)
    if pixels == nil || !sampleRect.contains(CGPoint(x: x, y: y)) {
      if sheet.marks.isEmpty && !expanded {
        sampleRect = renderer.bounds
        pixels = renderer.image
      } else {
        sampleRect = CGRect(x: x - 64, y: y - 64, width: 128, height: 128).intersection(
          canvasExtent)
        pixels = renderer.composite(sheet.marks, in: sampleRect, fill: canvasFill, canvas: canvasExtent)
      }
    }
    guard let bitmap = pixels,
      let rgb = sampleRGB(bitmap, x: x - Int(sampleRect.minX), y: y - Int(sampleRect.minY))
    else {
      loupe?.orderOut(nil)
      if lock { notice("该像素透明", .warning, on: self) }
      return
    }
    if lock {
      sampled = rgb
      loupe?.orderOut(nil)
      refreshToolbar()
      return
    }
    preview(rgb)
  }
  func preview(_ rgb: RGB) {
    let loupe = colorPreviewPanel()
    loupe.level = desktopPicker == nil ? .floating : .screenSaver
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
    let screenRect = NSScreen.screens.first { $0.frame.contains(location) }?.frame ?? self.screenRect
    loupe.setFrame(
      CGRect(
        x: min(screenRect.maxX - size.width, location.x + 15),
        y: min(screenRect.maxY - size.height, location.y + 15), width: size.width,
        height: size.height), display: true)
    if !loupe.isVisible { loupe.orderFrontRegardless() }
  }
  private var copySource: [Int]?
  private var copyBase: Sheet?
  func down(_ p: CGPoint, double: Bool, additive: Bool = false, copying: Bool = false) {
    if before != nil { endDrag() }
    if typing != nil {
      finishText(true)
      return
    }
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(canvas)
    // Only selection and inline text editing inspect existing marks.
    let hit =
      tool == .select || tool == .text
      ? sheet.topMark(at: p, tolerance: 6 / scale) : nil
    start = p
    if tool == .picker {
      sample(p, lock: true)
      return
    }
    if let i = hit, sheet.marks[i].tool == .text, tool == .text || (tool == .select && double && !copying) {
      start = sheet.marks[i].a
      beginText(i)
      return
    }
    if tool == .select {
      handleIndex = nil
      if copying, let hit {
        if !selected.contains(hit) { selection = hit }
        copySource = selected
        before = sheet
      } else if additive, let hit {
        if selected.contains(hit) { selected.removeAll { $0 == hit } } else { selected.append(hit) }
      } else {
        if selected.count == 1, let i = selection {
          handleIndex = sheet.marks[i].handles.firstIndex { $0.distance(p) < 9 / scale }
        }
        if handleIndex == nil && !selected.contains(hit ?? -1) { selection = hit }
        if selection != nil { before = sheet }
      }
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
        notice("已有编号 \(mark.number)", on: self)
      }
      mutate { $0.addNumber(mark) }
      return
    }
    if tool.isPen { mark.points = [p] }
    before = sheet
    sheet.marks.append(mark)
    changed()
  }
  func drag(_ p: CGPoint, shift: Bool) {
    var dirty: CGRect?
    guard let original = before else { return }
    if let copySource {
      if copyBase == nil {
        guard p.distance(start) * scale >= 3 else { return }
        selected = history.sheet.duplicate(copySource)
        copyBase = sheet
        refreshToolbar()
      }
      if let copyBase {
        history.sheet.moveGroup(selected, from: copyBase, by: p.offset(-start.x, -start.y), within: canvasExtent)
      }
    } else if selected.count > 1 {
      history.sheet.moveGroup(
        selected, from: original, by: p.offset(-start.x, -start.y), within: canvasExtent)
    } else if let i = selection {
      var m = original.marks[i]
      if let h = handleIndex {
        if m.tool == .text {
          m.resizeText(left: h == 0, to: p.x, in: cropRect)
        } else {
          m.reshape(h, p)
        }
      } else {
        m.move(p.x - start.x, p.y - start.y, in: canvasExtent)
        if m.tool == .text { m.fitText(in: cropRect) }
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
      if tool == .highlight && shift {
        let delta = q.offset(-start.x, -start.y)
        if abs(delta.x) >= abs(delta.y) { q.y = start.y } else { q.x = start.x }
        history.sheet.marks[i].points = [start, q]
      } else if tool.isPen {
        // Only the newest segment and its round join change for a pen stroke.
        // Shift-highlighting can replace the entire stroke, so repaint it in full.
        if tool == .pen {
          let last = history.sheet.marks[i].b
          let pad = history.sheet.marks[i].style.width * scale + 2
          dirty =
            CGRect(
              x: min(last.x, q.x) * scale + pan.x, y: min(last.y, q.y) * scale + pan.y,
              width: abs(q.x - last.x) * scale, height: abs(q.y - last.y) * scale
            )
            .insetBy(dx: -pad, dy: -pad).integral
        }
        history.sheet.marks[i].points.append(q)
      }
      history.sheet.marks[i].b = q
    }
    // Dragging changes geometry without changing the toolbar layout.
    invalidateText()
    if let dirty { canvas.setNeedsDisplay(dirty) } else { canvas.needsDisplay = true }
  }
  func endDrag() {
    guard let old = before else { return }
    before = nil
    if let copySource {
      self.copySource = nil
      copyBase = nil
      if zip(copySource, selected).allSatisfy({ old.marks[$0.0].a == sheet.marks[$0.1].a }) {
        sheet = old
        selected = copySource
      }
      history.commit(old)
      changed()
      return
    }
    handleIndex = nil
    if let m = selection.map({ sheet.marks[$0] }) ?? sheet.marks.last,
      (m.tool.isLine && m.a.distance(m.b) < 1)
        || (m.tool.isShape && min(m.box.width, m.box.height) < 1)
    {
      sheet = old
    } else if numbering, selection == nil, sheet.marks.count == old.marks.count + 1 {
      let number = badge(at: start)
      history.sheet.addNumber(number)
    }
    history.commit(old)
    refresh()
  }
  private var textDraft: Mark?
  private var manualWidth = false
  func beginText(_ i: Int?) {
    selection = nil
    editingIndex = i
    let existing = i.map { sheet.marks[$0] }
    var draft = existing ?? Mark(tool: .text, style: style, a: start, b: start)
    manualWidth = existing != nil
    if !manualWidth {
      // Keep the badge on the click and reserve the start of the line for it.
      var right = cropRect.maxX
      if numbering {
        let box = badge(at: start).box
        let gap = 5 / scale
        if right - box.maxX >= 80 / scale || box.minX - cropRect.minX < 80 / scale {
          draft.a.x = min(right - 1, box.maxX + gap)
        } else {
          right = box.minX - gap
          draft.a.x = max(cropRect.minX, right - 380 / scale)
        }
        draft.a.y = max(cropRect.minY, box.midY - draft.style.size * 0.6)
      }
      draft.textWidth = min(380 / scale, max(80 / scale, right - draft.a.x))
    }
    textDraft = draft
    let editor = InlineText(frame: canvas.bounds)
    editor.isRichText = false
    editor.allowsUndo = true
    editor.string = draft.text
    editor.textContainer?.lineFragmentPadding = 0
    editor.textContainer?.widthTracksTextView = true
    editor.isHorizontallyResizable = false
    editor.isVerticallyResizable = false
    editor.finish = { [weak self] save in self?.finishText(save) }
    editor.relayout = { [weak self] in self?.layoutText() }
    editor.resize = { [weak self, weak editor] width in
      guard let self, let editor else { return }
      let left = self.imagePoint(editor.frame.origin).x
      self.textDraft?.a.x = left
      self.manualWidth = true
      self.textDraft?.textWidth = max(
        24 / self.scale, min(width / self.scale, self.cropRect.maxX - left))
      self.layoutText()
    }
    typing = editor
    canvas.addSubview(editor)
    layoutText()
    window.makeFirstResponder(editor)
    refresh()
  }
  private func layoutText() {
    guard let editor = typing, var m = textDraft else { return }
    m.text = editor.string + (editor.string.isEmpty || editor.string.hasSuffix("\n") ? " " : "")
    let visible = CGRect(
      x: -pan.x / scale, y: -pan.y / scale, width: canvas.bounds.width / scale,
      height: canvas.bounds.height / scale
    ).intersection(cropRect)
    guard !visible.isEmpty else { return }
    m.fitText(in: visible)
    let font = NSFont.systemFont(
      ofSize: m.fontSize * scale, weight: m.style.bold ? .bold : .regular)
    if editor.font != font { editor.font = font }
    editor.textColor = RGB(m.style.color).color
    editor.backgroundColor = RGB(m.style.color).contrast.withAlphaComponent(0.85)
    var frame = m.box.applying(CGAffineTransform(scaleX: scale, y: scale)).offsetBy(
      dx: pan.x, dy: pan.y)
    let bottom = visible.maxY * scale + pan.y
    frame.size.height = min(visible.height * scale, max(26, ceil(frame.height) + 3))
    frame.origin.y = min(frame.minY, bottom - frame.height)
    editor.frame = frame
    window.invalidateCursorRects(for: editor)
    editor.needsDisplay = true
  }
  func finishText(_ save: Bool) {
    guard let field = typing, var m = textDraft else { return }
    m.text = field.string
    let i = editingIndex
    typing = nil
    editingIndex = nil
    textDraft = nil
    field.removeFromSuperview()
    window.makeFirstResponder(canvas)
    if save, !m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      if !manualWidth, let width = m.textWidth {
        m.textWidth = min(width, m.measureText(width: width).width + 1)
      }
      m.fitText(in: cropRect)
      let number = i == nil && numbering ? badge(at: start) : nil
      mutate {
        if let i { $0.marks[i] = m } else { $0.marks.append(m) }
        if let number { $0.addNumber(number) }
      }
    } else {
      refresh()
    }
  }
  func remove() {
    guard !selected.isEmpty else { return }
    let indices = selected.sorted(by: >)
    selection = nil
    mutate { sheet in for i in indices { sheet.marks.remove(at: i) } }
  }
  func action(_ n: String) {
    finishZoom()
    if n != Tool.picker.rawValue { desktopPicker?.stop() }
    outline.finishCrop(cancel: false)
    finishText(true)
    endDrag()
    switch n {
    case "撤销", "重做":
      selection = nil
      history.step(n == "重做")
      cropChanged()
      changed()
    case "清除所有标记":
      selection = nil
      mutate { $0 = Sheet(crop: $0.crop, marginFill: $0.marginFill) }
      notice("已清除所有标记 · ⌘Z 撤销", on: self)
    case "关闭": if confirm() { close() }
    case "拷贝并关闭": copy(true)
    case "拷贝图片": copy(false)
    case "保存": save()
    case "固定":
      if let image = output() {
        let draft = try? Draft(self)
        if draft == nil { notice("原图暂存失败，贴图只能继续添加标注", .warning, on: self) }
        controller.pins.append(Pin(image, name, draft: draft))
        RecentEdit.shared.remember(self, existing: draft)
        close()
      }
    case "识别文字", "翻译":
      if ocr == nil { ocr = TextService() }
      ocr?.begin(self, translate: n == "翻译")
    case "快捷指令": controller.workflowMenu(self)
    case Tool.picker.rawValue: pickScreenColor()
    default: if let t = Tool(rawValue: n) { choose(t) }
    }
  }
  func handle(_ e: NSEvent) -> Bool {
    if zoomAnimation != nil {
      finishZoom()
      if let typing {
        // The key arrived while the canvas was still first responder.
        typing.keyDown(with: e)
        return true
      }
    }
    if e.keyCode == 53, let desktopPicker {
      desktopPicker.cancel()
      return true
    }
    if outline.cropping {
      if e.keyCode == 53 { outline.finishCrop(cancel: true) }
      return true
    }
    if isDocument, before == nil, typing == nil,
      e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
      let page = canvas.bounds.height * 0.9
      let destination: CGFloat?
      switch e.keyCode {
      case 116: destination = pan.y + page
      case 121: destination = pan.y - page
      case 115: destination = -canvasExtent.minY * scale
      case 119: destination = canvas.bounds.height - canvasExtent.maxY * scale
      default: destination = nil
      }
      if let destination {
        moveView(CGPoint(x: pan.x, y: destination))
        return true
      }
    }
    if e.isARepeat && ![123, 124, 125, 126].contains(Int(e.keyCode)) { return true }
    if before != nil && e.keyCode != 53 { return true }
    if e.modifierFlags.contains(.command) {
      let flags = e.modifierFlags.intersection([.command, .shift, .option, .control])
      if let key = [2: "d", 33: "[", 30: "]"][Int(e.keyCode)],
        let action = MarkAction.allCases.first(where: { $0.key == key && $0.flags == flags }),
        selection != nil {
        performMarkAction(action)
        return true
      }
      switch e.keyCode {
      case 24, 69:
        setZoom(zoom * 1.25)
        return true
      case 27, 78:
        setZoom(zoom / 1.25)
        return true
      case 18 where isDocument:
        setZoom(1 / fitScale)
        return true
      case 29, 82:
        if isDocument { showOverview() } else { setZoom(1) }
        return true
      case 0:
        choose(.select)
        selected = Array(sheet.marks.indices)
        refresh()
        return true
      default: break
      }
    }
    switch e.keyCode {
    case 49: canvas.hand = true
    case 53:
      if privacyTask != nil {
        scanPrivacy()
        return true
      }
      if let old = before {
        before = nil
        if let copySource { selected = copySource }
        copySource = nil
        copyBase = nil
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
      let delta: [CGPoint] = [
        CGPoint(x: -1, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 0, y: -1),
      ]
      let d = delta[Int(e.keyCode) - 123]
      guard selection != nil else {
        guard sheet.crop != nil else { return false }
        let step: CGFloat = e.modifierFlags.contains(.shift) ? 10 : 1
        setCrop(
          ScreenshotOutline.adjusted(
            cropRect, handle: 8, dx: d.x * step, dy: d.y * step, within: canvasExtent))
        return true
      }
      let old = sheet
      let extent = canvasExtent
      mutate { $0.moveGroup(selected, from: old, by: d, within: extent) }
    default:
      let k = chord(e)
      if (k == "F" || k == "S"), captureArea != nil, !settings.keys.values.contains(k),
        desktopPicker == nil, typing == nil {
        recapture(scroll: k == "S")
        return true
      }
      let fixed = ["⌘Z": "撤销", "⇧⌘Z": "重做", "⌘C": "拷贝图片", "⌘S": "保存", "⌘W": "关闭"]
      guard
        let n = fixed[k] ?? editorCommands.first(where: { !k.isEmpty && settings.keys[$0] == k })
      else { return false }
      action(n)
    }
    return true
  }
  func output() -> CGImage? {
    guard privacyTask == nil else {
      notice("正在识别隐私，请等待识别完成或取消识别", on: self)
      return nil
    }
    outline.finishCrop(cancel: false)
    finishText(true)
    let result: CGImage?
    if let rect = sheet.crop {
      result = renderer.composite(sheet.marks, in: rect, fill: canvasFill)
    } else {
      result = renderer.output(sheet.marks)
    }
    guard let cg = result else {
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
    saved = sheet
    RecentEdit.shared.remember(self)
    if done { close() } else { notice("已拷贝图片", .success, on: self) }
  }
  func save() {
    guard let cg = output() else { return }
    let current = sheet
    if savePNG(cg, name, source) {
      completedExport(current, dragged: false)
    }
  }
  func completedExport(_ exported: Sheet, dragged: Bool) {
    guard controller.editor === self, recaptureID == nil else { return }
    notice(dragged ? "已拖出图片" : "已保存图片", .success, on: self)
    guard sheet == exported, typing == nil, before == nil, !outline.cropping else { return }
    saved = exported
    RecentEdit.shared.remember(self)
    if dragged ? settings.closeAfterDrag : settings.closeAfterSave {
      close(restoreFocus: !dragged)
    }
  }
  func confirm() -> Bool {
    finishText(true)
    if !dirty { return true }
    switch pointoAlert("关闭这张标注？", "未输出的修改将丢失。", ["拷贝并关闭", "继续编辑", "放弃"]) {
    case 0:
      guard let image = output() else { return false }
      guard deliver(image, name) else { return false }
      RecentEdit.shared.remember(self)
      return true
    case 2: return true
    default: return false
    }
  }
  func windowDidResignKey(_ notification: Notification) { desktopPicker?.cancel() }
  func windowDidMove(_ notification: Notification) { layout() }
  func windowDidChangeScreen(_ notification: Notification) { layout() }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if confirm() { close() }
    return false
  }
  func releaseRenderCaches() {
    pixels = nil
    renderer.releaseCaches()
  }
  func close(restoreFocus: Bool = true) {
    zoomAnimation?.invalidate()
    zoomAnimation = nil
    finalZoom = nil
    pendingTextPoint = nil
    desktopPicker?.stop()
    if NSColorPanel.sharedColorPanelExists {
      NSColorPanel.shared.setTarget(nil)
      NSColorPanel.shared.orderOut(nil)
    }
    privacyTask?.cancel()
    privacyTask = nil
    invalidateText()
    loupe?.orderOut(nil)
    loupe?.contentView = nil
    loupe = nil
    releaseRenderCaches()
    paletteWindow.orderOut(nil)
    window.removeChildWindow(glow)
    glow.orderOut(nil)
    window.removeChildWindow(paletteWindow)
    if switches.parent != nil { window.removeChildWindow(switches) }
    switches.orderOut(nil)
    switches.contentView = nil
    window.removeChildWindow(dimensions)
    dimensions.orderOut(nil)
    paletteWindow.contentView = nil
    hosting = nil
    window.orderOut(nil)
    window.delegate = nil
    glow.contentView = nil
    dimensions.contentView = nil
    window.contentView = nil
    controller.editor = nil
    if restoreFocus { controller.restore() }
  }
}
