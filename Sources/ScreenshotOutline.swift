import AppKit

// Keep the screenshot chrome in screen points and out of the image renderer.
final class ScreenshotOutline: NSView {
  static let margin: CGFloat = 6
  static var color: NSColor { Preferences.shared.theme.color }
  weak var owner: Editor?
  override var isFlipped: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  private var drag: (point: CGPoint, rect: CGRect, handle: Int, scale: CGFloat, anchor: CGPoint)?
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
    let frame = owner.window.frame
    drag = (owner.window.convertPoint(toScreen: event.locationInWindow), owner.cropRect, i, owner.scale,
      CGPoint(x: frame.midX, y: frame.maxY))
    owner.refresh()
  }
  override func mouseDragged(with event: NSEvent) {
    guard let owner, let drag else { return }
    // Keep the drag in screen coordinates as the window grows around its anchor.
    let p = owner.window.convertPoint(toScreen: event.locationInWindow)
    let rect = owner.resizedCrop(
      drag.rect, handle: drag.handle, dx: ((p.x - drag.point.x) / drag.scale).rounded(),
      dy: ((drag.point.y - p.y) / drag.scale).rounded())
    if rect != owner.cropRect {
      owner.history.sheet.crop = rect == owner.renderer.bounds ? nil : rect
      owner.fitCanvasExtent(anchor: drag.anchor)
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
      owner.fitCanvasExtent(anchor: drag.anchor)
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
    // AppKit coalesces live scroll and crop events into one layer update.
    window?.invalidateCursorRects(for: self)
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
