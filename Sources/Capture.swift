import AppKit
import Carbon
import ScreenCaptureKit

// Keep Pointo overlays out of captures, but allow the visible settings window.
enum CaptureWindows {
  static var settingsID: CGWindowID? {
    if let id = WindowBridge.shared.state?.settings { return CGWindowID(exactly: id) }
    guard let window = controller.prefsWindow, window.isVisible else { return nil }
    return CGWindowID(exactly: window.windowNumber)
  }

  static func includes(_ id: CGWindowID, owner: pid_t?) -> Bool {
    (owner != getpid() && (owner == nil || owner != WindowBridge.shared.pid)) || id == settingsID
  }

  // The menu process and the editor have separate PIDs. A newly shown panel can be
  // listed by WindowServer before its owner appears in SCShareableContent.applications.
  static func overlayIDs() -> Set<CGWindowID> {
    let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
      as? [[String: Any]] ?? []
    return Set(windows.compactMap { entry in
      guard let id = entry[kCGWindowNumber as String] as? CGWindowID,
        let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
        !includes(id, owner: pid) else { return nil }
      return id
    })
  }

  static func excludedIDs(known: Set<CGWindowID>, owners: [CGWindowID: pid_t],
    processes: Set<pid_t>, settings: CGWindowID?) -> Set<CGWindowID> {
    var result = known
    for (id, pid) in owners where processes.contains(pid) { result.insert(id) }
    if let settings { result.remove(settings) }
    return result
  }

  enum Exclusion { case applications, windows, otherApps }

  static func strategy(processes: Set<pid_t>, listed: Set<pid_t>, host: pid_t,
    panels: Set<CGWindowID>, registered: Set<CGWindowID>) -> Exclusion {
    if processes.isSubset(of: listed) { return .applications }
    if panels.isSubset(of: registered) { return .windows }
    // A hidden editor need not have an entry, but the process creating the
    // scrolling UI must be excluded even when WindowServer reports it late.
    return listed.contains(host) ? .applications : .otherApps
  }

  static func filter(_ display: SCDisplay, content: SCShareableContent,
    overlays: Set<CGWindowID> = [], ink: CGWindowID? = nil) -> SCContentFilter
  {
    let processes = Set([getpid(), WindowBridge.shared.pid].compactMap { $0 })
    var own = content.applications.filter { processes.contains($0.processID) }
    for window in content.windows {
      if let owner = window.owningApplication, processes.contains(owner.processID),
        !own.contains(where: { $0.processID == owner.processID }) { own.append(owner) }
    }
    let exceptions = Set([settingsID, ink].compactMap { $0 })
    let mode = strategy(processes: processes, listed: Set(own.map(\.processID)), host: getpid(),
      panels: overlays, registered: Set(content.windows.map(\.windowID)))
    // Exclude future control windows too when a camera is enabled mid-recording.
    if ink != nil, own.contains(where: { $0.processID == getpid() }) {
      return SCContentFilter(display: display, excludingApplications: own,
        exceptingWindows: content.windows.filter { exceptions.contains($0.windowID) })
    }
    switch mode {
    case .otherApps:
      // The last resort for scrolling only. Never start an unfiltered capture.
      let others = content.applications.filter { !processes.contains($0.processID) }
      return SCContentFilter(display: display, including: others,
        exceptingWindows: content.windows.filter { exceptions.contains($0.windowID) })
    case .applications:
      return SCContentFilter(display: display, excludingApplications: own,
        exceptingWindows: content.windows.filter { exceptions.contains($0.windowID) })
    case .windows: break
    }
    // A hidden editor or a menu-only process may have no application entry at all.
    var owners = [CGWindowID: pid_t]()
    for window in content.windows { owners[window.windowID] = window.owningApplication?.processID }
    let ids = excludedIDs(known: overlays.union(overlayIDs()), owners: owners,
      processes: processes, settings: settingsID).subtracting(exceptions)
    return SCContentFilter(display: display,
      excludingWindows: content.windows.filter { ids.contains($0.windowID) })
  }

