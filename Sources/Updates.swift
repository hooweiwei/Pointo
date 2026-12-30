import AppKit
import CryptoKit

struct PublishedRelease: Decodable {
  let tag_name: String
  let assets: [Asset]?
  let prerelease: Bool?
  let draft: Bool?
  var version: String? {
    let text = tag_name.hasPrefix("v") ? String(tag_name.dropFirst()) : tag_name
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    guard draft != true, prerelease != true, parts.count == 3,
      parts.allSatisfy({ UInt($0) != nil && $0.allSatisfy { $0.isASCII && $0.isNumber } })
    else { return nil }
    return text
  }

  struct Asset: Decodable {
    let name: String
    let browser_download_url: String
    let digest: String?
    let size: Int

    func verify(_ url: URL) throws {
      let data = try Data(contentsOf: url, options: .mappedIfSafe)
      guard data.count == size,
        digest == "sha256:" + SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()
      else { throw Failure("安装包校验失败，未打开。请重新检查更新。") }
    }
  }

  static var architecture: String {
    #if arch(arm64)
      return "arm64"
    #else
      var translated: Int32 = 0
      var size = MemoryLayout.size(ofValue: translated)
      sysctlbyname("sysctl.proc_translated", &translated, &size, nil, 0)
      return translated == 1 ? "arm64" : "x86_64"
    #endif
  }

  func installer(for arch: String, zip: Bool = false) -> Asset? {
    guard let version, ["arm64", "x86_64"].contains(arch) else { return nil }
    let name = "Pointo-\(version)-macOS-\(arch)." + (zip ? "zip" : "dmg")
    let expected = "https://github.com/hooweiwei/Pointo/releases/download/\(tag_name)/\(name)"
    return assets?.first {
      $0.name == name && $0.browser_download_url == expected && $0.size > 0
        && $0.digest?.range(of: "^sha256:[0-9a-f]{64}$", options: .regularExpression) != nil
    }
  }

  func download(arch: String = architecture) async throws -> StagedUpdate {
    guard let version, let asset = installer(for: arch, zip: true),
      let url = URL(string: asset.browser_download_url)
    else {
      throw Failure("未找到可校验的安装包，请查看发布页。")
    }
    let request = URLRequest(
      url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
    let (file, response) = try await URLSession.shared.download(for: request)
    defer { try? FileManager.default.removeItem(at: file) }
    guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https"
    else { throw Failure("下载失败，请稍后重试。") }
    try asset.verify(file)
    try Task.checkCancellation()
    let update = try StagedUpdate(version: version, asset: asset)
    try FileManager.default.moveItem(at: file, to: update.archive)
    return update
  }
}

final class UpdateChecker: ObservableObject {
  static let shared = UpdateChecker()
  @Published private(set) var checking = false
  @Published private(set) var message = ""
  @Published private(set) var available: String? = {
    guard let version = defaults.string(forKey: "knownUpdate"),
      version.compare(appVersion, options: .numeric) == .orderedDescending
    else { return nil }
    return version
  }()
  var releasePage: URL? {
    guard let raw = Bundle.main.object(forInfoDictionaryKey: "PointoGitHubURL") as? String else {
      return nil
    }
    return URL(string: raw + "/releases/latest")
  }
  init() {
    if let available { message = "发现新版本 " + available }
  }
  @Published var automatic = defaults.bool(forKey: "autoUpdates") {
    didSet {
      if WindowBridge.child { return }
      defaults.set(automatic, forKey: "autoUpdates")
      schedule()
    }
  }
  @Published private var remoteStaged = false
  var ready: Bool { staged != nil || remoteStaged }
  func receive(_ snapshot: HostState) {
    checking = snapshot.checking
    downloading = snapshot.downloading
    installing = snapshot.installing
    available = snapshot.available
    message = snapshot.message
    remoteStaged = snapshot.staged
    automatic = snapshot.automatic
  }
  private var timer: Timer?
  static func remaining(since last: Date?, now: Date) -> TimeInterval {
    guard let last, last <= now else { return 0 }
    return max(0, 86400 - now.timeIntervalSince(last))
  }
  func schedule() {
    timer?.invalidate()
    timer = nil
    guard automatic, !testing else { return }
    let delay = Self.remaining(
      since: defaults.object(forKey: "updateAttempt") as? Date, now: Date())
    let next = Timer(timeInterval: max(5, delay), repeats: false) { [weak self] _ in
      guard let self, self.automatic else { return }
      self.check(background: true)
    }
    next.tolerance = min(delay / 10, 900)
    timer = next
    RunLoop.main.add(next, forMode: .common)
  }

  @Published private(set) var downloading = false
  @Published private(set) var staged: StagedUpdate?
  @Published private(set) var installing = false
  private(set) var restartPending = false
  private var downloadTask: Task<Void, Never>?
  private var release: PublishedRelease?

  func cancelDownload() {
    if WindowBridge.child {
      WindowBridge.shared.post(.cancelDownload)
      return
    }
    downloadTask?.cancel()
  }

  func download() {
    if WindowBridge.child {
      WindowBridge.shared.post(.download)
      return
    }

    guard !checking, !downloading, !installing, staged == nil, let version = available else {
      return
    }
    guard StagedUpdate.supported(Bundle.main.bundleURL) else {
      message = "请将 Pointo.app 放入「应用程序」后重新打开，或从发布页手动安装。"
      return
    }
    downloading = true
    message = "正在下载 Pointo \(version)…"
    downloadTask = Task { @MainActor in
      defer {
        downloading = false
        downloadTask = nil
      }
      do {
        // Only the version survives a restart. Refresh its metadata before downloading.
        let candidate: PublishedRelease
        if let release, release.version == version {
          candidate = release
        } else {
          candidate = try await Self.latest()
        }
        guard candidate.version == version else {
          throw Failure("发布版本已变化，请重新检查更新。")
        }
        let update = try await candidate.download()
        try Task.checkCancellation()
        staged = update
        message = "Pointo \(version) 已下载并校验。"
      } catch {
        message = Task.isCancelled ? "已取消下载" : (error as? Failure)?.message ?? "下载失败，请重试或查看发布页。"
      }
    }
  }

