import AVFoundation
import ScreenCaptureKit
import SwiftUI

extension AppController {
  func selectRecording(fullScreen: Bool, continuous: Bool = false) {
    guard video == nil, ScreenAccess.shared.canCapture() else { return }
    let screen = activeScreen()
    guard
      let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
        .uint32Value
    else {
      notice("找不到当前显示器", .warning)
      return
    }
    let prepare: (CaptureTarget) -> Void = { [weak self] target in
      guard let self else { return }
      self.selector = nil
      RecordingResult.dismiss()
      let session = RecordingSession(target: target, screen: screen, id: id, continuous: continuous)
      self.video = session
      session.present()
    }
    if fullScreen {
      prepare(.region(CGRect(origin: .zero, size: screen.frame.size)))
      return
    }
    let picker = selectionPicker(screen: screen, id: id, continuous: continuous)
    picker.onCancel = { [weak self] in
      self?.selector = nil
      self?.restore()
    }
    picker.onFinish = prepare
    selector = picker
    picker.begin()
  }
  func selectionPicker(screen: NSScreen, id: CGDirectDisplayID, continuous: Bool) -> RegionSelector {
    let picker = RegionSelector(screen: screen)
    picker.view.recording = true
    picker.view.continuous = continuous
    if continuous, let last = RepeatArea.last,
      last.matches(RepeatArea.identity(id), size: screen.frame.size, scale: screen.backingScaleFactor) {
      picker.view.previousRect = last.rect
    }
    picker.view.snapping = prefs.snapWindows
    picker.view.loadWindows = { SnapWindow.candidates(display: CGDisplayBounds(id)) }
    return picker
  }
}