  @MainActor static func captureFilter(
    displayID: CGDirectDisplayID, panels: [NSPanel], ink: CGWindowID? = nil,
    windowID: CGWindowID? = nil
  )
    async throws -> (SCContentFilter, SCShareableContent)
  {
    let ids = Set(panels.compactMap { CGWindowID(exactly: $0.windowNumber) })
    // Wait only at startup, never on each frame. Include offscreen windows on retry.
    for attempt in 0...3 {
      if attempt > 0 { try await Task.sleep(nanoseconds: 40_000_000) }
      let content = try await SCShareableContent.excludingDesktopWindows(
        false, onScreenWindowsOnly: attempt == 0)
      try Task.checkCancellation()
      guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
        throw Failure("找不到当前显示器")
      }
      let registered = Set(content.windows.map(\.windowID))
      let hasHost = content.applications.contains { $0.processID == getpid() }
      if let ink, !registered.contains(ink) {
        if attempt < 3 { continue }
        throw Failure("无法载入录屏标注层，请重新选择录屏区域。")
      }
      if let windowID {
        // A window crop must never fall back to the contents of the display.
        guard let ink, let overlay = content.windows.first(where: { $0.windowID == ink }),
          let window = content.windows.first(where: { $0.windowID == windowID && $0.isOnScreen }),
          includes(windowID, owner: window.owningApplication?.processID)
        else { throw Failure("找不到所选窗口或标注层，请重新选择。") }
        return (SCContentFilter(display: display, including: [window, overlay]), content)
      }
      if attempt < 3 && !hasHost && !ids.isSubset(of: registered) { continue }
      return (filter(display, content: content, overlays: ids, ink: ink), content)
    }
    throw CancellationError()
  }
}

struct SnapWindow {
  let id: CGWindowID
  let frame: CGRect

  static func candidates(display: CGRect) -> [Self] {
    guard
      let list = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else { return [] }
    // Quartz gives front-to-back order and top-left global coordinates.
    return list.compactMap { entry in
      guard let pid = entry[kCGWindowOwnerPID as String] as? Int32,
        entry[kCGWindowLayer as String] as? Int == 0,
        (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0,
        let id = entry[kCGWindowNumber as String] as? CGWindowID,
        CaptureWindows.includes(id, owner: pid),
        let dict = entry[kCGWindowBounds as String] as? NSDictionary,
        let rect = CGRect(dictionaryRepresentation: dict),
        rect.width >= 4, rect.height >= 4, rect.intersects(display)
      else { return nil }
      return Self(id: id, frame: rect.offsetBy(dx: -display.minX, dy: -display.minY))
    }
  }
}

enum CaptureTarget {
  case region(CGRect)
  case window(SnapWindow)
}

final class SelectionView: NSView {
  var continuous = false
  var previousRect: CGRect?
  private var seriesHint: String {
    (snapping ? "单击选窗口或拖动框选" : "拖动框选") + "，选好后按空格保存" + (previousRect == nil ? "" : " · R 使用上次区域")
  }
  var recording = false
  var long = false
  var candidates: [SnapWindow] = []
  var snapping = false
  var hovered: SnapWindow?
  var dragged = false
  var loadWindows: (() -> [SnapWindow])?
  func hover(_ point: CGPoint) {
    let next = snapping ? candidates.first { $0.frame.contains(point) } : nil
    if next?.id != hovered?.id || next?.frame != hovered?.frame {
      hovered = next
      needsDisplay = true
    }
  }
  override func mouseMoved(with event: NSEvent) {
    if startPoint == nil { hover(convert(event.locationInWindow, from: nil)) }
  }
  var startPoint: NSPoint?
  var currentPoint: NSPoint?
  var onFinish: ((CaptureTarget) -> Void)?
  var onCancel: (() -> Void)?

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func cancelOperation(_ sender: Any?) { onCancel?() }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    window?.makeFirstResponder(self)
  }

