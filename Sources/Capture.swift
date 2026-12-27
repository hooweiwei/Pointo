import AppKit
import ScreenCaptureKit

final class SelectionView: NSView {
  var startPoint: NSPoint?
  var currentPoint: NSPoint?
  var onFinish: ((NSRect) -> Void)?
  var onCancel: (() -> Void)?

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    window?.makeFirstResponder(self)
  }

  var selectionRect: NSRect? {
    guard let s = startPoint, let c = currentPoint else { return nil }
    let r = NSRect(
      x: min(s.x, c.x), y: min(s.y, c.y), width: abs(s.x - c.x), height: abs(s.y - c.y))
    let clipped = r.intersection(bounds)
    return clipped.width < 4 || clipped.height < 4 ? nil : clipped
  }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.black.withAlphaComponent(0.35).setFill()
    let path = NSBezierPath(rect: bounds)
    if let r = selectionRect {
      path.append(NSBezierPath(rect: r))
      path.windingRule = .evenOdd
    }
    path.fill()
    if let r = selectionRect {
      ScreenshotOutline.color.setStroke()
      let border = NSBezierPath(rect: r)
      border.lineWidth = 2
      border.stroke()
      let label = "\(Int(r.width)) × \(Int(r.height))"
      let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12, weight: .medium),
        .foregroundColor: NSColor.white,
      ]
      (label as NSString).draw(
        at: NSPoint(x: r.minX, y: max(r.minY - 20, 4)), withAttributes: attrs)
    } else {
      let label = "拖动选择区域，松开确认，Esc 取消"
      let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 14, weight: .medium),
        .foregroundColor: NSColor.white,
      ]
      let size = (label as NSString).size(withAttributes: attrs)
      (label as NSString).draw(
        at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2),
        withAttributes: attrs)
    }
  }

  override func mouseDown(with event: NSEvent) {
    startPoint = convert(event.locationInWindow, from: nil)
    currentPoint = startPoint
    needsDisplay = true
  }
  override func mouseDragged(with event: NSEvent) {
    currentPoint = convert(event.locationInWindow, from: nil)
    needsDisplay = true
  }
  override func mouseUp(with event: NSEvent) {
    currentPoint = convert(event.locationInWindow, from: nil)
    if let r = selectionRect { onFinish?(r) } else { onCancel?() }
  }
  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53 {
      onCancel?()
    }  // Esc
    else if [36, 76].contains(event.keyCode) {  // Enter / 小键盘回车
      if let r = selectionRect { onFinish?(r) }
    } else {
      super.keyDown(with: event)
    }
  }
}

final class RegionSelector: NSObject {
  let window: NSWindow
  let view: SelectionView
  var onFinish: ((NSRect) -> Void)?
  var onCancel: (() -> Void)?

  init(screen: NSScreen) {
    view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
    window = KeyWindow(
      contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.backgroundColor = .clear
    window.isOpaque = false
    window.hasShadow = false
    window.level = .screenSaver
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    window.contentView = view
    super.init()
    view.onFinish = { [weak self] r in self?.finish(r) }
    view.onCancel = { [weak self] in self?.cancel() }
  }

  func begin() {
    NSCursor.crosshair.set()
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(view)
  }

  private func finish(_ r: NSRect) {
    let cb = onFinish
    NSCursor.arrow.set()
    window.orderOut(nil)
    cb?(r)
  }
  private func cancel() {
    let cb = onCancel
    NSCursor.arrow.set()
    window.orderOut(nil)
    cb?()
  }
}

// MARK: - 主控制器（菜单栏 + 热键 + 截图）

extension AppController {
  func capture() {
    guard CGPreflightScreenCaptureAccess() else {
      if CGRequestScreenCaptureAccess() == false,
        pointoAlert("框选需要屏幕录制权限", "也可以使用系统截屏，再从 Pointo 菜单手动打开图片。", ["打开系统设置", "取消"]) == 0
      {
        openSettings("Privacy_ScreenCapture")
      }
      return
    }
    let screen = activeScreen()
    let s = RegionSelector(screen: screen)
    selector = s
    s.onCancel = { [weak self] in
      self?.selector = nil
      self?.restore()
    }
    s.onFinish = { [weak self] region in
      guard let self else { return }
      self.selector = nil
      self.capturing = true
      Task { @MainActor in
        defer { self.capturing = false }
        do {
          let content = try await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: true)
          let number =
            screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
          guard let display = content.displays.first(where: { $0.displayID == number?.uint32Value })
          else { throw Failure("找不到当前显示器") }
          let omitted = content.applications.filter {
            $0.processID == ProcessInfo.processInfo.processIdentifier
          }
          let filter = SCContentFilter(
            display: display, excludingApplications: omitted, exceptingWindows: [])
          let cfg = SCStreamConfiguration()
          cfg.showsCursor = false
          cfg.sourceRect = region
          cfg.width = Int((region.width * screen.backingScaleFactor).rounded())
          cfg.height = Int((region.height * screen.backingScaleFactor).rounded())
          let image = try await SCScreenshotManager.captureImage(
            contentFilter: filter, configuration: cfg)
          let anchor = CGRect(
            x: screen.frame.minX + region.minX, y: screen.frame.maxY - region.maxY,
            width: region.width, height: region.height)
          self.open(image, anchor: anchor)
        } catch { pointoAlert("框选失败", error.localizedDescription) }
      }
    }
    NSApp.activate(ignoringOtherApps: true)
    s.begin()
  }
}
