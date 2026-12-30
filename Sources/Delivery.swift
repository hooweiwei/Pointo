import AppKit
import ImageIO
import UniformTypeIdentifiers

func makeName(_ date: Date = Date()) -> String {
  Preferences.shared.naming.next(date)
}

private func pngCandidate(_ name: String, index: Int) -> String {
  guard index > 0 else { return name }
  let suffix = String(format: "_%03ld.png", index)
  let stem = name.lowercased().hasSuffix(".png") ? String(name.dropLast(4)) : name
  return Naming.limited(stem, bytes: 255 - suffix.utf8.count) + suffix
}

func writeUniquePNG(_ image: CGImage, name: String, directory: URL) throws -> URL {
  guard let data = png(image) else { throw Failure("无法编码图片") }
  for index in 0... {
    let file = directory.appendingPathComponent(pngCandidate(name, index: index))
    do {
      try data.write(to: file, options: .withoutOverwriting)
      return file
    } catch CocoaError.fileWriteFileExists { continue }
  }
  throw Failure("无法生成文件名")
}

final class PNGSaveDelegate: NSObject, NSOpenSavePanelDelegate {
  func panel(_ sender: Any, userEnteredFilename filename: String, confirmed: Bool) -> String? {
    guard confirmed, let folder = (sender as? NSSavePanel)?.directoryURL else { return filename }
    let name = filename.lowercased().hasSuffix(".png") ? filename : filename + ".png"
    for index in 0... {
      let candidate = pngCandidate(name, index: index)
      if !FileManager.default.fileExists(atPath: folder.appendingPathComponent(candidate).path) {
        return candidate
      }
    }
    return nil
  }
}
func loadImage(_ image: NSImage) -> CGImage? {
  guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
  return cg
}
func readImage(_ url: URL) -> CGImage? {
  guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
    let info = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
    let w = info[kCGImagePropertyPixelWidth] as? Int,
    let h = info[kCGImagePropertyPixelHeight] as? Int
  else { return NSImage(contentsOf: url).flatMap(loadImage) }
  return CGImageSourceCreateThumbnailAtIndex(
    src, 0,
    [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: max(w, h),
    ] as CFDictionary)
}
func png(_ image: CGImage) -> Data? {
  let data = NSMutableData()
  guard
    let destination = CGImageDestinationCreateWithData(
      data, UTType.png.identifier as CFString, 1, nil)
  else { return nil }
  CGImageDestinationAddImage(destination, image, nil)
  guard CGImageDestinationFinalize(destination) else { return nil }
  return Data(referencing: data)
}
func copyString(_ s: String, on editor: Editor? = nil) {
  let pb = NSPasteboard.general
  pb.clearContents()
  if pb.setString(s, forType: .string) { notice("已拷贝", .success, on: editor) } else { pointoAlert("拷贝失败") }
}
let cacheBase = FileManager.default.temporaryDirectory.appendingPathComponent(
  "Pointo-\(getuid())", isDirectory: true)
