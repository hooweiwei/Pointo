import Foundation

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

  func check(background: Bool = false) {
    guard !checking else { return }
    guard let raw = Bundle.main.object(forInfoDictionaryKey: "PointoReleaseURL") as? String,
      let url = URL(string: raw), url.scheme == "https"
    else {
      message = "本地构建未配置发布地址。"
      return
    }
    checking = true
    message = ""
    defaults.set(Date(), forKey: "updateAttempt")
    schedule()
    Task { @MainActor in
      defer { checking = false }
      do {
        let request = URLRequest(
          url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
          let version = try JSONDecoder().decode(PublishedRelease.self, from: data).version
        else { throw URLError(.cannotParseResponse) }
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
        message = "无法获取版本信息，请稍后重试。"
      }
    }
  }
}
