import AppKit

final class RecordingBorder: NSView {
  var paused = false { didSet { needsDisplay = true } }
  var live = false { didSet { needsDisplay = true } }

  override func draw(_ dirtyRect: NSRect) {
    Self.stroke(bounds.insetBy(dx: 7, dy: 7), live: live, paused: paused)
  }

  static func stroke(_ rect: CGRect, live: Bool, paused: Bool = false) {
    let color = paused ? NSColor.systemOrange : live ? NSColor.systemRed : Preferences.shared.theme.color
    color.withAlphaComponent(0.85).setStroke()
    let edge = NSBezierPath(rect: rect)
    edge.lineWidth = 1.5
    edge.stroke()
    color.setStroke()
    let length = min(22, min(rect.width, rect.height) / 3)
    let corners = NSBezierPath()
    corners.lineWidth = 4
    corners.lineJoinStyle = .round
    corners.lineCapStyle = .round
    for x in [rect.minX, rect.maxX] {
      for y in [rect.minY, rect.maxY] {
        corners.move(to: CGPoint(x: x, y: y + (y == rect.minY ? length : -length)))
        corners.line(to: CGPoint(x: x, y: y))
        corners.line(to: CGPoint(x: x + (x == rect.minX ? length : -length), y: y))
      }
    }
    corners.stroke()
    let ticks = NSBezierPath()
    ticks.lineWidth = 2
    ticks.lineCapStyle = .round
    color.withAlphaComponent(0.72).setStroke()
    if rect.width > 64 {
      for y in [rect.minY, rect.maxY] {
        ticks.move(to: CGPoint(x: rect.midX, y: y - 4))
        ticks.line(to: CGPoint(x: rect.midX, y: y + 4))
      }
    }
    if rect.height > 64 {
      for x in [rect.minX, rect.maxX] {
        ticks.move(to: CGPoint(x: x - 4, y: rect.midY))
        ticks.line(to: CGPoint(x: x + 4, y: rect.midY))
      }
    }
    ticks.stroke()
  }
}

// Immutable bounds avoid rescanning every pen sample on each mouse event.
struct RecordingMark {
  let mark: Mark
  let area: CGRect

  init(_ mark: Mark) {
    self.mark = mark
    // Arrowheads extend up to two stroke widths sideways. Allow for antialiasing.
    let pad = mark.tool == .text ? mark.fontSize : mark.style.width * 2 + 2
    area = mark.box.insetBy(dx: -pad, dy: -pad).integral
  }
}

// Separate from the border so only intentional marks can enter the video.
final class RecordingCanvas: NSView, NSTextFieldDelegate {
  private var field: NSTextField?
  private var edges = Set<CGRectEdge>()
  var cameraRect = CGRect.null {
    didSet {
      guard label != nil, oldValue != cameraRect else { return }
      setNeedsDisplay(hintFrame(avoiding: oldValue).union(hintArea).insetBy(dx: -2, dy: -2))
    }
  }
  private var label: NSAttributedString?
  var hintArea: CGRect { hintFrame(avoiding: cameraRect) }
  private func hintFrame(avoiding camera: CGRect) -> CGRect {
    guard let label else { return .null }
    let size = label.size()
    let area = CGRect(x: bounds.maxX - size.width - 28, y: bounds.maxY - size.height - 22,
      width: size.width, height: size.height).insetBy(dx: -12, dy: -6)
    guard area.intersects(camera) else { return area }
    let left = area.offsetBy(dx: 16 - area.minX, dy: 0)
    if !left.intersects(camera) { return left }
    return area.offsetBy(dx: 0, dy: max(0, camera.minY - area.height - 8) - area.minY)
  }
  var hint = "" {
    didSet {
      guard hint != oldValue else { return }
      let previous = hintArea
      label = hint.isEmpty ? nil : NSAttributedString(string: hint, attributes: [
        .font: NSFont.systemFont(ofSize: 22, weight: .semibold), .foregroundColor: NSColor.white,
      ])
      setNeedsDisplay(previous.union(hintArea).insetBy(dx: -2, dy: -2).integral)
    }
  }
  override func resetCursorRects() {
    guard session?.movable == true else {
      if session?.tool != nil { addCursorRect(bounds, cursor: .crosshair) }
      return
    }
    addCursorRect(bounds.insetBy(dx: 7, dy: 7), cursor: .openHand)
    for x in [CGFloat(0), bounds.maxX - 7] {
      addCursorRect(
        CGRect(x: x, y: 7, width: 7, height: bounds.height - 14), cursor: .resizeLeftRight)
      for y in [CGFloat(0), bounds.maxY - 7] {
        addCursorRect(CGRect(x: x, y: y, width: 7, height: 7), cursor: .crosshair)
      }
    }
    for y in [CGFloat(0), bounds.maxY - 7] {
      addCursorRect(CGRect(x: 7, y: y, width: bounds.width - 14, height: 7), cursor: .resizeUpDown)
    }
  }

