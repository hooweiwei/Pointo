import AppKit
import ScreenCaptureKit

// The editor keeps keyboard focus. These panels consume only the picking gesture.
private final class PickerSurface: NSView {
  weak var picker: DesktopPicker?
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [
          .activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .cursorUpdate,
        ],
        owner: self))
  }
  override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
  override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
  override func mouseExited(with event: NSEvent) { picker?.pause() }
  override func mouseMoved(with event: NSEvent) {
    guard let window else { return }
    picker?.pick(window.convertPoint(toScreen: event.locationInWindow), lock: false)
  }
  override func mouseDown(with event: NSEvent) {
    guard let window else { return }
    picker?.pick(window.convertPoint(toScreen: event.locationInWindow), lock: true)
  }
  override func rightMouseDown(with event: NSEvent) { picker?.cancel() }
}

final class DesktopPicker {
  private weak var editor: Editor?
  private var panels: [NSPanel] = []
  private var filters: [CGDirectDisplayID: SCContentFilter] = [:]
  private var task: Task<Void, Never>?
  private var pending: CGPoint?
  private var readingDesktop = false
  private var locking = false
  private let previous: Tool
  init(_ editor: Editor, previous: Tool) {
    self.editor = editor
    self.previous = previous
  }

  func start() {
    guard let editor else { return }
    for screen in NSScreen.screens {
      let panel = NSPanel(
        contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false)
      panel.becomesKeyOnlyIfNeeded = true
      panel.isOpaque = false
      panel.backgroundColor = NSColor.black.withAlphaComponent(0.001)
      panel.hasShadow = false
      panel.level = .screenSaver
      panel.collectionBehavior = [.fullScreenAuxiliary, .stationary]
      panel.acceptsMouseMovedEvents = true
      let surface = PickerSurface(frame: CGRect(origin: .zero, size: screen.frame.size))
      surface.picker = self
      panel.contentView = surface
      panel.orderFrontRegardless()
      panels.append(panel)
    }
    editor.paletteWindow.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
    editor.paletteWindow.orderFrontRegardless()
    pick(NSEvent.mouseLocation, lock: false)
  }

  func pause() {
    guard !locking else { return }
    pending = nil
    readingDesktop = false
    editor?.loupe?.orderOut(nil)
    NSCursor.arrow.set()
  }

  func stop() {
    task?.cancel()
    pending = nil
    panels.forEach { $0.orderOut(nil) }
    panels.removeAll()
    editor?.paletteWindow.level = .floating
    editor?.loupe?.orderOut(nil)
    editor?.loupe?.level = .floating
    editor?.desktopPicker = nil
    editor = nil
    NSCursor.arrow.set()
  }

  func cancel() {
    let owner = editor
    stop()
    if previous != .picker { owner?.choose(previous) }
  }

  func pick(_ point: CGPoint, lock: Bool) {
    guard let editor, !locking else { return }
    if editor.paletteWindow.frame.contains(point) {
      pause()
      return
    }
    NSCursor.crosshair.set()
    let local = editor.canvas.convert(editor.window.convertPoint(fromScreen: point), from: nil)
    if editor.canvas.bounds.contains(local) {
      readingDesktop = false
      pending = nil
      if lock { stop() }
      editor.sample(editor.imagePoint(local), lock: lock)
      return
    }
    readingDesktop = true
    locking = lock
    pending = point
    // Coalesce motion while a tile is being read. A click always gets its own final read.
    guard task == nil else { return }
    task = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { task = nil }
      while let target = pending, !Task.isCancelled {
        pending = nil
        do {
          let rgb = try await read(target)
          try Task.checkCancellation()
          guard let editor = self.editor, readingDesktop else { return }
          if locking && pending != nil { continue }
          if locking {
            stop()
            editor.sampled = rgb
            editor.refreshToolbar()
          } else {
            editor.preview(rgb)
          }
        } catch {
          guard !Task.isCancelled, readingDesktop else { return }
          notice("当前仅可在画布内取色，请检查录屏权限", .warning, on: self.editor)
          stop()
          return
        }
      }
    }
  }

  static func tile(_ point: CGPoint, in frame: CGRect) -> CGRect {
    CGRect(
      x: min(max(0, floor(point.x - frame.minX) - 16), frame.width - 32),
      y: min(max(0, floor(frame.maxY - point.y) - 16), frame.height - 32),
      width: 32, height: 32)
  }

  @MainActor private func read(_ point: CGPoint) async throws -> RGB {
    if testing { return RGB("#4381FE") }
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }),
      let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
        .uint32Value,
      filters[id] != nil || CGPreflightScreenCaptureAccess()
    else { throw Failure("无法读取屏幕") }
    if filters[id] == nil {
      let content = try await SCShareableContent.excludingDesktopWindows(
        false, onScreenWindowsOnly: true)
      try Task.checkCancellation()
      guard let display = content.displays.first(where: { $0.displayID == id }) else {
        throw Failure("找不到显示器")
      }
      filters[id] = CaptureWindows.filter(display, content: content)
    }
    let rect = Self.tile(point, in: screen.frame)
    let scale = screen.backingScaleFactor
    let config = SCStreamConfiguration()
    config.sourceRect = rect
    config.width = Int(rect.width * scale)
    config.height = Int(rect.height * scale)
    config.showsCursor = false
    let image = try await SCScreenshotManager.captureImage(
      contentFilter: filters[id]!, configuration: config)
    guard
      let rgb = sampleRGB(
        image,
        x: Int((point.x - screen.frame.minX - rect.minX) * scale),
        y: Int((screen.frame.maxY - point.y - rect.minY) * scale))
    else { throw Failure("无法读取颜色") }
    return rgb
  }
}
