import AppKit
import ScreenCaptureKit

final class ScreenAccess: ObservableObject {
  static let shared = ScreenAccess()
  static let resetArguments = ["reset", "ScreenCapture", "com.weiwei.pointo"]
  @Published private(set) var allowed = false
  @Published private(set) var resetting = false
  @Published private(set) var needsRestart = false
  private var requesting = false
  private var deniedByCapture = false
  private var upgraded: Bool
  private let preflight: () -> Bool
  private let request: () -> Bool
  private let reset: () async -> Bool
  private let settings: () -> Void
  private let alert: (String, String, [String]) -> Int

  init(
    upgraded: Bool = ScreenAccess.upgradedSinceGrant,
    preflight: @escaping () -> Bool = CGPreflightScreenCaptureAccess,
    request: @escaping () -> Bool = CGRequestScreenCaptureAccess,
    reset: @escaping () async -> Bool = ScreenAccess.resetRecord,
    settings: @escaping () -> Void = { openSettings("Privacy_ScreenCapture") },
    alert: @escaping (String, String, [String]) -> Int = pointoAlert
  ) {
    self.upgraded = upgraded
    self.preflight = preflight
    self.request = request
    self.reset = reset
    self.settings = settings
    self.alert = alert
  }

  private static var upgradedSinceGrant: Bool {
    if let last = defaults.string(forKey: "captureGrantVersion") { return last != appVersion }
    // Releases through 1.4.5 didn't track permission state. A saved region
    // indicates a previous successful capture, not a current authorization.
    return RepeatArea.last != nil
  }

  // Never reset other apps, other services, or another user's record.
  private static func resetRecord() async -> Bool {
    guard !testing, Bundle.main.bundleIdentifier == resetArguments.last else { return false }
    return await Task.detached {
      let task = Process()
      task.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
      task.arguments = resetArguments
      task.standardOutput = FileHandle.nullDevice
      task.standardError = FileHandle.nullDevice
      do {
        try task.run()
        task.waitUntilExit()
        return task.terminationReason == .exit && task.terminationStatus == 0
      } catch { return false }
    }.value
  }

  func receive(_ snapshot: HostState) {
    allowed = snapshot.allowed
    resetting = snapshot.resetting
    needsRestart = snapshot.needsRestart
  }
  func refresh() {
    if WindowBridge.child {
      WindowBridge.shared.post(.refresh)
      return
    }

    guard !resetting, !requesting else { return }
    let reported = preflight()
    if !reported { deniedByCapture = false }
    let granted = reported && !deniedByCapture
    if allowed != granted { allowed = granted }
    if granted && needsRestart { needsRestart = false }
  }

  func openPermissions() {
    if WindowBridge.child {
      WindowBridge.shared.post(.permissions)
      return
    }

    if !allowed { needsRestart = true }
    settings()
  }

  var statusText: String { allowed ? "已授权。" : "未授权，版本更新后需重新授权。" }

  func authorize() {
    if WindowBridge.child {
      WindowBridge.shared.post(.authorize)
      return
    }
    guard !resetting, !requesting else { return }
    refresh()
    guard !allowed else { return }
    if upgraded || deniedByCapture {
      confirmRepair()
    } else if !askSystem() {
      showHelp()
    }
  }

  func canCapture() -> Bool {
    guard !resetting, !requesting else { return false }
    refresh()
    // A fresh capture can verify a stale positive preflight after returning from Settings.
    if allowed || deniedByCapture || (!upgraded && !needsRestart && askSystem()) { return true }
    showHelp()
    return false
  }

  func captureSucceeded() {
    upgraded = false
    deniedByCapture = false
    if !allowed { allowed = true }
    if needsRestart { needsRestart = false }
    if !testing && defaults.string(forKey: "captureGrantVersion") != appVersion {
      defaults.set(appVersion, forKey: "captureGrantVersion")
    }
  }

  private func askSystem() -> Bool {
    requesting = true
    defer { requesting = false }
    deniedByCapture = false
    _ = request()
    allowed = preflight()
    needsRestart = !allowed
    return allowed
  }

  func handleDenial(_ error: Error) -> Bool {
    let failure = error as NSError
    guard failure.domain == SCStreamErrorDomain,
      failure.code == SCStreamError.Code.userDeclined.rawValue
    else { return false }
    deniedByCapture = true
    allowed = false
    needsRestart = true
    showHelp()
    return true
  }

  private func showHelp() {
    let choice = alert(
      upgraded ? "更新后需要重新确认录屏权限" : "需要确认屏幕录制权限",
      "请在系统设置中允许 Pointo 录屏。若开关已经打开，先退出并重新打开 Pointo。更新后仍反复提示时，可选择「重新授权」。",
      ["打开系统设置", "稍后处理", "重新授权…"])
    if choice == 0 { openPermissions() }
    if choice == 2 { confirmRepair() }
  }

  func confirmRepair() {
    guard !resetting, !requesting else { return }
    guard
      alert(
        "重新授权屏幕录制？",
        "这会清除当前用户对 Pointo 的录屏授权记录，包括已有的许可。其他应用和权限不受影响。请在 macOS 提示时重新允许。",
        ["重新授权", "取消"]) == 0
    else { return }
    resetting = true
    Task { @MainActor in
      let success = await reset()
      resetting = false
      guard success else {
        refresh()
        if alert(
          "未能重置录屏权限",
          "请确认从「应用程序」启动 Pointo，并退出其他副本。在系统录屏设置中移除旧的 Pointo，再添加「应用程序」中的 Pointo。",
          ["打开系统设置", "取消"]) == 0
        {
          openPermissions()
        }
        return
      }
      if askSystem() {
        if !testing { notice("录屏权限已恢复，请重新截图") }
      } else {
        // A denied or pending request must not bring either settings window forward.
        if !testing { notice("录屏权限尚未生效，请在系统设置中允许 Pointo 录屏") }
      }
    }
  }
}
