import AVFoundation
import AppKit

struct CameraStyle: Codable, Equatable {
  var device = ""
  var size = 180
  var square = false
  var mirror = true
  var lowPower: Bool?
  var targetFPS: Int32 { lowPower == true ? 15 : 30 }
  var preset: AVCaptureSession.Preset { lowPower == true ? .vga640x480 : .hd1280x720 }

  static let sizes = [120, 180, 240]
  static func devices() -> [AVCaptureDevice] {
    AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
      mediaType: .video, position: .unspecified).devices
  }

  // Normalized travel keeps the chosen corner when resizing the recording region.
  func rect(in bounds: CGRect, anchor: CGPoint) -> CGRect {
    let inset = min(16, min(bounds.width, bounds.height) / 10)
    let side = floor(min(CGFloat(size), min(bounds.width, bounds.height) - 2 * inset))
    let travel = bounds.insetBy(dx: inset, dy: inset)
    return CGRect(x: (travel.minX + (travel.width - side) * anchor.x).rounded(),
      y: (travel.minY + (travel.height - side) * anchor.y).rounded(), width: side, height: side)
  }

  func anchor(for origin: CGPoint, in bounds: CGRect, snap: Bool) -> CGPoint {
    let lo = rect(in: bounds, anchor: .zero)
    let hi = rect(in: bounds, anchor: CGPoint(x: 1, y: 1))
    func fraction(_ value: CGFloat, _ start: CGFloat, _ end: CGFloat) -> CGFloat {
      guard end > start else { return 1 }
      let offset = value - start
      let range = end - start
      if snap && min(offset, range - offset) < 14 { return offset < range / 2 ? 0 : 1 }
      return max(0, min(1, offset / range))
    }
    return CGPoint(x: fraction(origin.x, lo.minX, hi.minX), y: fraction(origin.y, lo.minY, hi.minY))
  }
}

// All blocking capture operations are serialized, including rapid off/on and pause/resume.
private final class CameraSource {
  private static let queue = DispatchQueue(label: "Pointo.camera", qos: .userInitiated)
  private let session = AVCaptureSession()
  private var observers: [NSObjectProtocol] = []
  private var restoreRate: (() -> Void)?

  // Never force an unsupported duration on an external or variable-rate device.
  private func limitRate(_ fps: Int32, on device: AVCaptureDevice) {
    guard (try? device.lockForConfiguration()) != nil else { return }
    defer { device.unlockForConfiguration() }
    let target = CMTime(value: 1, timescale: fps)
    let format = device.activeFormat
    let previous = device.activeVideoMinFrameDuration
    guard !device.isAutoVideoFrameRateEnabled, previous.isNumeric, previous < target,
      device.activeVideoMaxFrameDuration >= target,
      format.videoSupportedFrameRateRanges.contains(where: {
        $0.minFrameDuration <= target && target <= $0.maxFrameDuration
      }) else { return }
    device.activeVideoMinFrameDuration = target
    restoreRate = {
      guard device.isConnected, (try? device.lockForConfiguration()) != nil else { return }
      defer { device.unlockForConfiguration() }
      guard !device.isAutoVideoFrameRateEnabled, device.activeFormat === format,
        device.activeVideoMinFrameDuration == target else { return }
      device.activeVideoMinFrameDuration = previous
    }
  }

  func start(_ style: CameraStyle, completion: @escaping (Result<AVCaptureVideoPreviewLayer, Error>) -> Void) {
    Self.queue.async { [self] in
      do {
        let selected = style.device.isEmpty ? AVCaptureDevice.default(for: .video)
          : CameraStyle.devices().first { $0.uniqueID == style.device }
        guard let device = selected else { throw Failure("摄像头未连接，请在「设置 → 录屏」选择可用设备。") }
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw Failure("摄像头不可用，请检查设备是否被占用。") }
        session.addInput(input)
        if session.canSetSessionPreset(style.preset) { session.sessionPreset = style.preset }
        else if session.canSetSessionPreset(.medium) { session.sessionPreset = .medium }
        let center = NotificationCenter.default
        for (name, object) in [(AVCaptureDevice.wasDisconnectedNotification, device as NSObject),
          (AVCaptureSession.runtimeErrorNotification, session as NSObject),
          (AVCaptureSession.wasInterruptedNotification, session as NSObject)] {
          observers.append(center.addObserver(forName: name, object: object, queue: .main) { _ in
            completion(.failure(Failure("摄像头已中断，请检查设备后重新开启。")))
          })
        }
        // Connect the native preview output before starting this video-only session.
        let preview = AVCaptureVideoPreviewLayer(session: session)
        session.startRunning()
        guard session.isRunning else { throw Failure("无法启动摄像头，请检查设备。") }
        limitRate(style.targetFPS, on: device)
        DispatchQueue.main.async { completion(.success(preview)) }
      } catch { DispatchQueue.main.async { completion(.failure(error)) } }
    }
  }
  func stop() {
    Self.queue.async { [self] in
      for observer in observers { NotificationCenter.default.removeObserver(observer) }
      observers.removeAll()
      restoreRate?()
      restoreRate = nil
      if session.isRunning { session.stopRunning() }
      for input in session.inputs { session.removeInput(input) }
    }
  }
}

