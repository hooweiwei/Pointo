import ScreenCaptureKit
import SwiftUI

private struct ScrollControls: View {
  @ObservedObject var session: ScrollSession
  var body: some View {
    HStack(spacing: 10) {
      if session.manual {
        Text(session.upward ? "裁去顶部" : "裁去底部")
        Slider(
          value: Binding(get: { Double(session.trim) }, set: { session.adjust(Int($0.rounded())) }),
          in: 0...Double(max(1, session.total - session.viewport))
        )
        .accessibilityLabel("裁去像素数")
        Text("\(session.trim) px").monospacedDigit().frame(width: 80)
        Stepper(
          "微调裁剪", value: Binding(get: { session.trim }, set: session.adjust),
          in: 0...max(1, session.total - session.viewport)
        ).labelsHidden()
        Button("返回") { session.endManual(apply: false) }
        Button("应用裁剪") { session.endManual(apply: true) }.disabled(session.trim == 0)
          .buttonStyle(.borderedProminent).tint(Color(nsColor: ScreenshotOutline.color))
      } else {
        if session.trim > 0 || (session.rewind > 0 && !session.lost) {
          Button(session.trim > 0 ? "撤销裁剪" : "裁到这里") { session.toggleTrim() }
        } else if session.total > session.viewport {
          Button("手动裁剪") { session.beginManual() }
            .help("暂停采集，手动调整长图末端")
        }
        VStack(alignment: .leading, spacing: 3) {
          Text(session.message).font(.system(size: 12, weight: .medium))
          Text(session.size).font(.system(size: 11)).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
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
      }
    }.padding(.horizontal, 12).frame(width: 620, height: 66)
      .background(Color(nsColor: RGB("#1D2026").color), in: RoundedRectangle(cornerRadius: 14))
      .environment(\.colorScheme, .dark).preferredColorScheme(.dark)
  }
}

private struct ScrollPreview: View {
  @ObservedObject var session: ScrollSession
  var body: some View {
    if let preview = session.preview {
      GeometryReader { box in
        let rows = preview.rows
        let unit = box.size.height / CGFloat(rows.count)
        let back = session.manual || session.trim > 0 ? session.trim : session.rewind
        let top = session.upward ? back : session.total - session.viewport - back
        let cut =
          session.upward
          ? session.trim - rows.lowerBound
          : rows.upperBound - (session.total - session.trim)
        let shade = unit * CGFloat(max(0, cut))
        Image(decorative: preview.image, scale: 2).resizable()
        if shade > 0 {
          Color.black.opacity(0.65).frame(height: shade)
            .offset(y: session.upward ? 0 : box.size.height - shade)
        }
        Rectangle().strokeBorder(
          session.lost && !session.manual && session.trim == 0
            ? Color.orange : Color(nsColor: ScreenshotOutline.color), lineWidth: 2
        )
        .frame(height: max(3, unit * CGFloat(session.viewport)))
        .offset(y: unit * CGFloat(max(0, top - rows.lowerBound)))
        if rows.count < session.total {
          let scale = box.size.height / CGFloat(session.total)
          Capsule().fill(.black.opacity(0.55)).frame(width: 6)
            .overlay(alignment: .top) {
              Capsule().fill(.white).frame(width: 4, height: max(4, scale * CGFloat(rows.count)))
                .offset(y: scale * CGFloat(rows.lowerBound))
            }
            .offset(x: box.size.width - 10)
        }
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
  @Published private(set) var manual = false
  private var processing = false
  private var maxPreview = 1440
  private var explicitDirection = false
  private var bodyHint: String?

  func beginManual() {
    guard !finishing, total > viewport, trim == 0 else { return }
    pause("手动裁剪")
    manual = true
    adjust(lost ? 0 : rewind)
  }

  func adjust(_ amount: Int) {
    guard manual else { return }
    trim = min(total - viewport, max(0, amount))
    refreshCut()
  }

  private func refreshCut() {
    // The worker mutates the stitch buffer. A pending frame refreshes the cut when it returns.
    guard !processing else { return }
    let back = manual || trim > 0 ? trim : rewind
    let rows = ScrollStitch.previewRows(
      width: stitch.width, height: total, viewport: viewport,
      upward: upward, back: back, maxPreview: maxPreview)
    guard preview?.rows != rows else { return }
    if let image = stitch.preview(back: back, maxHeight: maxPreview) {
      preview = image
    }
  }

  func endManual(apply: Bool) {
    manual = false
    if !apply { trim = 0 }
    refreshCut()
    if trim > 0 { pause("已选裁剪范围 · 可撤销") } else { pause(stopped ? "采集已停止 · 点击完成" : "已暂停 · 可继续滚动") }
  }

  func selectDirection(_ value: Bool) {
    upward = value
    explicitDirection = true
  }
  func toggleTrim() {
    if trim > 0 {
      trim = 0
      pauseReason = nil
      refreshCut()
      message = "已撤销裁剪"
      return
    }
    guard !lost, rewind > 0 else { return }
    trim = rewind
    pause("已选裁剪范围 · 可撤销")
  }
  #if CHECKS
    func simulate(_ frames: [CGImage], upward: Bool) throws -> NSView {
      self.upward = upward
      viewport = frames[0].height
      for frame in frames {
        _ = try stitch.append(frame, upward: upward, track: true)
      }
      total = stitch.height
      directionLocked = true
      lost = true
      maxPreview = 480
      refreshCut()
      message = upward ? "未接上，请向下滚回一小段" : "未接上，请向上滚回一小段"
      size = "128 × 600 / 30000 px"
      return NSHostingView(rootView: ScrollControls(session: self))
    }
  #endif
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
  @Published var preview: ScrollStitch.Preview?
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

  func refreshTheme() {
    border.contentView = NSHostingView(
      rootView: Rectangle().strokeBorder(Color(nsColor: ScreenshotOutline.color), lineWidth: 2))
    objectWillChange.send()
  }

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
    refreshTheme()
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
        maxPreview = max(80, min(1440, Int(visible.height - 180) * 2))
        while !Task.isCancelled {
          // Keep the confirmed cut stable even if inertial scrolling continues.
          if manual || trim > 0 {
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
          if manual || trim > 0 { continue }
          if preview == nil { ScreenAccess.shared.captureSucceeded() }
          let direction = upward
          let start = ProcessInfo.processInfo.systemUptime
          processing = true
          let (step, thumb, dimensions) = try await Self.ingest(
            image, into: stitch, upward: direction,
            detect: !directionLocked && !explicitDirection && !automatic,
            maxPreview: maxPreview)
          try Task.checkCancellation()
          processing = false
          misses = step == .mismatch ? misses + 1 : 0
          idle = step == .still ? idle + 1 : 0
          let elapsed = ProcessInfo.processInfo.systemUptime - start
          if trim > 0 { trim += stitch.height - total }
          total = stitch.height
          if rewind != stitch.rewind { rewind = stitch.rewind }
          if lost != (step == .mismatch) { lost = step == .mismatch }
          if automatic && rewind > 0 { pause("已回滚 · 可裁到这里") }
          if let thumb {
            preview = thumb
            positionPreview(thumb.image, area: area, visible: visible)
          }
          if manual || trim > 0 { refreshCut() }
          switch step {
          case .added:
            if total > viewport {
              directionLocked = true
              upward = stitch.goingUp
              pauseReason = nil
            }

            if let center = stitch.movingCenter, bodyHint == nil {
              if abs(center.x - 0.5) > 0.16 {
                bodyHint = center.x < 0.5 ? "请在左侧正文滚动" : "请在右侧正文滚动"
              } else if abs(center.y - 0.5) > 0.16 {
                bodyHint = center.y < 0.5 ? "请在上方正文滚动" : "请在下方正文滚动"
              }
            }
            size = dimensions
            message = bodyHint ?? "空格自动滚动 · 也可手动滚动"
          case .still:
            message =
              trim > 0
              ? "已选裁剪范围 · 可撤销"
              : rewind > 0 ? "已回滚 · 可裁到这里" : pauseReason ?? bodyHint ?? "空格自动滚动 · 也可手动滚动"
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
          if manual || trim > 0 {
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
            switch pacer.observe(
              step, at: ProcessInfo.processInfo.systemUptime, processing: elapsed)
            {
            case .wait: break
            case .pause: pause("页面未移动 · 已暂停")
            case .advance:
              if target?.advance(
                upward: upward, factor: pacer.factor, center: stitch.movingCenter, size: rect.size)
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
        processing = false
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
      ScrollStitch.Step, ScrollStitch.Preview?, String
    )
  {
    let oldBack = stitch.rewind
    let step = try stitch.append(frame, upward: upward, track: true, detect: detect)
    func rows(_ back: Int) -> Range<Int> {
      ScrollStitch.previewRows(
        width: stitch.width, height: stitch.height, viewport: frame.height,
        upward: stitch.goingUp, back: back, maxPreview: maxPreview)
    }
    let refresh =
      step == .added || (oldBack != stitch.rewind && rows(oldBack) != rows(stitch.rewind))
    return (
      step,
      refresh ? stitch.preview(back: stitch.rewind, maxHeight: maxPreview) : nil,
      "\(stitch.width) × \(stitch.height) / \(ScrollStitch.heightLimit(width:stitch.width)) px"
    )
  }

  func toggleAutomatic() {
    guard !manual, !stopped, !finishing, trim == 0, preview != nil else { return }
    guard !lost else {
      pause("请先滚回对齐，或手动裁剪")
      return
    }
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
    finishing = false
    automatic = false
    stopped = true
    message = explanation
    border.orderOut(nil)
  }
  func finish() {
    guard !manual else { return }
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