  private var modifiers: NSEvent.ModifierFlags = []

  var selectionRect: NSRect? {
    guard let s = startPoint, let c = currentPoint else { return nil }
    let centered = modifiers.contains(.option)
    let dx = c.x - s.x, dy = c.y - s.y
    let left = s.x - bounds.minX, right = bounds.maxX - s.x
    let top = s.y - bounds.minY, bottom = bounds.maxY - s.y
    let limitX = centered ? min(left, right) : (dx < 0 ? left : right)
    let limitY = centered ? min(top, bottom) : (dy < 0 ? top : bottom)
    var w = min(abs(dx), limitX), h = min(abs(dy), limitY)
    if modifiers.contains(.shift) {
      w = min(max(abs(dx), abs(dy)), limitX, limitY)
      h = w
    }
    let r = CGRect(x: centered || dx < 0 ? s.x - w : s.x,
                   y: centered || dy < 0 ? s.y - h : s.y,
                   width: centered ? 2 * w : w, height: centered ? 2 * h : h)
    return r.width < 4 || r.height < 4 ? nil : r
  }

  override func flagsChanged(with event: NSEvent) {
    guard startPoint != nil else { return }
    modifiers = event.modifierFlags
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    // Keep one alpha step for WindowServer hit testing, including outside the hint.
    NSColor.black.withAlphaComponent(1.0 / 255).setFill()
    bounds.fill(using: .copy)
    let highlight = selectionRect ?? (dragged ? nil : hovered?.frame.intersection(bounds))
    if let r = highlight {
      if dragged {
        let path = NSBezierPath(rect: bounds)
        path.append(NSBezierPath(rect: r))
        path.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.35).setFill()
        path.fill()
      }
      if recording {
        RecordingBorder.stroke(r, live: false)
      } else {
        ScreenshotOutline.color.setStroke()
        let border = NSBezierPath(rect: r)
        border.lineWidth = 2
        border.stroke()
      }
      let label =
        dragged
        ? "\(Int(r.width)) × \(Int(r.height))"
        : (continuous ? seriesHint : recording ? "单击录制窗口 · 拖动选择录屏区域" : long ? "单击选窗口 · 拖动框选正文" : "单击截窗口 · 拖动框选") + " · 空格关闭吸附 · Esc 取消"
      let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12, weight: .medium),
        .foregroundColor: NSColor.white,
      ]
      let size = (label as NSString).size(withAttributes: attrs)
      let pt = CGPoint(
        x: max(6, min(r.minX + 6, bounds.width - size.width - 8)), y: r.minY >= 24 ? r.minY - 20 : 6
      )
      NSColor.black.withAlphaComponent(0.8).setFill()
      NSBezierPath(
        roundedRect: CGRect(origin: pt, size: size).insetBy(dx: -5, dy: -3), xRadius: 4, yRadius: 4
      ).fill()
      (label as NSString).draw(at: pt, withAttributes: attrs)
    } else {
      let label = (continuous ? seriesHint : recording ? "拖动选择录屏区域" : long ? "框选滚动正文" : "拖动框选") + (snapping ? (continuous ? "" : " · 单击选窗口") : " · 空格开启窗口吸附") + " · Esc 取消"
      let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 14, weight: .medium),
        .foregroundColor: NSColor.white,
      ]
      let size = (label as NSString).size(withAttributes: attrs)
      let text = CGRect(
        x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width,
        height: size.height)
      NSColor.black.withAlphaComponent(0.78).setFill()
      NSBezierPath(roundedRect: text.insetBy(dx: -16, dy: -11), xRadius: 12, yRadius: 12).fill()
      (label as NSString).draw(at: text.origin, withAttributes: attrs)
    }
  }

  override func mouseDown(with event: NSEvent) {
    modifiers = event.modifierFlags
    startPoint = convert(event.locationInWindow, from: nil)
    dragged = false
    currentPoint = startPoint
    if let startPoint { hover(startPoint) }
    needsDisplay = true
  }
  override func mouseDragged(with event: NSEvent) {
    modifiers = event.modifierFlags
    currentPoint = convert(event.locationInWindow, from: nil)
    if let startPoint, let currentPoint, startPoint.distance(currentPoint) >= 4 { dragged = true }
    needsDisplay = true
  }
  private func accept(_ window: SnapWindow) {
    // Scrolling samples the visible display region instead of a single still window.
    onFinish?(long ? .region(window.frame.intersection(bounds)) : .window(window))
  }
  override func mouseUp(with event: NSEvent) {
    modifiers = event.modifierFlags
    currentPoint = convert(event.locationInWindow, from: nil)
    if let r = selectionRect, let startPoint, let currentPoint, startPoint.distance(currentPoint) >= 4 {
      onFinish?(.region(r))
    } else if !dragged, let startPoint, let currentPoint, startPoint.distance(currentPoint) < 4,
      let hovered
    {
      accept(hovered)
    } else {
      // A short click on empty space should leave manual selection ready to drag.
      startPoint = nil
      currentPoint = nil
      dragged = false
      needsDisplay = true
    }
  }
  override func keyDown(with event: NSEvent) {
    if event.keyCode == 15, continuous, let previousRect, startPoint == nil,
      event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
      onFinish?(.region(previousRect))
    } else if [49, 53, 36, 76].contains(event.keyCode) {
      if !event.isARepeat { selectionKey(event.keyCode) }
    } else {
      super.keyDown(with: event)
    }
  }

  func selectionKey(_ code: UInt16) {
    if code == 49 {
      guard startPoint == nil else { return }
      snapping.toggle()
      if snapping { candidates = loadWindows?() ?? [] }
      hover(convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil))
      needsDisplay = true
    } else if code == 53 {
      onCancel?()
    }  // Esc
    else if [36, 76].contains(code) {  // Enter / 小键盘回车
      if let r = selectionRect {
        onFinish?(.region(r))
      } else if !dragged, let hovered {
        accept(hovered)
      }
    }
  }
}