final class RecordingSession: ObservableObject {
  enum Phase { case ready, authorizing, countdown, starting, live, pausing, paused, resuming, saving, ended }
  @Published private(set) var phase = Phase.ready
  @Published var options = RecordingOptions.load()
  @Published private var seconds = 0
  private(set) var target: CaptureTarget
  private let screen: NSScreen
  private let id: CGDirectDisplayID
  let continuous: Bool
  @Published private(set) var savedCount = 0
  @Published private(set) var savingShot = false
  private var lastShot: URL?
  private var closeAfterShot = false
  private let engine: RecordingChain
  let panel = ToolPanel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
    defer: false)
  private var outline: NSPanel?
  private var timer: Timer?
  private var job: Task<Void, Never>?
  private var discard = false
  private var file: URL?
  private var startedAt: TimeInterval?
  private var elapsedBeforePause: TimeInterval = 0
  var canStop: Bool { phase == .live || phase == .paused }
  var canTogglePause: Bool { canStop && !updating && (phase != .paused || !camera.starting) }
  var canConfigure: Bool { phase == .ready || canStop }
  var pauseLabel: String {
    if phase == .resuming || phase == .pausing { return statusText }
    return phase == .paused ? "继续录制" : "暂停录制"
  }
  var timeText: String { Self.duration(seconds) }
  var canCancel: Bool { canStop || [.ready, .authorizing, .countdown].contains(phase) }
  var mode: String {
    switch target {
    case .window: return "窗口录屏"
    case .region(let rect):
      return rect.size == screen.frame.size
        ? "全屏录屏" : "区域录屏 · \(Int(rect.width)) × \(Int(rect.height))"
    }
  }
  static func duration(_ value: Int) -> String {
    value < 3600
      ? String(format: "%02d:%02d", value / 60, value % 60)
      : String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
  }
  var statusText: String {
    switch phase {
    case .ready: return mode
    case .authorizing: return "正在检查麦克风权限…"
    case .countdown: return seconds > 0 ? "\(seconds) 秒后开始录制" : "正在准备录制…"
    case .starting: return "正在准备录制…"
    case .live: return timeText
    case .pausing: return "正在暂停…"
    case .paused: return "已暂停 · " + timeText
    case .resuming: return "正在继续录制…"
    case .saving: return discard ? "正在取消…" : "正在保存…"
    case .ended: return "录制已结束"
    }
  }

  init(target: CaptureTarget, screen: NSScreen, id: CGDirectDisplayID,
       engine: RecordingChain = RecordingChain(), continuous: Bool = false) {
    self.continuous = continuous
    self.engine = engine
    self.target = target
    self.screen = screen
    self.id = id
  }

  private var ink: NSPanel?
  private let canvas = RecordingCanvas()
  let camera = RecordingCamera()
  func toggleCamera() {
    guard canAnnotate, canConfigure else { return }
    camera.toggle(in: canvas, defaults: options.camera ?? CameraStyle())
  }
  private let border = RecordingBorder()
  private var follow: Timer?
  private var frame = CGRect.zero
  // Only the empty/non-empty transition changes the toolbar.
  @Published private(set) var hasMarks = false
  private(set) var marks: [RecordingMark] = []
  func addMark(_ mark: Mark) {
    let item = RecordingMark(mark)
    marks.append(item)
    canvas.setNeedsDisplay(item.area)
    if !hasMarks { hasMarks = true }
  }
  func undoMark() {
    guard let item = marks.popLast() else { return }
    canvas.setNeedsDisplay(item.area)
    if marks.isEmpty { hasMarks = false }
  }
  func clearMarks() {
    guard hasMarks else { return }
    marks.removeAll()
    canvas.needsDisplay = true
    hasMarks = false
  }
  @Published var tool: Tool? { didSet { updateInput() } }
  private var canAnnotate: Bool { ink != nil }
  var showingTools: Bool { panel.isVisible }
  var requiresStatus: Bool { canStop || [.pausing, .resuming, .saving].contains(phase) }
  private var handles: RecordingHandles?
  private var gesture: RecordingDrag?
  private var dragLayout: Timer?
  private var nextDragLayout: TimeInterval = 0
  private var dragInterval: TimeInterval = 0
  private var controlledWindow: RecordingWindow.Control?
  private var available = true
  private var useNativeHandles = false
  private var editable: Bool { phase == .ready && canAnnotate && tool == nil && available }

  private let dimensions = NSTextField(labelWithString: "")
  private let switcher = NSButton()
  private var badges = [NSPanel]()
  let toolbarPosition = ToolbarPosition()
  private var keyMonitor: Any?
  private var hintMonitor: Any?
  private var hideHint: DispatchWorkItem?
  @Published private(set) var shortcuts = false
  @Published private(set) var updating = false
  @Published private(set) var ratioName = ""
  private var full: Bool {
    if case .region = target { return frame == screen.frame }
    return false
  }
  private func setupBadges() {
    switcher.target = self
    switcher.action = #selector(switchMode)
    switcher.isBordered = false
    dimensions.alignment = .center
    dimensions.textColor = .white
    for view: NSView in [dimensions, switcher] {
      let host = NSView()
      host.wantsLayer = true
      host.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.82).cgColor
      host.layer?.cornerRadius = 6
      host.appearance = NSAppearance(named: .darkAqua)
      host.addSubview(view)
      let badge = overlay(host)
      badge.ignoresMouseEvents = view === dimensions
      badge.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue)
      badges.append(badge)
    }
  }

  static func acceptsSnapshotKey(_ event: NSEvent, phase: Phase, typing: Bool) -> Bool {
    event.keyCode == 49 && !typing && (phase == .ready || phase == .live)
      && event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
  }

  private func monitorRecordingKeys() {
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, self.panel.isKeyWindow || self.ink?.isKeyWindow == true,
        NSApp.modalWindow == nil,
        event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
      else { return event }
      if self.panel.isVisible
        && Self.acceptsSnapshotKey(
          event, phase: self.phase,
          typing: NSApp.keyWindow?.firstResponder is NSTextView)
      {
        if !event.isARepeat { self.snapshot() }
        return nil
      }
      guard self.phase == .ready else { return event }
      if event.keyCode == 3 {
        if !event.isARepeat { self.switchMode() }
        return nil
      }
      if event.keyCode == 53 {
        self.cancel()
        return nil
      }
      return event
    }
  }
  private func removeSelectionControls() {
    endDrag()
    handles?.hide()
    handles = nil
    badges.forEach { $0.orderOut(nil) }
    badges.removeAll()
  }
  private func positionBadges(_ visible: CGRect) {
    guard phase == .ready, badges.count == 2 else { return }
    let size = continuous
      ? CGSize(width: frame.width * screen.backingScaleFactor, height: frame.height * screen.backingScaleFactor)
      : (try? RecordingSource.pixels(
        frame.size, scale: screen.backingScaleFactor, quality: options.quality)) ?? frame.size
    let aspect = frame.width / max(frame.height, 1)
    let ratio = RecordingLayout.ratios.first { abs(aspect - CGFloat($0.0) / CGFloat($0.1)) < 0.001 }
    let label = ratio.map { "\($0.0):\($0.1)" } ?? String(format: "%.2f:1", aspect)
    if ratioName != label { ratioName = label }
    var prefix = ""
    if case .window = target {
      prefix = continuous ? "仅此窗口  ·  " : "仅此窗口 · 开录后固定取景  ·  "
    }
    let caption = prefix + "\(Int(size.width)) × \(Int(size.height))  ·  \(label)"
    if dimensions.stringValue != caption { dimensions.stringValue = caption }
    let action = continuous ? "截图" : "录屏"
    let title = (full ? "切换为框选或窗口" : "切换为全屏") + action + "  F"
    if switcher.title != title { switcher.title = title }
    let labelSize = dimensions.intrinsicContentSize
    let buttonSize = switcher.intrinsicContentSize
    let w = labelSize.width + 18
    let r = buttonSize.width + 18
    let x = min(max(visible.minX, frame.minX), visible.maxX - w - r - 8)
    let y = min(visible.maxY - 28, max(visible.minY, frame.maxY + 7))
    for (i, v, width, left) in [
      (0, dimensions as NSControl, w, x),
      (1, switcher as NSControl, r, min(visible.maxX - r, max(x + w + 8, frame.maxX - r))),
    ] {
      let badge = badges[i]
      badge.place(at: CGRect(x: left, y: y, width: width, height: 24))
      let height = i == 0 ? labelSize.height : buttonSize.height
      let rect = CGRect(x: 4, y: (24 - height) / 2, width: width - 8, height: height)
      if v.frame != rect { v.frame = rect }
      if !badge.isVisible { badge.orderFrontRegardless() }
    }
  }
  @objc func switchMode() {
    guard phase == .ready, !savingShot, controller.selector == nil else { return }
    if full {
      reselect()
    } else {
      replaceSelection(.region(CGRect(origin: .zero, size: screen.frame.size)))
    }
  }

  func beginDrag(_ edges: Set<CGRectEdge>, at point: CGPoint) {
    guard editable, !edges.isEmpty || !full else { return }
    var guides = [CGRect]()
    if case .region = target {
      guides = [screen.frame] + SnapWindow.candidates(display: CGDisplayBounds(id)).map {
        screenRect($0.frame)
      }
    }
    nextDragLayout = 0
    dragInterval = 1 / Double(max(60, screen.maximumFramesPerSecond))
    gesture = RecordingDrag(frame: frame, start: point, edges: edges, guides: guides)
    handles?.setDragging(true)
  }

  func drag(to point: CGPoint, bypass: Bool) {
    guard editable, var drag = gesture else { return }
    let next = drag.update(point, in: screen.frame, bypass: bypass)
    gesture = drag
    border.snapped = Set(drag.snapped.keys)
    apply(next, resizing: !drag.edges.isEmpty)
  }

  func endDrag() {
    gesture = nil
    if let pending = dragLayout {
      pending.invalidate()
      dragLayout = nil
      if phase == .ready { layout() }
    }
    controlledWindow = nil
    border.snapped = []
    handles?.setDragging(false)
  }

  private func apply(_ next: CGRect, resizing: Bool) {
    guard next != frame else { return }
    switch target {
    case .region:
      syncRegion(next)
    case .window(let choice):
      do {
        let control: RecordingWindow.Control
        if let controlledWindow {
          control = controlledWindow
        } else {
          guard let window = RecordingWindow.lookup(choice.id) else {
            throw Failure("找不到所选窗口。")
          }
          control = try window.resolve()
          if gesture != nil { controlledWindow = control }
        }
        try control.apply(next, resizing: resizing)
      } catch {
        endDrag()
        notice(error.localizedDescription, .warning)
      }
      // The application may enforce a minimum size or constrain its position.
      track(choice.id)
    }
  }

  func proportion(_ ratio: (Int, Int)) {
    guard editable else { return }
    let next = RecordingLayout.fit(frame, in: screen.frame, ratio: ratio)
    guard min(next.width, next.height) >= 16 else {
      notice("请将选区向左移动或放大", .warning)
      return
    }
    apply(next, resizing: true)
  }
  private func screenRect(_ rect: CGRect) -> CGRect {
    CGRect(x: screen.frame.minX + rect.minX, y: screen.frame.maxY - rect.maxY,
           width: rect.width, height: rect.height)
  }

  private func syncRegion(_ next: CGRect) {
    frame = next
    let rect = CGRect(x: frame.minX - screen.frame.minX, y: screen.frame.maxY - frame.maxY,
                      width: frame.width, height: frame.height)
    switch target {
    case .window(let window):
      target = .window(SnapWindow(id: window.id, frame: rect))
    case .region:
      target = .region(rect)
    }
    // Update the capture target on every event. Move the overlay windows only
    // once per display interval, including a trailing update if the pointer stops.
    if gesture != nil, case .region = target {
      let now = ProcessInfo.processInfo.systemUptime
      if now < nextDragLayout {
        if dragLayout == nil {
          let timer = Timer(timeInterval: nextDragLayout - now, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.dragLayout = nil
            self.nextDragLayout = ProcessInfo.processInfo.systemUptime + self.dragInterval
            self.layout()
          }
          dragLayout = timer
          RunLoop.main.add(timer, forMode: .common)
        }
        return
      }
      dragLayout?.invalidate()
      dragLayout = nil
      nextDragLayout = now + dragInterval
    }
    layout()
  }

  #if CHECKS
    var snapshotFixture: CGImage?
  #endif

  @MainActor private func captureShot(
    _ selection: CaptureTarget, windows: [NSPanel], layer: CGWindowID?
  ) async throws -> (CGImage, String) {
    #if CHECKS
      if let snapshotFixture { return (snapshotFixture, "fixture.png") }
    #endif
    let source = try await RecordingSource.resolve(
      selection, screen: screen, displayID: id, panels: windows, ink: layer,
      naming: continuous ? controller.prefs.naming : nil)
    let config = SCStreamConfiguration()
    config.width = Int(source.size.width * CGFloat(source.filter.pointPixelScale))
    config.height = Int(source.size.height * CGFloat(source.filter.pointPixelScale))
    if let region = source.region {
      config.sourceRect = region
    } else {
      config.ignoreShadowsSingleWindow = true
    }
    config.showsCursor = false
    let image = try await SCScreenshotManager.captureImage(
      contentFilter: source.filter, configuration: config)
    let name = source.shotName?() ?? makeName()
    return (image, name)
  }

  func snapshot() {
    guard phase == .ready || phase == .live else { return }
    if phase == .ready, case .window(let window) = target {
      track(window.id)
      guard available else { notice("所选窗口已不可见，请重新选择。", .warning); return }
    }
    let selection = target
    if continuous {
      guard !savingShot else { notice("上一张仍在保存，本次未截图"); return }
      savingShot = true
    }
    let folder = continuous ? shotFolder : options.folder
    let create = continuous ? controller.prefs.repeatFolder == nil : options.directory == nil
    let windows = [panel, outline, camera.controls].compactMap { $0 } + badges + (handles?.panels ?? [])
    let layer = ink.flatMap { CGWindowID(exactly: $0.windowNumber) }
    Task { @MainActor in
      defer {
        if continuous {
          savingShot = false
          if closeAfterShot { cancel() }
        }
      }
      do {
        let (image, name) = try await captureShot(selection, windows: windows, layer: layer)
        let url = try await Task.detached {
          if create {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
          }
          return try writeUniquePNG(image, name: name, directory: folder)
        }.value
        if continuous {
          lastShot = url
          savedCount += 1
          outline?.alphaValue = 0.25
          NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.18
            outline?.animator().alphaValue = 1
          }, completionHandler: nil)
        } else {
          notice("快照已保存到 " + url.path, .success)
        }
      } catch {
        closeAfterShot = false
        notice((continuous ? "截图未保存：" : "快照失败：") + error.localizedDescription, .warning)
      }
    }
  }

  func toggle(_ key: WritableKeyPath<RecordingOptions, Bool>) {
    guard !updating, canConfigure else { return }
    var next = options
    next[keyPath: key].toggle()
    let current = phase
    if current == .ready || (current == .paused && !(next.microphone && !options.microphone)) {
      options = next
      return
    }
    updating = true
    Task { @MainActor in
      defer { updating = false }
      do {
        if next.microphone && !options.microphone {
          try await checkMicrophone(next)
        }
        guard phase == current else { return }
        if current == .live { try await engine.update(next) }
        if phase == current { options = next }
      } catch { if phase == current { notice("无法切换：" + error.localizedDescription, .warning) } }
    }
  }
  func toggleKeys() {
    guard canConfigure, canAnnotate else { return }
    if !shortcuts && !AXIsProcessTrusted() {
      if pointoAlert("录制快捷键？", "需要辅助功能权限。只显示带 ⌘ 或 ⌃ 的组合键，不显示普通打字。授权后请点击工具栏的「录制快捷键」。", ["前往设置", "取消"]) == 0
      {
        openSettings("Privacy_Accessibility")
      }
      return
    }
    shortcuts.toggle()
    updateKeys()
  }
  private func updateKeys() {
    if let hintMonitor {
      NSEvent.removeMonitor(hintMonitor)
      self.hintMonitor = nil
    }
    hideHint?.cancel()
    canvas.hint = ""
    guard phase == .live, shortcuts, canAnnotate else { return }
    hintMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self, self.phase == .live, self.shortcuts, !event.isARepeat,
        !event.modifierFlags.intersection([.command, .control]).isEmpty
      else { return }
      let label = chord(event)
      guard !label.isEmpty else { return }
      self.canvas.hint = label
      self.hideHint?.cancel()
      let work = DispatchWorkItem { [weak self] in self?.canvas.hint = "" }
      self.hideHint = work
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }
  }

  private func overlay(_ view: NSView) -> NSPanel {
    let window = ToolPanel(
      contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
      backing: .buffered, defer: false)
    window.hasShadow = false
    window.backgroundColor = .clear
    window.isOpaque = false
    window.ignoresMouseEvents = true
    window.hidesOnDeactivate = false
    window.level = .floating
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    window.contentView = view
    return window
  }

  func present() {
    panel.isReleasedWhenClosed = false
    panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
    panel.acceptsMouseMovedEvents = true
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.backgroundColor = .clear
    panel.isOpaque = false
    outline = overlay(border)
    outline?.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)
    canvas.session = self
    ink = overlay(canvas)
    configureTarget(target)
    handles = RecordingHandles(session: self, overlay: overlay)
    setupBadges()
    monitorRecordingKeys()
    installToolbar()
    layout()
    updateInput()
    ink?.orderFrontRegardless()
    outline?.orderFrontRegardless()
    panel.makeKeyAndOrderFront(nil)
    guard !continuous else { return }
    if options.shortcutsEnabled { toggleKeys() }
    if options.cameraEnabled { toggleCamera() }
  }

  private func configureTarget(_ selection: CaptureTarget) {
    follow?.invalidate()
    follow = nil
    available = true
    useNativeHandles = false
    target = selection
    switch target {
    case .region(let rect):
      frame = screenRect(rect)
    case .window(let choice):
      // Let the target app receive native resize hits when Pointo cannot drive it via AX.
      useNativeHandles = NSApp.window(withWindowNumber: Int(choice.id)) == nil && !AXIsProcessTrusted()
      let rect = choice.frame.intersection(CGRect(origin: .zero, size: screen.frame.size))
      target = .window(SnapWindow(id: choice.id, frame: rect))
      frame = screenRect(rect)
      let watcher = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in
        self?.track(choice.id)
      }
      follow = watcher
      RunLoop.main.add(watcher, forMode: .common)
    }
  }

  private func replaceSelection(_ selection: CaptureTarget) {
    endDrag()
    configureTarget(selection)
    layout()
    camera.controls?.orderFrontRegardless()
    ink?.orderFrontRegardless()
    outline?.orderFrontRegardless()
    panel.makeKeyAndOrderFront(nil)
  }

  private func track(_ windowID: CGWindowID) {
    guard let window = RecordingWindow.lookup(windowID),
      case let visible = RecordingWindow.flip(window.bounds).intersection(screen.frame),
      !visible.isEmpty else {
      if available {
        available = false
        endDrag()
        outline?.orderOut(nil)
        handles?.hide()
        badges.forEach { $0.orderOut(nil) }
      }
      return
    }
    let restored = !available
    available = true
    if visible != frame || restored { syncRegion(visible) }
    if restored { outline?.orderFrontRegardless() }
  }

  private func layoutHandles() {
    guard editable else { handles?.hide(); return }
    handles?.layout(frame, screen: screen, movable: !full, avoiding: badges.map(\.frame),
                    native: useNativeHandles)
  }

  private var readyToolbarSize: CGSize?
  private func installToolbar() {
    readyToolbarSize = nil
    let host = NSHostingView(rootView: RecordingControls(session: self))
    host.sizingOptions = [.intrinsicContentSize]
    panel.contentView = host
  }

  func layout() {
    ink?.place(at: frame)
    camera.layout()
    outline?.place(at: frame.insetBy(dx: -7, dy: -7))
    ink?.invalidateCursorRects(for: canvas)
    let display =
      NSScreen.screens.max {
        let a = $0.frame.intersection(frame)
        let b = $1.frame.intersection(frame)
        return a.width * a.height < b.width * b.height
      } ?? screen
    if available { positionBadges(display.visibleFrame) }
    layoutHandles()
    // Ready controls have fixed widths. Re-measure when replacing the hosting view.
    let size: CGSize
    if phase == .ready, let readyToolbarSize {
      size = readyToolbarSize
    } else {
      size = panel.contentView?.fittingSize ?? .zero
      if phase == .ready && size.width > 0 && size.height > 0 { readyToolbarSize = size }
    }
    if phase == .countdown || phase == .authorizing {
      panel.place(at: CGRect(
        x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
        width: size.width, height: size.height))
      return
    }
    let automatic = RecordingLayout.toolbar(for: frame, size: size, screen: display.visibleFrame)
    panel.place(at: toolbarPosition.frame(default: automatic))
  }

  private func updateInput() {
    ink?.ignoresMouseEvents = tool == nil
    if !editable { endDrag() }
    if !frame.isEmpty { layoutHandles() }
    canvas.endText()
    canvas.reset()
    ink?.invalidateCursorRects(for: canvas)
  }

  func toggleTools() {
    guard canStop else { return }
    tool = nil
    if panel.isVisible {
      panel.orderOut(nil)
    } else {
      layout()
      panel.makeKeyAndOrderFront(nil)
    }
  }

  @MainActor private func checkMicrophone(_ options: RecordingOptions) async throws {
    let granted = await AVCaptureDevice.requestAccess(for: .audio)
    try Task.checkCancellation()
    guard granted else { throw Failure("请在系统设置中允许 Pointo 使用麦克风，或关闭麦克风后重试。") }
    guard
      options.device.isEmpty
        ? AVCaptureDevice.default(for: .audio) != nil
        : options.devices.contains(where: { $0.uniqueID == options.device })
    else {
      throw Failure("麦克风不可用，请检查「设置 → 录屏 → 声音」中的设备。")
    }
  }

  func begin() {
    guard !continuous, phase == .ready, !camera.starting else { return }
    removeSelectionControls()
    phase = options.microphone ? .authorizing : .countdown
    tool = nil
    seconds = options.delay
    installToolbar()
    layout()
    job = Task { @MainActor in
      do {
        if options.microphone {
          try await checkMicrophone(options)
        }
        try Task.checkCancellation()
        phase = .countdown
        installToolbar()
        layout()
        while seconds > 0 {
          try await Task.sleep(for: .seconds(1))
          seconds -= 1
          layout()
        }
        // SCRecordingOutput ends when its stream configuration changes.
        follow?.invalidate()
        if case .window(let choice) = target {
          track(choice.id)
          guard available else { throw Failure("所选窗口已不可见，请重新选择。") }
        }
        let source = try await RecordingSource.resolve(
          target, screen: screen, displayID: id, panels: [panel, outline, camera.controls].compactMap { $0 },
          ink: ink.flatMap { CGWindowID(exactly: $0.windowNumber) })
        try Task.checkCancellation()
        let url = try Self.destination(in: options.folder, create: options.directory == nil)
        try await start(source, file: url)
      } catch {
        if phase != .ended { finish(error) }
      }
    }
  }

  @MainActor func start(_ source: RecordingSource, file url: URL) async throws {
    guard phase == .countdown || phase == .ready else { return }
    removeSelectionControls()
    follow?.invalidate()
    phase = .starting
    tool = nil
    panel.orderOut(nil)
    file = url
    engine.started = { [weak self] in self?.didStart() }
    engine.paused = { [weak self] in self?.didPause() }
    engine.resumed = { [weak self] in self?.didResume() }
    engine.completed = { [weak self] error in self?.finish(error) }
    try await engine.start(source, options: options, file: url)
  }

  static func destination(in folder: URL, create: Bool) throws -> URL {
    let fm = FileManager.default
    if create { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
    var directory: ObjCBool = false
    guard fm.fileExists(atPath: folder.path, isDirectory: &directory), directory.boolValue,
      fm.isWritableFile(atPath: folder.path)
    else {
      throw Failure("录屏文件夹不可写，请在「录屏」重新选择。")
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd_HHmmss"
    let name = "Recording_" + formatter.string(from: Date())
    var url = folder.appendingPathComponent(name + ".mp4")
    while fm.fileExists(atPath: url.path) {
      url = folder.appendingPathComponent(name + "_" + UUID().uuidString.prefix(6) + ".mp4")
    }
    return url
  }

  #if CHECKS
    // Exercise the live controls without screen access or a media stream.
    func previewLiveToolbar(seconds: Int) {
      phase = .live
      self.seconds = seconds
      removeSelectionControls()
      installToolbar()
      layout()
    }
    func dismissPreview() { finish(nil) }
  #endif

  private func didStart() {
    guard phase == .starting else { return }
    ScreenAccess.shared.captureSucceeded()
    phase = .live
    installToolbar()
    updateKeys()
    layout()
    panel.makeKeyAndOrderFront(nil)
    if options.hideBorder == true {
      outline?.orderOut(nil)
      outline = nil
    } else {
      border.live = true
    }
    controller.status?.isVisible = true
    controller.status?.button?.imagePosition = .imageLeading
    controller.status?.button?.toolTip = "Pointo · 停止录屏或标注"
    seconds = 0
    startClock()
  }

  func togglePause() {
    guard canTogglePause else { return }
    if phase == .live {
      phase = .pausing
      // The video-only preview stays live while the recording stream is stopped.
      if let startedAt { elapsedBeforePause += ProcessInfo.processInfo.systemUptime - startedAt }
      startedAt = nil
      timer?.invalidate()
      timer = nil
      seconds = Int(elapsedBeforePause)
      tool = nil
      updateKeys()
      controller.status?.button?.title = " 正在暂停…"
      Task { @MainActor in engine.pause() }
    } else {
      phase = .resuming
      controller.status?.button?.title = " 正在继续…"
      Task { @MainActor in
        guard phase == .resuming else { return }
        await engine.resume(options)
      }
    }
  }

  private func didPause() {
    guard phase == .pausing else { return }
    phase = .paused
    border.paused = true
    controller.status?.button?.toolTip = "Pointo · 已暂停，可继续录制或保存"
    let title = NSMutableAttributedString(string: " Ⅱ ", attributes: [
      .foregroundColor: NSColor.systemOrange, .font: NSFont.boldSystemFont(ofSize: 13)])
    title.append(NSAttributedString(string: timeText, attributes: [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
      .foregroundColor: NSColor.labelColor]))
    controller.status?.button?.attributedTitle = title
  }

  private func didResume() {
    guard phase == .resuming else { return }
    phase = .live
    border.paused = false
    controller.status?.button?.toolTip = "Pointo · 停止录屏或标注"
    updateKeys()
    startClock()
  }

  private func startClock() {
    startedAt = ProcessInfo.processInfo.systemUptime
    tick()
    let clock = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
    timer = clock
    RunLoop.main.add(clock, forMode: .common)
  }

  private func tick() {
    guard phase == .live, let startedAt else { return }
    let elapsed = Int(elapsedBeforePause + (ProcessInfo.processInfo.systemUptime - startedAt))
    if elapsed == seconds && controller.status?.button?.title == " ● " + statusText { return }
    seconds = elapsed
    let title = NSMutableAttributedString(
      string: " ● ",
      attributes: [
        .foregroundColor: NSColor.systemRed, .font: NSFont.systemFont(ofSize: 12),
      ])
    title.append(
      NSAttributedString(
        string: statusText,
        attributes: [
          .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
          .foregroundColor: NSColor.labelColor,
        ]))
    controller.status?.button?.attributedTitle = title
  }

  func stop() {
    guard canStop else { return }
    phase = .saving
    camera.shutdown()
    updateKeys()
    tool = nil
    panel.orderOut(nil)
    timer?.invalidate()
    controller.status?.button?.title = " 保存中"
    Task { @MainActor in await engine.stop(discard: discard) }
  }

  func cancel() {
    guard canCancel else { return }
    if savingShot { closeAfterShot = true; return }
    if canStop {
      guard pointoAlert("取消录制？", "停止录制并将本次视频移到废纸篓。", ["取消录制", phase == .paused ? "保持暂停" : "继续录制"]) == 0,
        canStop
      else { return }
      discard = true
      stop()
    } else {
      job?.cancel()
      discard = true
      finish(nil)
    }
  }

  private func finish(_ error: Error?) {
    guard phase != .ended else { return }
    phase = .ended
    camera.shutdown()
    if let keyMonitor {
      NSEvent.removeMonitor(keyMonitor)
      self.keyMonitor = nil
    }
    removeSelectionControls()
    updateKeys()
    follow?.invalidate()
    ink?.orderOut(nil)
    ink = nil
    timer?.invalidate()
    outline?.orderOut(nil)
    outline = nil
    panel.orderOut(nil)
    panel.contentView = nil
    controller.status?.button?.title = ""
    controller.status?.button?.imagePosition = .imageOnly
    controller.status?.button?.toolTip = "Pointo · 拖入一张图片开始标注"
    controller.status?.isVisible = !controller.prefs.hidden
    if controller.video === self { controller.video = nil }
    if continuous, let lastShot {
      Notice.shared.present("已保存 \(savedCount) 张截图", kind: .success, editor: nil,
                            anchor: nil, reveal: lastShot)
    }
    if let error {
      if !ScreenAccess.shared.handleDenial(error) {
        var detail = error.localizedDescription
        if let file, FileManager.default.fileExists(atPath: file.path) {
          detail += "\n未完成的文件保留在 " + file.path
        }
        pointoAlert("录屏未完成", detail)
      }
      return
    }
    guard let file else { return }
    if discard {
      do { try FileManager.default.trashItem(at: file, resultingItemURL: nil) } catch {
        pointoAlert("无法移到废纸篓", "录屏仍保存在 " + file.path)
      }
      return
    }
    guard let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 else {
      pointoAlert("未生成可用的录屏", file.path)
      return
    }
    if options.preview {
      RecordingResult.show(file, screen: screen)
    } else {
      notice("已保存 " + file.lastPathComponent, .success)
    }
    let current = RecordingOptions.load()
    if !options.automaticID.isEmpty, options.automaticID == current.automaticID,
      options.automaticName == current.automaticName
    {
      let item = Flow(id: options.automaticID, name: options.automaticName)
      Task { @MainActor in VideoFlow.run(item, file: file, automatic: true) }
    }
  }
}

extension RecordingSession {
  static var defaultShotFolder: URL {
    FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Pointo", isDirectory: true)
  }

  var shotFolder: URL { controller.prefs.repeatFolder ?? Self.defaultShotFolder }

  func chooseShotFolder() {
    guard continuous, !savingShot else { return }
    let picker = NSOpenPanel()
    picker.canChooseDirectories = true
    picker.canChooseFiles = false
    picker.canCreateDirectories = true
    picker.directoryURL = shotFolder
    picker.prompt = "选择"
    if picker.runModal() == .OK, let url = picker.url {
      controller.prefs.repeatFolder = url
    }
    panel.makeKeyAndOrderFront(nil)
  }

  func reselect() {
    guard phase == .ready, !savingShot, controller.selector == nil else { return }
    follow?.invalidate()
    endDrag()
    handles?.hide()
    badges.forEach { $0.orderOut(nil) }
    outline?.orderOut(nil)
    ink?.orderOut(nil)
    panel.orderOut(nil)
    camera.controls?.orderOut(nil)
    let picker = controller.selectionPicker(screen: screen, id: id, continuous: continuous)
    let resume: (CaptureTarget) -> Void = { [weak self] selection in
      controller.selector = nil
      self?.replaceSelection(selection)
    }
    picker.onCancel = { [target] in resume(target) }
    picker.onFinish = resume
    controller.selector = picker
    picker.begin()
  }
}