  func controlTextDidEndEditing(_ note: Notification) {
    endText(commit: (note.userInfo?["NSTextMovement"] as? Int) != NSTextMovement.cancel.rawValue)
  }
  func endText(commit: Bool = true) {
    guard let input = field else { return }
    field = nil
    let p = input.frame.origin
    if commit && !input.stringValue.isEmpty {
      var mark = Mark(
        tool: .text, style: Style(color: "#FF453A"), a: p, b: p, text: input.stringValue)
      mark.fitText(in: bounds)
      session?.addMark(mark)
    }
    input.removeFromSuperview()
    window?.resignKey()
  }
  private func text(at p: CGPoint) {
    endText()
    let w = min(bounds.width, 260)
    let input = NSTextField(
      frame: CGRect(
        x: min(p.x, bounds.width - w), y: max(0, min(p.y, bounds.height - 32)), width: w, height: 32
      ))
    input.font = .systemFont(ofSize: 22)
    input.textColor = .systemRed
    input.delegate = self
    field = input
    addSubview(input)
    window?.makeKeyAndOrderFront(nil)
    window?.makeFirstResponder(input)
  }
  weak var session: RecordingSession?
  private var start: CGPoint?
  private var draft: Mark?
  override var isFlipped: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.clear.setFill()
    dirtyRect.fill(using: .copy)
    if window?.ignoresMouseEvents == false {
      NSColor.black.withAlphaComponent(1 / 255).setFill()
      dirtyRect.fill()
    }
    for item in session?.marks ?? [] where item.area.intersects(dirtyRect) {
      item.mark.draw(in: bounds)
    }
    draft?.draw(in: bounds)
    if let label {
      let area = hintArea
      if area.intersects(dirtyRect) {
        NSColor.black.withAlphaComponent(0.76).setFill()
        NSBezierPath(roundedRect: area, xRadius: 9, yRadius: 9).fill()
        label.draw(at: area.origin.offset(12, 6))
      }
    }
  }
  override func mouseDown(with event: NSEvent) {
    if let tool = session?.tool {
      let p = convert(event.locationInWindow, from: nil)
      if tool == .text {
        text(at: p)
        return
      }
      draft = Mark(tool: tool, style: Style(color: "#FF453A", width: 3), a: p, b: p, points: [p])
    } else {
      let p = convert(event.locationInWindow, from: nil)
      edges = []
      if p.x <= 7 {
        edges.insert(.minXEdge)
      } else if p.x >= bounds.width - 7 {
        edges.insert(.maxXEdge)
      }
      if p.y <= 7 {
        edges.insert(.maxYEdge)
      } else if p.y >= bounds.height - 7 {
        edges.insert(.minYEdge)
      }
      start = NSEvent.mouseLocation
    }
  }
  override func mouseDragged(with event: NSEvent) {
    if let start {
      let now = NSEvent.mouseLocation
      if edges.isEmpty {
        session?.move(dx: now.x - start.x, dy: now.y - start.y)
      } else {
        session?.resize(edges, to: now)
      }
      self.start = now
    } else if draft != nil {
      let p = convert(event.locationInWindow, from: nil)
      if let last = draft?.b, draft?.tool == .pen {
        // Only the last joint and the new segment change while extending a stroke.
        let segment = CGRect(origin: last, size: .zero).union(CGRect(origin: p, size: .zero))
        let pad = (draft?.style.width ?? 3) + 2
        setNeedsDisplay(segment.insetBy(dx: -pad, dy: -pad).integral)
        draft?.points.append(p)
        draft?.b = p
      } else if var next = draft {
        let old = RecordingMark(next).area
        next.b = p
        setNeedsDisplay(old.union(RecordingMark(next).area))
        draft = next
      }
    }
  }
  override func mouseUp(with event: NSEvent) {
    if let draft, draft.tool == session?.tool { session?.addMark(draft) }
    start = nil
    draft = nil
  }
  func reset() {
    start = nil
    draft = nil
    needsDisplay = true
  }
}

enum RecordingLayout {
  static let ratios = [(16, 9), (1, 1), (4, 3), (9, 16)]
  static func fit(_ rect: CGRect, in screen: CGRect, ratio: (Int, Int)) -> CGRect {
    // Multiply first so an exact pixel boundary survives even-pixel encoding.
    let width = min(screen.maxX - rect.minX, rect.height * CGFloat(ratio.0) / CGFloat(ratio.1))
    let height = min(rect.height, width * CGFloat(ratio.1) / CGFloat(ratio.0))
    return CGRect(x: rect.minX, y: rect.maxY - height, width: width, height: height)
  }
  static func toolbar(for rect: CGRect, size: CGSize, screen: CGRect) -> CGRect {
    let gap = AnnotationLayout.gap
    let below = rect.minY - gap - size.height
    let above = rect.maxY + gap
    let y =
      below >= screen.minY
      ? below : above + size.height <= screen.maxY ? above : max(screen.minY, rect.minY) + gap
    return CGRect(
      x: max(screen.minX, min(rect.midX - size.width / 2, screen.maxX - size.width)),
      y: max(screen.minY, min(y, screen.maxY - size.height)), width: size.width, height: size.height
    )
  }
}
