import AVFoundation
import SwiftUI

struct RecordingControls: View {
  @ObservedObject var session: RecordingSession
  @ObservedObject var camera: RecordingCamera
  init(session: RecordingSession) {
    self.session = session
    self.camera = session.camera
  }

  // Pixso masters share a 1.25 pt stroke at 20 pt.
  private func glyph(_ name: String) -> Image {
    Image(nsImage: ToolbarImages.load(name, family: "Hugeicons/Recording"))
      .renderingMode(.template)
  }

  private func icon(
    _ title: String, _ image: Image, active: Bool = false, size: CGFloat = 20,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      image.renderingMode(.template).resizable().scaledToFit().frame(width: size, height: size).frame(width: 20, height: 20)
    }
    .buttonStyle(ToolbarButtonStyle(active: active))
    .accessibilityLabel(title).help(title)
  }

  private func option(
    _ title: String, _ name: String, enabled: Bool, action: @escaping () -> Void
  ) -> some View {
    option(title, glyph(name), enabled: enabled, action: action)
  }
  private func option(
    _ title: String, _ image: Image, enabled: Bool, action: @escaping () -> Void
  ) -> some View {
    icon(title, image, action: action)
      .overlay(alignment: .topTrailing) {
        if enabled {
          Circle().fill(Color.green).frame(width: 5, height: 5)
            .padding(2).allowsHitTesting(false).accessibilityHidden(true)
        }
      }
      .accessibilityValue(enabled ? "开启" : "关闭")
  }

  private func option(
    _ title: String, _ name: String, _ key: WritableKeyPath<RecordingOptions, Bool>
  ) -> some View {
    option(title, name, enabled: session.options[keyPath: key]) { session.toggle(key) }
      .disabled(session.updating)
  }

  private func drawing(_ tool: Tool, _ image: NSImage) -> some View {
    icon(tool.rawValue, Image(nsImage: image), active: session.tool == tool,
         size: SecondaryGlyph.displaySize(for: tool)) {
      session.tool = session.tool == tool ? nil : tool
    }
  }
  private var cameraLabel: String {
    if camera.starting { return "取消开启摄像头" }
    if session.phase == .paused && camera.enabled { return "暂停中仍在预览，点击关闭摄像头" }
    return "摄像头画中画"
  }
  @ViewBuilder private func recordingActions(locked: Bool) -> some View {
    Group {
      option("录制麦克风", session.options.microphone ? "mic" : "mic-off", \.microphone)
      option(cameraLabel,
        Image(systemName: camera.enabled || camera.starting ? "video" : "video.slash"),
        enabled: camera.enabled || camera.starting) { session.toggleCamera() }
      option("录制系统声音", session.options.audio ? "sound" : "sound-off", \.audio)
      option("录制鼠标点击", "click", \.clicks)
      option("录制快捷键", "keys", enabled: session.shortcuts) {
        session.toggleKeys()
      }
    }.disabled(!session.canConfigure)
    toolbarDivider
    icon("快照并保存到录屏文件夹  空格", glyph("camera")) { session.snapshot() }
      .disabled(locked)
    if session.phase == .ready {
      Button {
        delayOpen.toggle()
      } label: {
        HStack(spacing: 3) {
          glyph("timer").resizable().frame(width: 20, height: 20)
          Text(session.options.delay == 0 ? "无" : "\(session.options.delay)s")
        }
      }.buttonStyle(ToolbarButtonStyle(active: delayOpen, width: 53)).help("开始倒计时")
        .popover(isPresented: $delayOpen) {
          HStack {
            ForEach([0, 3, 5, 10], id: \.self) { n in
              Button(n == 0 ? "无" : "\(n)s") {
                session.options.delay = n
                delayOpen = false
              }
              .buttonStyle(ToolbarButtonStyle(active: n == session.options.delay))
            }
          }.padding(6)
        }
      Button {
        session.begin()
      } label: {
        HStack(spacing: 6) {
          Circle().fill(.red).frame(width: 12, height: 12)
          Text("开始录制").fontWeight(.medium)
        }
      }.buttonStyle(ToolbarButtonStyle(active: false, width: 96)).help(session.mode).disabled(camera.starting)
      icon("取消录制", glyph("close")) { session.cancel() }
    } else {
      Button { session.togglePause() } label: {
        if session.phase == .pausing || session.phase == .resuming {
          ProgressView().controlSize(.small)
        } else {
          Image(systemName: session.phase == .paused ? "play.fill" : "pause.fill")
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(session.phase == .paused ? Color.orange : Color.primary)
        }
      }.buttonStyle(ToolbarButtonStyle(active: false))
        .accessibilityLabel(session.pauseLabel).help(session.pauseLabel)
        .disabled(!session.canTogglePause)
      Button {
        session.stop()
      } label: {
        HStack(spacing: 6) {
          RoundedRectangle(cornerRadius: 3).fill(.red).frame(width: 14, height: 14)
          Text(session.timeText).font(.system(size: 13, weight: .medium).monospacedDigit())
        }
      }.buttonStyle(ToolbarButtonStyle(active: false, width: 94)).help("停止录屏并保存")
        .accessibilityLabel(
          "停止录屏并保存")
        .disabled(!session.canStop)
      icon("收起录屏工具栏", glyph("close")) { session.toggleTools() }.disabled(!session.canStop)
    }
  }

  @State private var delayOpen = false
  var body: some View {
    toolbarRow(shadow: false) {
      let recording = session.phase != .ready
      let locked = recording && session.phase != .live
      if !recording || session.canStop || session.phase == .pausing || session.phase == .resuming {
        ToolbarGrip(position: session.toolbarPosition) { [weak session] in session?.layout() }
          .frame(width: 16, height: 32)
        Group {
          if session.phase == .ready {
            icon("拖动边缘调整大小 · 拖动顶部手柄或按住 ⌥ 拖动移动选区", Image(nsImage: MainGlyph.select.image), active: true) {
              session.tool = nil
            }
            toolbarDivider
            ForEach(RecordingLayout.ratios.indices, id: \.self) { i in
              let ratio = RecordingLayout.ratios[i]
              let name = "\(ratio.0):\(ratio.1)"
              Button { session.proportion(ratio) } label: {
                HStack(spacing: 2) {
                  glyph("\(ratio.0)-\(ratio.1)").resizable().frame(width: 20, height: 20)
                  Text(name)
                }
              }
                .accessibilityLabel(name)
                .font(.system(size: 12, weight: .medium)).buttonStyle(
                  ToolbarButtonStyle(active: session.ratioName == name, width: 56)
                )
                .help("以左上角为锚点调整为 " + name)
            }
            toolbarDivider
          } else if recording {
            drawing(.pen, MainGlyph.pen.image)
            drawing(.line, SecondaryGlyph.masterLine.image)
            drawing(.arrow, SecondaryGlyph.masterArrow.image)
            drawing(.rect, SecondaryGlyph.rectangle.image)
            drawing(.oval, SecondaryGlyph.oval.image)
            drawing(.text, MainGlyph.text.image)
            toolbarDivider
            icon("撤销", Image(nsImage: MainGlyph.undo.image)) {
              session.undoMark()
            }.disabled(!session.hasMarks)
            icon("清空标注", Image(nsImage: MainGlyph.eraser.image)) { session.clearMarks() }
              .disabled(!session.hasMarks)
            toolbarDivider
          }
        }.disabled(locked)
        if session.continuous {
          ContinuousActions(session: session)
        } else {
          recordingActions(locked: locked)
        }
      } else {
        Text(session.statusText).font(.headline.monospacedDigit()).padding(.horizontal, 12)
        if session.canCancel {
          icon("取消录制", glyph("close")) { session.cancel() }
        }
      }
    }.environment(\.toolbarTheme, Preferences.shared.theme)
      .preferredColorScheme(.dark).environment(\.colorScheme, .dark)
  }
}

