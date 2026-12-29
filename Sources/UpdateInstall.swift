import AppKit

// A private, single-use staging directory. Never clean files in Downloads.
final class StagedUpdate {
  let directory: URL
  let version: String
  let asset: PublishedRelease.Asset
  private let fm = FileManager.default
  var archive: URL { directory.appendingPathComponent(asset.name) }
  var replacement: URL { directory.appendingPathComponent("Pointo.app") }
  private(set) var installed = false
  private var keepBackup = false

  init(version: String, asset: PublishedRelease.Asset) throws {
    self.version = version
    self.asset = asset
    directory = cacheBase.appendingPathComponent("Updates").appendingPathComponent(
      UUID().uuidString)
    try fm.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
  }

  deinit { discard() }

  func discard() {
    if !keepBackup && !installed { try? fm.removeItem(at: directory) }
  }

  static func supported(_ url: URL) -> Bool {
    let home = FileManager.default.homeDirectoryForCurrentUser
    return [
      "/Applications/Pointo.app", home.appendingPathComponent("Applications/Pointo.app").path,
    ]
    .contains(url.path) && url.resolvingSymlinksInPath().path == url.path
  }

  private func run(_ path: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationReason == .exit, process.terminationStatus == 0 else {
      throw Failure("无法解包或验证应用，请从发布页手动安装。")
    }
  }

  static func matches(_ app: URL, version: String) -> Bool {
    let plist = app.appendingPathComponent("Contents/Info.plist")
    guard let data = try? Data(contentsOf: plist),
      let info = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any]
    else { return false }
    return info["CFBundleIdentifier"] as? String == "com.weiwei.pointo"
      && info["CFBundleExecutable"] as? String == "Pointo"
      && info["CFBundleShortVersionString"] as? String == version
      && info["CFBundlePackageType"] as? String == "APPL"
  }

  func prepare() throws {
    try asset.verify(archive)
    if fm.fileExists(atPath: replacement.path) { try fm.removeItem(at: replacement) }
    try run("/usr/bin/ditto", ["-x", "-k", archive.path, directory.path])
    guard Self.matches(replacement, version: version),
      let files = fm.enumerator(at: replacement, includingPropertiesForKeys: [.isSymbolicLinkKey]),
      try replacement.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false
    else { throw Failure("安装包与目标版本不匹配，请重新下载。") }
    for case let url as URL in files {
      guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
        throw Failure("安装包包含意外的链接，已取消更新。")
      }
    }
    try run("/usr/bin/codesign", ["--verify", "--strict", "--all-architectures", replacement.path])
    guard
      Bundle(url: replacement)?.executableArchitectures?.contains(
        NSNumber(value: PublishedRelease.architecture == "arm64" ? CPU_TYPE_ARM64 : CPU_TYPE_X86_64)
      ) == true
    else { throw Failure("安装包与本机芯片不匹配。") }

  }

  // Atomic exchange keeps the old bundle available until Launch Services accepts the new one.
  func exchange(with target: URL) throws {
    guard renamex_np(target.path, replacement.path, UInt32(RENAME_SWAP)) == 0 else {
      throw Failure("无法替换应用，请检查「应用程序」的写入权限，或从发布页手动安装。")
    }
    installed.toggle()
  }

  func finish(launched: Bool, target: URL) throws {
    guard installed else { return }
    if launched {
      installed = false
      discard()
    } else {
      do { try exchange(with: target) } catch {
        keepBackup = true
        // Keep the previous app outside the routine stale-download sweep.
        let backup = cacheBase.appendingPathComponent("Recovery-" + UUID().uuidString)
        try? fm.moveItem(at: directory, to: backup)
        let path = fm.fileExists(atPath: backup.path) ? backup : directory
        NSWorkspace.shared.open(path)
        throw Failure("无法自动恢复，请将打开的文件夹中的旧版拖回「应用程序」。")
      }
      discard()
      throw Failure("新版未能启动，已恢复旧版。请从发布页手动安装。")
    }
  }
}
