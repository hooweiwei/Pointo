import ScreenCaptureKit
import SwiftUI

#if CHECKS
  let testing = true
#else
  let testing = false
#endif
let defaults =
  testing ? UserDefaults(suiteName: "PointoTest-" + UUID().uuidString)! : UserDefaults.standard
let appVersion =
  Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
func asset(_ name: String) -> NSImage? { NSImage(named: name) }
func activeScreen() -> NSScreen {
  NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main!
}
@discardableResult func pointoAlert(
  _ title: String, _ detail: String = "", _ buttons: [String] = ["好"]
) -> Int {
  let a = NSAlert()
  a.messageText = title
  a.informativeText = detail
  for s in buttons { a.addButton(withTitle: s) }
  if buttons.count > 1 { a.buttons[1].keyEquivalent = "\u{1b}" }
  return a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
}
private extension NSMenuItem {
  func setStatusSymbol(_ name: String) {
    image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
    // SDK 26 lacks NSMenuItem.ImageVisibility. Use the public macOS 27 setter
    // dynamically for .visible (1), keeping the system default on older macOS.
    if #available(macOS 27.0, *), responds(to: NSSelectorFromString("setPreferredImageVisibility:")) {
      setValue(1, forKey: "preferredImageVisibility")
    }
  }
}

func openSettings(_ section: String) {
  let path =
    section == "language"
    ? "com.apple.Localization-Settings.extension"
    : section == "keyboard"
      ? "com.apple.Keyboard-Settings.extension" : "com.apple.preference.security?" + section
  if !NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:" + path)!) {
    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
  }
}
final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
  var editor: Editor? { didSet { WindowBridge.shared.report() } }
  var status: NSStatusItem?
  var prefsWindow: NSWindow? { didSet { WindowBridge.shared.report() } }
  var pins = [Pin]() { didSet { WindowBridge.shared.report() } }
  var video: RecordingSession?
  var scrolling: ScrollSession?
  var selector: RegionSelector?
  var previous: NSRunningApplication?
  var capturing = false
  var delayTimer: Timer?
  var delayPanel: NSPanel?
  var monitor: Any?
  let prefs = Preferences.shared
  private var memoryPressure: DispatchSourceMemoryPressure?
  func releaseDisposableCaches() {
    ToolbarImages.releaseCache()
    editor?.releaseRenderCaches()
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    let pressure = DispatchSource.makeMemoryPressureSource(
      eventMask: [.warning, .critical], queue: .main)
    pressure.setEventHandler { [weak self] in self?.releaseDisposableCaches() }
    memoryPressure = pressure
    pressure.activate()
    NotificationCenter.default.addObserver(
      forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main
    ) { _ in
      let prefs = Preferences.shared
      if prefs.theme.followsSystem {
        prefs.objectWillChange.send()
        prefs.refreshTheme()
      }
    }
    NSApp.setActivationPolicy(.accessory)
    #if WINDOW_SMOKE
      windowSmoke()
    #endif
    if WindowBridge.child {
      WindowBridge.shared.connectChild()
    } else {
      cleanCache()
      if StagedUpdate.supported(Bundle.main.bundleURL) {
        ScreenAccess.shared.prepareAfterUpdate()
      }
      UpdateChecker.shared.schedule()
      if !defaults.bool(forKey: "migrated") {
        if let old = defaults.persistentDomain(forName: "com.weiwei.macshotlite"),
          old["hasShownGuide"] != nil
        {
          prefs.keys[globalCommands[0]] = "⇧⌘A"
          defaults.set(prefs.keys, forKey: "keys")
        } else if !prefs.hasGlobalShortcut {
          #if !WINDOW_SMOKE && !CHECKS
          DispatchQueue.main.async {
            if pointoAlert("设置常用快捷键？", "可为框选或窗口截图、标注剪贴板图片和图片置顶设置全局快捷键。也可以稍后在「设置 → 快捷键」中配置。", ["设置快捷键…", "稍后设置"]) == 0 {
              self.settings(.keys)
            }
          }
          #endif
        }
        defaults.set(true, forKey: "migrated")
      }
      let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
      status = item
      let logo =
        Bundle.main.url(forResource: "PointoV2Template", withExtension: "svg")
        .flatMap { NSImage(contentsOf: $0) }
        ?? NSImage(systemSymbolName: "scope", accessibilityDescription: "Pointo")
      logo?.isTemplate = true
      item.button?.image = logo
      item.button?.toolTip = "Pointo · 拖入一张图片开始标注"
      if let button = item.button { _ = ImageDropView(button: button) }
      item.isVisible = !prefs.hidden
      let menu = NSMenu()
      menu.delegate = self
      item.menu = menu
    }
    let main = NSMenu()
    let edit = NSMenu(title: "编辑")
    let application = NSMenu(title: "Pointo")
    main.addItem(withTitle: "Pointo", action: nil, keyEquivalent: "").submenu = application
    application.addItem(
      withTitle: "退出 Pointo", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    let entry = main.addItem(withTitle: "编辑", action: nil, keyEquivalent: "")
    entry.submenu = edit
    for (n, a, k) in [
      ("撤销", "undo:", "z"), ("重做", "redo:", "Z"), ("剪切", "cut:", "x"), ("拷贝", "copy:", "c"),
      ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a"),
    ] { edit.addItem(withTitle: n, action: Selector(a), keyEquivalent: k) }
    NSApp.mainMenu = main
    installWindowMenu(in: main)
    if !WindowBridge.child { prefs.install() }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
      guard let self else { return e }
      if let key = self.prefs.recording, self.prefsWindow?.isKeyWindow == true {
        self.prefs.record(e, key)
        return nil
      }
      if NSApp.modalWindow != nil { return e }
      if e.modifierFlags.intersection([.command, .option, .control, .shift]) == .command {
        if e.keyCode == 43 {
          self.settings(.general)
          return nil
        }
        if e.keyCode == 31 {
          self.invoke(3)
          return nil
        }
        if e.keyCode == 12 {
          NSApp.terminate(nil)
          return nil
        }
        if e.keyCode == 13, let window = self.prefsWindow, window.isKeyWindow {
          window.performClose(nil)
          return nil
        }
      }
      if let editor = self.editor, e.window === editor.window,
        editor.window.firstResponder === editor.canvas, editor.handle(e)
      {
        return nil
      }
      return e
    }
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    settings(.general)
    return false
  }
  func windowWillClose(_ notification: Notification) {
    if let window = notification.object as? NSWindow, window === prefsWindow {
      window.delegate = nil
      window.contentView = nil
      prefsWindow = nil
      Flows.shared.releaseCatalog()
    }
    prefs.recording = nil
    editor?.refresh()
  }
  func windowDidResignKey(_ notification: Notification) { prefs.recording = nil }
  private var restartRequested = false
  func restart() {
    if WindowBridge.child {
      WindowBridge.shared.post(.restart)
      return
    }
    guard !testing, video == nil, !capturing, selector == nil, scrolling == nil, delayTimer == nil else {
      notice("请先完成或取消截图、录屏")
      return
    }
    guard !UpdateChecker.shared.installing, !ScreenAccess.shared.resetting else {
      notice("请等待当前操作完成后再重启")
      return
    }
    guard pointoAlert("重启 Pointo？", "重启会关闭所有贴图。未保存的标注会在退出前询问。", ["重启", "取消"]) == 0 else { return }
    restartRequested = true
    NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
  }
  func cancelRemoteQuit() {
    restartRequested = false
    if UpdateChecker.shared.restartPending { UpdateChecker.shared.postponeRestart() }
  }
  func applicationWillTerminate(_ notification: Notification) {
    UpdateChecker.shared.staged?.discard()
    guard restartRequested else { return }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/sh")
    task.arguments = [
      "-c",
      """
      while kill -0 "$1" 2>/dev/null; do sleep 0.1; done
      exec /usr/bin/open -n "$2"
      """,
      "Pointo restart", String(getpid()), Bundle.main.bundleURL.path,
    ]
    do { try task.run() } catch { pointoAlert("请手动重新打开 Pointo") }
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if WindowBridge.child {
      WindowBridge.shared.post(.requestQuit)
      return .terminateCancel
    }
    if let video {
      cancelRemoteQuit()
      notice(video.continuous ? "请先结束区域连续截图" : "请先停止录屏并等待保存完成")
      return .terminateCancel
    }
    let updates = UpdateChecker.shared
    if updates.installing && !updates.restartPending {
      cancelRemoteQuit()
      return .terminateCancel
    }
    if Flows.shared.running != nil {
      cancelRemoteQuit()
      pointoAlert("快捷指令正在运行", "请等待运行结束后退出。")
      return .terminateCancel
    }
    if editor?.confirm() == false {
      cancelRemoteQuit()
      return .terminateCancel
    }
    if WindowBridge.shared.remote {
      WindowBridge.shared.askToQuit()
      return .terminateCancel
    }
    return updates.restartPending ? updates.launchUpdate() : .terminateNow
  }
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.minimumWidth = 220
    menu.removeAllItems()
    func add(_ title: String, _ symbol: String, _ id: Int, _ key: String = "") {
      let i = menu.addItem(withTitle: title, action: #selector(menuAction(_:)), keyEquivalent: "")
      i.target = self
      i.tag = id
      i.setStatusSymbol(symbol)
      if !key.isEmpty {
        i.keyEquivalent = String(key.suffix(1)).lowercased()
        i.keyEquivalentModifierMask = modifiers(key)
      }
    }
    func command(_ tag: Int, label: String? = nil, symbol: String? = nil) {
      guard let action = globalActions.first(where: { $0.tag == tag }) else { return }
      let title =
        tag == 4
        ? (WindowBridge.shared.state?.visible == true || pins.contains { $0.panel.isVisible }
          ? "隐藏所有贴图" : "显示所有贴图") : commandLabel(action.title)
      let conflict = prefs.failures.contains(action.title)
      add(
        (label ?? title) + (conflict ? "（快捷键冲突）" : ""), symbol ?? action.icon, tag,
        conflict ? "" : prefs.keys[action.title] ?? (tag == 3 ? "⌘O" : ""))
    }
    menu.autoenablesItems = false
    if let video {
      if video.continuous {
        add("区域连续截图 · 已存 \(video.savedCount) 张", "rectangle.stack", 66)
        menu.items.last?.isEnabled = false
        add("截取当前区域并保存", "camera", 12, prefs.continuousShortcut)
        menu.items.last?.isEnabled = canInvoke(12)
        add("重新框选", "viewfinder", 19)
        menu.items.last?.isEnabled = canInvoke(19)
        add("结束连续截图", "xmark.circle", 63)
        menu.items.last?.isEnabled = canInvoke(63)
        return
      }
      add(video.statusText, video.phase == .paused ? "pause.circle" : "record.circle", 66)
      menu.items.last?.isEnabled = false
      if video.canStop {
        command(71, label: video.pauseLabel, symbol: video.phase == .paused ? "play.circle" : "pause.circle")
        menu.items.last?.isEnabled = video.canTogglePause
        command(62)
        add(video.showingTools ? "收起录屏工具栏" : "显示录屏工具栏", "pencil", 70)
      }
      if video.canCancel { add("取消录制…", "xmark.circle", 63) }
      return
    }
    if scrolling != nil {
      add("完成长截图", "checkmark.circle", 16)
      add("取消长截图", "xmark.circle", 17)
    } else if delayTimer != nil {
      add("取消延迟截图", "xmark.circle", 15)
    }
    if !menu.items.isEmpty { menu.addItem(.separator()) }
    command(0)
    command(11)
    if scrolling == nil { command(16) }
    command(72)
    menu.items.last?.toolTip = "框选一次，工具栏聚焦时按空格，每次自动保存一张 PNG"
    command(12)
    menu.items.last?.toolTip = prefs.autoRepeat ? "重新截取并自动保存" : "重新截取并进入标注"
    if delayTimer == nil {
      let parent = menu.addItem(withTitle: "延迟截图", action: nil, keyEquivalent: "")
      parent.setStatusSymbol("timer")
      let sub = NSMenu()
      parent.submenu = sub
      for base in [20, 40] {
        if base == 40 { sub.addItem(.separator()) }
        for seconds in [3, 5, 10] {
          let title = base == 20 ? "框选或窗口" : "全屏"
          let item = sub.addItem(
            withTitle: "\(title) · \(seconds) 秒", action: #selector(menuAction(_:)),
            keyEquivalent: "")
          item.tag = base + seconds
          item.target = self
        }
      }
    }
    menu.addItem(.separator())
    command(60)
    command(61)
    add("录屏设置", "slider.horizontal.3", 64)
    let recordingMenu = NSMenu()
    recordingMenu.autoenablesItems = false
    menu.items.last?.submenu = recordingMenu
    let settings = RecordingOptions.load()
    for (tag, title, key) in RecordingOptions.menuOptions {
      let enabled = settings[keyPath: key]
      let item = recordingMenu.addItem(withTitle: title, action: nil, keyEquivalent: "")
      item.tag = tag
      item.state = enabled ? .on : .off
      // A control handles its own clicks without ending AppKit menu tracking.
      let row = NSView(frame: NSRect(x: 0, y: 0, width: 178, height: 30))
      let toggle = NSButton(checkboxWithTitle: title, target: self, action: #selector(toggleRecordingOption(_:)))
      toggle.frame = row.bounds.insetBy(dx: 12, dy: 2)
      toggle.tag = tag
      toggle.state = item.state
      row.addSubview(toggle)
      item.view = row
    }
    menu.addItem(.separator())
    command(1)
    command(2)
    command(3)
    if editor != nil || WindowBridge.shared.state?.editor == true { command(5) }
    if prefs.allowRecovery && RecentEdit.shared.current != nil { command(13) }
    if !pins.isEmpty || (WindowBridge.shared.state?.pins ?? 0) > 0 { command(4) }
    if WindowBridge.shared.state?.passThrough == true
      || pins.contains(where: { $0.panel.ignoresMouseEvents })
    {
      add("恢复所有贴图的鼠标交互", "cursorarrow", 14)
    }
    menu.addItem(.separator())
    add("设置…", "gearshape", 8, "⌘,")
    if let version = UpdateChecker.shared.available {
      add("查看新版本 " + version + "…", "arrow.down.circle", 18)
    }
    add("关于 Pointo", "info.circle", 9)
    add("重启 Pointo", "arrow.clockwise", 75)
    add("退出 Pointo", "power", 10, "⌘Q")
    for item in menu.items where !item.isSeparatorItem {
      item.isEnabled = canInvoke(item.tag)
    }
  }
  func canInvoke(_ tag: Int) -> Bool {
    guard NSApp.modalWindow == nil, selector == nil, !capturing else { return false }
    if let video {
      if video.continuous { return [12, 19, 63, 72].contains(tag) && !video.savingShot }
      return ((tag == 62 || tag == 70) && video.canStop) || (tag == 63 && video.canCancel)
        || (tag == 71 && video.canTogglePause)
    }
    if tag == 10 { return true }
    if scrolling != nil { return tag == 16 || tag == 17 }
    return delayTimer == nil || tag == 15
  }
  @objc func toggleRecordingOption(_ sender: NSButton) {
    invoke(sender.tag)
    let settings = RecordingOptions.load()
    guard let option = RecordingOptions.menuOptions.first(where: { $0.tag == sender.tag }) else { return }
    let enabled = settings[keyPath: option.key]
    sender.state = enabled ? .on : .off
    sender.superview?.enclosingMenuItem?.state = sender.state
  }
  @objc func menuAction(_ i: NSMenuItem) { invoke(i.tag) }
  func rememberApp() {
    if let app = NSWorkspace.shared.frontmostApplication,
      app.processIdentifier != WindowBridge.shared.pid,
      app.processIdentifier != ProcessInfo.processInfo.processIdentifier
    {
      previous = app
    }
  }
  func restore() {
    if WindowBridge.child {
      if prefsWindow == nil { WindowBridge.shared.post(.restore) }
      return
    }
    if prefsWindow?.isVisible != true, let target = previous, !target.isTerminated {
      target.activate(options: [])
    }
  }
  func invoke(_ i: Int) {
    guard NSApp.modalWindow == nil, selector == nil, !capturing else { return }
    if let video {
      if video.continuous {
        switch i {
        case 12, 72: video.snapshot()
        case 19: video.reselect()
        case 63: video.cancel()
        default: break
        }
        return
      }
      if i == 71 { video.togglePause() }
      else if i == 70 { video.toggleTools() }
      else if i == 62 { video.stop() }
      else if i == 63 { video.cancel() }
      return
    }
    if let scrolling, i != 10 {
      if i == 17 {
        scrolling.cancel()
      } else if i == 16 {
        scrolling.finish()
      } else {
        notice("请先完成或取消长截图")
      }
      return
    }
    if i == 15 {
      cancelDelay()
      return
    }
    if i == 10 {
      NSApp.terminate(nil)
      return
    }
    if i == 75 {
      restart()
      return
    }
    guard delayTimer == nil else { return }
    rememberApp()
    if [1, 2, 3, 65].contains(i) || (WindowBridge.shared.remote && [4, 5, 14].contains(i)),
      WindowBridge.shared.invoke(i)
    {
      return
    }
    if let option = RecordingOptions.menuOptions.first(where: { $0.tag == i }) {
      var options = RecordingOptions.load()
      options[keyPath: option.key].toggle()
      options.save()
      RecordingPreferences.shared.refresh()
      if WindowBridge.shared.remote { WindowBridge.shared.post(.videoOptionsChanged) }
      return
    }
    switch i {
    case 23, 25, 30: capture(delay: i - 20)
    case 43, 45, 50: capture(fullScreen: true, delay: i - 40)
    case 60, 61: selectRecording(fullScreen: i == 61)
    case 62, 71: notice("当前没有正在录制的视频")
    case 0: capture()
    case 18:
      settings(.about)
    case 16: capture(long: true)
    case 11: capture(fullScreen: true)
    case 12: capture(repeating: true)
    case 72: selectRecording(fullScreen: false, continuous: true)
    case 1, 2:
      let pb = NSPasteboard.general
      let image =
        pb.data(forType: .png).flatMap { NSBitmapImageRep(data: $0)?.cgImage }
        ?? NSImage(pasteboard: pb).flatMap(loadImage)
      guard let image else {
        notice("剪贴板里没有可用图片")
        return
      }
      if i == 1 { open(image) } else { pin(image, makeName()) }
    case 3:
      let panel = NSOpenPanel()
      panel.allowedContentTypes = [.image]
      panel.allowsMultipleSelection = false
      NSApp.activate(ignoringOtherApps: true)
      if panel.runModal() == .OK, let url = panel.url {
        guard let image = readImage(url) else {
          pointoAlert("无法打开图片")
          return
        }
        open(image, source: url)
      }
    case 4:
      let hide = pins.contains { $0.panel.isVisible }
      for pin in pins {
        if hide { pin.panel.orderOut(nil) } else { pin.panel.orderFrontRegardless() }
      }
    case 13:
      guard prefs.allowRecovery else {
        notice("请先在「截图」开启「允许继续编辑上次图片」")
        return
      }
      guard let draft = RecentEdit.shared.current else {
        notice("没有可继续编辑的图片")
        return
      }
      _ = reopen(draft)
    case 14: for pin in pins { pin.panel.ignoresMouseEvents = false }
    case 5:
      guard let editor else { notice("当前没有标注窗口"); return }
      NSApp.activate(ignoringOtherApps: true)
      editor.window.makeKeyAndOrderFront(nil)
    case 6: settings(.keys)
    case 7, 65:
      settings(i == 65 ? .recording : .screenshot)
      (prefsWindow?.contentView as? NSHostingView<SettingsView>)?.rootView.navigation.destination =
        i == 65 ? "录屏快捷指令" : "截图快捷指令"
    case 8: settings(.general)
    case 9: settings(.about)
    default: break
    }
  }
  func pin(_ image: CGImage, _ name: String) { pins.append(Pin(image, name)) }
  @discardableResult func open(
    _ image: CGImage, source: URL? = nil, anchor: CGRect? = nil, name: String? = nil,
    area: RepeatArea? = nil, restoring: Sheet? = nil, replacing: UUID? = nil, completion: ((Bool) -> Void)? = nil
  ) -> Bool {
    if WindowBridge.shared.open(
      WindowRequest(source: source, anchor: anchor, name: name, area: area, sheet: restoring, replacing: replacing),
      image: image, completion: completion)
    {
      return true
    }
    if let replacing, editor?.recaptureID != replacing {
      completion?(false)
      return false
    }
    if let old = editor {
      guard replacing != nil || old.confirm() else {
        completion?(false)
        return false
      }
      old.close(restoreFocus: false)
    }
    let current = Editor(image, source: source, anchor: anchor, name: name)
    current.captureArea = area
    if let restoring {
      current.sheet = restoring
      current.saved = restoring
      current.cropChanged()
    }
    editor = current
    current.show()
    completion?(true)
    return true
  }
  // AppKit supplies the native Move & Resize commands and their keyboard equivalents.
  func installWindowMenu(in main: NSMenu) {
    let menu = NSMenu(title: "窗口")
    main.addItem(withTitle: menu.title, action: nil, keyEquivalent: "").submenu = menu
    menu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
    NSApp.windowsMenu = menu
  }
  func settings(_ page: Page) {
    if WindowBridge.shared.settings(page) { return }
    prefs.recording = nil
    prefs.warning = ""
    let w =
      prefsWindow
      ?? SettingsWindow(
        contentRect: CGRect(x: 0, y: 0, width: 840, height: 720),
        styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
        backing: .buffered,
        defer: false)
    if prefsWindow == nil { w.center() }
    w.isReleasedWhenClosed = false
    w.title = "Pointo 设置"
    w.collectionBehavior = [.fullScreenPrimary, .fullScreenAllowsTiling]
    w.titleVisibility = .hidden
    w.titlebarAppearsTransparent = true
    w.delegate = self
    if let host = w.contentView as? NSHostingView<SettingsView> {
      host.rootView.navigation.page = page
    } else {
      let host = NSHostingView(rootView: SettingsView(navigation: SettingsNavigation(page)))
      host.sizingOptions = [.minSize]
      w.contentView = host
    }
    prefsWindow = w
    NSApp.activate(ignoringOtherApps: true)
    w.makeKeyAndOrderFront(nil)
  }
  func workflowMenu(_ editor: Editor) {
    let menu = NSMenu()
    for v in Flows.shared.items {
      let item = menu.addItem(withTitle: v.name, action: #selector(workflow(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = v.id
      if prefs.native, let img = Flows.shared.icons[v.id]?.copy() as? NSImage {
        img.size = CGSize(width: 18, height: 18)
        item.image = img
      }
    }
    if menu.items.count > 0 { menu.addItem(.separator()) }
    let it = menu.addItem(
      withTitle: "管理快捷指令…", action: #selector(menuAction(_:)), keyEquivalent: "")
    it.target = self
    it.tag = 7
    menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
  }
  @objc func workflow(_ i: NSMenuItem) {
    if let id = i.representedObject as? String,
      let item = Flows.shared.items.first(where: { $0.id == id }), let editor
    {
      Flows.shared.run(item, editor)
    }
  }
}
let app = NSApplication.shared
let controller = AppController()
#if CHECKS
  runChecks()
  exit(0)
#else
  app.delegate = controller
  app.run()
#endif