private struct ContinuousActions: View {
  @ObservedObject var session: RecordingSession
  @ObservedObject var prefs = Preferences.shared
  private var panel: NSPanel { session.panel }
  @State private var focused = true

  private var shortcut: String {
    focused ? "空格" : prefs.continuousShortcut
  }

  var body: some View {
    Group {
      Button { session.chooseShotFolder() } label: {
        Label(session.shotFolder.lastPathComponent, systemImage: "folder")
          .lineLimit(1).truncationMode(.middle).frame(maxWidth: 94)
      }
      .buttonStyle(ToolbarButtonStyle(active: false, width: 104))
      .help("更改保存位置 · " + session.shotFolder.path)
      .disabled(session.savingShot)
      toolbarDivider
      Button { session.snapshot() } label: {
        HStack(spacing: 5) {
          Image(nsImage: ToolbarImages.load("camera", family: "Hugeicons/Recording"))
            .renderingMode(.template).resizable().frame(width: 20, height: 20)
          Text("截图")
          if !shortcut.isEmpty { Text(shortcut).font(.caption).opacity(0.85) }
        }
      }
      .buttonStyle(ToolbarButtonStyle(active: true, width: 104))
      .disabled(session.savingShot)
      .help("每次保存一张 PNG，工具栏聚焦时可按空格")
      Text(session.savingShot ? "保存中…" : "已存 \(session.savedCount) 张")
        .monospacedDigit().frame(width: 88)
      toolbarDivider
      Button { session.cancel() } label: {
        Image(nsImage: ToolbarImages.load("close", family: "Hugeicons/Recording"))
          .renderingMode(.template).resizable().frame(width: 20, height: 20)
      }
      .buttonStyle(ToolbarButtonStyle(active: false))
      .help("结束区域连续截图 · Esc")
    }
    .font(.system(size: 13, weight: .medium))
    .onAppear { focused = panel.isKeyWindow }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification, object: panel)) { _ in focused = true }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification, object: panel)) { _ in focused = false }
  }
}

