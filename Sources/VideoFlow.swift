import AppKit
import Combine

enum VideoFlow {
  static let catalogUpdates = PassthroughSubject<[Flow], Never>()
  static var hasReadCatalog: Bool { defaults.bool(forKey: "videoCatalogRequested") }

  static func publishCatalog(_ list: [Flow]) {
    if WindowBridge.child {
      WindowBridge.shared.post(.videoCatalog(list))
    } else {
      catalogUpdates.send(list)
    }
  }

  static func catalog() async throws -> [Flow] {
    let list = try await Task.detached {
      Flows.parse(try Flows.command(["list", "--show-identifiers"]))
    }.value
    if !hasReadCatalog {
      defaults.set(true, forKey: "videoCatalogRequested")
      defaults.synchronize()
    }
    return list
  }

  // A shortcut may move, replace or delete its input. Never hand it the original.
  static func withCopy(of file: URL, run: (URL) throws -> Void) throws {
    let fm = FileManager.default
    let directory = fm.temporaryDirectory.appendingPathComponent(
      "Pointo-Video-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(
      at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: directory) }
    let copy = directory.appendingPathComponent(file.lastPathComponent)
    try fm.copyItem(at: file, to: copy)
    try run(copy)
  }

  @MainActor static func run(_ item: Flow, file: URL, automatic: Bool = false) {
    let flows = Flows.shared
    guard flows.running == nil, WindowBridge.shared.state?.busy != true else {
      notice("已有快捷指令正在运行，视频已保留", .warning)
      return
    }
    if !automatic
      && pointoAlert(
        "运行「\(item.name)」？",
        "将传入完整录屏的副本。指令可能上传视频或修改其他文件。", ["运行", "取消"]) != 0
    {
      return
    }
    flows.running = item.id
    notice("正在运行「\(item.name)」…")
    Task {
      defer { flows.running = nil }
      do {
        let list = try await catalog()
        guard list.contains(where: { $0.id == item.id && $0.name == item.name }) else {
          throw Failure("指令已移除或改名，请重新选择。")
        }
        try await Task.detached {
          try withCopy(of: file) { copy in
            _ = try Flows.command(["run", item.id, "-i", copy.path])
          }
        }.value
        notice("已完成「\(item.name)」", .success)
      } catch {
        pointoAlert("视频指令未完成", error.localizedDescription + "\n录屏原件保存在 " + file.path)
      }
    }
  }
}