  func discardDownload() {
    if WindowBridge.child {
      WindowBridge.shared.post(.discard)
      return
    }

    guard !installing else { return }
    staged?.discard()
    staged = nil
    message = "已清理下载的更新。"
  }

  func restart() {
    if WindowBridge.child {
      WindowBridge.shared.post(.install)
      return
    }

    guard !testing, let update = staged, !installing, !checking, !downloading else { return }
    guard !controller.capturing, controller.selector == nil, controller.scrolling == nil,
      controller.video == nil, controller.delayTimer == nil, !ScreenAccess.shared.resetting, Flows.shared.running == nil,
      WindowBridge.shared.state?.busy != true
    else {
      message = "请完成当前操作后再重启。"
      return
    }
    if !controller.pins.isEmpty || (WindowBridge.shared.state?.pins ?? 0) > 0,
      pointoAlert("重启会关闭所有贴图", "标注中的图片会在退出前单独询问。", ["重启并更新", "稍后"]) != 0
    {
      return
    }
    installing = true
    message = "正在准备更新…"
    Task { @MainActor in
      do {
        try await Task.detached { try update.prepare() }.value
        guard !controller.capturing, controller.selector == nil, controller.scrolling == nil,
          controller.video == nil, controller.delayTimer == nil, !ScreenAccess.shared.resetting
        else {
          postponeRestart()
          return
        }
        // terminateLater runs a nested event loop. Leave the main dispatch queue
        // before requesting termination so Launch Services can deliver its reply.
        restartPending = true
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
      } catch { installationFailed(error) }
    }
  }

  func postponeRestart() {
    restartPending = false
    installing = false
    message = "更新已保留，可稍后重启。"
  }

  func installationFailed(_ error: Error) {
    restartPending = false
    installing = false
    if WindowBridge.shared.canRoute && !WindowBridge.shared.remote {
      DispatchQueue.main.async { controller.settings(.about) }
    }
    staged = nil
    message = (error as? Failure)?.message ?? "更新失败，请从发布页手动安装。"
  }

  func launchUpdate() -> NSApplication.TerminateReply {
    let target = Bundle.main.bundleURL
    do {
      guard let update = staged, StagedUpdate.supported(target),
        StagedUpdate.matches(target, version: appVersion),
        update.version.compare(appVersion, options: .numeric) == .orderedDescending
      else { throw Failure("应用位置或版本已变化，请重新打开 Pointo。") }
      try update.exchange(with: target)
      controller.prefs.setUpdatePaused(true)
      let config = NSWorkspace.OpenConfiguration()
      config.createsNewApplicationInstance = true
      NSWorkspace.shared.openApplication(at: target, configuration: config) { running, error in
        DispatchQueue.main.async {
          do {
            let launched =
              error == nil && running != nil && running?.processIdentifier != getpid()
              && running?.isTerminated == false
            try update.finish(launched: launched, target: target)
            NSApp.reply(toApplicationShouldTerminate: true)
          } catch {
            controller.prefs.setUpdatePaused(false)
            self.installationFailed(error)
            NSApp.reply(toApplicationShouldTerminate: false)
          }
        }
      }
      return .terminateLater
    } catch {
      installationFailed(error)
      return .terminateCancel
    }
  }

  private static func latest() async throws -> PublishedRelease {
    guard let raw = Bundle.main.object(forInfoDictionaryKey: "PointoReleaseURL") as? String,
      let url = URL(string: raw), url.scheme == "https"
    else { throw Failure("本地构建未配置发布地址。") }
    let request = URLRequest(
      url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
    let (data, response) = try await URLSession.shared.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.host == "api.github.com",
      response.url?.scheme == "https"
    else {
      throw URLError(.badServerResponse)
    }
    return try JSONDecoder().decode(PublishedRelease.self, from: data)
  }

  func check(background: Bool = false) {
    if WindowBridge.child {
      WindowBridge.shared.post(.check)
      return
    }

    guard !checking, !downloading, !installing, staged == nil else {
      if background {
        defaults.set(Date(), forKey: "updateAttempt")
        schedule()
      }
      return
    }
    checking = true
    message = ""
    defaults.set(Date(), forKey: "updateAttempt")
    schedule()
    Task { @MainActor in
      defer { checking = false }
      do {
        let latest = try await Self.latest()
        guard let version = latest.version else { throw URLError(.cannotParseResponse) }
        release = latest
        available =
          version.compare(appVersion, options: .numeric) == .orderedDescending ? version : nil
        defaults.set(available, forKey: "knownUpdate")
        message = available == nil ? "已是最新版本" : "发现新版本 \(version)"
        if background, automatic, available != nil, controller.selector == nil,
          controller.scrolling == nil, controller.editor == nil,
          WindowBridge.shared.state?.editor != true, !controller.capturing,
          controller.video == nil, controller.delayTimer == nil, defaults.string(forKey: "updateNotified") != version
        {
          defaults.set(version, forKey: "updateNotified")
          notice("Pointo \(version) 已发布 · 在「关于 Pointo」中查看")
        }
      } catch {
        message = (error as? Failure)?.message ?? "无法获取版本信息，请稍后重试。"
      }
    }
  }
}
