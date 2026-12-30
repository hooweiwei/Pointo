import ScreenCaptureKit
import SwiftUI

private struct ScrollControls: View {
  @ObservedObject var session: ScrollSession
  var body: some View {
    HStack(spacing: 10) {
      if session.trim > 0 || session.rewind > 0 {
        Button(session.trim > 0 ? "撤销裁剪" : "裁到这里") { session.toggleTrim() }
          .disabled(session.trim == 0 && session.lost)
      }
      VStack(alignment: .leading, spacing: 3) {
        Text(session.message).font(.system(size: 12, weight: .medium))
        Text(session.size).font(.system(size: 11)).foregroundStyle(.secondary)
      }.frame(width: 190, alignment: .leading)
      Picker(
        "方向", selection: Binding(get: { session.upward }, set: { session.selectDirection($0) })
      ) {
        Text("↑ 向上").tag(true)
        Text("↓ 向下").tag(false)
      }.labelsHidden().frame(width: 84).disabled(
        session.directionLocked || session.automatic || session.stopped
      )
      .help("向上截更早消息，向下截后续正文。拼接后方向锁定。")
      Button(session.automatic ? "停止滚动" : "自动滚动") { session.toggleAutomatic() }
        .disabled(session.preview == nil || session.stopped || session.trim > 0)
        .help("空格键启动或暂停自动滚动")
      Button("取消") { session.cancel() }
      Button("完成") { session.finish() }.disabled(session.preview == nil)
        .buttonStyle(.borderedProminent).tint(Color(nsColor: ScreenshotOutline.color))
    }.padding(.horizontal, 12).frame(width: 620, height: 66)
      .background(Color(nsColor: RGB("#1D2026").color), in: RoundedRectangle(cornerRadius: 14))
      .preferredColorScheme(.dark)
  }
}

private struct ScrollPreview: View {
  @ObservedObject var session: ScrollSession
  var body: some View {
    if let image = session.preview {
      GeometryReader { box in
        let unit = box.size.height / CGFloat(max(1, session.total))
        let top =
          session.upward ? session.rewind : session.total - session.viewport - session.rewind
        Image(decorative: image, scale: 2).resizable()
        if session.trim > 0 {
          Color.black.opacity(0.65).frame(height: unit * CGFloat(session.trim))
            .offset(y: session.upward ? 0 : unit * CGFloat(session.total - session.trim))
        }
        Rectangle().strokeBorder(
          session.lost ? Color.orange : Color(nsColor: ScreenshotOutline.color), lineWidth: 2
        )
        .frame(height: max(3, unit * CGFloat(session.viewport)))
        .offset(y: unit * CGFloat(max(0, top)))
      }
      .clipShape(RoundedRectangle(cornerRadius: 6))
    }
  }
}