// Only this view belongs to the included annotation window. The drag surface and
// controls live in a separate, excluded panel even when the toolbar is hidden.
private final class CameraPicture: NSView {
  private var preview: AVCaptureVideoPreviewLayer?
  func attach(_ video: AVCaptureVideoPreviewLayer) {
    wantsLayer = true
    video.videoGravity = .resizeAspectFill
    layer?.addSublayer(video)
    preview = video
  }
  func apply(_ style: CameraStyle) {
    wantsLayer = true
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer?.cornerRadius = style.square ? min(24, bounds.width / 6) : bounds.width / 2
    layer?.masksToBounds = true
    layer?.borderWidth = 2
    layer?.borderColor = NSColor.white.withAlphaComponent(0.82).cgColor
    preview?.frame = bounds
    if let connection = preview?.connection, connection.isVideoMirroringSupported {
      connection.automaticallyAdjustsVideoMirroring = false
      connection.isVideoMirrored = style.mirror
    }
    CATransaction.commit()
  }
  func detach() {
    preview?.removeFromSuperlayer()
    preview = nil
    removeFromSuperview()
  }
}

private final class CameraHandle: NSView {
  weak var camera: RecordingCamera?
  private var dragStart: CGPoint?
  private var lastMove: TimeInterval = 0
  private var tracking: NSTrackingArea?
  private let buttons = NSStackView()
  override init(frame: NSRect) {
    super.init(frame: frame)
    buttons.spacing = 1
    buttons.wantsLayer = true
    buttons.layer?.cornerRadius = 10
    buttons.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.76).cgColor
    for (index, item) in [("rectangle.on.rectangle", "切换圆形或圆角矩形"),
      ("arrow.up.left.and.arrow.down.right", "切换头像大小"), ("arrow.left.and.right", "切换镜像"),
      ("xmark", "关闭摄像头")].enumerated() {
      let button = NSButton(image: NSImage(systemSymbolName: item.0, accessibilityDescription: item.1)!,
        target: self, action: #selector(change(_:)))
      button.isBordered = false
      button.contentTintColor = .white
      button.toolTip = item.1
      button.tag = index
      button.widthAnchor.constraint(equalToConstant: 24).isActive = true
      button.heightAnchor.constraint(equalToConstant: 26).isActive = true
      buttons.addArrangedSubview(button)
    }
    buttons.isHidden = true
    addSubview(buttons)
  }
  required init?(coder: NSCoder) { fatalError() }
  @objc private func change(_ sender: NSButton) { camera?.change(sender.tag) }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    tracking = area
  }
  override func layout() {
    super.layout()
    let size = buttons.fittingSize
    buttons.frame = CGRect(x: floor((bounds.width - size.width) / 2), y: 6, width: size.width, height: size.height)
  }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.black.withAlphaComponent(1 / 255).setFill()
    dirtyRect.fill()
  }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  func reset() { dragStart = nil; buttons.isHidden = true }
  override func mouseEntered(with event: NSEvent) { buttons.isHidden = bounds.width < 102 }
  override func mouseExited(with event: NSEvent) { buttons.isHidden = true }
  override func mouseDown(with event: NSEvent) { dragStart = event.locationInWindow }
  override func mouseDragged(with event: NSEvent) {
    // High-polling mice can emit multiple moves within a single display frame.
    // The final mouse-up always applies the precise drop position.
    guard event.timestamp - lastMove >= 1.0 / 120 else { return }
    lastMove = event.timestamp
    move(false)
  }
  override func mouseUp(with event: NSEvent) { move(true); dragStart = nil }
  private func move(_ snap: Bool) {
    guard let start = dragStart else { return }
    camera?.drag(to: NSEvent.mouseLocation.offset(-start.x, -start.y), snap: snap)
  }
}

