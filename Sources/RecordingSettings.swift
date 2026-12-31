import AVFoundation
import SwiftUI

struct RecordingOptions: Codable, Equatable {
  var quality = 1080
  var delay = 3
  var cursor = true
  var clicks = false
  var audio = false
  var microphone = false
  var device = ""
  var hideBorder: Bool?
  var camera: CameraStyle?
  // Older preferences omit these keys. Keep the initial state off when decoding them.
  private var cameraOnByDefault: Bool?
  private var shortcutsOnByDefault: Bool?
  var cameraEnabled: Bool {
    get { cameraOnByDefault == true }
    set { cameraOnByDefault = newValue ? true : nil }
  }
  var shortcutsEnabled: Bool {
    get { shortcutsOnByDefault == true }
    set { shortcutsOnByDefault = newValue ? true : nil }
  }

  static let menuOptions: [(tag: Int, title: String, key: WritableKeyPath<Self, Bool>)] = [
    (67, "录制麦克风", \.microphone),
    (73, "摄像头画中画", \.cameraEnabled),
    (68, "录制系统声音", \.audio),
    (69, "录制鼠标点击", \.clicks),
    (74, "录制快捷键", \.shortcutsEnabled),
  ]

  var preview = true
  var directory: URL?
  var automaticID = ""
  var automaticName = ""

  static func load() -> Self {
    defaults.synchronize()
    guard let data = defaults.data(forKey: "recordingOptions"),
      let value = try? JSONDecoder().decode(Self.self, from: data)
    else { return Self() }
    return value
  }
  func save() {
    defaults.set(try? JSONEncoder().encode(self), forKey: "recordingOptions")
    defaults.synchronize()
  }

  var folder: URL {
    directory ?? FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
  }
  var devices: [AVCaptureDevice] {
    AVCaptureDevice.DiscoverySession(
      deviceTypes: [.microphone, .external], mediaType: .audio,
      position: .unspecified
    ).devices
  }
}

final class RecordingPreferences: ObservableObject {
  static let shared = RecordingPreferences()
  @Published var value = RecordingOptions.load() {
    didSet { if value != oldValue { value.save() } }
  }
  func refresh() {
    let current = RecordingOptions.load()
    if value != current { value = current }
  }
}

struct RecordingSettings: View {
  @ObservedObject private var preferences = RecordingPreferences.shared
  private var options: RecordingOptions { preferences.value }
  @State private var choices: [Flow] = []
  @State private var message = ""
  @State private var revision = 0