final class ScrollSession: ObservableObject {
  private let side = NSPanel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
    defer: false)
  @Published private(set) var rewind = 0
  @Published private(set) var trim = 0
  @Published private(set) var lost = false
  private(set) var total = 0
  private(set) var viewport = 0
  private var explicitDirection = false
  func selectDirection(_ value: Bool) {
    upward = value
    explicitDirection = true
  }
  func toggleTrim() {
    if trim > 0 {
      trim = 0
      pauseReason = nil
      message = "已撤销裁剪"
      return
    }
    guard !lost, rewind > 0 else { return }
    trim = rewind
    pause("已选裁剪范围 · 可撤销")
  }
  private func positionPreview(_ image: CGImage, area: CGRect, visible: CGRect) {
    let w = CGFloat(image.width) / 2
    let h = CGFloat(image.height) / 2
    let right = area.maxX + 10
    let left = area.minX - 10 - w
    let x = right + w <= visible.maxX ? right : left >= visible.minX ? left : visible.maxX - w - 6
    var y = min(visible.maxY - h - 6, max(visible.minY + 6, area.maxY - h))
    if CGRect(x: x, y: y, width: w, height: h).intersects(controls.frame) {
      y = controls.frame.midY > visible.midY ? controls.frame.minY - 8 - h : controls.frame.maxY + 8
    }
    side.setFrame(CGRect(x: x, y: y, width: w, height: h), display: true)
    if !side.isVisible { side.orderFrontRegardless() }
  }
  @Published var preview: CGImage?
  @Published var message = "正在准备首帧…"
  @Published var size = "请先保持页面静止"
  @Published private(set) var automatic = false
  @Published private(set) var directionLocked = false
  @Published var upward = false
  private var target: ScrollTarget?
  private var pacer = ScrollPacer()
  private var pauseReason: String?
  private let controls = ScrollPanel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
    defer: false)
  private let border = NSPanel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
    defer: false)
  private var task: Task<Void, Never>?
  var replacing: UUID?
  private var finishing = false
  @Published private(set) var stopped = false
  private let stitch = ScrollStitch()
  private var generateName: (() -> String)?
  private var name: String?

  func start(_ rect: CGRect, screen: NSScreen, id: CGDirectDisplayID) {
    let scale = screen.backingScaleFactor
    let w = Int((rect.width * scale).rounded())
    let h = Int((rect.height * scale).rounded())
    guard w >= 64, h >= 80, w * h <= ScrollStitch.maxPixels, h <= ScrollStitch.maxHeight else {
      cancel()
      notice("请框选至少 64 × 80 像素、最多 2400 万像素的区域")
      return
    }
    let area = CGRect(
      x: screen.frame.minX + rect.minX, y: screen.frame.maxY - rect.maxY,
      width: rect.width, height: rect.height)
    viewport = h
    side.ignoresMouseEvents = true
    side.contentView = NSHostingView(rootView: ScrollPreview(session: self))
    for panel in [border, controls, side] {
      panel.level = .popUpMenu
      panel.hidesOnDeactivate = false
      panel.isReleasedWhenClosed = false
      panel.collectionBehavior = [.fullScreenAuxiliary, .canJoinAllSpaces]
      panel.isOpaque = false
      panel.backgroundColor = .clear
    }
    border.ignoresMouseEvents = true
    border.hasShadow = false
    border.contentView = NSHostingView(
      rootView: Rectangle().strokeBorder(Color(nsColor: ScreenshotOutline.color), lineWidth: 2))
    border.setFrame(area.insetBy(dx: -2, dy: -2), display: true)
    target = ScrollTarget(display: CGDisplayBounds(id), region: rect)
    controls.session = self
    controls.contentView = NSHostingView(rootView: ScrollControls(session: self))
    controls.isMovableByWindowBackground = true
    let visible = screen.visibleFrame
    let x = min(max(visible.minX, area.midX - 310), visible.maxX - 620)
    var origin = CGPoint(x: x, y: visible.maxY - 74)
    if area.minY >= visible.minY + 80 {
      origin.y = area.minY - 76
    } else if area.maxY <= visible.maxY - 80 {
      origin.y = area.maxY + 10
    } else if area.maxX + 638 <= visible.maxX {
      origin.x = area.maxX + 10
    } else if area.minX - 638 >= visible.minX {
      origin.x = area.minX - 630
    }
    controls.setFrame(CGRect(origin: origin, size: CGSize(width: 620, height: 66)), display: true)
    // Register the preview before taking the window inventory. Reuse this exact
    // window for every thumbnail so the window-ID fallback covers later frames.
    side.hasShadow = false
    side.setFrame(CGRect(x: x, y: origin.y, width: 32, height: 32), display: false)
    side.orderFrontRegardless()
    border.orderFrontRegardless()
    controls.makeKeyAndOrderFront(nil)
    let frame = screen.frame
    task = Task { @MainActor in
      do {
        let (filter, content) = try await CaptureWindows.scrollingFilter(
          displayID: id, panels: [border, controls, side])
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = rect
        cfg.showsCursor = false
        cfg.width = w
        cfg.height = h
        generateName = controller.prefs.naming.captureName(
          Date(), target: .region(rect), display: CGDisplayBounds(id), content: content)
        let deadline = Date().addingTimeInterval(180)
        var misses = 0
        var idle = 0
        var factor: CGFloat = 1
        let maxPreview = max(80, min(1440, Int(visible.height - 180) * 2))
        while !Task.isCancelled {
          // Keep the confirmed cut stable even if inertial scrolling continues.
          if trim > 0 {
            if finishing {
              deliver()
              return
            }
            if Date() >= deadline {
              stop("已满 3 分钟，采集已停止")
              return
            }
            try await Task.sleep(nanoseconds: 120_000_000)
            continue
          }
          guard
            NSScreen.screens.contains(where: {
              $0 == screen && $0.frame == frame && $0.backingScaleFactor == scale
            })
          else {
            throw Failure("显示器已改变，已停止采集。")
          }
          let finalFrame = finishing
          let image = try await SCScreenshotManager.captureImage(
            contentFilter: filter, configuration: cfg)
          try Task.checkCancellation()
          if trim > 0 { continue }
          if preview == nil { ScreenAccess.shared.captureSucceeded() }
          let direction = upward
          let start = ProcessInfo.processInfo.systemUptime
          let (step, thumb, dimensions) = try await Self.ingest(
            image, into: stitch, upward: direction,
            detect: !directionLocked && !explicitDirection && !automatic,
            maxPreview: maxPreview)
          try Task.checkCancellation()
          misses = step == .mismatch ? misses + 1 : 0
          idle = step == .still ? idle + 1 : 0
          let elapsed = ProcessInfo.processInfo.systemUptime - start
          if trim > 0 { trim += stitch.height - total }
          total = stitch.height
          if rewind != stitch.rewind { rewind = stitch.rewind }
          if lost != (step == .mismatch) { lost = step == .mismatch }
          if automatic {
            if step == .mismatch || elapsed > 0.08 {
              factor = max(0.45, factor * 0.7)
            } else if step == .added && elapsed < 0.035 {
              factor = min(1.35, factor + 0.05)
            }
            if rewind > 0 { pause("已回滚 · 可裁到这里") }
          }
          switch step {
          case .added:
            if preview != nil {
              directionLocked = true
              upward = stitch.goingUp
              pauseReason = nil
            }
            preview = thumb
            if let thumb { positionPreview(thumb, area: area, visible: visible) }
            size = dimensions
            message = "空格自动滚动 · 也可手动滚动"
          case .still:
            message =
              trim > 0
              ? "已选裁剪范围 · 可撤销" : rewind > 0 ? "已回滚 · 可裁到这里" : pauseReason ?? "空格自动滚动 · 也可手动滚动"
          case .mismatch:
            if misses >= 5 {
              pause(upward ? "未接上，请向下滚回一小段" : "未接上，请向上滚回一小段")
            } else {
              message = "正在对齐画面…"
            }
          case .limit:
            stop("已到长度上限，保留已拼接部分")
            return
          }
          if trim > 0 {
            message = "已选裁剪范围 · 可撤销"
            continue
          }
          if finalFrame && (step != .mismatch || misses >= 5) {
            if step == .mismatch { stop("末帧未接上，保留已拼接部分") } else { deliver() }
            return
          }
          if Date() >= deadline {
            stop("已满 3 分钟，采集已停止")
            return
          }
          if automatic {
            if step != .mismatch { message = "自动滚动中 · 空格暂停" }
            switch pacer.observe(step, at: ProcessInfo.processInfo.systemUptime) {
            case .wait: break
            case .pause: pause("页面未移动 · 已暂停")
            case .advance:
              if target?.advance(
                upward: upward, factor: factor, center: stitch.movingCenter, size: rect.size)
                != true
              {
                pause("已暂停 · 请检查目标窗口")
              }
            }
          }
          // Keep frames close during kinetic scrolling, then back off at rest.
          if !finishing || finalFrame {
            let pause: UInt64 = idle >= 4 || misses >= 5 ? 120 : 45
            try await Task.sleep(nanoseconds: pause * 1_000_000)
          }
        }
      } catch {
        guard !Task.isCancelled else { return }
        if preview != nil {
          stop("采集已停止，可保留已拼接部分")
        } else {
          cancel()
          if !ScreenAccess.shared.handleDenial(error) {
            pointoAlert("长截图失败", error.localizedDescription)
          }
        }
      }
    }
  }

  private static func ingest(
    _ frame: CGImage, into stitch: ScrollStitch, upward: Bool, detect: Bool, maxPreview: Int
  ) async throws
    -> (
      ScrollStitch.Step, CGImage?, String
    )
  {
    let step = try stitch.append(frame, upward: upward, track: true, detect: detect)
    return (
      step, step == .added ? stitch.thumbnail(maxWidth: 288, maxHeight: maxPreview) : nil,
      "\(stitch.width) × \(stitch.height) / \(ScrollStitch.heightLimit(width:stitch.width)) px"
    )
  }

  func toggleAutomatic() {
    guard !stopped, !finishing, trim == 0, preview != nil else { return }
    if automatic {
      pause("已暂停 · 空格继续")
      return
    }
    guard target != nil else {
      pause("未找到窗口，请手动滚动")
      return
    }
    guard CGPreflightPostEventAccess() else {
      pause("自动滚动需要辅助功能权限")
      if pointoAlert("允许 Pointo 自动滚动", "请在辅助功能中允许 Pointo 控制滚动。手动滚动不需要这个权限。", ["打开系统设置", "手动滚动"])
        == 0
      {
        openSettings("Privacy_Accessibility")
      }
      return
    }
    controls.makeKeyAndOrderFront(nil)
    guard controls.isKeyWindow else {
      pause("请点击面板后重试")
      return
    }
    pauseReason = nil
    pacer = ScrollPacer(settledAfter: ProcessInfo.processInfo.systemUptime + 0.15)
    automatic = true
  }
  func pause(_ reason: String) {
    automatic = false
    pauseReason = reason
    message = reason
  }
  private func stop(_ explanation: String) {
    automatic = false
    stopped = true
    message = explanation
    border.orderOut(nil)
  }
  func finish() {
    automatic = false
    if stopped { deliver() } else { finishing = true }
  }
  private func deliver() {
    guard let image = stitch.output(trim: trim) else {
      cancel()
      notice("无法生成长图")
      return
    }
    stop("已停止采集，点完成进入标注")
    controls.orderOut(nil)
    side.orderOut(nil)
    if name == nil { name = generateName?() }
    controller.open(image, name: name, replacing: replacing) { [weak self] accepted in
      guard let self, controller.scrolling === self else { return }
      if accepted {
        self.replacing = nil
        self.cancel()
      } else {
        self.controls.orderFrontRegardless()
        self.side.orderFrontRegardless()
      }
    }
  }
  func cancel() {
    automatic = false
    controls.session = nil
    task?.cancel()
    task = nil
    border.orderOut(nil)
    controls.orderOut(nil)
    side.orderOut(nil)
    side.contentView = nil
    controls.contentView = nil
    controller.scrolling = nil
    if let replacing {
      controller.resumeCapture(replacing)
      self.replacing = nil
    }
  }
}