final class RecordingCamera: ObservableObject {
  @Published private(set) var enabled = false
  @Published private(set) var starting = false
  private var source: CameraSource?
  private weak var canvas: RecordingCanvas?
  private var picture: CameraPicture?
  private var handle: NSPanel?
  private var reusablePanel: NSPanel?
  private var appliedStyle: CameraStyle?
  private var style = CameraStyle()
  private var anchor = CGPoint(x: 1, y: 1)
  private var generation = 0
  private var ready: (() -> Void)?
  private var suspended = false
  var controls: NSPanel? { handle }

  func toggle(in view: RecordingCanvas, defaults: CameraStyle) {
    if enabled || starting { close(); return }
    canvas = view
    style = defaults
    launch()
  }

  private func launch() {
    #if CHECKS
    if testingPreview, let canvas { preview(in: canvas, style: style); return }
    #endif
    generation += 1
    let token = generation
    starting = true
    Task { @MainActor [weak self] in
      let allowed = await AVCaptureDevice.requestAccess(for: .video)
      guard let self, token == generation else { return }
      guard allowed else {
        fail("未获摄像头权限，请在「系统设置 → 隐私与安全性 → 摄像头」中允许 Pointo。")
        return
      }
      let input = CameraSource()
      source = input
      input.start(style) { [weak self] result in
        guard let self, self.generation == token else { return }
        switch result {
        case .failure(let error): self.fail(error.localizedDescription)
        case .success(let preview):
          let image = CameraPicture()
          image.attach(preview)
          self.show(image)
        }
      }
    }
  }

  private func show(_ image: CameraPicture) {
    guard let canvas, let window = canvas.window else { close(); return }
    picture = image
    canvas.addSubview(image)
    let panel = reusablePanel ?? makePanel()
    reusablePanel = panel
    handle = panel
    layout()
    panel.order(.above, relativeTo: window.windowNumber)
    enabled = true
    starting = false
    complete()
  }

  private func makePanel() -> NSPanel {
    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.backgroundColor = .clear
    panel.isOpaque = false
    panel.hasShadow = false
    panel.animationBehavior = .none
    panel.hidesOnDeactivate = false
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    let surface = CameraHandle(frame: .zero)
    surface.camera = self
    panel.contentView = surface
    return panel
  }

  func layout() {
    guard let picture, let canvas, let window = canvas.window else { return }
    let rect = style.rect(in: canvas.bounds, anchor: anchor)
    let resized = picture.frame.size != rect.size
    if picture.frame != rect { picture.frame = rect }
    if resized || appliedStyle != style {
      picture.apply(style)
      appliedStyle = style
    }
    if canvas.cameraRect != rect { canvas.cameraRect = rect }
    let screen = window.convertToScreen(canvas.convert(rect, to: nil))
    guard let handle, handle.frame != screen else { return }
    handle.setFrame(screen, display: handle.frame.size != screen.size)
  }

  func drag(to origin: CGPoint, snap: Bool) {
    guard let canvas, let window = canvas.window, let handle else { return }
    let rect = CGRect(origin: origin, size: handle.frame.size)
    let local = canvas.convert(window.convertFromScreen(rect), from: nil)
    anchor = style.anchor(for: local.origin, in: canvas.bounds, snap: snap)
    layout()
  }

  func change(_ action: Int) {
    switch action {
    case 0: style.square.toggle()
    case 1:
      let index = CameraStyle.sizes.firstIndex(of: style.size) ?? 1
      style.size = CameraStyle.sizes[(index + 1) % CameraStyle.sizes.count]
    case 2: style.mirror.toggle()
    default: close(); return
    }
    layout()
  }

  private func complete() {
    let action = ready
    ready = nil
    action?()
  }
  private func fail(_ message: String) {
    close()
    notice(message, .warning)
  }
  private func detach() {
    generation += 1
    (handle?.contentView as? CameraHandle)?.reset()
    handle?.orderOut(nil)
    appliedStyle = nil
    handle = nil
    picture?.detach()
    picture = nil
    canvas?.cameraRect = .null
    source?.stop()
    source = nil
    starting = false
  }
  func suspend() {
    suspended = enabled
    detach()
  }
  func resume(_ completion: @escaping () -> Void) {
    guard suspended else { completion(); return }
    suspended = false
    ready = completion
    launch()
  }
  func shutdown() {
    close()
    reusablePanel?.contentView = nil
    reusablePanel = nil
  }

  func close() {
    suspended = false
    enabled = false
    detach()
    complete()
  }

  #if CHECKS
  private var testingPreview = false
  func preview(in canvas: RecordingCanvas, style: CameraStyle) {
    testingPreview = true
    self.canvas = canvas
    self.style = style
    let image = CameraPicture()
    image.wantsLayer = true
    image.layer?.backgroundColor = NSColor.systemTeal.cgColor
    show(image)
  }
  #endif
}
