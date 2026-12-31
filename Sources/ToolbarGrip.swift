import SwiftUI

extension NSPanel {
  // SwiftUI handles content invalidation. Moving a panel does not require repainting it.
  func place(at rect: CGRect) {
    guard frame != rect else { return }
    if frame.size == rect.size {
      setFrameOrigin(rect.origin)
    } else {
      setFrame(rect, display: true)
    }
  }
}

// Keep the top row in place across tool changes, even if the second row disappears.
final class ToolbarPosition {
  var anchor: CGPoint?

  func frame(default automatic: CGRect) -> CGRect {
    guard let anchor else { return automatic }
    let screens = NSScreen.screens.map(\.visibleFrame)
    guard let screen = screens.first(where: { $0.insetBy(dx: -1, dy: -1).contains(anchor) })
    else { return automatic }
    return Self.clamp(
      CGRect(
        x: anchor.x - automatic.width / 2, y: anchor.y - automatic.height,
        width: automatic.width, height: automatic.height), to: screen)
  }

  static func clamp(_ rect: CGRect, to screen: CGRect) -> CGRect {
    CGRect(
      x: max(screen.minX, min(rect.minX, screen.maxX - rect.width)),
      y: max(screen.minY, min(rect.minY, screen.maxY - rect.height)),
      width: rect.width, height: rect.height)
  }
}

struct ToolbarGrip: NSViewRepresentable {
  let position: ToolbarPosition
  let reset: () -> Void

  func makeNSView(context: Context) -> Handle {
    let view = Handle()
    view.toolTip = "拖动工具栏 · 双击恢复自动定位"
    return view
  }
  func updateNSView(_ view: Handle, context: Context) {
    view.position = position
    view.reset = reset
  }

  final class Handle: NSView {
    var position: ToolbarPosition?
    var reset: (() -> Void)?
    private var grab: CGPoint?
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func draw(_ dirtyRect: NSRect) {
      NSColor.white.withAlphaComponent(0.46).setFill()
      for x in [-2.5, 2.5] {
        for y in [-5.0, 0, 5] {
          NSBezierPath(
            ovalIn: CGRect(
              x: bounds.midX + x - 1.25, y: bounds.midY + y - 1.25,
              width: 2.5, height: 2.5)
          ).fill()
        }
      }
    }
    override func mouseDown(with event: NSEvent) {
      if event.clickCount == 2 {
        position?.anchor = nil
        reset?()
        return
      }
      grab = event.locationInWindow
      NSCursor.closedHand.set()
    }
    override func mouseDragged(with event: NSEvent) {
      guard let window, let grab else { return }
      let point = window.convertPoint(toScreen: event.locationInWindow)
      guard let display = NSScreen.screens.first(where: { $0.frame.contains(point) }) else {
        return
      }
      let rect = ToolbarPosition.clamp(
        CGRect(
          x: point.x - grab.x, y: point.y - grab.y,
          width: window.frame.width, height: window.frame.height), to: display.visibleFrame)
      position?.anchor = CGPoint(x: rect.midX, y: rect.maxY)
      window.setFrameOrigin(rect.origin)
    }
    override func mouseUp(with event: NSEvent) {
      grab = nil
      NSCursor.openHand.set()
    }
  }
}
