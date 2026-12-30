import AppKit
import ScreenCaptureKit

final class ScreenAccess: ObservableObject {
  static let shared = ScreenAccess(requestHistory: defaults)
  static let resetArguments = ["reset", "ScreenCapture", "com.weiwei.pointo"]
  @Published private(set) var allowed = false
  @Published private(set) var resetting = false
  @Published private(set) var needsRestart = false
  private var requesting = false
  private var deniedByCapture = false
  private var upgraded: Bool
  private var preparingUpgrade = false
  private enum AuthorizationSource { case capture, preferences }
  private var authorizationPending: AuthorizationSource?
  private static let requestKey = "screenCaptureRequestedVersion"
  private let requestHistory: UserDefaults?
  private var hasRequestedAccess: Bool
  private let preflight: () -> Bool
  private let request: () -> Bool
  private let reset: () async -> Bool
  private let settings: () -> Void
  private let confirm: (ScreenPermissionPrompt) -> Bool

  init(
    upgraded: Bool = ScreenAccess.upgradedSinceGrant,
    requestHistory: UserDefaults? = nil,
    preflight: @escaping () -> Bool = CGPreflightScreenCaptureAccess,
    request: @escaping () -> Bool = CGRequestScreenCaptureAccess,
    reset: @escaping () async -> Bool = ScreenAccess.resetRecord,
    settings: @escaping () -> Void = { openSettings("Privacy_ScreenCapture") },
    confirm: @escaping (ScreenPermissionPrompt) -> Bool = { $0.present() }
  ) {
    self.upgraded = upgraded
    self.requestHistory = requestHistory
    hasRequestedAccess = requestHistory?.string(forKey: Self.requestKey) == appVersion
      || requestHistory?.string(forKey: "captureGrantVersion") == appVersion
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
      if preflight() {
        success = true
      } else {
        success = await reset()
        if success {
          hasRequestedAccess = false
          requestHistory?.removeObject(forKey: Self.requestKey)
        }
      }
      if success { store.set(version, forKey: key) }
      resetting = false
      preparingUpgrade = false
      refresh()
      if let source = authorizationPending {
        authorizationPending = nil
        if !allowed { _ = beginAuthorization(from: source) }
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
    if !allowed && !hasRequestedAccess && !deniedByCapture {
      _ = askSystem()
      return
    }
    openSettingsPage()
  }

  private func openSettingsPage() {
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
      if authorizationPending == nil { authorizationPending = .preferences }
      return
    }
    guard !resetting, !requesting else { return }
    refresh()
    guard !allowed else { return }
    _ = beginAuthorization(from: .preferences)
  }

  // The first request may present macOS's own Open Settings / Deny dialog.
  // Its Bool is not a button choice. Never chain another dialog or deep link.
  private func beginAuthorization(from source: AuthorizationSource) -> Bool {
    if !hasRequestedAccess && !deniedByCapture {
      if source == .capture && upgraded {
        // A reset removes the system entry. Register it only after the user accepts the guide.
        requesting = true
        let proceed = confirm(.update)
        requesting = false
        guard proceed else { return false }
        refresh()
        if allowed { return true }
      }
      return askSystem()
    }
    showHelp()
    return false
  }

  func canCapture() -> Bool {
    if preparingUpgrade {
      authorizationPending = .capture
      return false
    }
    guard !resetting, !requesting else { return false }
    refresh()
    // A fresh capture can verify a stale positive preflight after returning from Settings.
    if allowed || deniedByCapture { return true }
    return beginAuthorization(from: .capture)
  }

  func captureSucceeded() {
    upgraded = false
    hasRequestedAccess = true
    deniedByCapture = false
    if !allowed { allowed = true }
    if needsRestart { needsRestart = false }
    if !testing && defaults.string(forKey: "captureGrantVersion") != appVersion {
      defaults.set(appVersion, forKey: "captureGrantVersion")
    }
  }

  private func askSystem() -> Bool {
    hasRequestedAccess = true
    requesting = true
    defer { requesting = false }
    deniedByCapture = false
    requestHistory?.set(appVersion, forKey: Self.requestKey)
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
    if open { openSettingsPage() }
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
        if confirm(.failure) { openSettingsPage() }
        return
      }
      if askSystem() && !testing { notice("录屏权限已恢复，请重新截图") }
    }
  }
}
