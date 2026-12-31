import SwiftUI

struct Flow: Identifiable, Codable {
  let id: String
  var name: String
  var pinned = false
}
struct Failure: LocalizedError {
  let message: String
  var errorDescription: String? { message }
  init(_ m: String) { message = m }
}
final class Flows: ObservableObject {
  static let shared = Flows()
  var pinnedCount: Int { items.lazy.filter(\.pinned).count }
  @Published var items: [Flow] =
    (try? JSONDecoder().decode([Flow].self, from: defaults.data(forKey: "flows") ?? Data())) ?? []
  {
    didSet { defaults.set(try? JSONEncoder().encode(items), forKey: "flows") }
  }
  @Published var available: [Flow] = []
  @Published var icons: [String: NSImage] =
    (defaults.dictionary(forKey: "flowIcons") as? [String: Data] ?? [:]).compactMapValues {
      NSImage(data: $0)
    }
  {
    didSet {
      var data = defaults.dictionary(forKey: "flowIcons") as? [String: Data] ?? [:]
      for id in oldValue.keys where icons[id] == nil { data.removeValue(forKey: id) }
      for (id, icon) in icons where oldValue[id] !== icon { data[id] = icon.tiffRepresentation }
      defaults.set(data, forKey: "flowIcons")
    }
  }
  @Published var message = ""
  @Published var loading = false
  @Published var running: String?
  @Published var listed = false
  static func parse(_ raw: String) -> [Flow] {
    raw.components(separatedBy: .newlines).compactMap { line in
      guard
        let range = line.range(
          of: #"[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}"#, options: .regularExpression)
      else { return nil }
      var name = line.replacingCharacters(in: range, with: "").trimmingCharacters(in: .whitespaces)
      if name.hasSuffix("()") { name.removeLast(2) }
      if name.hasSuffix("[]") { name.removeLast(2) }
      return Flow(id: String(line[range]), name: name.trimmingCharacters(in: .whitespaces))
    }
  }
  static func command(_ args: [String]) throws -> String {
    let task = Process()
    let pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
    task.arguments = args
    task.standardOutput = args.first == "list" ? pipe : FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    try task.run()
    let data = args.first == "list" ? pipe.fileHandleForReading.readDataToEndOfFile() : Data()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else { throw Failure("快捷指令不可用或已取消，请检查权限和输入文件。") }
    return String(decoding: data, as: UTF8.self)
  }
  private var catalogGeneration = 0
  func releaseCatalog() {
    catalogGeneration &+= 1
    loading = false
    // Keep the last availability check for shortcuts still on the toolbar.
    let saved = Set(items.map(\.id))
    available = available.filter { saved.contains($0.id) }
  }
  func reload() {
    let generation = catalogGeneration
    guard !loading else { return }
    loading = true
    message = "读取系统快捷指令…"
    DispatchQueue.global().async {
      let result = Result { try Self.command(["list", "--show-identifiers"]) }
      DispatchQueue.main.async {
        guard self.catalogGeneration == generation else { return }
        self.loading = false
        switch result {
        case .failure(let error): self.message = error.localizedDescription
        case .success(let raw):
          let all = Self.parse(raw)
          self.available = all
          self.listed = true
          self.message = all.isEmpty ? "没有找到可添加的快捷指令" : ""
          self.items = self.items.map {
            var item = $0
            if let current = all.first(where: { $0.id == item.id }) { item.name = current.name }
            return item
          }
          if Preferences.shared.native && defaults.bool(forKey: "iconApproved") { self.loadIcons() }
        }
      }
    }
  }
  func add(_ item: Flow) {
    guard !items.contains(where: { $0.id == item.id }) else { return }
    items.append(item)
    if Preferences.shared.native { askIcons() }
  }
  func askIcons() {
    if !defaults.bool(forKey: "iconApproved") {
      guard
        pointoAlert("读取系统快捷指令图标？", "仅为已添加的项目读取图标，系统可能请求自动化权限。也可以使用单色缩写。", ["读取图标", "使用单色"]) == 0
      else {
        Preferences.shared.native = false
        return
      }
      defaults.set(true, forKey: "iconApproved")
    }
    loadIcons()
  }
  func loadIcons() {
    for id in items.map(\.id) where UUID(uuidString: id) != nil {
      DispatchQueue.main.async {
        guard Preferences.shared.native, self.items.contains(where: { $0.id == id }) else { return }
        let script = NSAppleScript(
          source:
            "tell application \"Shortcuts Events\" to get icon of (first shortcut whose id is \"\(id)\")"
        )
        var error: NSDictionary?
        if let data = script?.executeAndReturnError(&error).data, let img = NSImage(data: data) {
          let icon = NSImage(size: CGSize(width: 36, height: 36))
          icon.lockFocus()
          img.draw(in: CGRect(x: 0, y: 0, width: 36, height: 36))
          icon.unlockFocus()
          self.icons[id] = icon
        } else {
          self.message = "部分图标不可用，使用名称缩写。"
        }
      }
    }
  }
  func run(_ item: Flow, _ editor: Editor) {
    guard running == nil else {
      notice("已有快捷指令正在运行", .warning, on: editor)
      return
    }
    if listed && !available.contains(where: { $0.id == item.id }) {
      pointoAlert("找不到快捷指令", "请在快捷指令设置中刷新或重新添加。")
      return
    }
    let key = "trusted." + item.id
    if !defaults.bool(forKey: key) {
      guard pointoAlert("运行「\(item.name)」？", "将传递当前合成后的 PNG。此操作可能联网或修改其他应用的内容。", ["运行", "取消"]) == 0
      else { return }
      defaults.set(true, forKey: key)
    }
    guard let cg = editor.output() else { return }
    let fileName = editor.name
    running = item.id
    notice("正在运行 \(item.name)…", on: editor)
    DispatchQueue.global(qos: .userInitiated).async { [weak editor] in
      let result = Result { () throws -> Void in
        guard let data = png(cg) else { throw Failure("无法编码图片") }
        let file = try stage(data, fileName, folder: "Runs")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        _ = try Self.command(["run", item.id, "-i", file.path])
      }
      DispatchQueue.main.async { [weak editor] in
        self.running = nil
        switch result {
        case .success: notice("已完成 \(item.name)", .success, on: editor)
        case .failure(let e): pointoAlert("指令执行失败", e.localizedDescription)
        }
      }
    }
  }
}
