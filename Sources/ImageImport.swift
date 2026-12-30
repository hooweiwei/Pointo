import AppKit
import UniformTypeIdentifiers

final class ImageDropView: NSView {
  init(button: NSStatusBarButton) {
    super.init(frame: button.bounds)
    autoresizingMask = [.width, .height]
    registerForDraggedTypes([.fileURL, .png, .tiff])
    button.addSubview(self)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func mouseDown(with event: NSEvent) { superview?.mouseDown(with: event) }
  override func rightMouseDown(with event: NSEvent) { superview?.rightMouseDown(with: event) }

  static func fileURLs(_ board: NSPasteboard) -> [URL] {
    board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
      ?? []
  }

  static func accepts(_ board: NSPasteboard) -> Bool {
    if board.types?.contains(.fileURL) == true {
      let urls = fileURLs(board)
      return urls.count == 1
        && UTType(filenameExtension: urls[0].pathExtension)?.conforms(to: .image) == true
    }
    return board.availableType(from: [.png, .tiff]) != nil
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard sender.draggingSourceOperationMask.contains(.copy),
      Self.accepts(sender.draggingPasteboard)
    else { return [] }
    (superview as? NSButton)?.highlight(true)
    return .copy
  }
  override func draggingExited(_ sender: NSDraggingInfo?) {
    (superview as? NSButton)?.highlight(false)
  }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    (superview as? NSButton)?.highlight(false)
    let board = sender.draggingPasteboard
    guard Self.accepts(board) else { return false }
    if board.types?.contains(.fileURL) == true {
      return controller.importImage(Self.fileURLs(board))
    }
    guard let image = NSImage(pasteboard: board).flatMap(loadImage) else { return false }
    return controller.importImage([], bitmap: image)
  }
}

extension AppController {
  func application(_ application: NSApplication, open urls: [URL]) {
    // Launch Services may deliver files before applicationDidFinishLaunching.
    DispatchQueue.main.async { _ = self.importImage(urls) }
  }

  func importImage(_ urls: [URL], bitmap: CGImage? = nil) -> Bool {
    guard video == nil, NSApp.modalWindow == nil, selector == nil, !capturing, scrolling == nil, delayTimer == nil
    else {
      notice("请先完成当前操作")
      return false
    }
    guard urls.count == 1 || (urls.isEmpty && bitmap != nil) else {
      notice("一次只能标注一张图片")
      return false
    }
    guard let image = bitmap ?? urls.first.flatMap(readImage) else {
      notice("无法打开图片")
      return false
    }
    rememberApp()
    return open(image, source: urls.first)
  }
}