func stage(_ data: Data, _ name: String, folder: String) throws -> URL {
  let directory = cacheBase.appendingPathComponent(folder).appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(
    at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  let url = directory.appendingPathComponent(name)
  try data.write(to: url, options: .atomic)
  return url
}
func cleanCache() {
  let fm = FileManager.default
  for (sub, age) in [("Clipboard", 86400.0), ("Runs", 86400.0), ("Updates", 86400.0)] {
    guard
      let items = try? fm.contentsOfDirectory(
        at: cacheBase.appendingPathComponent(sub), includingPropertiesForKeys: [.creationDateKey])
    else { continue }
    for url in items {
      guard UUID(uuidString: url.lastPathComponent) != nil else { continue }
      if let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate,
        created.timeIntervalSinceNow < -age
      {
        try? fm.removeItem(at: url)
      }
    }
  }
}
func deliver(_ cg: CGImage, _ name: String, pasteboard: NSPasteboard = .general) -> Bool {
  guard let data = png(cg) else {
    pointoAlert("无法编码图片")
    return false
  }
  let item = NSPasteboardItem()
  guard item.setData(data, forType: .png) else { return false }
  let file = try? stage(data, name, folder: "Clipboard")
  if let file { item.setString(file.absoluteString, forType: .fileURL) }
  pasteboard.clearContents()
  guard pasteboard.writeObjects([item]) else {
    if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    pointoAlert("无法写入剪贴板")
    return false
  }
  if file == nil { notice("已拷贝图片，但无法附带文件名") }
  return true
}
func savePNG(_ cg: CGImage, _ name: String, _ source: URL? = nil) -> Bool {
  let panel = NSSavePanel()
  let delegate = PNGSaveDelegate()
  panel.delegate = delegate
  panel.nameFieldStringValue = name
  panel.allowedContentTypes = [.png]
  panel.canCreateDirectories = true
  if let dir = defaults.url(forKey: "folder"), FileManager.default.isWritableFile(atPath: dir.path)
  {
    panel.directoryURL = dir
  }
  guard withExtendedLifetime(delegate, { panel.runModal() }) == .OK, let url = panel.url else {
    return false
  }
  let inputID = try? source?.resourceValues(forKeys: [.fileResourceIdentifierKey])
    .fileResourceIdentifier
  let destinationID = try? url.resourceValues(forKeys: [.fileResourceIdentifierKey])
    .fileResourceIdentifier
  if (inputID != nil && inputID?.isEqual(destinationID) == true)
    || url.resolvingSymlinksInPath().standardizedFileURL
      == source?.resolvingSymlinksInPath().standardizedFileURL
  {
    pointoAlert("请选择其他文件名，保留原图")
    return false
  }
  do {
    _ = try writeUniquePNG(
      cg, name: url.lastPathComponent, directory: url.deletingLastPathComponent())
    if !defaults.bool(forKey: "fixedFolder") {
      defaults.set(url.deletingLastPathComponent(), forKey: "folder")
    }
    return true
  } catch {
    pointoAlert("保存失败", error.localizedDescription)
    return false
  }
}
final class Pin: NSImageView {
  let cg: CGImage, name: String
  let panel = NSPanel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel, .resizable],
    backing: .buffered, defer: false)
  var base: CGSize = .zero
  let draft: Draft?
  init(_ cg: CGImage, _ name: String, draft: Draft? = nil) {
    self.draft = draft
    self.cg = cg
    self.name = name
    super.init(frame: .zero)
    panel.isReleasedWhenClosed = false
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.contentView = self
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    image = NSImage(cgImage: cg, size: CGSize(width: cg.width, height: cg.height))
    imageScaling = .scaleProportionallyUpOrDown
    let s = activeScreen()
    let r = s.visibleFrame
    let scale = min(
      1 / s.backingScaleFactor, r.width * 0.7 / CGFloat(cg.width),
      r.height * 0.7 / CGFloat(cg.height))
    base = CGSize(width: CGFloat(cg.width) * scale, height: CGFloat(cg.height) * scale)
    panel.aspectRatio = base
    panel.setFrame(
      CGRect(
        x: r.midX - base.width / 2, y: r.midY - base.height / 2, width: base.width,
        height: base.height), display: true)
    let m = NSMenu()
    for (i, n) in ["拷贝图片", "保存…", "恢复大小", "继续标注", "鼠标穿透", "原始像素大小", "关闭贴图"].enumerated() {
      let it = m.addItem(withTitle: n, action: #selector(performItem(_:)), keyEquivalent: "")
      it.tag = i
      it.target = self
    }
    menu = m
    toolTip = "拖动移动 · 滚动缩放 · ⌥ 滚动调透明度 · 右键操作 · 双击关闭"
    panel.orderFrontRegardless()
  }
  required init?(coder: NSCoder) { fatalError() }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseDown(with e: NSEvent) {
    if e.clickCount > 1 { closePin() } else { panel.performDrag(with: e) }
  }
  override func scrollWheel(with e: NSEvent) {
    if e.modifierFlags.contains(.option) {
      panel.alphaValue = min(1, max(0.15, panel.alphaValue + e.scrollingDeltaY * 0.012))
      return
    }
    resize(panel.frame.width / base.width * exp(e.scrollingDeltaY * 0.01))
  }
  func resize(_ factor: CGFloat) {
    let r = panel.frame
    let s = panel.screen?.visibleFrame ?? activeScreen().visibleFrame
    let f = max(0.15, min(factor, s.width / base.width, s.height / base.height))
    var rect = CGRect(
      x: r.midX - base.width * f / 2, y: r.midY - base.height * f / 2, width: base.width * f,
      height: base.height * f)
    rect.origin.x = max(s.minX, min(rect.minX, s.maxX - rect.width))
    rect.origin.y = max(s.minY, min(rect.minY, s.maxY - rect.height))
    panel.setFrame(rect, display: true)
  }
  @objc func performItem(_ item: NSMenuItem) {
    switch item.tag {
    case 0: _ = deliver(cg, name)
    case 1: if savePNG(cg, name) { notice("已保存图片", .success, anchor: panel.frame) }
    case 2:
      resize(1)
      panel.alphaValue = 1
    case 3:
      if draft.map({ controller.reopen($0) }) ?? controller.open(cg, name: name) { closePin() }
    case 4:
      guard !Preferences.shared.hidden else {
        notice("请先显示菜单栏图标，方便关闭穿透", .warning, anchor: panel.frame)
        return
      }
      panel.ignoresMouseEvents = true
      WindowBridge.shared.report()
      notice("从 Pointo 菜单关闭鼠标穿透", anchor: panel.frame)
    case 5: resize(CGFloat(cg.width) / (panel.backingScaleFactor * base.width))
    default: closePin()
    }
  }
  func closePin() {
    panel.orderOut(nil)
    panel.contentView = nil
    controller.pins.removeAll { $0 === self }
  }
}
