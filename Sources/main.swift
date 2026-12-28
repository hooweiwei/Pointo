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
func notice(_ text: String) {
  let host = NSHostingView(
    rootView: Text(text).foregroundColor(.white).padding(10).background(Color.black.opacity(0.86))
      .cornerRadius(10))
  let size = host.fittingSize
  let r = activeScreen().visibleFrame
  let w = NSPanel(
    contentRect: CGRect(
      x: r.midX - size.width / 2, y: r.maxY - 70, width: size.width, height: size.height),
    styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
  w.isOpaque = false
  w.backgroundColor = .clear
  w.isReleasedWhenClosed = false
  w.ignoresMouseEvents = true
  w.level = .popUpMenu
  w.contentView = host
  w.orderFrontRegardless()
  DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { w.orderOut(nil) }
}
func openSettings(_ section: String) {
  let path =
    section == "keyboard"
    ? "com.apple.Keyboard-Settings.extension" : "com.apple.preference.security?" + section
  if !NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:" + path)!) {
    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
  }
}
final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
  var editor: Editor?
  var status: NSStatusItem?
  var prefsWindow: NSWindow?
  var pins = [Pin]()
  var selector: RegionSelector?
  var previous: NSRunningApplication?
  var capturing = false
  var monitor: Any?
  let prefs = Preferences.shared
  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.accessory)
    cleanCache()
    if !defaults.bool(forKey: "migrated") {
      if let old = defaults.persistentDomain(forName: "com.weiwei.macshotlite"),
        old["hasShownGuide"] != nil
      {
        prefs.keys[globalCommands[0]] = "⇧⌘A"
        defaults.set(prefs.keys, forKey: "keys")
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
    item.button?.toolTip = "Pointo"
    item.isVisible = !prefs.hidden
    let menu = NSMenu()
    menu.delegate = self
    item.menu = menu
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
    prefs.install()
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
        if e.keyCode == 13, self.prefsWindow?.isKeyWindow == true {
          self.prefsWindow?.close()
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
    }
    prefs.recording = nil
    editor?.refresh()
  }
  func windowDidResignKey(_ notification: Notification) { prefs.recording = nil }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if Flows.shared.running != nil {
      pointoAlert("快捷指令正在运行", "请等待运行结束后退出。")
      return .terminateCancel
    }
    return editor?.confirm() == false ? .terminateCancel : .terminateNow
  }
  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.minimumWidth = 220
    menu.removeAllItems()
    func add(_ title: String, _ symbol: String, _ id: Int, _ key: String = "") {
      let i = menu.addItem(withTitle: title, action: #selector(menuAction(_:)), keyEquivalent: "")
      i.target = self
      i.tag = id
      i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      if !key.isEmpty {
        i.keyEquivalent = String(key.suffix(1)).lowercased()
        i.keyEquivalentModifierMask = modifiers(key)
      }
    }
    for (i, n) in globalCommands.enumerated() {
      add(
        n + (prefs.failures.contains(n) ? "（热键冲突）" : ""),
        ["rectangle.dashed", "doc.on.doc", "pin"][i], i,
        prefs.failures.contains(n) ? "" : prefs.keys[n] ?? "")
    }
    add("打开图片…", "folder", 3, "⌘O")
    if !pins.isEmpty { add("显示所有贴图（\(pins.count)）", "pin.fill", 4) }
    if editor != nil { add("返回标注", "pencil", 5) }
    menu.addItem(.separator())
    add("快捷键…", "keyboard", 6)
    add("管理快捷指令…", "square.2.layers.3d", 7)
    add("设置…", "gearshape", 8, "⌘,")
    menu.addItem(.separator())
    add("关于 Pointo", "info.circle", 9)
    add("退出 Pointo", "power", 10, "⌘Q")
  }
  @objc func menuAction(_ i: NSMenuItem) { invoke(i.tag) }
  func rememberApp() {
    if let app = NSWorkspace.shared.frontmostApplication,
      app.processIdentifier != ProcessInfo.processInfo.processIdentifier
    {
      previous = app
    }
  }
  func restore() {
    if prefsWindow?.isVisible != true, let target = previous, !target.isTerminated {
      target.activate(options: [])
    }
  }
  func invoke(_ i: Int) {
    guard NSApp.modalWindow == nil, selector == nil, !capturing else { return }
    rememberApp()
    switch i {
    case 0: capture()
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
    case 4: pins.forEach { $0.panel.orderFrontRegardless() }
    case 5:
      NSApp.activate(ignoringOtherApps: true)
      editor?.window.makeKeyAndOrderFront(nil)
    case 6: settings(.keys)
    case 7: settings(.flows)
    case 8: settings(.general)
    case 9: settings(.about)
    case 10: NSApp.terminate(nil)
    default: break
    }
  }
  func pin(_ image: CGImage, _ name: String) { pins.append(Pin(image, name)) }
  func open(_ image: CGImage, source: URL? = nil, anchor: CGRect? = nil) {
    if let old = editor {
      guard old.confirm() else { return }
      old.close(restoreFocus: false)
    }
    let current = Editor(image, source: source, anchor: anchor)
    editor = current
    current.show()
  }
  func settings(_ page: Page) {
    prefs.recording = nil
    prefs.warning = ""
    let w =
      prefsWindow
      ?? NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 580, height: 520),
        styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered,
        defer: false)
    if prefsWindow == nil { w.center() }
    w.isReleasedWhenClosed = false
    w.title = "Pointo 设置"
    w.level = .floating
    w.titleVisibility = .hidden
    w.titlebarAppearsTransparent = true
    w.delegate = self
    let host = NSHostingView(rootView: SettingsView(page: page))
    host.sizingOptions = []
    w.contentView = host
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
