import AppKit

// WindowServer routes clicks directly to other apps. Only handles have input windows;
// the mask, outline and annotation layer remain click-through during setup.
final class RecordingMask: NSView {
  var cutout = CGRect.zero {
    didSet {
      guard cutout != oldValue else { return }
      // Outside the two cutouts the translucent shade is unchanged.
      setNeedsDisplay(oldValue.union(cutout).insetBy(dx: -1, dy: -1))
    }
  }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.clear.setFill()
    dirtyRect.fill(using: .copy)
    let path = NSBezierPath(rect: bounds)
    path.append(NSBezierPath(rect: cutout))
    path.windingRule = .evenOdd
    NSColor.black.withAlphaComponent(0.24).setFill()
    path.fill()
  }
}

final class RecordingHandle: NSView {
  weak var session: RecordingSession?
  var edges: Set<CGRectEdge> = []
  var cursor = NSCursor.openHand
  var grip = false
  private var hovered = false { didSet { needsDisplay = true } }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }
  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }
  override func mouseDown(with event: NSEvent) {
    session?.beginDrag(edges, at: NSEvent.mouseLocation)
  }
  override func mouseDragged(with event: NSEvent) {
    (edges.isEmpty ? NSCursor.closedHand : cursor).set()
    session?.drag(to: NSEvent.mouseLocation, bypass: event.modifierFlags.contains(.control))
  }
  override func mouseUp(with event: NSEvent) {
    session?.endDrag()
    cursor.set()
  }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.black.withAlphaComponent(1 / 255).setFill()
    bounds.fill(using: .copy)
    guard grip else { return }
    NSColor.black.withAlphaComponent(hovered ? 0.88 : 0.66).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
    NSColor.white.setFill()
    for dx in [-6, 0, 6] {
      for dy in [-3, 3] {
        NSBezierPath(ovalIn: CGRect(x: bounds.midX + CGFloat(dx) - 1.5,
          y: bounds.midY + CGFloat(dy) - 1.5, width: 3, height: 3)).fill()
      }
    }
  }
}

final class RecordingHandles {
  let mask = RecordingMask()
  private let shade: NSPanel
  private let grip: NSPanel
  private let option: NSPanel
  private let edges: [NSPanel]
  private var modifiers: Timer?
  private var interior = CGRect.null
  private var dragging = false
  var panels: [NSPanel] { [shade, grip, option] + edges }

  init(session: RecordingSession, overlay: (NSView) -> NSPanel) {
    shade = overlay(mask)
    shade.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
    func handle(_ sides: Set<CGRectEdge>, _ cursor: NSCursor) -> NSPanel {
      let view = RecordingHandle()
      view.edges = sides
      view.cursor = cursor
      view.session = session
      let panel = overlay(view)
      panel.ignoresMouseEvents = false
      panel.animationBehavior = .none
      return panel
    }
    option = handle([], .openHand)
    grip = handle([], .openHand)
    if let view = grip.contentView as? RecordingHandle {
      view.grip = true
      view.toolTip = "拖动移动选区 · 也可按住 ⌥ 拖动框内"
      view.addTrackingArea(NSTrackingArea(rect: .zero,
        options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: view, userInfo: nil))
    }
    func diagonal(_ p: NSCursor.FrameResizePosition) -> NSCursor {
      .frameResize(position: p, directions: .all)
    }
    edges = [
      handle([.minXEdge, .minYEdge], diagonal(.bottomLeft)),
      handle([.minYEdge], .resizeUpDown),
      handle([.maxXEdge, .minYEdge], diagonal(.bottomRight)),
      handle([.minXEdge], .resizeLeftRight),
      handle([.maxXEdge], .resizeLeftRight),
      handle([.minXEdge, .maxYEdge], diagonal(.topLeft)),
      handle([.maxYEdge], .resizeUpDown),
      handle([.maxXEdge, .maxYEdge], diagonal(.topRight)),
    ]
  }

  private func watchOption(_ enabled: Bool) {
    guard enabled != (modifiers != nil) else { return }
    guard enabled else {
      modifiers?.invalidate()
      modifiers = nil
      return
    }
    // Modifier state is available even when another app has focus and keyboard
    // monitoring is not authorized. Keep the source panel alive until mouse-up.
    let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
      self?.refreshOption()
    }
    modifiers = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  private func refreshOption() {
    guard !dragging else { return }
    let show = !interior.isEmpty && NSEvent.modifierFlags.contains(.option)
    guard show != option.isVisible else { return }
    if show {
      option.place(at: interior)
      option.order(.below, relativeTo: grip.windowNumber)
    } else { option.orderOut(nil) }
  }

  func setDragging(_ value: Bool) {
    dragging = value
    refreshOption()
  }

  func layout(_ frame: CGRect, screen: NSScreen, movable: Bool, avoiding badges: [CGRect], native: Bool) {
    mask.cutout = frame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
    shade.place(at: screen.frame)
    if !shade.isVisible { shade.orderFrontRegardless() }
    if native {
      watchOption(false)
      interior = .null
      for control in [grip, option] + edges { control.orderOut(nil) }
      return
    }
    // Prefer 5 pt outside and 3 pt inside. At a display edge keep all 8 pt reachable.
    let outer = frame.insetBy(dx: -5, dy: -5).intersection(screen.frame)
    let dx = min(8, outer.width / 2), dy = min(8, outer.height / 2)
    let x = [outer.minX, outer.minX + dx, outer.maxX - dx, outer.maxX]
    let y = [outer.minY, outer.minY + dy, outer.maxY - dy, outer.maxY]
    var index = 0
    for j in 0..<3 {
      for i in 0..<3 where i != 1 || j != 1 {
        let panel = edges[index]
        index += 1
        let rect = CGRect(x: x[i], y: y[j], width: x[i+1] - x[i], height: y[j+1] - y[j])
        if rect.isEmpty { panel.orderOut(nil); continue }
        panel.place(at: rect)
        if !panel.isVisible { panel.orderFrontRegardless() }
      }
    }
    interior = movable ? outer.insetBy(dx: dx, dy: dy) : .null
    watchOption(!interior.isEmpty)
    if movable {
      var rect = CGRect(x: frame.midX - 18, y: outer.maxY + 2, width: 36, height: 20)
      if !screen.visibleFrame.contains(rect) || badges.contains(where: { $0.intersects(rect) }) {
        rect.origin.y = min(screen.visibleFrame.maxY, y[2]) - rect.height - 2
      }
      rect.origin.x = max(screen.frame.minX, min(screen.frame.maxX - rect.width, rect.minX))
      for badge in badges where rect.intersects(badge) {
        rect.origin.y = badge.minY - rect.height - 2
      }
      grip.place(at: rect)
      if !grip.isVisible { grip.orderFrontRegardless() }
      if option.isVisible { option.place(at: interior) }
    } else { grip.orderOut(nil) }
    refreshOption()
  }

  func hide() {
    watchOption(false)
    interior = .null
    panels.forEach { $0.orderOut(nil) }
  }
  deinit { modifiers?.invalidate() }
}
