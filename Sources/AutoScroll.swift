import AppKit

// Wait for confirmed movement and a quiet frame before issuing another wheel
// event. Never queue wheel events while a seam is unresolved.
struct ScrollPacer {
  enum Decision { case wait, advance, pause }
  var sentAt: TimeInterval?
  var settledAfter: TimeInterval = 0
  private(set) var factor: CGFloat = 1
  mutating func observe(
    _ step: ScrollStitch.Step, at now: TimeInterval, processing: TimeInterval = 0
  ) -> Decision {
    switch step {
    case .added:
      // Measure the page's response to the wheel as well as our own processing.
      let slow = processing > 0.08 || sentAt.map { now - $0 > 0.35 } == true
      if slow {
        factor = max(0.45, factor * 0.7)
      } else if sentAt != nil && processing < 0.035 {
        factor = min(1.35, factor + 0.05)
      }
      sentAt = nil
      settledAfter = now + (slow ? 0.3 : 0.12)
    case .still:
      if let sentAt { return now - sentAt >= 1.25 ? .pause : .wait }
      if now >= settledAfter {
        sentAt = now
        return .advance
      }
    case .limit: return .pause
    case .mismatch:
      factor = max(0.45, factor * 0.7)
      settledAfter = now + 0.15
    }
    return .wait
  }
}

struct ScrollTarget {
  let point: CGPoint
  let window: CGWindowID
  let distance: Int32

  static func frontWindow(at point: CGPoint) -> CGWindowID? {
    guard
      let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0)
        as? [[String: Any]]
    else { return nil }
    for item in list {
      guard let bounds = item[kCGWindowBounds as String] as? NSDictionary,
        CGRect(dictionaryRepresentation: bounds)?.contains(point) == true,
        (item[kCGWindowAlpha as String] as? Double ?? 1) > 0
      else { continue }
      guard let id = item[kCGWindowNumber as String] as? CGWindowID,
        CaptureWindows.includes(id, owner: item[kCGWindowOwnerPID as String] as? Int32)
      else { continue }
      return id
    }
    return nil
  }

  init?(display: CGRect, region: CGRect) {
    point = CGPoint(x: display.minX + region.midX, y: display.minY + region.midY)
    guard let id = Self.frontWindow(at: point) else { return nil }
    window = id
    distance = Int32(min(160, max(6, region.height * 0.18)))
  }
  func advance(upward: Bool, factor: CGFloat = 1, center: CGPoint? = nil, size: CGSize = .zero)
    -> Bool
  {
    var point = self.point
    if let center {
      point.x += (center.x - 0.5) * size.width
      point.y += (center.y - 0.5) * size.height
    }
    let distance = max(6, Int32(CGFloat(self.distance) * factor))
    guard CGPreflightPostEventAccess(), Self.frontWindow(at: point) == window,
      NSEvent.pressedMouseButtons == 0,
      NSEvent.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
      let event = CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
        wheel1: upward ? distance : -distance, wheel2: 0, wheel3: 0)
    else { return false }
    event.location = point
    event.flags = []
    event.post(tap: .cgSessionEventTap)
    return true
  }
}

// Keep Space scoped to the floating panel. No keyboard monitor or permanent shortcut.
final class ScrollPanel: NSPanel {
  weak var session: ScrollSession?
  override var canBecomeKey: Bool { true }
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, event.keyCode == 53 {
      session?.cancel()
      return
    }
    if event.type == .keyDown, event.keyCode == 49,
      event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
    {
      if !event.isARepeat { session?.toggleAutomatic() }
      return
    }
    super.sendEvent(event)
  }
  override func resignKey() {
    super.resignKey()
    if session?.automatic == true { session?.pause("已暂停 · 点击自动滚动继续") }
  }
}
