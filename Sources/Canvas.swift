import AppKit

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
    if event.clickCount == 2, string.isEmpty, let owner = (superview as? Canvas)?.owner,
      owner.isDocument, owner.zoom > 1 {
      owner.showOverview()
      return
    }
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
  // A double click delivers a real single click first. Restore its undo/redo
  // state only for a standalone dot or number, never for a completed stroke.
  private var singleClick: (tool: Tool, history: History)?
  func clearClick() { singleClick = nil }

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
      if owner.isDocument && e.modifierFlags.contains(.shift) && e.scrollingDeltaX == 0 {
        owner.moveView(owner.pan.offset(e.scrollingDeltaY * unit, 0))
      } else {
        owner.moveView(owner.pan.offset(e.scrollingDeltaX * unit, e.scrollingDeltaY * unit))
      }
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
    let previous = singleClick
    clearClick()
    if owner.isDocument, owner.zoom > 1, owner.tool != .select, owner.tool != .picker,
      e.clickCount == 2, owner.before == nil {
      if let previous, previous.tool == owner.tool, owner.history.undo.last == previous.history.sheet {
        owner.history = previous.history
        owner.changed()
      }
      owner.showOverview()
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
    if owner.isDocument, owner.zoom > 1, !wasTyping, owner.tool == .number || owner.tool.isPen {
      singleClick = (owner.tool, owner.history)
    }
    owner.down(p, double: e.clickCount > 1, additive: additive,
               copying: e.modifierFlags.contains(.option))
    if owner.tool == .select, !wasTyping, !additive, owner.selection == nil, owner.typing == nil {
      if owner.isDocument && owner.zoom > 1 {
        panStart = convert(e.locationInWindow, from: nil).offset(-owner.pan.x, -owner.pan.y)
      } else {
        windowGrip = e.locationInWindow
      }
    }
  }
  override func mouseDragged(with e: NSEvent) {
    if let windowGrip, let window {
      let p = window.convertPoint(toScreen: e.locationInWindow)
      window.setFrameOrigin(p.offset(-windowGrip.x, -windowGrip.y))
      owner?.layout()
      return
    }
    clearClick()
    if let panStart {
      owner?.moveView(convert(e.locationInWindow, from: nil).offset(-panStart.x, -panStart.y))
      return
    }
    if let press = overviewPress, let owner {
      guard press.tool != .number, press.tool != .text,
        point(e).distance(press.point) * owner.scale >= 3 else { return }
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
    owner.focusDocument(at: press.point)
  }
  override func keyDown(with e: NSEvent) { if owner?.handle(e) != true { super.keyDown(with: e) } }
}
