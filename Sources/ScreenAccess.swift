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
  private var preparingUpgrade = false
  private var guidePending = false
  private var requestedThisSession = false
  private let preflight: () -> Bool
  private let request: () -> Bool
  private let reset: () async -> Bool
  private let settings: () -> Void
  private let confirm: (ScreenPermissionPrompt) -> Bool

  init(
    upgraded: Bool = ScreenAccess.upgradedSinceGrant,
    preflight: @escaping () -> Bool = CGPreflightScreenCaptureAccess,
    request: @escaping () -> Bool = CGRequestScreenCaptureAccess,
    reset: @escaping () async -> Bool = ScreenAccess.resetRecord,
    settings: @escaping () -> Void = { openSettings("Privacy_ScreenCapture") },
    confirm: @escaping (ScreenPermissionPrompt) -> Bool = { $0.present() }
  ) {
    self.upgraded = upgraded
    self.preflight = preflight
    self.request = request
    self.reset = reset
    self.settings = settings
    self.confirm = confirm
  }

  private static var upgradedSinceGrant: Bool {
    if let last = defaults.string(forKey: "captureGrantVersion") {
      return last.compare(appVersion, options: .numeric) == .orderedAscending
    }
    // Releases through 1.4.5 didn't track permission state. A saved region
    // indicates a previous successful capture, not a current authorization.
    return RepeatArea.last != nil
  }

  // Only an installed host with a previous successful capture is eligible.
  // A failed preflight alone cannot distinguish an old signature from a first install.
  func prepareAfterUpdate(version: String = appVersion, store: UserDefaults = defaults) {
    let key = "captureUpgradeCheckedVersion"
    guard upgraded, !resetting, !requesting, !WindowBridge.child else { return }
    if let checked = store.string(forKey: key),
      checked.compare(version, options: .numeric) != .orderedAscending { return }

    refresh()
    if allowed {
      store.set(version, forKey: key)
      return
    }
    preparingUpgrade = true
    resetting = true
    Task { @MainActor in
      // A grant may have arrived while the app was launching.
      let success: Bool
      if preflight() { success = true } else { success = await reset() }
      if success { store.set(version, forKey: key) }
      resetting = false
      preparingUpgrade = false
      refresh()
      if guidePending {
        guidePending = false
        if !allowed { showHelp() }
      }
    }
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

    guard !requesting, !resetting else { return }
    refresh()
    // Opening the pane on its own does not register this build in the TCC list.
    // Request only after a user action, never during background cleanup.
    if !allowed && !requestedThisSession && !deniedByCapture && askSystem() { return }
    if !allowed { needsRestart = true }
    settings()
  }

  var statusText: String { allowed ? "已授权。" : "未授权，版本更新后需重新授权。" }

  func authorize() {
    if WindowBridge.child {
      WindowBridge.shared.post(.authorize)
      return
    }
    if preparingUpgrade {
      guidePending = true
      return
    }
    guard !resetting, !requesting else { return }
    refresh()
    guard !allowed else { return }
    showHelp()
  }

  func canCapture() -> Bool {
    if preparingUpgrade {
      guidePending = true
      return false
    }
    guard !resetting, !requesting else { return false }
    refresh()
    // A fresh capture can verify a stale positive preflight after returning from Settings.
    if allowed || deniedByCapture { return true }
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
    requestedThisSession = true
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
    guard !requesting, !resetting else { return }
    requesting = true
    let open = confirm(upgraded ? .update : .first)
    requesting = false
    if open { openPermissions() }
  }

  func confirmRepair() {
    if WindowBridge.child {
      WindowBridge.shared.post(.repair)
      return
    }
    guard !resetting, !requesting else { return }
    refresh()
    guard needsRestart, !allowed else { return }
    requesting = true
    let approved = confirm(.repair)
    requesting = false
    guard approved else { return }
    resetting = true
    Task { @MainActor in
      let success = await reset()
      resetting = false
      guard success else {
        refresh()
        if confirm(.failure) { openPermissions() }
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
