import AppKit

// All gesture geometry is in AppKit screen points. Always measure from mouse-down:
// neither snapping nor constraints imposed by another app may accumulate pointer drift.
struct RecordingDrag {
  let frame: CGRect
  let start: CGPoint
  let edges: Set<CGRectEdge> // Empty for translation.
  let guides: [CGRect]
  private(set) var snapped = [CGRectEdge: CGFloat]()

  mutating func update(_ point: CGPoint, in screen: CGRect, bypass: Bool) -> CGRect {
    let previous = snapped
    snapped.removeAll()
    let moving = edges.isEmpty
    func axis(_ low: CGRectEdge, _ high: CGRectEdge, _ minKey: KeyPath<CGRect, CGFloat>,
              _ maxKey: KeyPath<CGRect, CGFloat>, _ delta: CGFloat,
              near proposed: CGRect? = nil) -> (CGFloat, CGFloat) {
      let a = frame[keyPath: minKey], b = frame[keyPath: maxKey]
      let left = moving || edges.contains(low), right = moving || edges.contains(high)
      guard left || right else { return (a, b) }
      let minimum = min(32, b - a)
      let lower = left ? screen[keyPath: minKey] - a : a + minimum - b
      let upper = right ? screen[keyPath: maxKey] - b : b - minimum - a
      var shift = min(upper, max(lower, delta))
      if let proposed {
        var distance = CGFloat.infinity
        var match: (CGRectEdge, CGFloat)?
        for (edge, origin, active) in [(low, a, left), (high, b, right)] where active {
          for guide in guides where proposed.intersects(guide) {
            for line in [guide[keyPath: minKey], guide[keyPath: maxKey]] {
              let offset = line - origin
              guard offset >= lower && offset <= upper else { continue }
              let gap = abs(offset - delta)
              let held = previous[edge] == line && gap < 12
              guard held || (gap <= 8 && gap < distance) else { continue }
              distance = held ? -.infinity : gap
              match = (edge, line)
              shift = offset
            }
          }
        }
        if let (edge, line) = match { snapped[edge] = line }
      }
      return (left ? a + shift : a, right ? b + shift : b)
    }
    func candidate(near proposed: CGRect? = nil) -> CGRect {
      let (x, r) = axis(.minXEdge, .maxXEdge, \.minX, \.maxX, point.x - start.x, near: proposed)
      let (y, t) = axis(.minYEdge, .maxYEdge, \.minY, \.maxY, point.y - start.y, near: proposed)
      return CGRect(x: x, y: y, width: r - x, height: t - y)
    }
    let raw = candidate()
    guard !bypass, !guides.isEmpty else { return raw }
    return candidate(near: raw.insetBy(dx: -12, dy: -12))
  }
}

// WindowServer identifies the capture source. Accessibility moves the actual window.
// Match within the owner, and refuse ambiguous matches (e.g. stacked documents).
struct RecordingWindow {
  let id: CGWindowID
  let pid: pid_t
  let bounds: CGRect

  static func lookup(_ id: CGWindowID) -> Self? {
    // AppKit commits frame changes before WindowServer publishes the new bounds.
    if let local = NSApp.window(withWindowNumber: Int(id)) {
      guard local.isVisible, !local.isMiniaturized else { return nil }
      return Self(id: id, pid: getpid(), bounds: flip(local.frame))
    }
    guard let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
      let row = rows.first, row[kCGWindowIsOnscreen as String] as? Bool == true,
      let pid = row[kCGWindowOwnerPID as String] as? pid_t,
      let dict = row[kCGWindowBounds as String] as? NSDictionary,
      let rect = CGRect(dictionaryRepresentation: dict) else { return nil }
    return Self(id: id, pid: pid, bounds: rect)
  }

  static func flip(_ rect: CGRect) -> CGRect {
    CGRect(x: rect.minX, y: CGDisplayBounds(CGMainDisplayID()).height - rect.maxY,
           width: rect.width, height: rect.height)
  }

  enum Control {
    case local(NSWindow)
    case external(AXUIElement)

    func apply(_ frame: CGRect, resizing: Bool) throws {
      switch self {
      case .local(let window):
        window.setFrame(frame, display: true)
      case .external(let element):
        try RecordingWindow.apply(frame, to: element, resizing: resizing)
      }
    }
  }

  func resolve() throws -> Control {
    if pid == getpid(), let window = NSApp.window(withWindowNumber: Int(id)) {
      return .local(window)
    }
    guard AXIsProcessTrusted() else {
      throw Failure("请在系统设置中允许 Pointo 使用辅助功能，或直接拖动原窗口。")
    }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.2)
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
    let matches = (value as? [AXUIElement] ?? []).filter { window in
      AXUIElementSetMessagingTimeout(window, 0.1)
      var p = CGPoint.zero, s = CGSize.zero
      func read(_ key: String, _ type: AXValueType, _ out: UnsafeMutableRawPointer) -> Bool {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, key as CFString, &raw) == .success,
          let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return false }
        return AXValueGetValue(raw as! AXValue, type, out)
      }
      return read(kAXPositionAttribute, .cgPoint, &p) && read(kAXSizeAttribute, .cgSize, &s)
        && CGRect(origin: p, size: s).integral == bounds.integral
    }
    guard matches.count == 1 else { throw Failure("无法唯一识别窗口，请直接调整原窗口。") }
    return .external(matches[0])
  }

  private static func apply(_ frame: CGRect, to window: AXUIElement, resizing: Bool) throws {
    var rect = flip(frame)
    if resizing {
      guard let size = AXValueCreate(.cgSize, &rect.size),
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, size) == .success
      else { throw Failure("此窗口无法调整大小。") }
    }
    guard let position = AXValueCreate(.cgPoint, &rect.origin),
      AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position) == .success
    else { throw Failure("此窗口无法移动。") }
  }
}
