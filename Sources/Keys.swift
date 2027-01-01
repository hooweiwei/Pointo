import Carbon
import SwiftUI

let globalActions = [
  (title: "截图并标注", icon: "rectangle.dashed", tag: 0),
  (title: "全屏截图并标注", icon: "display", tag: 11),
  (title: "滚动长截图", icon: "rectangle.portrait.and.arrow.forward", tag: 16),
  (title: "区域连续截图", icon: "rectangle.stack", tag: 72),
  (title: "重复上次截图区域", icon: "repeat", tag: 12),
  (title: "标注剪贴板图片", icon: "doc.on.doc", tag: 1),
  (title: "固定剪贴板图片", icon: "pin", tag: 2),
  (title: "显示或隐藏全部贴图", icon: "pin.slash", tag: 4),
  (title: "打开图片并标注", icon: "folder", tag: 3),
  (title: "继续编辑上次图片", icon: "clock.arrow.circlepath", tag: 13),
  (title: "返回当前标注窗口", icon: "pencil", tag: 5),
  (title: "框选或窗口录屏", icon: "record.circle", tag: 60),
  (title: "全屏录屏", icon: "display", tag: 61),
  (title: "暂停或继续录屏", icon: "pause.circle", tag: 71),
  (title: "停止录屏并保存", icon: "stop.circle", tag: 62),
]
// Titles stored in existing keyboard preferences remain stable across menu copy changes.
func commandLabel(_ name: String) -> String {
  switch name {
  case "截图并标注": return "框选或窗口截图"
  case "打开图片并标注": return "打开图片并标注…"
  case "固定": return "将图片置顶"
  case "全屏截图并标注": return "全屏截图"
  case "重复上次截图区域": return "再截上次区域"
  case "显示或隐藏全部贴图": return "显示或隐藏所有贴图"
  case "固定剪贴板图片": return "将剪贴板图片置顶"
  default: return name
  }
}
let globalCommands = globalActions.map(\.title)
let editorCommands = Tool.allCases.map(\.rawValue) + ["识别文字", "翻译", "固定", "快捷指令"]
let builtins = [
  "选择": "V", "手绘": "P", "线条": "L", "箭头": "A", "矩形": "R", "椭圆": "O", "文字": "T", "编号": "N", "模糊": "B",
  "取色": "I", "标尺": "M",
]
let codes: [UInt16: String] = [
  0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q",
  13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5",
  25: "9", 26: "7", 28: "8", 29: "0", 31: "O", 32: "U", 34: "I", 35: "P", 37: "L", 38: "J", 40: "K",
  45: "N", 46: "M",
]
func chord(_ event: NSEvent) -> String {
  guard let c = codes[event.keyCode] else { return "" }
  let f = event.modifierFlags
  return (f.contains(.control) ? "⌃" : "") + (f.contains(.option) ? "⌥" : "")
    + (f.contains(.shift) ? "⇧" : "") + (f.contains(.command) ? "⌘" : "") + c
}
func modifiers(_ s: String) -> NSEvent.ModifierFlags {
  var f = NSEvent.ModifierFlags()
  if s.contains("⌃") { f.insert(.control) }
  if s.contains("⌥") { f.insert(.option) }
  if s.contains("⇧") { f.insert(.shift) }
  if s.contains("⌘") { f.insert(.command) }
  return f
}
final class Preferences: ObservableObject {
  static let shared = Preferences()
  @Published var keys: [String: String] = {
    var keys = defaults.dictionary(forKey: "keys") as? [String: String] ?? builtins
    if let old = keys.removeValue(forKey: "框选截图"), keys[globalCommands[0]] == nil {
      keys[globalCommands[0]] = old
    }
    return keys
  }()
  @Published var closeAfterSave = !defaults.bool(forKey: "keepAfterSave") {
    didSet { defaults.set(!closeAfterSave, forKey: "keepAfterSave") }
  }
  @Published var closeAfterDrag = !defaults.bool(forKey: "keepAfterDrag") {
    didSet { defaults.set(!closeAfterDrag, forKey: "keepAfterDrag") }
  }
  @Published var theme = InterfaceTheme.load() {
    didSet {
      guard oldValue != theme else { return }
      defaults.set(try? JSONEncoder().encode(theme), forKey: "interfaceTheme")
      refreshTheme()
    }
  }
  func refreshTheme() {
    controller.editor?.outline.needsDisplay = true
    controller.editor?.canvas.needsDisplay = true
    controller.editor?.typing?.needsDisplay = true
    controller.selector?.view.needsDisplay = true
    controller.scrolling?.refreshTheme()
  }
  @Published var allowRecovery = defaults.bool(forKey: "allowRecovery") {
    didSet {
      defaults.set(allowRecovery, forKey: "allowRecovery")
      if !allowRecovery { RecentEdit.shared.clear() }
    }
  }
  @Published var naming = Naming.load(from: defaults) {
    didSet { naming.save(to: defaults) }
  }
  @Published var autoRepeat = defaults.bool(forKey: "autoRepeat") {
    didSet { defaults.set(autoRepeat, forKey: "autoRepeat") }
  }
  var continuousShortcut: String {
    for key in ["区域连续截图", "重复上次截图区域"] where !failures.contains(key) {
      if let chord = keys[key], !chord.isEmpty { return chord }
    }
    return ""
  }
  @Published var repeatFolder = defaults.url(forKey: "repeatFolder") {
    didSet {
      defaults.set(repeatFolder, forKey: "repeatFolder")
      if WindowBridge.shared.remote && oldValue != repeatFolder {
        defaults.synchronize()
        WindowBridge.shared.post(.repeatFolderChanged)
      }
    }
  }
  @Published var snapWindows = !defaults.bool(forKey: "disableWindowSnap") {
    didSet { defaults.set(!snapWindows, forKey: "disableWindowSnap") }
  }
  @Published var recognition = RecognitionMode.current {
    didSet {
      defaults.set(recognition.rawValue, forKey: "recognitionMode")
      controller.editor?.invalidateText()
    }
  }
  @Published var recording: String?
  @Published var warning = ""
  @Published var failures = Set<String>()
  @Published var initial = Tool(rawValue: defaults.string(forKey: "initial") ?? "") ?? .arrow {
    didSet { defaults.set(initial.rawValue, forKey: "initial") }
  }
  @Published var remember = !defaults.bool(forKey: "forget") {
    didSet { defaults.set(!remember, forKey: "forget") }
  }
  @Published var native = !defaults.bool(forKey: "mono") {
    didSet { defaults.set(!native, forKey: "mono") }
  }
  @Published var hidden = defaults.bool(forKey: "hidden") {
    didSet {
      defaults.set(hidden, forKey: "hidden")
      controller.status?.isVisible = !hidden || controller.video?.requiresStatus == true
      if hidden { for pin in controller.pins { pin.panel.ignoresMouseEvents = false } }
    }
  }
  private var refs: [String: EventHotKeyRef] = [:]
  private let signature: OSType = 0x504F_494E
  func refreshHost() {
    defaults.synchronize()
    let savedTheme = InterfaceTheme.load()
    if theme != savedTheme { theme = savedTheme }
    if closeAfterSave == defaults.bool(forKey: "keepAfterSave") { closeAfterSave.toggle() }
    if closeAfterDrag == defaults.bool(forKey: "keepAfterDrag") { closeAfterDrag.toggle() }
    if allowRecovery != defaults.bool(forKey: "allowRecovery") { allowRecovery.toggle() }
    let current = Naming.load(from: defaults)
    if naming != current { naming = current }
    if autoRepeat != defaults.bool(forKey: "autoRepeat") { autoRepeat.toggle() }
    if repeatFolder != defaults.url(forKey: "repeatFolder") {
      repeatFolder = defaults.url(forKey: "repeatFolder")
    }
    if snapWindows == defaults.bool(forKey: "disableWindowSnap") { snapWindows.toggle() }
    if hidden != defaults.bool(forKey: "hidden") { hidden.toggle() }
    if let saved = defaults.dictionary(forKey: "keys") as? [String: String] { keys = saved }
  }
  func commitRemote(_ name: String, _ key: String) {
    keys[name] = key.isEmpty ? nil : key
    defaults.set(keys, forKey: "keys")
    recording = nil
    warning = ""
  }
  var hasGlobalShortcut: Bool {
    globalCommands.contains { keys[$0] != nil && !failures.contains($0) }
  }
  func install() {
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(
      GetEventDispatcherTarget(),
      { _, event, _ in
        var id = EventHotKeyID()
        guard
          GetEventParameter(
            event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
            MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr
        else { return OSStatus(eventNotHandledErr) }
        if id.signature == SelectionKeys.signature {
          let code = UInt16(truncatingIfNeeded: id.id)
          DispatchQueue.main.async { controller.selector?.handleHotKey(code) }
          return noErr
        }
        guard id.signature == 0x504F_494E, id.id > 0, id.id <= UInt32(globalActions.count)
        else { return OSStatus(eventNotHandledErr) }
        let index = Int(id.id) - 1
        DispatchQueue.main.async {
          let p = Preferences.shared
          if WindowBridge.shared.state?.recording == true {
            WindowBridge.shared.post(.conflict(commandLabel(globalCommands[index])))
            return
          }
          if p.recording != nil {
            p.warning = "此组合已用于「\(commandLabel(globalCommands[index]))」"
            return
          }
          controller.invoke(globalActions[index].tag)
        }
        return noErr
      }, 1, &spec, nil, nil)
    for n in globalCommands { if let k = keys[n], !register(n, k) { failures.insert(n) } }
  }
  func setUpdatePaused(_ paused: Bool) {
    for n in globalCommands {
      if !register(n, paused ? "" : keys[n] ?? "") { failures.insert(n) }
    }
  }
  func register(_ n: String, _ key: String) -> Bool {
    guard let idx = globalCommands.firstIndex(of: n) else { return true }
    if key.isEmpty {
      if let ref = refs.removeValue(forKey: n) { UnregisterEventHotKey(ref) }
      failures.remove(n)
      return true
    }
    guard let code = codes.first(where: { $0.value == String(key.suffix(1)) })?.key else {
      return false
    }
    let f = modifiers(key)
    var flags = 0
    if f.contains(.command) { flags |= cmdKey }
    if f.contains(.option) { flags |= optionKey }
    if f.contains(.control) { flags |= controlKey }
    if f.contains(.shift) { flags |= shiftKey }
    var ref: EventHotKeyRef?
    guard
      RegisterEventHotKey(
        UInt32(code), UInt32(flags), EventHotKeyID(signature: signature, id: UInt32(idx + 1)),
        GetEventDispatcherTarget(), 0, &ref) == noErr, let ref
    else { return false }
    if let previous = refs[n] { UnregisterEventHotKey(previous) }
    refs[n] = ref
    failures.remove(n)
    return true
  }
  func set(_ name: String, _ k: String) {
    if k.isEmpty {
      if WindowBridge.child && globalCommands.contains(name) {
        WindowBridge.shared.post(.register(name, k))
        return
      }
      _ = register(name, k)
      keys.removeValue(forKey: name)
    } else {
      if globalCommands.contains(name),
        modifiers(k).intersection([.control, .option, .command]).isEmpty
      {
        warning = "全局操作需包含 ⌘、⌥ 或 ⌃"
        return
      }
      if [
        "⌘0", "⌘D", "⌘C", "⌘S", "⌘Z", "⇧⌘Z", "⌘O", "⌘Q", "⌘W", "⌘V", "⌘X", "⌘A", "⌘H", "⌘M", "⌘N", "⌘T",
        "⇧⌘3",
        "⇧⌘4", "⇧⌘5", "⇧⌘6", "⌃⇧⌘3", "⌃⇧⌘4", "⌃⇧⌘5", "⌃⇧⌘6",
      ].contains(k) {
        warning = "与系统截屏或常用命令冲突"
        return
      }
      if let other = keys.first(where: { $0.key != name && $0.value == k }) {
        warning = "已用于「\(commandLabel(other.key))」"
        return
      }
      if keys[name] != k || failures.contains(name) {
        if WindowBridge.child && globalCommands.contains(name) {
          WindowBridge.shared.post(.register(name, k))
          return
        }
        guard register(name, k) else {
          warning = "无法注册该组合，旧键位已保留"
          return
        }
      }
      keys[name] = k
    }
    defaults.set(keys, forKey: "keys")
    recording = nil
    warning = ""
  }
  func reset(_ group: Int) {
    if group == 0 {
      for n in globalCommands { set(n, "") }
    } else {
      for n in editorCommands { keys.removeValue(forKey: n) }
      keys.merge(builtins) { _, v in v }
      defaults.set(keys, forKey: "keys")
    }
    recording = nil
    warning = ""
  }
  func record(_ e: NSEvent, _ n: String) {
    if e.keyCode == 53 {
      recording = nil
      warning = ""
      return
    }
    if [51, 117].contains(e.keyCode) {
      set(n, "")
      return
    }
    let k = chord(e)
    if k.isEmpty { warning = "请使用字母或数字" } else { set(n, k) }
  }
}
