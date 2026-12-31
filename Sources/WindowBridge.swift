import AppKit
import Combine

// The app launches the same signed executable with an inherited socket.
// Only the original process owns the menu, capture, hotkeys and installer.
final class WindowBridge {
  static let shared = WindowBridge()
  static let child = !testing && CommandLine.arguments.dropFirst().first == "--pointo-windows"
  private var link: WindowChannel?
  private var process: Process?
  private var observers = Set<AnyCancellable>()
  private var idleTimer: Timer?
  private var startup: Timer?
  private var nextPage: Page?
  private var localOnly = false
  private var exiting = false
  private var requestedQuit = false
  private var approved = false
  private var reporting = false
  private var refreshing = false
  private typealias Pending = (WindowRequest, CGImage, ((Bool) -> Void)?)
  private var pending: [UUID: Pending] = [:]
  private var actions = [Int]()
  private(set) var state: WindowState?
  var pid: pid_t? { process?.processIdentifier }
  var remote: Bool { process != nil }
  var canRoute: Bool {
    !testing && !Self.child && !localOnly && !defaults.bool(forKey: "singleProcess")
      && Bundle.main.bundleIdentifier != nil
  }

  func connectChild() {
    let parent = getppid()
    var path = [CChar](repeating: 0, count: 4096)
    guard proc_pidpath(parent, &path, UInt32(path.count)) > 0,
      URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath()
        == Bundle.main.executableURL?.resolvingSymlinksInPath()
    else { exit(1) }
    link = WindowChannel(.standardInput) { [weak self] packet in
      guard let packet else { exit(0) }
      self?.receiveChild(packet)
    }
    Preferences.shared.objectWillChange.sink { [weak self] in self?.settingsChanged() }.store(
      in: &observers)
    Flows.shared.$running.dropFirst().sink { [weak self] _ in self?.report() }.store(in: &observers)
    post(.ready)
    report()
  }

  @discardableResult func post(_ message: WindowMessage) -> Bool { link?.post(message) == true }