  var body: some View {
    Section(header: SettingsGroupTitle("录制画面")) {
      Picker("视频质量", selection: $preferences.value.quality) {
        Text("标准 · 最高 1080p").tag(1080)
        Text("高清 · 最高 4K").tag(2160)
      }
      Picker("开始倒计时", selection: $preferences.value.delay) {
        Text("无").tag(0)
        Text("3 秒").tag(3)
        Text("5 秒").tag(5)
        Text("10 秒").tag(10)
      }
      Toggle("显示鼠标指针", isOn: $preferences.value.cursor)
      Toggle("录制鼠标点击", isOn: $preferences.value.clicks)
      Toggle("录制快捷键", isOn: $preferences.value.shortcutsEnabled)
      Text("需要辅助功能权限。视频中只显示带 ⌘ 或 ⌃ 的字母、数字组合键。")
        .font(.callout).foregroundStyle(.secondary)
      Toggle(
        "录制时显示红色边框",
        isOn: Binding(
          get: { options.hideBorder != true }, set: { preferences.value.hideBorder = !$0 }))
    }
    Section(header: SettingsGroupTitle("声音")) {
      Toggle("录制系统声音", isOn: $preferences.value.audio)
      Toggle("录制麦克风", isOn: $preferences.value.microphone)
      if options.microphone {
        Picker("麦克风设备", selection: $preferences.value.device) {
          Text("系统默认").tag("")
          let devices = options.devices
          ForEach(devices, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
          if !options.device.isEmpty && !devices.contains(where: { $0.uniqueID == options.device })
          {
            Text("设备未连接").tag(options.device)
          }
        }
      }
      Text("工具栏中的声音开关只影响本次录制。首次启用麦克风时，系统会请求使用权限。")
        .font(.callout).foregroundStyle(.secondary)
    }
    CameraSettings(enabled: $preferences.value.cameraEnabled, style: Binding(get: { options.camera ?? CameraStyle() },
      set: { preferences.value.camera = $0 }))
    Section(header: SettingsGroupTitle("视频与快照")) {
      LabeledContent("保存位置") {
        Text(options.folder.path).lineLimit(1).truncationMode(.middle).help(options.folder.path)
        Button("选择文件夹…") {
          let panel = NSOpenPanel()
          panel.canChooseFiles = false
          panel.canChooseDirectories = true
          panel.canCreateDirectories = true
          panel.directoryURL = options.folder
          if panel.runModal() == .OK, let url = panel.url { preferences.value.directory = url }
        }
      }
      Toggle("录制完成后显示预览", isOn: $preferences.value.preview)
      Text("视频保存为 MP4，录屏工具栏拍摄的 PNG 快照保存在同一文件夹。")
        .font(.callout).foregroundStyle(.secondary)
    }
    Section(header: HStack {
      SettingsGroupTitle("录屏快捷指令")
      Spacer()
      Button("刷新") { revision += 1 }.buttonStyle(.bordered).controlSize(.regular).font(.body)
    }) {
      HStack {
        Text("保存视频后自动运行")
        Spacer()
        Menu(options.automaticID.isEmpty ? "无" : options.automaticName) {
          Button("无") {
            preferences.value.automaticID = ""
            preferences.value.automaticName = ""
          }
          Divider()
          ForEach(choices) { item in
            Button(item.name) {
              if pointoAlert(
                "每次录屏后运行「\(item.name)」？",
                "将自动传入完整视频的副本，可能包含声音和敏感画面。指令可能上传内容或修改其他文件。仅选择你信任的指令。",
                ["允许自动运行", "取消"]) == 0
              {
                preferences.value.automaticID = item.id
                preferences.value.automaticName = item.name
              }
            }
          }
        }.lineLimit(1).frame(maxWidth: 210, alignment: .trailing)
      }
      Text("选择接收视频文件的 macOS 快捷指令。指令需自行保存处理结果，Pointo 会保留录屏原件。")
        .font(.callout).foregroundStyle(.secondary)
      if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
      Button("打开「快捷指令」应用 ↗") {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Shortcuts.app"))
      }.buttonStyle(.link)
    }
    .task(id: revision) {
      guard !testing else { return }
      message = "正在读取快捷指令…"
      do {
        let list = try await VideoFlow.catalog()
        guard !Task.isCancelled else { return }
        choices = list
        VideoFlow.publishCatalog(list)
        message = list.isEmpty ? "未找到快捷指令" : ""
        if !options.automaticID.isEmpty
          && !list.contains(where: {
            $0.id == options.automaticID && $0.name == options.automaticName
          })
        {
          message = "指令已移除或改名，请重新选择。"
        }
      } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }
    .onAppear { preferences.refresh() }
  }
}

private struct CameraSettings: View {
  @Binding var enabled: Bool
  @Binding var style: CameraStyle
  @State private var devices: [AVCaptureDevice] = []
  var body: some View {
    Section(header: SettingsGroupTitle("摄像头")) {
      Toggle("摄像头画中画", isOn: $enabled)
      Text("开启后，进入录屏准备界面时自动预览。画中画会出现在视频和录屏快照中。")
        .font(.callout).foregroundStyle(.secondary)
      Picker("摄像头设备", selection: $style.device) {
        Text("系统默认").tag("")
        ForEach(devices, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
        if !style.device.isEmpty && !devices.contains(where: { $0.uniqueID == style.device }) {
          Text("设备未连接").tag(style.device)
        }
      }
      Picker("头像形状", selection: $style.square) {
        Text("圆形").tag(false)
        Text("圆角矩形").tag(true)
      }
      Picker("默认大小", selection: $style.size) {
        Text("小").tag(120)
        Text("中").tag(180)
        Text("大").tag(240)
      }
      Toggle("镜像画面", isOn: $style.mirror)
      Toggle("低功耗画中画", isOn: Binding(
        get: { style.lowPower == true }, set: { style.lowPower = $0 }))
      Text("低功耗模式优先使用 480p、15 帧/秒。实际规格取决于设备，不影响屏幕录制分辨率。")
        .font(.callout).foregroundStyle(.secondary)
      Text("每次录制需手动开启摄像头，麦克风单独控制。")
        .font(.callout).foregroundStyle(.secondary)
    }
    .onAppear { if !testing { devices = CameraStyle.devices() } }
    .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in
      devices = CameraStyle.devices()
    }
    .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in
      devices = CameraStyle.devices()
    }
  }
}