private final class SelectionPanel: NSPanel {
  var passive = false
  override var canBecomeKey: Bool { !passive }
}

// Capture only these keys while the overlay is visible. No global keyboard monitor.
final class SelectionKeys {
  static let signature: OSType = 0x50534C43
  private var refs: [EventHotKeyRef] = []

  init?() {
    for code: UInt32 in [53, 49, 36, 76] {
      var ref: EventHotKeyRef?
      let id = EventHotKeyID(signature: Self.signature, id: code)
      guard RegisterEventHotKey(code, 0, id, GetEventDispatcherTarget(), 0, &ref) == noErr,
        let ref else { return nil }
      refs.append(ref)
    }
  }

  deinit { for ref in refs { UnregisterEventHotKey(ref) } }
}

final class RegionSelector: NSObject, NSWindowDelegate {
  let window: NSWindow
  let view: SelectionView
  var onFinish: ((CaptureTarget) -> Void)?
  var onCancel: (() -> Void)?

  init(screen: NSScreen) {
    view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
    let panel = SelectionPanel(
      contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    panel.hidesOnDeactivate = false
    panel.becomesKeyOnlyIfNeeded = false
    panel.isReleasedWhenClosed = false
    window = panel
    window.backgroundColor = .clear
    window.isOpaque = false
    window.hasShadow = false
    window.level = .screenSaver
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    window.acceptsMouseMovedEvents = true
    window.contentView = view
    super.init()
    view.onFinish = { [weak self] r in self?.finish(r) }
    view.onCancel = { [weak self] in self?.cancel() }
  }

  private var keys: SelectionKeys?

  func handleHotKey(_ code: UInt16) {
    if keys != nil { view.selectionKey(code) }
  }

  func begin(keepingFocus: Bool = false) {
    window.delegate = self
    NSCursor.crosshair.set()
    if keepingFocus, let panel = window as? SelectionPanel, let keys = SelectionKeys() {
      self.keys = keys
      panel.passive = true
      panel.becomesKeyOnlyIfNeeded = true
      view.addTrackingArea(NSTrackingArea(rect: .zero,
        options: [.activeAlways, .mouseMoved, .inVisibleRect], owner: view, userInfo: nil))
      panel.orderFrontRegardless()
    } else {
      // Keep keyboard cancellation available if another app owns a shortcut.
      window.makeKeyAndOrderFront(nil)
      window.makeFirstResponder(view)
    }
    if view.snapping { view.candidates = view.loadWindows?() ?? [] }
    view.hover(view.convert(window.mouseLocationOutsideOfEventStream, from: nil))
  }

  func windowDidResignKey(_ notification: Notification) { cancel() }

  private func dismiss() {
    keys = nil
    window.delegate = nil
    view.onFinish = nil
    view.onCancel = nil
    NSCursor.arrow.set()
    window.orderOut(nil)
  }
  private func finish(_ r: CaptureTarget) {
    dismiss()
    onFinish?(r)
  }
  private func cancel() {
    dismiss()
    onCancel?()
  }
}

// MARK: - 主控制器（菜单栏 + 热键 + 截图）

extension AppController {
  func capture(
    long: Bool = false, fullScreen: Bool = false, repeating: Bool = false, delay: Int = 0
  ) {
    guard ScreenAccess.shared.canCapture() else { return }
    if repeating, let last = RepeatArea.last {
      for screen in NSScreen.screens {
        guard
          let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
            as? NSNumber,
          last.matches(
            RepeatArea.identity(number.uint32Value), size: screen.frame.size,
            scale: screen.backingScaleFactor)
        else { continue }
        take(.region(last.rect), on: screen, id: number.uint32Value, repeating: true)
        return
      }
      guard pointoAlert("上次使用的显示器或缩放已改变", "请重新框选，避免截错位置。", ["重新框选", "取消"]) == 0 else { return }
    }
    let screen = activeScreen()
    guard
      let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
    else {
      pointoAlert("找不到当前显示器")
      return
    }
    let displayID = number.uint32Value
    if fullScreen {
      take(
        .region(CGRect(origin: .zero, size: screen.frame.size)), on: screen, id: displayID,
        delay: delay)
      return
    }
    let s = RegionSelector(screen: screen)
    s.view.long = long
    s.view.snapping = prefs.snapWindows
    s.view.loadWindows = { SnapWindow.candidates(display: CGDisplayBounds(displayID)) }
    selector = s
    s.onCancel = { [weak self] in
      self?.selector = nil
      self?.restore()
    }
    s.onFinish = { [weak self] region in
      guard let self else { return }
      self.selector = nil
      if long, case .region(let rect) = region {
        let session = ScrollSession()
        self.scrolling = session
        self.restore()
        session.start(rect, screen: screen, id: displayID)
      } else if repeating, case .window(let candidate) = region {
        let rect = candidate.frame.intersection(CGRect(origin: .zero, size: screen.frame.size))
        self.take(.region(rect), on: screen, id: displayID, repeating: true)
      } else {
        self.take(region, on: screen, id: displayID, repeating: repeating, delay: delay)
      }
    }
    s.begin(keepingFocus: !long && delay == 0)
  }