struct RecordingResult: View {
  private static var panel: NSPanel?
  static func dismiss() {
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
  }
  static func show(_ url: URL, screen: NSScreen) {
    dismiss()
    let visible = (NSScreen.screens.contains(screen) ? screen : activeScreen()).visibleFrame
    let rect = CGRect(x: visible.maxX - 366, y: visible.minY + 20, width: 346, height: 276)
    let window = NSPanel(
      contentRect: rect, styleMask: [.nonactivatingPanel, .borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.level = .floating
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hidesOnDeactivate = false
    window.isMovableByWindowBackground = true
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    window.contentView = NSHostingView(rootView: RecordingResult(file: url))
    panel = window
    window.orderFrontRegardless()
  }

  let file: URL
  @State private var frame: NSImage?
  @State private var duration = ""
  @State private var choices: [Flow] = []
  @State private var loading = false
  @State private var loaded = false

  var body: some View {
    VStack(spacing: 10) {
      HStack {
        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle).help(file.path)
        Spacer()
        Button {
          Self.dismiss()
        } label: {
          Image(systemName: "xmark.circle.fill")
        }
        .buttonStyle(.plain).help("关闭预览")
      }
      ZStack {
        Color.black
        if let frame { Image(nsImage: frame).resizable().scaledToFit() }
        Button {
          NSWorkspace.shared.open(file)
        } label: {
          Image(systemName: "play.circle.fill").font(.system(size: 38)).foregroundStyle(.white)
            .shadow(radius: 4)
        }.buttonStyle(.plain).help("打开视频")
      }
      .frame(width: 318, height: 178)
      .overlay(alignment: .bottomTrailing) {
        Text(duration).font(.caption.monospacedDigit()).padding(4)
          .background(.black.opacity(0.6)).foregroundStyle(.white).padding(6)
      }.clipShape(RoundedRectangle(cornerRadius: 9))
      .onDrag { NSItemProvider(object: file as NSURL) }
      .help("拖出视频文件")
      HStack {
        Button("拷贝文件") {
          NSPasteboard.general.clearContents()
          if NSPasteboard.general.writeObjects([file as NSURL]) { notice("已拷贝视频文件", .success) }
        }
        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        Menu("快捷指令") {
          if choices.isEmpty { Text(loading ? "读取中…" : loaded ? "未找到快捷指令" : "未载入视频指令") }
          ForEach(choices) { item in
            Button(item.name) { VideoFlow.run(item, file: file) }
          }
          Divider()
          Button(loaded ? "刷新列表" : "读取系统快捷指令…") {
            loading = true
            Task {
              defer { loading = false }
              do {
                choices = try await VideoFlow.catalog()
                loaded = true
              } catch { pointoAlert("无法读取快捷指令", error.localizedDescription) }
            }
          }.disabled(loading)
          Button("录屏快捷指令设置…") { controller.invoke(65) }
        }.fixedSize()
      }
    }.padding(14)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
      .onReceive(VideoFlow.catalogUpdates) { list in
        choices = list
        loaded = true
      }
      .task {
        if !testing && VideoFlow.hasReadCatalog {
          loading = true
          defer { loading = false }
          if let list = try? await VideoFlow.catalog(), !loaded {
            choices = list
            loaded = true
          }
        }
      }
      .task {
        let asset = AVURLAsset(url: file)
        if let time = try? await asset.load(.duration), time.seconds.isFinite {
          let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
          duration =
            RecordingSession.duration(Int(time.seconds)) + " · "
            + ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 636, height: 356)
        if let (cg, _) = try? await generator.image(at: .zero) {
          frame = NSImage(cgImage: cg, size: .zero)
        }
      }
  }
}
