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

  func installer(for arch: String) -> Asset? {
    guard let version, ["arm64", "x86_64"].contains(arch) else { return nil }
    let name = "Pointo-\(version)-macOS-\(arch).dmg"
    let expected = "https://github.com/hooweiwei/Pointo/releases/download/\(tag_name)/\(name)"
    return assets?.first {
      $0.name == name && $0.browser_download_url == expected && $0.size > 0
        && $0.digest?.range(of: "^sha256:[0-9a-f]{64}$", options: .regularExpression) != nil
    }
  }

  func download(to folder: URL, arch: String = architecture) async throws -> URL {
    guard let asset = installer(for: arch), let url = URL(string: asset.browser_download_url) else {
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
    let fm = FileManager.default
    var destination = folder.appendingPathComponent(asset.name)
    if fm.fileExists(atPath: destination.path) {
      destination = destination.deletingPathExtension().appendingPathExtension(UUID().uuidString)
        .appendingPathExtension("dmg")
    }
    try fm.moveItem(at: file, to: destination)
    return destination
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
      defaults.set(automatic, forKey: "autoUpdates")
      schedule()
    }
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
  private var downloadTask: Task<Void, Never>?
  private var release: PublishedRelease?

  func cancelDownload() { downloadTask?.cancel() }

  func download() {
    guard !checking, !downloading, let version = available else { return }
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
        let folder = try FileManager.default.url(
          for: .downloadsDirectory, in: .userDomainMask,
          appropriateFor: nil, create: true)
        let file = try await candidate.download(to: folder)
        guard !Task.isCancelled else {
          message = "安装包已保存到「下载」。"
          return
        }
        if NSWorkspace.shared.open(file) {
          message = "校验通过。请退出 Pointo，再将新版拖入「应用程序」替换。"
        } else {
          NSWorkspace.shared.activateFileViewerSelecting([file])
          message = "校验通过，请从「下载」打开安装包。"
        }
      } catch {
        message = Task.isCancelled ? "已取消下载" : (error as? Failure)?.message ?? "下载失败，请重试或查看发布页。"
      }
    }
  }

  private static func latest() async throws -> PublishedRelease {
    guard let raw = Bundle.main.object(forInfoDictionaryKey: "PointoReleaseURL") as? String,
      let url = URL(string: raw), url.scheme == "https"
    else { throw Failure("本地构建未配置发布地址。") }
    let request = URLRequest(
      url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
    let (data, response) = try await URLSession.shared.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
      throw URLError(.badServerResponse)
    }
    return try JSONDecoder().decode(PublishedRelease.self, from: data)
  }

  func check(background: Bool = false) {
    guard !checking, !downloading else {
      if background { schedule() }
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
          controller.scrolling == nil, controller.editor == nil, !controller.capturing,
          controller.delayTimer == nil, defaults.string(forKey: "updateNotified") != version
        {
          defaults.set(version, forKey: "updateNotified")
          notice("Pointo \(version) 已发布 · 在通用设置中查看")
        }
      } catch {
        message = (error as? Failure)?.message ?? "无法获取版本信息，请稍后重试。"
      }
    }
  }
}