  func take(
    _ target: CaptureTarget, on screen: NSScreen, id: CGDirectDisplayID, repeating: Bool = false,
    delay: Int = 0, replacing: UUID? = nil
  ) {
    if delay > 0 {
      startDelay(delay) { [weak self] in
        self?.take(target, on: screen, id: id, repeating: repeating)
      }
      return
    }
    let automatic = repeating && prefs.autoRepeat
    let folder = prefs.repeatFolder
    let date = Date()
    capturing = true
    Task { @MainActor in
      defer { capturing = false }
      do {
        let content = try await SCShareableContent.excludingDesktopWindows(
          false, onScreenWindowsOnly: true)
        let filter: SCContentFilter
        let cfg = SCStreamConfiguration()
        cfg.showsCursor = false
        let region: CGRect
        let scale: CGFloat
        switch target {
        case .region(let rect):
          guard let display = content.displays.first(where: { $0.displayID == id }) else {
            throw Failure("找不到当前显示器")
          }
          filter = CaptureWindows.filter(display, content: content)
          region = rect
          cfg.sourceRect = rect
          scale = screen.backingScaleFactor
        case .window(let candidate):
          guard
            let window = content.windows.first(where: {
              $0.windowID == candidate.id
                && CaptureWindows.includes(candidate.id, owner: $0.owningApplication?.processID)
            })
          else {
            throw Failure("窗口已关闭或无法截取，请重新选择或拖动框选。")
          }
          filter = SCContentFilter(desktopIndependentWindow: window)
          cfg.ignoreShadowsSingleWindow = true
          let display = CGDisplayBounds(id)
          region = window.frame.offsetBy(dx: -display.minX, dy: -display.minY)
          scale = CGFloat(filter.pointPixelScale)
        }
        cfg.width = max(1, Int((region.width * scale).rounded()))
        cfg.height = max(1, Int((region.height * scale).rounded()))
        let generateName = prefs.naming.captureName(
          date, target: target, display: CGDisplayBounds(id), content: content)
        let image = try await SCScreenshotManager.captureImage(
          contentFilter: filter, configuration: cfg)
        ScreenAccess.shared.captureSucceeded()
        let name = generateName()
        let anchor = CGRect(
          x: screen.frame.minX + region.minX, y: screen.frame.maxY - region.maxY,
          width: region.width, height: region.height)
        let area = RepeatArea.identity(id).map {
          RepeatArea(
            display: $0, size: screen.frame.size, scale: screen.backingScaleFactor, rect: region)
        }
        RepeatArea.last = area
        if automatic {
          do {
            guard let folder else { throw Failure("请在「截图 → 区域连续截图」中选择自动保存文件夹。") }
            let url = try await Task.detached(priority: .userInitiated) {
              try writeUniquePNG(image, name: name, directory: folder)
            }.value
            notice("已保存 " + String(url.lastPathComponent.prefix(54)))
            if selector == nil && NSApp.isActive { restore() }
            return
          } catch {
            pointoAlert("自动保存失败，请手动保存", error.localizedDescription)
          }
        }
        open(image, anchor: anchor, name: name, area: area, replacing: replacing) { ok in
          if !ok, let replacing { self.resumeCapture(replacing) }
        }
      } catch {
        if let replacing { resumeCapture(replacing) }
        if !ScreenAccess.shared.handleDenial(error) {
          pointoAlert("截图失败", error.localizedDescription)
        }
      }
    }
  }
}

extension AppController {
  func startDelay(_ seconds: Int, action: @escaping () -> Void) {
    cancelDelay()
    restore()
    var remaining = seconds
    let panel = NSPanel(
      contentRect: CGRect(x: 0, y: 0, width: 166, height: 36),
      styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = false
    panel.level = .popUpMenu
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    let button = NSButton(title: "", target: self, action: #selector(cancelDelay))
    button.bezelStyle = .rounded
    button.appearance = NSAppearance(named: .darkAqua)
    panel.contentView = button
    let r = activeScreen().visibleFrame
    panel.setFrameOrigin(CGPoint(x: r.midX - 83, y: r.maxY - 50))
    button.title = "\(remaining) 秒后截图 · 取消"
    panel.orderFrontRegardless()
    delayPanel = panel
    let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
      guard let self else {
        timer.invalidate()
        return
      }
      remaining -= 1
      if remaining > 0 {
        button.title = "\(remaining) 秒后截图 · 取消"
        return
      }
      self.cancelDelay()
      action()
    }
    delayTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }
  @objc func cancelDelay() {
    delayTimer?.invalidate()
    delayTimer = nil
    delayPanel?.orderOut(nil)
    delayPanel = nil
  }
}
