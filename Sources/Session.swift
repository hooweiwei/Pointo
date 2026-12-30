import AppKit
import ImageIO

// Keep editable annotations separately from the flattened export. The backing file
// has no directory entry and disappears when the last file descriptor closes.
final class Draft {
  let sheet: Sheet
  let name: String
  let source: URL?
  private let file: FileHandle

  init(_ editor: Editor) throws {
    sheet = editor.sheet
    name = editor.name
    source = editor.source
    var path = Array(
      FileManager.default.temporaryDirectory.appendingPathComponent("Pointo-XXXXXX").path
        .utf8CString)
    let fd = mkstemp(&path)
    guard fd >= 0 else { throw Failure("无法创建编辑缓存") }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    guard unlink(path) == 0, fcntl(fd, F_SETFD, FD_CLOEXEC) >= 0,
      let data = png(editor.renderer.image)
    else { throw Failure("无法暂存原图") }
    try handle.write(contentsOf: data)
    file = handle
    offset = 0
  }
  private let offset: UInt64
  init(packet: WindowPacket, sheet: Sheet, name: String, source: URL?) {
    file = packet.file
    offset = packet.offset
    self.sheet = sheet
    self.name = name
    self.source = source
  }
  func copyOriginal(to target: FileHandle) throws {
    try file.seek(toOffset: offset)
    while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty {
      try target.write(contentsOf: data)
    }
  }
  func image() throws -> CGImage { try Self.read(file, offset: offset) }
  static func read(_ file: FileHandle, offset: UInt64) throws -> CGImage {
    try file.seek(toOffset: offset)
    guard let data = try file.readToEnd(),
      let src = CGImageSourceCreateWithData(data as CFData, nil),
      let cg = CGImageSourceCreateImageAtIndex(src, 0, nil)
    else { throw Failure("无法读取原图") }
    return cg
  }
}

final class RecentEdit: ObservableObject {
  static let shared = RecentEdit()
  @Published private(set) var available = false
  func receiveAvailability(_ value: Bool) {
    if WindowBridge.child && available != value { available = value }
  }
  func clearFromSettings() {
    if WindowBridge.child {
      if !WindowBridge.shared.post(.clearDraft) { notice("无法清除暂存图片，请重试") }
    } else {
      clear()
    }
  }
  private var draft: Draft?
  private var deadline = Date.distantPast
  private var expiry: Timer?
  var current: Draft? {
    if draft != nil && Date() >= deadline { clear() }
    return draft
  }
  func clear() {
    expiry?.invalidate()
    expiry = nil
    draft = nil
    if available { available = false }
  }
  func remember(_ editor: Editor, existing: Draft? = nil, lifetime: TimeInterval = 600) {
    clear()
    guard Preferences.shared.allowRecovery else { return }
    do { draft = try existing ?? Draft(editor) } catch {
      notice("已输出，但无法暂存原图", .warning, on: editor)
      return
    }
    guard let draft else { return }
    if WindowBridge.child {
      WindowBridge.shared.remember(draft)
      self.draft = nil
      return
    }
    accept(draft, lifetime: lifetime)
  }
  func accept(_ draft: Draft, lifetime: TimeInterval = 600) {
    clear()
    guard Preferences.shared.allowRecovery else { return }
    self.draft = draft
    available = true
    deadline = Date().addingTimeInterval(lifetime)
    expiry = Timer.scheduledTimer(withTimeInterval: lifetime, repeats: false) { [weak self] _ in
      self?.clear()
    }
  }
}

extension AppController {
  func reopen(_ draft: Draft) -> Bool {
    do {
      return open(try draft.image(), source: draft.source, name: draft.name, restoring: draft.sheet)
    } catch {
      pointoAlert("无法继续标注", error.localizedDescription)
      return false
    }
  }
}

// The dimensions badge is a file drag handle. Only materialize a PNG once drag starts.
final class ExportBadge: NSTextField, NSDraggingSource {
  weak var owner: Editor?
  private var origin: CGPoint?
  private var staged: URL?
  private var exported: Sheet?
  init(owner: Editor) {
    self.owner = owner
    super.init(frame: .zero)
    isEditable = false
    isSelectable = false
    isBezeled = false
    drawsBackground = false
    textColor = .white
    font = .systemFont(ofSize: 12, weight: .semibold)
    alignment = .center
    wantsLayer = true
    layer?.backgroundColor = NSColor.black.withAlphaComponent(0.84).cgColor
    layer?.cornerRadius = 6
    toolTip = "拖到 Finder 或其他应用，导出当前标注图"
    setAccessibilityLabel("拖出标注图片")
  }
  required init?(coder: NSCoder) { fatalError() }
  override var intrinsicContentSize: NSSize {
    let s = super.intrinsicContentSize
    return NSSize(width: s.width + 20, height: s.height + 8)
  }
  override func draw(_ dirtyRect: NSRect) {
    cell?.draw(withFrame: bounds.insetBy(dx: 6, dy: 4), in: self)
  }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
  override func mouseDown(with event: NSEvent) { origin = event.locationInWindow }
  func prepare() throws -> URL {
    guard let owner, let image = owner.output(), let data = png(image) else {
      throw Failure("图片编码失败")
    }
    let url = try stage(data, owner.name, folder: "Clipboard")
    staged = url
    exported = owner.sheet
    return url
  }
  override func mouseDragged(with event: NSEvent) {
    guard let start = origin, start.distance(event.locationInWindow) > 3 else { return }
    origin = nil
    do {
      let url = try prepare()
      let item = NSDraggingItem(pasteboardWriter: url as NSURL)
      let icon = NSWorkspace.shared.icon(forFile: url.path)
      let p = convert(event.locationInWindow, from: nil)
      item.setDraggingFrame(CGRect(x: p.x - 24, y: p.y - 24, width: 48, height: 48), contents: icon)
      beginDraggingSession(with: [item], event: event, source: self)
    } catch { pointoAlert("拖出图片失败", error.localizedDescription) }
  }
  func draggingSession(
    _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation { .copy }
  func draggingSession(
    _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
  ) {
    complete(success: operation.contains(.copy))
  }
  func complete(success: Bool) {
    if !success, let staged {
      try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
    }
    if success, let exported { owner?.completedExport(exported, dragged: true) }
    exported = nil
    staged = nil
  }
}