  private func start() -> Bool {
    if remote { return !exiting }
    guard canRoute, let executable = Bundle.main.executableURL else { return false }
    var pair = [Int32](repeating: -1, count: 2)
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else {
      localOnly = true
      return false
    }
    let host = FileHandle(fileDescriptor: pair[0], closeOnDealloc: true)
    let peer = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
    _ = fcntl(pair[0], F_SETFD, FD_CLOEXEC)
    _ = fcntl(pair[1], F_SETFD, FD_CLOEXEC)
    let task = Process()
    task.executableURL = executable
    task.arguments = ["--pointo-windows"]
    task.standardInput = peer
    do { try task.run() } catch {
      localOnly = true
      return false
    }
    try? peer.close()
    process = task
    link = WindowChannel(host) { [weak self] packet in
      guard let packet else {
        self?.disconnected()
        return
      }
      self?.receiveHost(packet)
    }
    for publisher in [ScreenAccess.shared.objectWillChange, UpdateChecker.shared.objectWillChange, RecentEdit.shared.objectWillChange] {
      publisher.sink { [weak self] in
        DispatchQueue.main.async { self?.publishHost() }
      }.store(in: &observers)
    }
    startup = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak task] _ in
      if task?.isRunning == true { task?.terminate() }
    }
    return true
  }

  private func disconnected() {
    startup?.invalidate()
    idleTimer?.invalidate()
    observers.removeAll()
    link?.close()
    link = nil
    process = nil
    let lost = !exiting
    let quit = requestedQuit && approved
    if requestedQuit && !approved { controller.cancelRemoteQuit() }
    requestedQuit = false
    approved = false
    exiting = false
    state = nil
    if quit {
      NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
      return
    }
    let requests = pending
    pending.removeAll()
    let commands = actions
    actions.removeAll()
    let page = nextPage
    nextPage = nil
    if lost {
      localOnly = true
      if requests.isEmpty && commands.isEmpty && page == nil { notice("界面进程已关闭，本次将使用内置窗口") }
    }
    if let page { controller.settings(page) }
    for tag in commands { controller.invoke(tag) }
    for (_, pair) in requests { retry(pair) }
  }

  private func retry(_ pair: Pending) {
    let (request, image, completion) = pair
    controller.open(
      image, source: request.source, anchor: request.anchor, name: request.name,
      area: request.area, restoring: request.sheet, replacing: request.replacing, completion: completion)
  }

  func invoke(_ tag: Int) -> Bool {
    guard canRoute else { return false }
    if exiting {
      actions.append(tag)
      return true
    }
    guard start(), post(.invoke(tag)) else { return false }
    idleTimer?.invalidate()
    actions.append(tag)
    return true
  }

  func settings(_ page: Page) -> Bool {
    guard canRoute else { return false }
    if exiting {
      nextPage = page
      return true
    }
    guard start() else { return false }
    idleTimer?.invalidate()
    nextPage = page
    if !post(.settings(page.rawValue)) {
      nextPage = nil
      return false
    }
    return true
  }

  func open(_ request: WindowRequest, image: CGImage, completion: ((Bool) -> Void)?) -> Bool {
    guard canRoute else { return false }
    if exiting {
      pending[request.id] = (request, image, completion)
      return true
    }
    guard start() else { return false }
    idleTimer?.invalidate()
    pending[request.id] = (request, image, completion)
    let connection = link
    encoding.async {
      let packet = autoreleasepool { try? WindowPacket(.open(request), image: image) }
      DispatchQueue.main.async {
        guard connection === self.link, self.pending[request.id] != nil else { return }
        if let packet, connection?.send(packet) == true { return }
        self.failed(request.id)
      }
    }
    return true
  }
  private let encoding = DispatchQueue(label: "Pointo.window.images", qos: .userInitiated)
  private func failed(_ id: UUID) {
    guard let pair = pending.removeValue(forKey: id) else { return }
    if state?.idle == false {
      pair.2?(false)
      notice("图片传递失败，请关闭已有窗口后重试")
      return
    }
    localOnly = true
    retry(pair)
    scheduleExit()
  }

  func report() {
    guard Self.child, !reporting else { return }
    reporting = true
    DispatchQueue.main.async {
      self.reporting = false
      let c = controller
      self.post(
        .state(
          WindowState(
            editor: c.editor != nil, settings: c.prefsWindow?.windowNumber,
            pins: c.pins.count, visible: c.pins.contains { $0.panel.isVisible },
            passThrough: c.pins.contains { $0.panel.ignoresMouseEvents },
            busy: Flows.shared.running != nil, recording: c.prefs.recording != nil)))
    }
  }

  private func settingsChanged() {
    guard !refreshing else { return }
    refreshing = true
    DispatchQueue.main.async {
      self.refreshing = false
      defaults.synchronize()
      self.post(.preferences)
      self.report()
    }
  }

  private func scheduleExit() {
    idleTimer?.invalidate()
    guard state?.idle == true, pending.isEmpty, actions.isEmpty, nextPage == nil, !requestedQuit,
      !exiting
    else { return }
    idleTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
      guard let self else { return }
      self.exiting = self.post(.idle)
    }
  }

  func askToQuit() {
    guard !requestedQuit else { return }
    requestedQuit = true
    idleTimer?.invalidate()
    if exiting {
      approved = true
      return
    }
    if !post(.quit) {
      requestedQuit = false
      controller.cancelRemoteQuit()
    }
  }

  private func receiveChild(_ packet: WindowPacket) {
    let c = controller
    switch packet.message {
    case .repeatFolderChanged:
      defaults.synchronize()
      let folder = defaults.url(forKey: "repeatFolder")
      if c.prefs.repeatFolder != folder { c.prefs.repeatFolder = folder }
    case .videoOptionsChanged: RecordingPreferences.shared.refresh()
    case .settings(let name):
      if let page = Page(rawValue: name) { c.settings(page) }
    case .resumeCapture(let id): c.editor?.resumeCapture(id)
    case .invoke(let tag):
      post(.invoked)
      c.invoke(tag)
    case .open(let request):
      guard let image = try? packet.image() else {
        post(.failed(request.id))
        return
      }
      let ok = c.open(
        image, source: request.source, anchor: request.anchor, name: request.name,
        area: request.area, restoring: request.sheet, replacing: request.replacing)
      post(.accepted(request.id, ok))
    case .idle, .quit:
      let quitting: Bool
      if case .quit = packet.message { quitting = true } else { quitting = false }
      if quitting && Flows.shared.running != nil { notice("请等待快捷指令运行结束后退出") }
      guard NSApp.modalWindow == nil, Flows.shared.running == nil,
        quitting
          ? c.editor?.confirm() != false : c.editor == nil && c.prefsWindow == nil && c.pins.isEmpty
      else {
        post(.cancelled)
        report()
        return
      }
      c.prefsWindow?.makeFirstResponder(nil)
      defaults.synchronize()
      post(.exiting)
      exit(0)
    case .host(let snapshot):
      RecentEdit.shared.receiveAvailability(snapshot.hasDraft)
      ScreenAccess.shared.receive(snapshot)
      UpdateChecker.shared.receive(snapshot)
      if c.prefs.failures != snapshot.failures { c.prefs.failures = snapshot.failures }
      return
    case .conflict(let title): c.prefs.warning = "此组合已用于「" + title + "」"
    case .registered(let name, let key, let ok):
      if ok { c.prefs.commitRemote(name, key) } else { c.prefs.warning = "无法注册该组合，旧键位已保留" }
    default: return
    }
    report()
  }

  private func receiveHost(_ packet: WindowPacket) {
    let c = controller
    let updates = UpdateChecker.shared
    switch packet.message {
    case .ready:
      startup?.invalidate()
      publishHost()
    case .state(let next):
      state = next
      if next.settings != nil { nextPage = nil }
      scheduleExit()
    case .invoked: if !actions.isEmpty { actions.removeFirst() }
    case .accepted(let id, let ok): pending.removeValue(forKey: id)?.2?(ok)
    case .failed(let id): failed(id)
    case .recapture(let id, let area, let scroll): c.recapture(id, area: area, scroll: scroll)
    case .restore: c.restore()
    case .requestQuit: NSApp.terminate(nil)
    case .cancelled:
      let wasIdle = exiting
      exiting = false
      if requestedQuit {
        requestedQuit = false
        approved = false
        c.cancelRemoteQuit()
      }
      guard wasIdle else { return }
      let commands = actions
      actions.removeAll()
      for command in commands { c.invoke(command) }
      let queued = pending
      pending.removeAll()
      if let page = nextPage { _ = settings(page) }
      for (_, pair) in queued { retry(pair) }
    case .exiting:
      exiting = true
      approved = true
    case .videoCatalog(let list): VideoFlow.publishCatalog(list)
    case .preferences: c.prefs.refreshHost()
    case .register(let name, let key):
      let ok = c.prefs.register(name, key)
      if ok { c.prefs.keys[name] = key.isEmpty ? nil : key }
      post(.registered(name, key, ok))
      publishHost()
    case .clearDraft:
      RecentEdit.shared.clear()
      publishHost()
    case .draft(let sheet, let name, let source):
      RecentEdit.shared.accept(Draft(packet: packet, sheet: sheet, name: name, source: source))
    case .permissions: ScreenAccess.shared.openPermissions()
    case .authorize: ScreenAccess.shared.authorize()
    case .repair: ScreenAccess.shared.confirmRepair()
    case .restart:
      NSApp.activate(ignoringOtherApps: true)
      c.restartForPermission()
    case .refresh:
      ScreenAccess.shared.refresh()
      publishHost()
    case .automatic(let enabled): updates.automatic = enabled
    case .check: updates.check()
    case .download: updates.download()
    case .cancelDownload: updates.cancelDownload()
    case .discard: updates.discardDownload()
    case .install:
      NSApp.activate(ignoringOtherApps: true)
      updates.restart()
    default: break
    }
  }

  func remember(_ draft: Draft) {
    guard
      let packet = try? WindowPacket(.draft(draft.sheet, draft.name, draft.source), draft: draft),
      link?.send(packet) == true
    else {
      notice("无法暂存原图")
      return
    }
  }

  private func publishHost() {
    guard remote else { return }
    let a = ScreenAccess.shared
    let u = UpdateChecker.shared
    post(
      .host(
        HostState(
          allowed: a.allowed, resetting: a.resetting, needsRestart: a.needsRestart,
          checking: u.checking, downloading: u.downloading, installing: u.installing,
          staged: u.staged != nil,
          available: u.available, message: u.message, automatic: u.automatic,
          hasDraft: RecentEdit.shared.available, failures: controller.prefs.failures)))
  }
}
