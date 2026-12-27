import ServiceManagement
import SwiftUI

enum Page: String, CaseIterable {
  case general = "通用设置"
  case keys = "快捷键"
  case style = "标注与保存"
  case flows = "快捷指令"
  case about = "关于"
  var symbol: String {
    switch self {
    case .general: return "gearshape"
    case .keys: return "keyboard"
    case .style: return "pencil.tip"
    case .flows: return "square.2.layers.3d"
    case .about: return "info.circle"
    }
  }
}
extension View {
  fileprivate func settingsTitle() -> some View { font(.system(size: 13, weight: .medium)) }
  fileprivate func settingsNote() -> some View {
    font(.system(size: 11, weight: .regular)).foregroundStyle(.secondary)
  }
}

struct InitialToolPopup: NSViewRepresentable {
  @Binding var selection: Tool
  final class Coordinator: NSObject {
    var selection: Binding<Tool>
    init(_ selection: Binding<Tool>) { self.selection = selection }
    @objc func changed(_ sender: NSPopUpButton) {
      guard let title = sender.titleOfSelectedItem, let tool = Tool(rawValue: title) else { return }
      selection.wrappedValue = tool
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator($selection) }
  func makeNSView(context: Context) -> NSPopUpButton {
    let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    popup.addItems(withTitles: Tool.allCases.map(\.rawValue))
    popup.setAccessibilityLabel("新图默认工具")
    popup.target = context.coordinator
    popup.action = #selector(Coordinator.changed(_:))
    return popup
  }
  func updateNSView(_ popup: NSPopUpButton, context: Context) {
    context.coordinator.selection = $selection
    popup.selectItem(withTitle: selection.rawValue)
  }
}
struct SettingsView: View {
  @ObservedObject var p = Preferences.shared
  @ObservedObject var flows = Flows.shared
  @State var page: Page
  @Environment(\.colorScheme) private var colorScheme
  @State private var allowed = CGPreflightScreenCaptureAccess()
  @State var group = 0
  @State var login = SMAppService.mainApp.status
  @State var folder = defaults.url(forKey: "folder")
  @State var fixed = defaults.bool(forKey: "fixedFolder")
  @State var message = ""
  var body: some View {
    VStack(spacing: 0) {
      VStack(spacing: 0) {
        Text("Pointo 设置").settingsTitle().frame(maxWidth: .infinity).frame(height: 34)
        HStack(spacing: 6) {
          ForEach(Page.allCases, id: \.self) { tab in
            Button {
              p.recording = nil
              p.warning = ""
              page = tab
            } label: {
              VStack(spacing: 5) {
                Image(systemName: tab.symbol).font(.system(size: 19)).frame(height: 22)
                Text(tab.rawValue)
              }
              .frame(width: 96, height: 56).contentShape(Rectangle()).background(
                RoundedRectangle(cornerRadius: 8).fill(
                  page == tab ? Color.primary.opacity(0.08) : .clear)
              ).foregroundStyle(page == tab ? Color.accentColor : Color.primary)
            }.buttonStyle(.plain).accessibilityAddTraits(page == tab ? .isSelected : [])
          }
        }.padding(.bottom, 10)
      }.frame(maxWidth: .infinity).background(
        Color.white.opacity(colorScheme == .dark ? 0.055 : 0.5))
      Divider().frame(height: 1)
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          switch page {
          case .general: general
          case .keys: keys
          case .style: styles
          case .flows: workflow
          case .about: about
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
      }.id(page)
    }.background(Color(nsColor: .windowBackgroundColor)).ignoresSafeArea()
      .font(.system(size: 13, weight: .regular))
      .toggleStyle(.switch)
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in
        allowed = CGPreflightScreenCaptureAccess()
        login = SMAppService.mainApp.status
      }
  }
  func setting<V: View>(_ title: String, _ note: String = "", @ViewBuilder control: () -> V)
    -> some View
  {
    HStack(spacing: 12) {
      description(title, note)
      Spacer(minLength: 0)
      control().labelsHidden().fixedSize()
    }.frame(minHeight: 24)
  }
  func switchRow(_ title: String, _ note: String, _ binding: Binding<Bool>) -> some View {
    setting(title, note) { Toggle(title, isOn: binding) }
  }
  func card<V: View>(@ViewBuilder _ content: () -> V) -> some View {
    VStack(alignment: .leading, spacing: 11) { content() }.padding(14).frame(
      maxWidth: .infinity, alignment: .leading
    ).background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.045)))
  }
  func description(_ title: String, _ note: String) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title)
      if !note.isEmpty {
        Text(note).settingsNote().fixedSize(
          horizontal: false, vertical: true)
      }
    }
  }
  private func updateLogin(_ enabled: Bool) {
    let service = SMAppService.mainApp
    defer { login = service.status }
    let app = Bundle.main.bundleURL.resolvingSymlinksInPath()
    if enabled && (app.path.hasPrefix("/Volumes/") || app.path.contains("/AppTranslocation/")) {
      pointoAlert("请先安装 Pointo", "退出当前副本，将 Pointo 拖到「应用程序」，再从那里打开并设置登录项。")
      return
    }
    do {
      if enabled {
        if service.status == .requiresApproval {
          SMAppService.openSystemSettingsLoginItems()
        } else if service.status != .enabled {
          try service.register()
        }
      } else if service.status == .enabled || service.status == .requiresApproval {
        try service.unregister()
      }
    } catch {
      if enabled && service.status == .enabled { return }
      let error = error as NSError
      let guidance =
        enabled
        ? "请在「系统设置 → 通用 → 登录项与扩展」检查旧的 Pointo 登录项，再点「＋」选择当前应用。"
        : "请在「系统设置 → 通用 → 登录项与扩展」中移除 Pointo。"
      let detail =
        "\(guidance)\n\n当前应用  \(app.path)\n\(error.localizedDescription)（\(error.domain) \(error.code)）"
      if pointoAlert(enabled ? "macOS 未能添加登录项" : "macOS 未能移除登录项", detail, ["打开登录项", "取消"]) == 0 {
        SMAppService.openSystemSettingsLoginItems()
      }
    }
  }
  @ViewBuilder var general: some View {
    Text("启动与显示").settingsTitle()
    card {
      switchRow(
        "登录时启动", login == .requiresApproval ? "等待你在系统设置中允许启动。" : "登录 macOS 后在后台启动 Pointo。",
        Binding(get: { login == .enabled }, set: updateLogin)
      )
      if login == .requiresApproval {
        Button("在系统设置中允许") { SMAppService.openSystemSettingsLoginItems() }
      }
      Divider()
      switchRow("隐藏菜单栏图标", "重新打开 Pointo.app 可回到设置。", $p.hidden)
    }
    Text("截图并标注").settingsTitle()
    card {
      setting("屏幕录制权限", allowed ? "已允许框选截图。" : "未授权。仍可手动打开文件或标注剪贴板图片。") {
        Button("打开系统设置…") { openSettings("Privacy_ScreenCapture") }
      }
    }
    Text("软件更新").settingsTitle()
    card {
      setting("当前版本", "Pointo \(appVersion)") {
        Button("检查更新…") { checkUpdate() }
      }
      if !message.isEmpty { Text(message).settingsNote() }
    }
  }
  func checkUpdate() {
    guard let raw = Bundle.main.object(forInfoDictionaryKey: "PointoReleaseURL") as? String,
      let url = URL(string: raw), url.scheme == "https"
    else {
      message = "本地构建未配置发布地址。"
      return
    }
    message = "正在检查…"
    URLSession.shared.dataTask(with: url) { data, _, _ in
      let version = data.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) }?[
        "version"]
      DispatchQueue.main.async {
        if let version {
          message =
            version.compare(appVersion, options: .numeric) == .orderedDescending
            ? "发现新版本 \(version)" : "已是最新版本"
        } else {
          message = "无法获取版本信息，请稍后重试。"
        }
      }
    }.resume()
  }
  @ViewBuilder var keys: some View {
    Picker("", selection: $group) {
      Text("全局操作").tag(0)
      Text("编辑器").tag(1)
      Text("常用键位").tag(2)
    }.labelsHidden().pickerStyle(.segmented).frame(width: 310).frame(maxWidth: .infinity).onChange(
      of: group
    ) { _, _ in
      p.recording = nil
      p.warning = ""
    }
    if group == 2 {
      card {
        ForEach(
          [
            "拷贝并关闭|↩", "拷贝图片|⌘C", "另存图片|⌘S", "撤销 / 重做|⌘Z / ⇧⌘Z", "删除选中标注|Delete", "取消或关闭|Esc",
            "文字换行|⇧↩", "设置|⌘,",
          ], id: \.self
        ) { s in
          let parts = s.components(separatedBy: "|")
          HStack {
            Text(parts[0])
            Spacer()
            Text(parts[1])
          }
        }
      }
    } else {
      HStack {
        Text(group == 0 ? "全局快捷键" : "工具与图片操作").settingsTitle()
        Spacer()
        Button("恢复本组默认") { p.reset(group) }
      }
      Text(
        !p.warning.isEmpty
          ? p.warning
          : p.recording != nil
            ? "请按下组合键，Esc 取消，Delete 清除。"
            : group == 0 ? "可从菜单栏或用快捷键主动接图。Pointo 不监听剪贴板和截图目录。" : "输入文字时暂停工具切换。"
      ).foregroundStyle(p.warning.isEmpty ? Color.primary : Color.orange)
      card {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: group + 1), spacing: 8) {
          ForEach(group == 0 ? globalCommands : editorCommands, id: \.self) { n in
            HStack {
              Text(n)
              Spacer()
              if p.failures.contains(n) {
                Image(systemName: "exclamationmark.triangle").help("注册失败，请重新设置")
              }
              Button {
                p.warning = ""
                p.recording = p.recording == n ? nil : n
              } label: {
                Text(p.recording == n ? "请按键…" : p.keys[n] ?? "录制…").frame(minWidth: 72)
              }
              .accessibilityLabel("录制" + n)
              Button {
                p.set(n, "")
              } label: {
                Image(systemName: "xmark")
              }.buttonStyle(.plain).disabled(p.keys[n] == nil).accessibilityLabel("清除" + n)
            }.padding(.horizontal, 3)
          }
        }
      }
      if group == 0 {
        card {
          HStack {
            description("系统截屏快捷键", "系统设置 → 键盘 → 键盘快捷键 → 截屏")
            Spacer()
            Button("打开系统设置 ↗") { openSettings("keyboard") }
          }
        }
      }
    }
  }
  @ViewBuilder var styles: some View {
    Text("标注").settingsTitle()
    card {
      setting("新图默认工具") {
        InitialToolPopup(selection: $p.initial).frame(width: 120, height: 24)
      }
      Divider()
      switchRow("记住标注样式", "下次打开图片时沿用上次的颜色、线宽和字号。", $p.remember)
    }
    Text("保存").settingsTitle()
    card {
      setting("默认保存位置", fixed ? folder?.path ?? "" : "") {
        Menu(fixed ? "指定文件夹" : "上次使用的文件夹") {
          Button("上次使用的文件夹") {
            fixed = false
            defaults.set(false, forKey: "fixedFolder")
          }
          Button("指定文件夹…") {
            let pane = NSOpenPanel()
            pane.canChooseDirectories = true
            pane.canChooseFiles = false
            pane.canCreateDirectories = true
            if pane.runModal() == .OK, let url = pane.url {
              folder = url
              fixed = true
              defaults.set(true, forKey: "fixedFolder")
              defaults.set(url, forKey: "folder")
            }
          }
        }.fixedSize()
      }
      Divider()
      setting("文件名示例", "保存和拷贝图片时使用相同的命名规则。") {
        Text(makeName()).monospacedDigit()
      }
    }
  }
  @ViewBuilder var workflow: some View {
    Text("工具栏").settingsTitle()
    card {
      switchRow(
        "使用快捷指令原图标", "读取图标需自动化权限，无法读取时显示名称缩写。",
        Binding(
          get: { p.native },
          set: { v in
            p.native = v
            if v { flows.askIcons() } else { flows.icons.removeAll() }
          }))
    }
    HStack {
      Text("已添加的指令").settingsTitle()
      Text("已固定 \(flows.items.filter{$0.pinned}.count) / 3").settingsNote()
      Spacer()
      Button("刷新") { flows.reload() }.disabled(flows.loading)
    }
    card {
      if flows.items.isEmpty {
        Text("还没有添加快捷指令。固定后可在工具栏直接运行。")
        Divider()
      }
      ForEach(Array(flows.items.enumerated()), id: \.element.id) { i, item in
        HStack {
          if p.native, let icon = flows.icons[item.id] {
            Image(nsImage: icon).resizable().frame(width: 21, height: 21)
          } else {
            Image(systemName: "square.2.layers.3d")
          }
          Text(item.name).lineLimit(1).truncationMode(.middle).help(item.name)
          if flows.listed && !flows.available.contains(where: { $0.id == item.id }) {
            Text("已失效").foregroundStyle(.orange)
          }
          Spacer()
          smallButton("arrow.up", "上移") { flows.items.swapAt(i, i - 1) }.disabled(i == 0)
          smallButton("arrow.down", "下移") { flows.items.swapAt(i, i + 1) }.disabled(
            i + 1 == flows.items.count)
          smallButton(item.pinned ? "pin.fill" : "pin", "固定") {
            if !item.pinned && flows.items.filter({ $0.pinned }).count >= 3 {
              flows.message = "最多固定三项"
              return
            }
            flows.items[i].pinned.toggle()
          }.foregroundStyle(item.pinned ? Color.blue : Color.primary)
          smallButton("xmark", "移除") {
            flows.items.remove(at: i)
            flows.icons[item.id] = nil
            defaults.removeObject(forKey: "trusted." + item.id)
          }
        }
        Divider()
      }
      HStack {
        Menu {
          if flows.available.allSatisfy({ v in flows.items.contains { $0.id == v.id } }) {
            Text(flows.loading ? "正在读取…" : "没有可添加的快捷指令")
          }
          ForEach(flows.available.filter { v in !flows.items.contains(where: { $0.id == v.id }) }) {
            v in Button(v.name) { flows.add(v) }
          }
        } label: {
          Label("添加快捷指令", systemImage: "plus").labelStyle(.titleAndIcon)
        }
        .fixedSize()
        Spacer()
        Button("打开快捷指令 ↗") {
          NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Shortcuts.app"))
        }
      }
      if !flows.message.isEmpty { Text(flows.message).settingsNote() }
    }.onAppear {
      #if !CHECKS
        flows.reload()
      #endif
    }
    Text("只传入标注后的 PNG。移除不会删除系统指令。").settingsNote()
  }
  func smallButton(_ icon: String, _ label: String, _ run: @escaping () -> Void) -> some View {
    Button(action: run) {
      Image(systemName: icon).font(.system(size: icon.hasPrefix("pin") ? 12 : 13)).frame(
        width: 26, height: 26
      ).contentShape(Rectangle())
    }.buttonStyle(.plain).help(label).accessibilityLabel(label)
  }
  var about: some View {
    VStack(spacing: 10) {
      Image(nsImage: asset("Logo") ?? NSApp.applicationIconImage).resizable().scaledToFit().frame(
        width: 86, height: 86)
      Text("Pointo").font(.system(size: 25, weight: .medium))
      Text(
        "版本 \(appVersion) (\(Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "1"))"
      ).settingsNote()
      Text("为 macOS 设计的轻量截图标注工具。\n用箭头、编号和文字说明重点，用快捷指令处理标注图。").multilineTextAlignment(.center)
        .padding(.vertical, 8)
      Text("开发者  weiwei")
      if let raw = Bundle.main.object(forInfoDictionaryKey: "PointoGitHubURL") as? String,
        let url = URL(string: raw), url.scheme == "https", url.host == "github.com"
      {
        Link(raw, destination: url)
      }
      Button("拷贝屏幕信息") {
        let s = activeScreen()
        copyString(
          "Pointo \(appVersion) · \(Int(s.frame.width)) × \(Int(s.frame.height)) pt · \(s.backingScaleFactor)×"
        )
      }
      Text("只包含版本、屏幕尺寸和缩放比例，不含截图。").settingsNote()
    }.frame(maxWidth: .infinity)
  }
}
