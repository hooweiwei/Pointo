import ScreenCaptureKit
import SwiftUI

func runChecks() {
  setbuf(stdout, nil)
  func check(_ value: Bool, _ label: String) {
    if !value {
      print("FAIL: " + label)
      exit(1)
    }
    print("PASS: " + label)
  }
  func pump() { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.15)) }
  func capture(_ view: NSView, _ name: String) {
    guard let dir = ProcessInfo.processInfo.environment["POINTO_CHECK_DIR"] else { return }
    view.layoutSubtreeIfNeeded()
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(
      to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
  }
  func checkRecordingPaint(_ session: RecordingSession) {
    let view = RecordingCanvas(frame: CGRect(x: 0, y: 0, width: 480, height: 320))
    view.session = session
    func bitmap() -> CGContext {
      let c = CGContext(data: nil, width: 960, height: 640, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      c.translateBy(x: 0, y: 640)
      c.scaleBy(x: 2, y: -2)
      return c
    }
    let partial = bitmap()
    let reference = bitmap()
    func render(_ c: CGContext, _ area: CGRect, full: Bool = false) -> Data {
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
      c.saveGState()
      c.clip(to: area)
      view.draw(full ? view.bounds : area)
      c.restoreGState()
      NSGraphicsContext.restoreGraphicsState()
      return Data(bytes: c.data!, count: c.bytesPerRow * c.height)
    }
    var previous = render(bitmap(), view.bounds)
    func compare(_ area: CGRect, _ title: String) {
      // Quartz antialiasing depends on clipping. Compare culled vs all marks under
      // identical clips, then independently check the full-frame change fits the clip.
      check(render(partial, area) == render(reference, area, full: true),
        "recording partial redraw " + title)
      let current = render(bitmap(), view.bounds)
      let x0 = max(0, Int(area.minX * 2)) * 4
      let x1 = min(partial.width, Int(area.maxX * 2)) * 4
      let stride = partial.bytesPerRow
      let covered = (0..<partial.height).allSatisfy { row in
        let y = row  // Flipped context maps y = 0 to the first bitmap row.
        let start = row * stride
        let end = start + stride
        if CGFloat(y) < area.minY * 2 || CGFloat(y) >= area.maxY * 2 {
          return previous[start..<end] == current[start..<end]
        }
        return previous[start..<(start+x0)] == current[start..<(start+x0)]
          && previous[(start+x1)..<end] == current[(start+x1)..<end]
      }
      check(covered, "recording redraw covers all changed pixels " + title)
      previous = current
    }
    let a = CGPoint(x: 55, y: 40), b = CGPoint(x: 415, y: 282)
    for tool in [Tool.pen, .arrow, .line, .rect, .oval, .text] {
      var mark = Mark(tool: tool, style: Style(color: "#FF453A", width: 3), a: a, b: b,
        points: [a, CGPoint(x: 445, y: 294), b], text: "测试 Pointo")
      if tool == .text { mark.fitText(in: view.bounds) }
      session.addMark(mark)
      compare(session.marks.last!.area, tool.rawValue)
    }
    check(session.hasMarks && session.marks.count == 6, "recording undo enabled")
    for label in ["⌘⇧S", "⌃C", ""] {
      let old = view.hintArea
      view.hint = label
      let change = old.union(view.hintArea).insetBy(dx: -2, dy: -2).integral
      check(change.width < 200 && change.height < 80, "recording shortcut update stays local")
      compare(change, "shortcut " + label)
    }
    let area = session.marks.last!.area
    session.undoMark()
    compare(area, "undo")
    session.clearMarks()
    compare(view.bounds, "clear")
    check(!session.hasMarks && session.marks.isEmpty, "recording undo disabled after clearing")
  }
  func checkSurfaces(_ editor: Editor) {
    guard let halo = editor.glow.contentView, let content = editor.window.contentView else {
      return
    }
    check(
      editor.glow.isVisible && editor.glow.ignoresMouseEvents && !editor.window.hasShadow
        && !editor.glow.hasShadow, "click-through glow without system shadow")
    check(
      editor.canvas.layer?.masksToBounds == true && editor.canvas.layer?.cornerRadius == 8
        && editor.canvas.layer?.borderWidth == 0.6, "screen-only rounded canvas and highlight")
    halo.displayIfNeeded()
    let limit = Int(82 * editor.glow.backingScaleFactor)
    check(
      halo.layer?.contents.map {
        let image = $0 as! CGImage
        return max(image.width, image.height) <= limit
      } == true,
      "halo texture bounded independently of image dimensions")
    let image = editor.window.convertToScreen(editor.canvas.frame)
    check(editor.glow.frame == image.insetBy(dx: -32, dy: -32), "32 pt centered halo")
    check(
      abs(image.minY - editor.paletteWindow.frame.maxY + AnnotationLayout.topPadding - 17) < 1,
      "17 pt visual toolbar gap")
    guard let dir = ProcessInfo.processInfo.environment["POINTO_CHECK_DIR"] else { return }
    let views = [halo, content, editor.hosting!]
    let frames = views.map { $0.window!.convertToScreen($0.frame) }
    let rect = frames.reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -18, dy: -18)
    let layers = views.map { view -> NSBitmapImageRep in
      let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
      view.cacheDisplay(in: view.bounds, to: bitmap)
      return bitmap
    }
    for (name, hex) in [("dark", "#1D2026"), ("light", "#EDF0F3"), ("white", "#FFFFFF")] {
      let shot = NSImage(size: rect.size)
      shot.lockFocus()
      RGB(hex).color.setFill()
      CGRect(origin: .zero, size: rect.size).fill()
      for (layer, frame) in zip(layers, frames) {
        layer.draw(
          in: frame.offsetBy(dx: -rect.minX, dy: -rect.minY),
          from: CGRect(origin: .zero, size: layer.size), operation: .sourceOver,
          fraction: 1, respectFlipped: true, hints: nil)
      }
      shot.unlockFocus()
      let result = NSBitmapImageRep(data: shot.tiffRepresentation!)!
      try! result.representation(using: .png, properties: [:])!.write(
        to: URL(fileURLWithPath: dir).appendingPathComponent("surface-" + name + ".png"))
    }
  }
  let base = CGContext(
    data: nil, width: 960, height: 520, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  base.setFillColor(NSColor.white.cgColor)
  base.fill(CGRect(x: 0, y: 0, width: 960, height: 520))
  base.setFillColor(NSColor.red.cgColor)
  base.fill(CGRect(x: 0, y: 400, width: 60, height: 120))
  let original = base.makeImage()!
  do {
    let tall = CGContext(data: nil, width: 1362, height: 5261, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    let edit = Editor(tall)
    defer { edit.close(restoreFocus: false) }
    let canvas = edit.canvas
    func mouse(_ type: NSEvent.EventType, _ point: CGPoint, count: Int = 1) {
      let local = CGPoint(x: point.x * edit.scale + edit.pan.x, y: point.y * edit.scale + edit.pan.y)
      let event = NSEvent.mouseEvent(with: type, location: canvas.convert(local, to: nil),
        modifierFlags: [], timestamp: 0, windowNumber: edit.window.windowNumber, context: nil,
        eventNumber: 0, clickCount: count, pressure: 1)!
      switch type {
      case .leftMouseDown: canvas.mouseDown(with: event)
      case .leftMouseDragged: canvas.mouseDragged(with: event)
      default: canvas.mouseUp(with: event)
      }
    }
    func click(_ point: CGPoint, count: Int = 1) {
      mouse(.leftMouseDown, point, count: count)
      mouse(.leftMouseUp, point, count: count)
    }
    edit.show()
    edit.choose(.rect)
    check(edit.isDocument && edit.zoom == 1 && edit.pan == .zero && !edit.switches.isVisible
      && abs(canvas.bounds.height - edit.scale * 5261) < 1, "tall image opens in full overview")
    func checkDocumentBars(_ label: String) {
      let visible = edit.screenRect
      let image = edit.window.convertToScreen(canvas.frame)
      let badge = edit.dimensions.frame
      let toolbar = edit.paletteWindow.frame
      check(visible.contains(badge) && badge.minY > image.maxY
        && visible.contains(toolbar) && toolbar.maxY < image.minY
        && toolbar.minY >= visible.minY + 10, label)
    }
    checkDocumentBars("overview reserves badge and Dock clearance")
    let focus = CGPoint(x: 640, y: 3650)
    mouse(.leftMouseDown, focus)
    mouse(.leftMouseDragged, focus.offset(350, 500))
    mouse(.leftMouseUp, focus.offset(350, 500))
    check(edit.zoom == 1 && edit.sheet.marks.count == 1, "overview drag draws without zoom")
    edit.action("撤销")
    click(focus)
    pump()
    pump()
    check(edit.zoom > 1 && edit.sheet.marks.isEmpty && !edit.isZooming &&
      abs(edit.imagePoint(CGPoint(x: 0, y: canvas.bounds.midY)).y - focus.y) < 1,
      "overview click centers the requested row without drawing")
    check(edit.switches.isVisible && !edit.switches.frame.intersects(edit.dimensions.frame)
      && !edit.switches.frame.intersects(edit.window.convertToScreen(canvas.frame)),
      "zoom controls outside image and clear of dimensions")
    checkDocumentBars("zoomed editor reserves badge and Dock clearance")
    let width = canvas.bounds.width
    let readingPan = edit.pan
    edit.choose(.pen)
    check(edit.pan == readingPan && edit.switches.isVisible, "switching tools preserves reading position")
    edit.showOverview()
    edit.finishZoom()
    check(edit.zoom == 1 && !edit.switches.isVisible, "overview hides document controls")
    let screen = edit.screenRect
    edit.window.setFrameOrigin(CGPoint(x: screen.minX + 22, y: edit.window.frame.minY))
    let home = edit.window.frame
    for _ in 0..<4 {
      click(focus)
      edit.finishZoom()
      check(abs(canvas.bounds.width - min(1362, screen.width * 0.85)) < 1,
        "reading width fits within 85 percent of screen")
      check(abs(edit.window.frame.midX - screen.midX) < 1, "zoom centers window independently of overview")
      edit.setZoom(2 / edit.fitScale)
      check(abs(edit.window.frame.midX - screen.midX) < 1 && canvas.bounds.width <= screen.width * 0.85 + 1,
        "additional zoom keeps viewport centered and capped")
      edit.moveView(CGPoint(x: -150, y: -100))
      check(edit.pan.x == -150 && edit.pan.y == -100, "zoomed document pans both axes")
      click(focus, count: 2)
      edit.finishZoom()
      check(edit.window.frame == home && edit.sheet.marks.isEmpty, "double click restores exact overview position")
    }
    edit.choose(.number)
    click(focus)
    edit.finishZoom()
    check(edit.zoom > 1 && edit.sheet.marks.isEmpty, "first number click only zooms")
    click(focus)
    click(focus, count: 2)
    edit.finishZoom()
    check(edit.zoom == 1 && edit.sheet.marks.isEmpty && edit.sheet.next == 1, "double click leaves no number")
    click(focus)
    edit.finishZoom()
    click(focus)
    check(edit.zoom > 1 && edit.sheet.marks.count == 1 &&
      edit.sheet.marks[0].a.distance(focus) < 0.1, "second click adds exactly one number at source point")
    edit.setZoom(1)
    edit.choose(.select)
    click(focus)
    edit.finishZoom()
    check(edit.selection == 0 && edit.zoom > 1, "select and focus existing mark")
    click(focus.offset(200, 120), count: 2)
    edit.finishZoom()
    check(edit.zoom == 1, "double click background restores full image")
    edit.action("撤销")
    edit.choose(.text)
    click(focus)
    edit.finishZoom()
    check(edit.typing == nil && edit.zoom > 1, "first text click only zooms")
    click(focus)
    check(edit.typing != nil, "second text click starts editing")
    edit.finishText(false)
    edit.choose(.rect)
    edit.moveView(CGPoint(x: 0, y: -99999))
    let bottom = edit.imagePoint(CGPoint(x: 0, y: edit.canvas.bounds.height))
    check(abs(bottom.y - 5261) < 0.01, "document scroll reaches last row")
    edit.canvas.displayIfNeeded()
    edit.canvas.layer?.displayIfNeeded()
    edit.moveView(CGPoint(x: 0, y: -100000))
    check(!edit.canvas.needsDisplay && edit.canvas.layer?.needsDisplay() != true,
      "scrolling beyond last row skips canvas invalidation")
    let start = edit.imagePoint(CGPoint(x: 80, y: edit.canvas.bounds.height - 90))
    edit.down(start, double: false)
    edit.drag(start.offset(55, 55), shift: false)
    edit.endDrag()
    check(edit.sheet.marks.first?.a == start && edit.output()?.height == 5261,
      "scrolled annotation uses source coordinates and exports full height")
    edit.setZoom(1)
    check(edit.canvas.bounds.width < width && edit.pan == .zero, "document overview")
    edit.fitWidth()
    check(abs(edit.canvas.bounds.width - width) < 1, "restore document width")
    check(abs(edit.imagePoint(CGPoint(x: 0, y: edit.canvas.bounds.height)).y - bottom.y) < 0.01,
      "return from overview to last reading position")
    edit.setZoom(1 / edit.fitScale)
    check(edit.zoomPercent == 100 && abs(edit.scale - 1) < 0.001, "document native size")
    edit.setCrop(CGRect(x: -12, y: 0, width: 1374, height: 5261))
    check(edit.zoomPercent == 100 && edit.sheet.marks.first?.a == start,
      "document expansion preserves zoom and marks")
  }
  do {
    let edit = Editor(original)
    edit.choose(.select)
    let p = CGPoint(x: 90, y: 90)
    var marks: [Mark] = []
    for i in 0..<5 {
      let pt = p.offset(CGFloat(i * 80), 0)
      marks.append(Mark(tool: .number, style: Style(), a: pt, b: pt, number: i + 1))
    }
    let initial = Sheet(marks: marks, next: 6)
    edit.sheet = initial
    edit.selected = [2, 1]
    func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = .command) {
      let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
        windowNumber: edit.window.windowNumber, context: nil, characters: "",
        charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
      check(edit.handle(event), "mark command \(code)")
    }
    key(30)
    check(edit.sheet.marks.map(\.number) == [1,4,2,3,5] && edit.selected == [3,2], "move block up")
    key(33)
    check(edit.sheet == initial, "move block down")
    key(30, [.command, .shift])
    check(edit.sheet.marks.map(\.number) == [1,4,5,2,3], "bring selection to front")
    key(33, [.command, .shift])
    check(edit.sheet.marks.map(\.number) == [2,3,1,4,5], "send selection to back")
    edit.action("撤销")
    edit.action("撤销")
    edit.selected = [2, 1]
    key(2)
    check(edit.selected == [6,5] && edit.sheet.marks.map(\.number) == Array(1...7)
      && edit.sheet.next == 8 && edit.sheet.marks[5].a != marks[1].a, "duplicate group and advance counter")
    edit.action("撤销")
    check(edit.sheet == initial, "undo duplication restores next number")
    edit.selected = [0, 2]
    edit.down(p, double: false, copying: true)
    edit.endDrag()
    check(edit.sheet == initial, "option click without drag")
    edit.down(p, double: false, copying: true)
    edit.drag(p.offset(10, 10), shift: false)
    key(53, [])
    check(edit.sheet == initial && edit.selected == [0,2], "escape restores original selection")
    edit.down(p, double: false, copying: true)
    edit.drag(p.offset(10, 10), shift: false)
    edit.drag(p.offset(50, 60), shift: false)
    edit.endDrag()
    check(edit.sheet.marks.count == 7 && edit.sheet.marks[6].a == marks[2].a.offset(50,60)
      && edit.sheet.marks[0] == marks[0], "option drag creates exactly one group")
    edit.action("撤销")
    check(edit.sheet == initial, "option drag is one history step")
    edit.action("重做")
    check(edit.sheet.marks.count == 7, "redo option drag")
    let cover = Mark(tool: .redact, style: Style(), a: p, b: p.offset(50,50))
    edit.sheet = Sheet(marks: [cover, marks[0]])
    check(edit.markMenu(at: p)?.items.count == 6 && edit.selection == 0, "context menu hits top privacy cover")
    edit.performMarkAction(.back)
    check(edit.sheet.marks.first == cover, "cannot send redaction behind other content")
    edit.close(restoreFocus: false)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
    try! png(original)!.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    board.writeObjects([url as NSURL])
    check(ImageDropView.accepts(board) && ImageDropView.fileURLs(board) == [url], "accept one Finder image")
    board.clearContents()
    board.writeObjects([url as NSURL, url.appendingPathExtension("png") as NSURL])
    check(!ImageDropView.accepts(board), "reject multiple files")
    board.clearContents()
    board.setData(png(original), forType: .png)
    check(ImageDropView.accepts(board), "accept dragged bitmap")
    check(controller.importImage([url]) && controller.editor?.source == url, "open imported file in editor")
    controller.editor?.close(restoreFocus: false)
  }
  do {
    var pair = [Int32](repeating: -1, count: 2)
    check(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0, "window socket pair")
    var packet: WindowPacket?
    let reader = WindowChannel(FileHandle(fileDescriptor: pair[0], closeOnDealloc: true)) {
      packet = $0
    }
    let writer = WindowChannel(FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)) { _ in }
    let sheet = Sheet(marks: [Mark(tool: .arrow, style: Style(), a: .zero, b: CGPoint(x: 35, y: 40))])
    let request = WindowRequest(name: "测试.png", sheet: sheet)
    check(writer.send(try! WindowPacket(.open(request), image: original)), "transfer image descriptor")
    pump()
    guard case .open(let decoded) = packet?.message, let image = try? packet?.image() else {
      fatalError("window request not received")
    }
    check(decoded.sheet == sheet && decoded.name == request.name && decoded.id == request.id,
          "window sheet round trip")
    check(decoded.pixels != nil && image.bitmapInfo == original.bitmapInfo, "native window pixels")
    packet = nil
    reader.close()
    writer.close()
    check(image.dataProvider?.data as Data? == original.dataProvider?.data as Data?,
          "mapped pixels survive descriptor close")
    check(!WindowState(editor: false, settings: nil, pins: 1, visible: false,
                       passThrough: false, busy: false, recording: false).idle, "hidden pins keep UI alive")
  }
  // Compare edge and corner coverage with the original full-frame paths.
  for (width, height) in [(320, 180), (80, 80), (72, 100)] {
    let glow = AnnotationGlow(image: original)
    glow.frame = CGRect(x: 0, y: 0, width: width, height: height)
    func pixels(_ reference: Bool) -> [UInt8] {
      let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      NSGraphicsContext.saveGraphicsState()
      defer { NSGraphicsContext.restoreGraphicsState() }
      NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
      if reference {
        let image = glow.bounds.insetBy(dx: 32, dy: 32)
        let r = min(8, image.width / 2, image.height / 2)
        for i in 0..<32 {
          let d = CGFloat(i)
          let f = 1 - d / 32
          let a = 0.035 * f
          NSColor.white.withAlphaComponent(0.12 * f * (1 - a) + a).setFill()
          let path = NSBezierPath()
          for offset in [d, d + 1] {
            path.append(
              NSBezierPath(
                roundedRect: image.insetBy(dx: -offset, dy: -offset),
                xRadius: r + offset, yRadius: r + offset))
          }
          path.windingRule = .evenOdd
          path.fill()
        }
      } else {
        glow.draw(glow.bounds)
      }
      return Array(
        UnsafeBufferPointer(
          start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
    }
    let old = pixels(true)
    let new = pixels(false)
    let delta = stride(from: 3, to: old.count, by: 4).map { abs(Int(old[$0]) - Int(new[$0])) }
      .max()!
    check(delta <= 1, "halo alpha matches reference at \(width)x\(height), max delta \(delta)")
  }
  func checkScreenAccess() {
    for scenario in [ScreenPermissionPrompt.first, .update] {
      let alert = scenario.dialog
      check(alert.buttons.map(\.title) == ["打开系统权限页", "取消"]
        && alert.buttons.last?.keyEquivalent == "\u{1b}" && alert.accessoryView != nil
        && alert.informativeText.contains("录屏与系统录音"), "native permission guide \(scenario)")
      check(alert.messageText == (scenario == .first ? "授权屏幕录制权限" : "更新后请重新确认录屏权限"),
        "specific permission title \(scenario)")
    }
    let repair = ScreenPermissionPrompt.repair.dialog
    check(repair.buttons.first?.hasDestructiveAction == true
      && repair.buttons.first?.keyEquivalent != "\r" && repair.accessoryView == nil,
      "reset is separate and not the default action")
    check(ScreenPermissionPrompt.failure.dialog.buttons.map(\.title) == ["打开系统权限页", "取消"],
      "reset failure requires explicit navigation")
    check(ScreenAccess.resetArguments == ["reset", "ScreenCapture", "com.weiwei.pointo"],
      "reset targets only Pointo screen capture")

    let suite = "PointoUpgradeTests-" + UUID().uuidString
    let store = UserDefaults(suiteName: suite)!
    defer { store.removePersistentDomain(forName: suite) }
    var events = [String]()
    var valid = false
    var resetOK = true
    func upgradedApp(_ upgraded: Bool = true) -> ScreenAccess {
      ScreenAccess(upgraded: upgraded, preflight: { valid },
        request: { events.append("request"); return false },
        reset: { events.append("reset"); return resetOK },
        settings: { events.append("settings") },
        confirm: { events.append(String(describing: $0)); return true })
    }
    let newInstall = upgradedApp(false)
    newInstall.prepareAfterUpdate(version: "1.5.3", store: store)
    check(events.isEmpty && !newInstall.resetting, "fresh install skips background reset")
    let upgrade = upgradedApp()
    upgrade.prepareAfterUpdate(version: "1.5.3", store: store)
    upgrade.prepareAfterUpdate(version: "1.5.3", store: store)
    pump()
    check(events == ["reset"] && !upgrade.resetting, "upgrade cleans once without prompts")
    check(!upgrade.canCapture() && events == ["reset", "update", "request"],
      "upgrade guide precedes system registration without opening settings twice")
    check(!upgrade.canCapture() && events == ["reset", "update", "request", "update", "settings"],
      "explicit retry uses the guide and settings without another request")
    upgrade.openPermissions()
    check(events.last == "settings" && events.count == 6, "no repeated system prompt in same session")
    events = []
    let restart = upgradedApp()
    restart.prepareAfterUpdate(version: "1.5.3", store: store)
    restart.prepareAfterUpdate(version: "1.5.2", store: store)
    pump()
    check(events.isEmpty, "restart and downgrade preserve permissions")
    valid = true
    let retained = upgradedApp()
    retained.prepareAfterUpdate(version: "1.5.4", store: store)
    check(retained.canCapture() && events.isEmpty, "valid grant survives upgrade")
    valid = false
    let revoked = upgradedApp()
    revoked.prepareAfterUpdate(version: "1.5.4", store: store)
    check(!revoked.resetting && events.isEmpty, "later revocation does not trigger upgrade reset")
    let pending = upgradedApp()
    pending.prepareAfterUpdate(version: "1.5.5", store: store)
    check(!pending.canCapture() && events.isEmpty, "capture waits for cleanup")
    pump()
    check(events == ["reset", "update", "request"], "early capture gets upgrade guide after cleanup")
    events = []
    let pendingSettings = upgradedApp()
    pendingSettings.prepareAfterUpdate(version: "1.5.5.1", store: store)
    pendingSettings.authorize()
    pump()
    check(events == ["reset", "request"], "preferences keep the system-first flow during cleanup")
    events = []
    let delayed = upgradedApp()
    delayed.prepareAfterUpdate(version: "1.5.6", store: store)
    valid = true
    pump()
    check(delayed.allowed && events.isEmpty, "recheck permission before cleanup")
    valid = false
    resetOK = false
    let failed = upgradedApp()
    failed.prepareAfterUpdate(version: "1.5.7", store: store)
    pump()
    check(events == ["reset"] && !failed.resetting, "failed automatic reset stays quiet")
    resetOK = true
    let retry = upgradedApp()
    retry.prepareAfterUpdate(version: "1.5.7", store: store)
    pump()
    check(events == ["reset", "reset"], "failed cleanup can retry on next launch")

    events = []
    func persistentAccess() -> ScreenAccess {
      ScreenAccess(upgraded: false, requestHistory: store, preflight: { false },
        request: { events.append("request"); return false },
        reset: { fatalError() }, settings: { events.append("settings") },
        confirm: { _ in events.append("guide"); return true })
    }
    store.set("0.0.1", forKey: "screenCaptureRequestedVersion")
    persistentAccess().openPermissions()
    check(events == ["request"], "old build does not suppress new system request")
    persistentAccess().authorize()
    check(events == ["request", "guide", "settings"], "restart after denial uses only the retry guide")
    var immediate = false
    let grantedNow = ScreenAccess(upgraded: false, preflight: { immediate },
      request: { immediate = true; return true }, reset: { fatalError() },
      settings: { fatalError() }, confirm: { _ in fatalError() })
    check(grantedNow.canCapture() && grantedNow.allowed, "immediate system grant continues capture")

    var granted = false
    var accept = false
    var resetSucceeds = true
    var grantOnRequest = false
    var requests = 0
    var resets = 0
    var settings = 0
    var prompts: [ScreenPermissionPrompt] = []
    let access = ScreenAccess(
      upgraded: true, preflight: { granted },
      request: {
        requests += 1
        granted = grantOnRequest
        return granted
      },
      reset: {
        resets += 1
        return resetSucceeds
      }, settings: { settings += 1 },
      confirm: { prompt in
        prompts.append(prompt)
        return accept
      })
    access.confirmRepair()
    check(prompts.isEmpty, "no repair before troubleshooting")
    check(!access.canCapture() && prompts == [.update] && requests == 0 && resets == 0
      && settings == 0 && !access.needsRestart, "cancel upgrade guide leaves system access untouched")
    accept = true
    check(!access.canCapture() && prompts == [.update, .update] && requests == 1 && resets == 0
      && settings == 0 && access.needsRestart, "system denial does not open preferences")
    accept = false
    prompts.removeAll()
    access.authorize()
    check(prompts == [.update] && settings == 0 && requests == 1, "cancel retry leaves settings closed")
    accept = true
    access.authorize()
    check(prompts == [.update, .update] && settings == 1 && resets == 0 && requests == 1
      && access.needsRestart && controller.prefsWindow == nil, "upgrade opens only system permissions")
    accept = false
    access.confirmRepair()
    check(prompts.last == .repair && !access.resetting && resets == 0, "cancel repair leaves grant untouched")
    accept = true
    access.confirmRepair()
    access.confirmRepair()
    check(access.resetting && !access.canCapture(), "block concurrent repairs and captures")
    pump()
    check(resets == 1 && requests == 2 && settings == 1 && access.needsRestart && !access.allowed
      && controller.prefsWindow == nil, "repair never automatically opens settings")
    resetSucceeds = false
    access.confirmRepair()
    pump()
    check(resets == 2 && requests == 2 && !access.resetting && prompts.last == .failure
      && settings == 2, "failed reset offers system page")
    resetSucceeds = true
    grantOnRequest = true
    access.confirmRepair()
    pump()
    check(access.allowed && !access.needsRestart && requests == 3 && settings == 2,
      "confirmed repair with immediate grant")
    access.confirmRepair()
    check(!access.resetting && access.canCapture() && resets == 3,
      "valid authorization bypasses guide and repair")
    check(!access.handleDenial(URLError(.timedOut)), "non-permission errors retain original diagnostics")
    accept = false
    check(access.handleDenial(NSError(domain: SCStreamErrorDomain, code: -3801))
      && access.needsRestart && prompts.last == .update, "capture denial despite positive preflight")
    access.refresh()
    check(!access.allowed && access.needsRestart && access.canCapture(),
      "stale preflight cannot hide denial but permits explicit retry")
    access.captureSucceeded()
    check(access.allowed && !access.needsRestart, "successful retry clears stale denial")
    granted = false
    check(!access.canCapture() && prompts.last == .first, "subsequent denial is not an upgrade")

    prompts = []
    settings = 0
    var firstRequests = 0
    let first = ScreenAccess(
      upgraded: false, preflight: { granted },
      request: { firstRequests += 1; return false }, reset: { fatalError() }, settings: { settings += 1 },
      confirm: { prompts.append($0); return accept })
    check(first.statusText == "未授权，版本更新后需重新授权。", "ungranted status")
    first.authorize()
    check(prompts.isEmpty && firstRequests == 1 && settings == 0 && first.needsRestart,
      "first settings authorization shows only the system prompt")
    first.authorize()
    check(prompts == [.first] && firstRequests == 1 && settings == 0, "cancel first retry guide")
    accept = true
    check(!first.canCapture() && prompts == [.first, .first] && settings == 1
      && firstRequests == 1 && first.needsRestart && controller.prefsWindow == nil, "retry deep links only once")
    granted = true
    first.refresh()
    first.authorize()
    check(first.allowed && first.statusText == "已授权。" && !first.needsRestart
      && first.canCapture() && prompts.count == 2 && settings == 1, "return from settings refreshes access")
  }
  checkScreenAccess()
  let now = Date()
  check(
    UpdateChecker.remaining(since: nil, now: now) == 0
      && UpdateChecker.remaining(since: now.addingTimeInterval(-60), now: now) == 86340
      && UpdateChecker.remaining(since: now.addingTimeInterval(-90000), now: now) == 0,
    "daily update schedule and overdue restart")
  check(
    PrivacyScan.ranges("邮箱 demo@example.org 电话 138-0000-0000").count == 2
      && PrivacyScan.ranges("11010119900101123X").count == 1
      && PrivacyScan.ranges("1234 5678 9012 3456").count == 1
      && PrivacyScan.ranges("Pointo 1.2.0").isEmpty, "privacy patterns")
  let doc = CGContext(
    data: nil, width: 128, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  for y in 0..<600 {
    doc.setFillColor(
      red: CGFloat((y * 97) % 251) / 250, green: CGFloat((y * 13) % 239) / 238, blue: 0.7, alpha: 1)
    doc.fill(CGRect(x: 0, y: y, width: 128, height: 1))
  }
  let page = doc.makeImage()!
  let stitch = ScrollStitch()
  func feed(_ top: Int) -> ScrollStitch.Step {
    try! stitch.append(page.cropping(to: CGRect(x: 0, y: top, width: 128, height: 200))!)
  }
  check(
    feed(0) == .added && feed(0) == .still && feed(60) == .added && feed(30) == .mismatch
      && feed(400) == .mismatch && stitch.height == 260,
    "scroll rejects reverse and disjoint views")
  check(
    feed(180) == .added && feed(300) == .added && feed(400) == .added && stitch.height == 600
      && stitch.thumbnail() != nil && png(stitch.image()!) == png(page),
    "scroll recovers and stitches every pixel once")
  check(
    ScrollStitch.match(
      Array(repeating: 7, count: 120 * 64), Array(repeating: 8, count: 120 * 64)) == nil,
    "ambiguous blank content never stitched")
  // A stationary header, footer, sidebar and transient scroll indicator must
  // neither vote on displacement nor invalidate the last successful frame.
  func viewport(_ offset: Int, indicator: Bool = false) -> CGImage {
    let ctx = CGContext(
      data: nil, width: 256, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(gray: 0.8, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: 256, height: 300))
    for y in stride(from: 0, to: 300, by: 12) {
      ctx.setFillColor(gray: 0.1, alpha: 1)
      ctx.fill(CGRect(x: 5, y: y, width: 60, height: 6))
    }
    ctx.draw(
      page.cropping(to: CGRect(x: 0, y: offset, width: 128, height: 170))!,
      in: CGRect(x: 74, y: 40, width: 128, height: 170))
    if indicator {
      ctx.setFillColor(gray: 0.2, alpha: 1)
      ctx.fill(CGRect(x: 236, y: 100, width: 4, height: 64))
    }
    return ctx.makeImage()!
  }
  let sticky = ScrollStitch()
  func scroll(_ pos: Int, indicator: Bool = false) -> ScrollStitch.Step {
    try! sticky.append(viewport(pos, indicator: indicator))
  }
  check(
    scroll(0) == .added && scroll(3, indicator: true) == .added && scroll(3) == .still,
    "small scroll with fixed chrome and fading scrollbar")
  check(
    scroll(50) == .added && scroll(132) == .added && scroll(230) == .added && sticky.height == 530,
    "continuous scroll with static sidebar")
  check(abs((sticky.movingCenter?.x ?? 0) * 256 - 138) <= 4
      && abs((sticky.movingCenter?.y ?? 0) * 300 - 175) <= 6,
    "wheel target follows body beside static sidebar")
  let body = sticky.image()!.cropping(to: CGRect(x: 74, y: 90, width: 128, height: 400))!
  check(
    png(body) == png(page.cropping(to: CGRect(x: 0, y: 0, width: 128, height: 400))!),
    "moving body preserves every row across fixed headers")
  check(
    ScrollStitch.heightLimit(width: 800) == 30000 && ScrollStitch.heightLimit(width: 1920) == 12500
      && ScrollStitch.heightLimit(width: 3840) == 6250, "height budget follows source width")
  let backward = ScrollStitch()
  for pos in [230, 132, 50, 3, 0] {
    let result = try! backward.append(viewport(pos), upward: true)
    check(result == .added, "prepend earlier messages at " + String(pos))
  }
  let older = backward.image()!.cropping(to: CGRect(x: 74, y: 90, width: 128, height: 400))!
  check(png(older) == png(body), "scrolling up and down preserves identical message order")
  for up in [false, true] {
    let tracking = ScrollStitch()
    func track(_ y: Int, detect: Bool = false) -> ScrollStitch.Step {
      let start = up ? 400 - y : y
      let crop = page.cropping(to: CGRect(x: 0, y: start, width: 128, height: 200))!
      return try! tracking.append(crop, upward: tracking.goingUp, track: true, detect: detect)
    }
    check(track(0) == .added && track(70, detect: true) == .added && tracking.goingUp == up,
      "detect first movement up=\(up)")
    check(track(150) == .added && track(110) == .still && track(30) == .still
      && tracking.rewind == 120, "reverse scroll tracks position")
    let expected = page.cropping(to: CGRect(x: 0, y: up ? 370 : 0, width: 128, height: 230))!
    check(png(tracking.output(trim: tracking.rewind)!) == png(expected)
      && tracking.output(trim: 0)?.height == 350, "trim and undo preserve pixels")
    check(track(100) == .still && track(180) == .added && tracking.rewind == 0
      && tracking.height == 380, "return through frontier without duplicating rows")
    let thumb = tracking.thumbnail(maxWidth: 288, maxHeight: 600)!
    check(thumb.height == 600 && thumb.width == 202, "sidebar preview preserves aspect")
  }
  for up in [false, true] {
    let frames = (up ? [400, 300, 200, 100, 0] : [0, 100, 200, 300, 400]).map {
      page.cropping(to: CGRect(x: 0, y: $0, width: 128, height: 200))!
    }
    let session = ScrollSession()
    let controls = try! session.simulate(frames, upward: up)
    check(session.size == "128 × 600 px · 高度上限 30000 px", "scroll dimensions reflect actual stitched rows")
    var statusChanges = 0
    let observer = session.objectWillChange.sink { statusChanges += 1 }
    session.pause(session.message)
    check(statusChanges == 0, "unchanged pause reason does not refresh scroll controls")
    observer.cancel()
    controls.setFrameSize(controls.fittingSize)
    capture(controls, "scroll-lost")
    let end = up ? 0..<256 : 344..<600
    check(session.preview?.rows == end && session.preview?.image.width == 240,
      "long preview follows frontier up=\(up)")
    session.beginManual()
    session.adjust(200)
    pump()
    capture(controls, "scroll-manual")
    check(session.manual && session.trim == 200 && session.preview?.rows == 172..<428,
      "manual cut follows preview when tracking is lost")
    session.endManual(apply: false)
    check(!session.manual && session.trim == 0 && session.preview?.rows == end,
      "return restores frontier")
    session.beginManual()
    session.adjust(10000)
    session.endManual(apply: true)
    check(session.trim == 400 && !session.manual, "manual cut preserves first viewport")
    session.toggleTrim()
    check(session.trim == 0 && session.preview?.rows == end, "undo manual cut")
    let strip = ScrollStitch()
    for frame in frames { _ = try! strip.append(frame, upward: up) }
    let local = strip.preview(back: 200, maxHeight: 256)!
    let expected = page.cropping(to: CGRect(x: 0, y: 200, width: 128, height: 200))!
    check(local.rows == 200..<400 && local.image.width == 163, "narrow preview keeps entire viewport")
    let cut = strip.output(trim: 200)!
    check(png(cut.cropping(to: CGRect(x: 0, y: up ? 0 : 200, width: 128, height: 200))!) == png(expected),
      "manual trim keeps correct boundary pixels")
  }
  // Render a real AppKit clip view at successive scroll positions without posting system events.
  let scrollView = NSScrollView(frame: CGRect(x: 0, y: 0, width: 128, height: 200))
  scrollView.drawsBackground = false
  let document = NSImageView(frame: CGRect(x: 0, y: 0, width: 128, height: 600))
  document.image = NSImage(cgImage: page, size: document.frame.size)
  scrollView.documentView = document
  let clip = scrollView.contentView
  let native = ScrollStitch()
  for pos in [400, 300, 200, 100, 0] {
    clip.scroll(to: CGPoint(x: 0, y: pos))
    scrollView.reflectScrolledClipView(clip)
    let rep = clip.bitmapImageRepForCachingDisplay(in: clip.bounds)!
    clip.cacheDisplay(in: clip.bounds, to: rep)
    let result = try! native.append(rep.cgImage!, track: true)
    check(result == .added, "native scroll view position " + String(pos))
  }
  check(native.height == native.width * 600 / 128, "AppKit clip view has no missing or duplicated rows")
  var slow = ScrollPacer()
  check(slow.observe(.still, at: 0) == .advance && slow.observe(.added, at: 0.5) == .wait
    && slow.factor < 1 && slow.observe(.still, at: 0.7) == .wait
    && slow.observe(.still, at: 0.9) == .advance, "slow pages reduce distance and extend settling")
  for _ in 0..<10 { _ = slow.observe(.mismatch, at: 1) }
  check(slow.factor == 0.45 && slow.observe(.still, at: 1.2) == .wait, "bounded adaptive wheel step")
  var pace = ScrollPacer()
  check(
    pace.observe(.added, at: 0) == .wait && pace.observe(.still, at: 0.1) == .wait
      && pace.observe(.still, at: 0.2) == .advance && pace.observe(.still, at: 0.5) == .wait
      && pace.observe(.still, at: 1.6) == .pause, "no queued wheel events at page boundary")
  check(
    pace.observe(.added, at: 2) == .wait && pace.observe(.mismatch, at: 2.5) == .wait
      && pace.observe(.still, at: 2.55) == .wait && pace.observe(.still, at: 2.8) == .advance,
    "auto scroll waits for a settled seam")
  let paired = Editor(original)
  controller.editor = paired
  paired.show()
  paired.choose(.arrow)
  paired.sheet.next = 7
  paired.toggleNumbering()
  pump()
  capture(paired.hosting!, "linked-initial")
  let origin = CGPoint(x: 160, y: 110)
  paired.down(origin, double: false)
  paired.drag(CGPoint(x: 400, y: 145), shift: false)
  paired.endDrag()
  pump()
  capture(paired.hosting!, "linked")
  check(
    paired.sheet.marks.map(\.tool) == [.arrow, .number] && paired.sheet.marks.last?.a == origin
      && paired.sheet.marks.last?.number == 7 && paired.sheet.next == 8,
    "linked badge shares arrow origin and configured sequence")
  paired.action("撤销")
  check(
    paired.sheet.marks.isEmpty && paired.sheet.next == 7,
    "undo removes both marks and restores sequence")
  paired.action("重做")
  paired.choose(.rect)
  paired.down(origin, double: false)
  paired.endDrag()
  check(paired.sheet.marks.count == 2 && paired.sheet.next == 8, "empty shapes consume no number")
  paired.down(CGPoint(x: 450, y: 180), double: false)
  paired.drag(CGPoint(x: 625, y: 320), shift: false)
  paired.endDrag()
  check(
    paired.sheet.next == 9 && paired.sheet.marks.last?.number == 8,
    "switching tools continues linked numbers")
  paired.choose(.text)
  let labelPoint = CGPoint(x: 200, y: 300)
  paired.down(labelPoint, double: false)
  paired.finishText(false)
  check(paired.sheet.next == 9, "cancelled text consumes no number")
  paired.down(labelPoint, double: false)
  paired.typing?.string = "重点内容"
  paired.finishText(true)
  check(
    paired.sheet.next == 10 && paired.sheet.marks.last?.a == labelPoint
      && !paired.sheet.marks[4].box.intersects(paired.sheet.marks[5].box),
    "text leaves space beside number")
  paired.beginText(4)
  paired.typing?.string = "补充说明"
  paired.finishText(true)
  check(
    paired.sheet.next == 10 && paired.sheet.marks.count == 6,
    "editing text never adds another number")
  pump()
  capture(paired.canvas, "paired-canvas")
  paired.choose(.select)
  paired.down(origin, double: false)
  paired.drag(CGPoint(x: 118, y: 110), shift: false)
  paired.endDrag()
  check(
    paired.sheet.next == 10 && paired.sheet.marks.count == 6, "moving a badge preserves numbering")
  paired.choose(.arrow)
  paired.down(CGPoint(x: 350, y: 350), double: false)
  paired.drag(CGPoint(x: 390, y: 390), shift: false)
  let escape = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
    windowNumber: paired.window.windowNumber, context: nil, characters: "\u{1b}",
    charactersIgnoringModifiers: "", isARepeat: false, keyCode: 53)!
  check(
    paired.handle(escape) && paired.sheet.next == 10 && paired.sheet.marks.count == 6,
    "cancelled linked drag restores badge and counter")
  paired.choose(.number)
  paired.down(origin, double: false)
  paired.choose(.arrow)
  check(!paired.numbering && paired.sheet.next == 11, "standalone numbering remains available")
  paired.close(restoreFocus: false)
  let sample = Editor(original)
  controller.editor = sample
  sample.show()
  sample.choose(.select)
  pump()
  let oldFrame = sample.window.frame
  let preferences = Preferences.shared
  check(preferences.closeAfterSave && preferences.closeAfterDrag, "close defaults enabled")
  check(InterfaceTheme.presets.count == 8 && preferences.theme.name == "雾蓝", "default theme")
  let oldInk = sample.ink
  let clean = png(sample.output()!)
  for (_, hex) in InterfaceTheme.presets {
    preferences.theme.hex = hex
    check(RGB(ScreenshotOutline.color).hex == hex && InterfaceTheme.load().hex == hex, "theme " + hex)
  }
  preferences.theme.hex = "#8E72C7"
  sample.choose(.arrow)
  pump()
  check(preferences.theme.hex == "#8E72C7", "theme retained on tool switch")
  let toolbar = sample.paletteWindow.contentView!
  capture(toolbar, "theme-bar")
  if let bitmap = toolbar.bitmapImageRepForCachingDisplay(in: toolbar.bounds) {
    toolbar.cacheDisplay(in: toolbar.bounds, to: bitmap)
    var purple = 0
    for y in stride(from: 0, to: bitmap.pixelsHigh, by: 5) {
      for x in stride(from: 0, to: bitmap.pixelsWide, by: 5) {
        guard let color = bitmap.colorAt(x: x, y: y) else { continue }
        let rgb = RGB(color)
        // P3 and calibrated display captures vary. Lavender has blue > red > green.
        if rgb.b > rgb.r + 25 && rgb.r > rgb.g + 12 { purple += 1 }
      }
    }
    check(purple > 25, "open toolbar renders selected theme")
  }
  check(oldInk == sample.ink && clean == png(sample.output()!), "theme leaves drawing and export untouched")
  preferences.theme.hex = "#112233"
  check(preferences.theme.name == "自定义" && InterfaceTheme.load().hex == "#112233", "custom theme persists")
  preferences.theme.followsSystem = true
  check(ScreenshotOutline.color == NSColor.controlAccentColor, "system accent mode")
  preferences.theme = InterfaceTheme()
  sample.choose(.select)
  let hud = Notice.shared.panel
  notice("已拷贝图片", .success, on: sample)
  pump()
  let anchor = sample.window.convertToScreen(sample.canvas.frame)
  check(hud.isVisible && hud.ignoresMouseEvents && !hud.isKeyWindow
    && abs(hud.frame.midX-anchor.midX) <= 1 && abs(hud.frame.midY-anchor.midY) <= 1, "HUD centered and noninteractive")
  capture(hud.contentView!, "hud-success")
  let smallBounds = CGRect(x: -400, y: 200, width: 45, height: 24)
  let leftDisplay = CGRect(x: -960, y: 0, width: 960, height: 640)
  let tinyNotice = Notice.frame(size: hud.frame.size, anchor: smallBounds, screen: leftDisplay)
  check(leftDisplay.contains(tinyNotice) && !tinyNotice.intersects(smallBounds), "HUD avoids tiny image on second display")
  notice("未识别到文字", .warning, on: sample)
  pump()
  check(hud === Notice.shared.panel, "HUD reused")
  capture(hud.contentView!, "hud-warning")
  sample.captureArea = RepeatArea(display: "test", size: CGSize(width: 1600, height: 900),
    scale: 1, rect: CGRect(x: 100, y: 100, width: 960, height: 520))
  sample.layout()
  let bounds = sample.window.convertToScreen(sample.canvas.frame)
  check(abs(sample.dimensions.frame.minX - bounds.minX) <= 1
    && abs(sample.switches.frame.maxX - bounds.maxX) <= 1
    && !sample.dimensions.frame.intersects(sample.switches.frame), "left dimensions and right capture actions")
  if let bar = sample.switches.contentView { capture(bar, "capture-actions") }
  let token = UUID()
  func strategy(_ listed: Set<pid_t>, _ registered: Set<CGWindowID>) -> CaptureWindows.Exclusion {
    CaptureWindows.strategy(processes: [123, 456], listed: listed, host: 123,
      panels: [10, 11, 12], registered: registered)
  }
  check(strategy([123, 456], []) == .applications, "both capture processes excluded")
  check(strategy([], [10, 11, 12]) == .windows, "window-only inventory can start scrolling")
  check(strategy([456], [10]) == .otherApps && strategy([], []) == .otherApps,
    "missing host and preview never produce an unrestricted scroll filter")
  check(strategy([123], [10]) == .applications, "hidden editor does not block host exclusion")
  let exclusions = CaptureWindows.excludedIDs(known: [10, 11, 12, 16],
    owners: [13: 123, 14: 456, 15: 789, 16: 456], processes: [123, 456], settings: 16)
  check(exclusions == [10, 11, 12, 13, 14], "exclude anonymous panels and both processes but keep settings and other apps")
  check(CaptureWindows.excludedIDs(known: [10, 11, 12], owners: [:], processes: [123],
    settings: nil) == [10, 11, 12], "missing application list falls back to overlay IDs")
  sample.suspendCapture(token)
  check(!sample.switches.isVisible && !sample.dimensions.isVisible && !sample.paletteWindow.isVisible
    && !sample.glow.isVisible, "hide all editor overlays before recapture")
  sample.resumeCapture(UUID())
  check(!sample.window.isVisible, "stale capture cannot restore editor")
  sample.resumeCapture(token)
  check(sample.window.isVisible && sample.recaptureID == nil && sample.switches.isVisible
    && sample.dimensions.isVisible && sample.paletteWindow.isVisible && sample.glow.isVisible,
    "cancel restores original editor and overlays")
  sample.captureArea = nil
  sample.layout()
  check(!sample.switches.isVisible, "no screen actions for imported images")
  func windowMouse(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
    NSEvent.mouseEvent(
      with: type, location: CGPoint(x: x, y: 80), modifierFlags: [], timestamp: 0,
      windowNumber: sample.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
      pressure: 1)!
  }
  sample.canvas.mouseDown(with: windowMouse(.leftMouseDown, 100))
  sample.canvas.mouseDragged(with: windowMouse(.leftMouseDragged, 120))
  sample.canvas.mouseUp(with: windowMouse(.leftMouseUp, 100))
  pump()
  check(
    abs(sample.window.frame.minX - oldFrame.minX - 20) < 1 && !sample.dirty
      && !sample.paletteWindow.frame.intersects(sample.window.frame),
    "move editor without editing or covering image")
  check(abs(hud.frame.midX - sample.window.frame.midX) <= 1, "HUD follows moving editor")
  sample.setCrop(CGRect(x: 100, y: 40, width: 800, height: 400))
  sample.applyPrivacy([
    CGRect(x: 10, y: 20, width: 40, height: 50), CGRect(x: 100, y: 200, width: 160, height: 55),
  ])
  check(
    sample.sheet.marks.first?.a == CGPoint(x: 110, y: 60)
      && sampleRGB(sample.output()!, x: 25, y: 30)?.hex == "#333333",
    "opaque privacy covers with crop offset")
  sample.action("撤销")
  check(sample.sheet.marks.isEmpty && sample.sheet.crop != nil, "undo privacy as one group")
  sample.choose(.text)
  sample.apply {
    $0.size = 36
    $0.color = "#333333"
    $0.outline = false
  }
  sample.down(CGPoint(x: 160, y: 100), double: false)
  sample.typing?.string = "demo@example.com"
  sample.finishText(true)
  sample.choose(.blur)
  sample.scanPrivacy()
  let scanLimit = Date().addingTimeInterval(45)
  while sample.privacyTask != nil && Date() < scanLimit { pump() }
  check(
    sample.sheet.marks.contains { $0.tool == .redact && $0.box.contains(CGPoint(x: 220, y: 120)) },
    "Vision detects synthetic email with top-left coordinates")
  sample.close(restoreFocus: false)
  let e = Editor(original)
  controller.editor = e
  e.show()
  pump()
  check(
    e.loupe == nil && e.ocr == nil && e.renderer.context == nil,
    "plain editor defers optional tools")
  func draw(_ t: Tool, _ x: CGFloat, _ y: CGFloat, _ a: CGFloat, _ b: CGFloat) {
    e.choose(t)
    e.down(CGPoint(x: x, y: y), double: false)
    e.drag(CGPoint(x: a, y: b), shift: false)
    e.endDrag()
  }
  print("frames", e.window.frame, e.paletteWindow.frame)
  check(e.paletteWindow.frame.width > 350 && e.paletteWindow.frame.height > 40, "floating toolbar")
  check(e.paletteWindow.isVisible && e.dimensions.isVisible, "child windows visible")
  let content = e.window.contentView!
  let outline = content.subviews.compactMap { $0 as? ScreenshotOutline }.first!
  check(
    outline.nodes.count == 8
      && outline.nodes.allSatisfy {
        outline.bounds.contains(CGRect(origin: $0, size: .zero).insetBy(dx: -4.25, dy: -4.25))
      }, "eight complete screenshot nodes")
  check(content.hitTest(CGPoint(x: 10, y: 10)) === e.canvas, "outline passes canvas clicks")
  check(
    e.canvas.frame.size == CGSize(width: 960 * e.scale, height: 520 * e.scale),
    "canvas scale preserved")
  check(
    sampleRGB(e.output()!, x: 0, y: 0)?.hex == "#FF0000", "screenshot frame excluded from export")
  check(
    MainGlyph.allCases.count == 20
      && MainGlyph.allCases.allSatisfy {
        $0.image.isValid && $0.image.isTemplate && $0.image.size == CGSize(width: 24, height: 24)
      }, "19 Hugeicons and caret are template images")
  check(
    SecondaryGlyph.allCases.count == 10
      && SecondaryGlyph.allCases.allSatisfy {
        let side: CGFloat = ($0 == .masterLine || $0 == .masterArrow) ? 41 : 24
        return $0.image.isValid && $0.image.isTemplate
          && $0.image.size == CGSize(width: side, height: side)
          && $0.image === ToolbarImages.load($0.rawValue, family: "Hugeicons")
      }, "secondary templates preserve 24 and 41 pt artboards")
  check(
    SecondaryGlyph.subtype(.line) === SecondaryGlyph.masterLine.image
      && SecondaryGlyph.masterLine.image !== MainGlyph.line.image
      && SecondaryGlyph.subtype(.rect) === SecondaryGlyph.rectangle.image
      && SecondaryGlyph.rectangle.image !== MainGlyph.shape.image
      && SecondaryGlyph.subtype(.arrow) === SecondaryGlyph.masterArrow.image
      && SecondaryGlyph.subtype(.round) === SecondaryGlyph.round.image
      && SecondaryGlyph.subtype(.oval) === SecondaryGlyph.oval.image
      && SecondaryGlyph.subtype(.lens) === SecondaryGlyph.lens.image,
    "secondary tool glyph mappings")
  check(
    SecondaryGlyph.arrow.image !== ToolbarImages.load("arrow-up-right")
      && SecondaryGlyph.bold.image !== ToolbarImages.load("bold"),
    "secondary cache separates Kubai and Tabler")
  let lineSize = SecondaryGlyph.displaySize(for: .line)
  check(
    lineSize == SecondaryGlyph.displaySize(for: .arrow)
      && abs(lineSize * 3.5 / 41 - 20 * 1.5 / 24) < 0.001
      && abs(lineSize * 40.8333 / 41 - 20 * 17.5 / 24) < 0.1,
    "secondary line and arrow match primary line stroke and extent")
  check(
    Tool.shapes.allSatisfy { SecondaryGlyph.displaySize(for: $0) == 20 },
    "secondary shape sizes unchanged")
  let arrowSVG = try! String(
    contentsOfFile: "Resources/Hugeicons/arrow-up-right.svg", encoding: .utf8)
  let lineSVG = try! String(contentsOfFile: "Resources/Hugeicons/master-line.svg", encoding: .utf8)
  check(
    lineSVG.contains(#"viewBox="0 0 41 41""#) && lineSVG.contains(#"stroke-width="3.5""#)
      && lineSVG.contains("M1.75 39.0833L39.0833 1.75"), "original Figma line master")
  let masterSVG = try! String(
    contentsOfFile: "Resources/Hugeicons/master-arrow-up-right.svg", encoding: .utf8)
  check(
    masterSVG.contains(#"viewBox="0 0 41 41""#) && masterSVG.contains(#"stroke-width="3.5""#)
      && masterSVG.contains("M36.7505 4.08318L1.75 39.0837")
      && SecondaryGlyph.masterArrow.image !== SecondaryGlyph.arrow.image, "independent master arrow"
  )
  check(
    arrowSVG.contains("l-15.5 15.5")
      && SecondaryGlyph.subtype(.arrow) === SecondaryGlyph.masterArrow.image,
    "previous long arrow retained separately")
  check(MainGlyph.allCases.filter(\.grouped) == [.line, .shape, .mask], "group indicators")
  check(MainGlyph.pin.image !== ToolbarImages.load("pin"), "family-specific image cache")
  check(
    Bar.compact(width: 714, pinned: 0) && !Bar.compact(width: 715, pinned: 0)
      && Bar.compact(width: 750, pinned: 3), "compact layout accounts for pinned actions")
  check(e.hosting!.fittingSize.width == 663 + 52, "main toolbar width with shadow")
  capture(e.hosting!, "bar")
  func verifyGrip(_ panel: NSWindow, refresh: () -> Void) {
    func find(_ view: NSView) -> ToolbarGrip.Handle? {
      if let grip = view as? ToolbarGrip.Handle { return grip }
      for child in view.subviews { if let grip = find(child) { return grip } }
      return nil
    }
    guard let grip = find(panel.contentView!) else { check(false, "toolbar grip installed"); return }
    let original = panel.frame
    let midpoint = panel.screen!.visibleFrame
    let p = grip.convert(CGPoint(x: 8, y: 16), to: nil)
    func send(_ type: NSEvent.EventType, at location: CGPoint, count: Int = 1) {
      let event = NSEvent.mouseEvent(with:type,location:location,modifierFlags:[],timestamp:0,
        windowNumber:panel.windowNumber,context:nil,eventNumber:0,clickCount:count,pressure:1)!
      switch type {
      case .leftMouseDown: grip.mouseDown(with:event)
      case .leftMouseDragged: grip.mouseDragged(with:event)
      default: grip.mouseUp(with:event)
      }
    }
    let delta: CGFloat = original.midY < midpoint.midY ? 35 : -35
    send(.leftMouseDown,at:p)
    send(.leftMouseDragged,at:CGPoint(x:p.x,y:p.y+delta))
    send(.leftMouseUp,at:p)
    refresh()
    check(abs(panel.frame.minY-original.minY-delta) < 1, "dragged toolbar survives layout")
    send(.leftMouseDown,at:p,count:2)
    check(panel.frame == original, "double click restores toolbar placement")
  }
  verifyGrip(e.paletteWindow) { e.layout() }
  func pendingCanvasDraw() -> Bool {
    e.canvas.needsDisplay || e.canvas.layer?.needsDisplay() == true
  }
  e.canvas.displayIfNeeded()
  e.canvas.layer?.displayIfNeeded()
  e.choose(.line)
  check(!pendingCanvasDraw(), "tool switch without selection leaves canvas clean")
  e.refresh()
  check(pendingCanvasDraw(), "content refresh invalidates canvas")
  for tool in Tool.lines + Tool.shapes + [.blur, .mosaic, .redact, .text] {
    e.choose(tool)
    pump()
    check(
      e.kind == tool
        && e.paletteWindow.frame.height == AnnotationLayout.topPadding + 44 + 6 + 44 + 2,
      "secondary row " + tool.rawValue)
    capture(e.hosting!, "options-" + tool.rawValue)
  }
  draw(.line, 100, 200, 400, 200)
  e.choose(.select)
  pump()
  capture(e.hosting!, "review-C")
  Flows.shared.items = (1...3).map { Flow(id: String($0), name: "测试\($0)", pinned: true) }
  pump()
  check(e.paletteWindow.frame.width == 715 + 3 * 32, "pinned flows expand the live toolbar")
  capture(e.hosting!, "pinned")
  Flows.shared.available = Flows.shared.items + [Flow(id: "unused", name: "未添加")]
  Flows.shared.releaseCatalog()
  check(
    Flows.shared.available.map(\.id) == Flows.shared.items.map(\.id),
    "release unused shortcuts only")
  Flows.shared.available = []
  Flows.shared.items = []
  pump()
  check(e.paletteWindow.frame.width == 715, "unpin restores toolbar width")
  e.down(CGPoint(x: 100, y: 200), double: false)
  e.endDrag()
  pump()
  check(e.selection != nil && e.kind == .line, "selected object shows delete action")
  capture(e.hosting!, "options-selected")
  e.down(CGPoint(x: 400, y: 200), double: false)
  e.drag(CGPoint(x: 500, y: 210), shift: false)
  e.endDrag()
  check(e.sheet.marks.last?.b.x == 500, "endpoint resize")
  e.action("清除所有标记")
  e.choose(.text)
  e.apply {
    $0.size = 36
    $0.color = "#333333"
    $0.outline = false
  }
  e.down(CGPoint(x: 160, y: 55), double: false)
  e.typing?.string = "TESTING VISION"
  e.finishText(true)
  let text = e.output()!
  func pixel(_ cg: CGImage, _ x: Int, _ y: Int) -> RGB {
    sampleRGB(cg, x: x, y: y)!
  }
  check(
    pixel(text, 20, 20).r > 210 && pixel(text, 20, 20).g < 60 && pixel(text, 20, 500).g > 200,
    "top-left oriented image")
  e.apply { $0.color = "#FF494D" }
  draw(.rect, 125, 37, 510, 120)
  draw(.arrow, 630, 200, 536, 119)
  draw(.measure, 120, 190, 520, 190)
  draw(.oval, 180, 240, 270, 300)
  draw(.round, 400, 310, 600, 380)
  draw(.pen, 150, 450, 480, 440)
  draw(.number, 125, 38, 0, 0)
  draw(.number, 400, 320, 0, 0)
  check(e.sheet.next == 3, "number sequence")
  e.mutate { $0.renumber(from: 9) }
  check(e.sheet.next == 11 && e.sheet.marks.last?.number == 10, "renumber")
  e.action("清除所有标记")
  check(e.sheet.marks.isEmpty && e.sheet.next == 1, "clear")
  e.action("撤销")
  check(e.sheet.next == 11 && e.sheet.marks.count == 9, "undo clear")
  e.action("重做")
  e.action("撤销")
  e.choose(.select)
  e.down(CGPoint(x: 400, y: 320), double: false)
  e.drag(CGPoint(x: 435, y: 353), shift: false)
  e.endDrag()
  check(e.sheet.marks.last?.a.x == 435, "move selected number")
  e.remove()
  e.action("撤销")
  e.choose(.arrow)
  pump()
  capture(content, "screenshot-frame")
  checkSurfaces(e)
  let composed = e.output()!
  check(
    composed.width == 960 && composed.height == 520 && pixel(composed, 125, 80).g < 150,
    "pixel size and overlay")
  let pb = NSPasteboard.withUniqueName()
  defer { pb.releaseGlobally() }
  let name = makeName()
  check(deliver(composed, name, pasteboard: pb), "private pasteboard write")
  let url = URL(string: pb.string(forType: .fileURL)!)!
  defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
  check(
    url.lastPathComponent == name && pb.data(forType: .png) == (try? Data(contentsOf: url)),
    "PNG and named file agree")
  if let dir = ProcessInfo.processInfo.environment["POINTO_CHECK_DIR"] {
    try? png(composed)?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("canvas.png"))
  }
  draw(.blur, 0, 0, 150, 160)
  check(pixel(e.output()!, 59, 50).g > 0, "Gaussian blur")
  check(
    RGB("#FF494D").value("HSL") == "359° 100% 64%"
      && RGB("#000000").value("CMYK") == "0% 0% 0% 100%", "color conversion")
  let secondScreen = CGRect(x: -1440, y: 100, width: 1440, height: 900)
  check(DesktopPicker.tile(CGPoint(x: -1440, y: 999), in: secondScreen).origin == .zero
    && DesktopPicker.tile(CGPoint(x: -1, y: 100), in: secondScreen).origin == CGPoint(x: 1408, y: 868),
    "desktop picker clips tile on secondary display")
  e.choose(.arrow)
  e.action("取色")
  let picker = e.desktopPicker
  e.action("取色")
  check(picker != nil && picker === e.desktopPicker, "single desktop picker")
  let center = e.window.convertToScreen(e.canvas.frame)
  let inside = CGPoint(x: center.minX + 59.5 * e.scale, y: center.maxY - 50.5 * e.scale)
  picker?.pick(inside, lock: false)
  check(e.loupe?.isVisible == true, "original color preview")
  let bar = e.paletteWindow.frame
  let toolbarPoint = CGPoint(x: bar.midX, y: bar.midY)
  picker?.pick(toolbarPoint, lock: false)
  check(NSCursor.current == .arrow, "picker restores arrow over toolbar")
  if ProcessInfo.processInfo.environment["POINTO_LOCAL_EVENTS_ONLY"] != "1" {
    check(NSWindow.windowNumber(at: toolbarPoint, belowWindowWithWindowNumber: 0)
      == e.paletteWindow.windowNumber, "desktop picker leaves toolbar clickable")
  }
  check(e.loupe?.isVisible == false && e.paletteWindow.level.rawValue > NSWindow.Level.screenSaver.rawValue,
    "toolbar above picker with preview hidden")
  picker?.cancel()
  check(e.tool == .arrow && e.desktopPicker == nil, "cancel restores drawing tool")
  e.action("取色")
  e.desktopPicker?.pick(inside, lock: true)
  check(e.sampled?.hex == pixel(e.output()!, 59, 50).hex && e.desktopPicker == nil,
    "canvas locks original pixel with flipped coordinates and releases desktop picker")
  e.action("取色")
  let outside = CGPoint(x: center.minX - 10, y: center.midY)
  e.desktopPicker?.pick(outside, lock: false)
  e.desktopPicker?.pick(outside, lock: true)
  pump()
  check(e.sampled?.hex == "#4381FE" && e.desktopPicker == nil, "desktop click supersedes hover")
  let previousColor = e.sampled?.hex
  e.action("取色")
  e.desktopPicker?.cancel()
  check(e.sampled?.hex == previousColor, "cancel preserves previous color")
  e.action("取色")
  e.desktopPicker?.pick(outside, lock: true)
  e.choose(.rect)
  pump()
  check(e.sampled == nil && e.desktopPicker == nil && e.paletteWindow.level == .floating, "switch tools while picking")
  e.choose(.picker)
  e.sample(CGPoint(x: 125, y: 200), lock: true)
  check(e.sampled != nil, "picker")
  let blurred = e.output()!
  for (x, y) in [(59, 50), (120, 190), (959, 519), (125, 80), (10, 10), (0, 519)] {
    e.sample(CGPoint(x: x, y: y), lock: true)
    check(e.sampled?.hex == pixel(blurred, x, y).hex, "picker matches export at \(x),\(y)")
  }
  check(e.pixels!.width <= 128 && e.pixels!.height <= 128, "bounded picker")
  check(e.renderer.blurBytes > 0 && e.renderer.blurBytes < 150 * 160 * 8, "local blur cache")
  let renderer = Renderer(original)
  renderer.releaseCaches()
  check(
    renderer.context == nil && renderer.blurBytes == 0, "cleanup does not initialize Core Image")
  for i in 0..<12 {
    autoreleasepool {
      let mark = Mark(
        tool: .blur, style: Style(strength: i % 3 + 1), a: CGPoint(x: i, y: 0),
        b: CGPoint(x: 900, y: 500))
      check(renderer.output([mark]) != nil && renderer.blurBytes <= 8 * 1024 * 1024, "blur budget")
    }
  }
  check(renderer.context != nil, "blur creates context on demand")
  renderer.releaseCaches()
  check(renderer.context == nil && renderer.blurBytes == 0, "release blur context and patches")
  let mask = Mark(tool: .mosaic, style: Style(), a: .zero, b: CGPoint(x: 300, y: 200))
  _ = renderer.output([mask])
  let singleCost = renderer.blurBytes
  var moved = mask
  moved.move(100, 100, in: renderer.bounds)
  _ = renderer.output([mask, moved])
  check(singleCost > 0 && renderer.blurBytes == 2 * singleCost, "retain both live mask patches")
  _ = renderer.output([moved])
  check(renderer.blurBytes == singleCost, "discard removed patch while another mask remains")
  _ = renderer.output([Mark(tool: .arrow, style: Style(), a: .zero, b: CGPoint(x: 15, y: 15))])
  check(renderer.blurBytes == 0, "unused blur patches discarded")
  e.sample(CGPoint(x: 10, y: 20), lock: false)
  let preview = e.loupe?.contentView
  let sheetBeforePressure = e.sheet
  controller.releaseDisposableCaches()
  check(
    e.pixels == nil && e.sheet == sheetBeforePressure,
    "pressure preserves edits and drops picker pixels")
  e.sample(CGPoint(x: 800, y: 300), lock: false)
  check(preview === e.loupe?.contentView && e.loupe?.isVisible == true, "picker reuses preview")
  e.choose(.number)
  pump()
  capture(e.hosting!, "number")
  e.choose(.rect)
  e.apply {
    $0.fill = true
    $0.color = "#333333"
  }
  draw(.rect, 115, 20, 600, 140)
  let hidden = e.output()!
  check(sampleRGB(hidden, x: 200, y: 70)?.hex == "#333333", "covered pixels in sRGB")
  check(sampleRGB(composed, x: 125, y: 80)?.hex == "#FF494D", "exact red sample")
  check(
    sampleRGB(original, x: 20, y: 20)?.hex != sampleRGB(original, x: 20, y: 500)?.hex,
    "picker orientation")
  var found: String?
  var masked: String?
  let until = Date(timeIntervalSinceNow: 60)
  DispatchQueue.global().async {
    let a = try? recognize(text)
    let b = try? recognize(hidden)
    DispatchQueue.main.async {
      found = a
      masked = b
    }
  }
  while found == nil && Date() < until { pump() }
  print("OCR synthetic", found ?? "unavailable")
  check(
    found?.uppercased().contains("VISION") == true && masked != nil
      && masked?.uppercased().contains("VISION") == false, "Vision reads composite only")
  check(e.ocr == nil, "OCR service deferred until requested")
  e.action("识别文字")
  let worker = e.ocr!
  pump()
  check(worker.panel != nil, "OCR panel opens")
  e.action("撤销")
  check(worker.panel == nil && worker.original.isEmpty, "editing invalidates OCR")
  pump()
  check(worker.panel == nil, "stale OCR completion dropped")
  let date = Calendar(identifier: .gregorian).date(
    from: DateComponents(
      year: 2026, month: 6, day: 28, hour: 14, minute: 30, second: 25))!
  let partsRule = Naming(template: "📷_{date}-{date}{unknown}")
  let parts = partsRule.templateParts
  check(parts.map(\.text) == ["📷_", "{date}", "-", "{date}", "{unknown}"]
    && parts[1].range.location == 3 && parts[3].range.location == 10
    && parts.map(\.text).joined() == partsRule.template, "visual template preserves literal and UTF-16 selections")
  let standard = "Screenshot_20260628_143025.png"
  check(makeName(date) == standard, "default screenshot template")
  let rule = Naming(template: "{app}-{title}-{number}")
  let title = rule.filename(date, app: "微信", title: "聊天窗口", number: 1)
  check(title == "微信-聊天窗口-001.png", "custom screenshot template")
  check(
    rule.filename(date, app: nil, title: nil, number: 2) == "app-title-002.png"
      && rule.filename(date, app: "微信", title: "", number: 3) == "微信-title-003.png"
      && rule.filename(date, app: " ? ", title: "  /  ", number: 4) == "app-title-004.png",
    "missing or empty metadata uses variable names")
  check(
    rule.filename(date, app: "  A/B ", title: " .订单:详情\n", number: 1000) == "A_B-订单_详情-1000.png",
    "safe window title and four digit number")
  check(
    rule.filename(date, app: "App", title: String(repeating: "图", count: 400), number: 9).utf8.count
      < 240,
    "UTF-8 title length")
  check(
    Naming(template: "{app}_{Screenshot}_{title}", prefix: "").filename(
      date, app: "A", title: "B", number: 1) == "A_B.png",
    "empty prefix drops adjacent separator")
  check(
    Naming(template: "{Screenshot}-固定-{unknown}-{title}", prefix: "记录").filename(
      date, app: nil, title: "{number}", number: 5)
      == "记录-固定-{unknown}-{number}.png",
    "editable prefix, literal unknown token, no recursive expansion")
  check(
    Naming(template: #"__a\b/c:d*e?f"g<h>i|j--"#).filename(date, app: nil, title: nil, number: 1)
      == "a_b_c_d_e_f_g_h_i_j.png", "all forbidden characters and outer separators")
  for value in ["", " \n", "..__/?:-*"] {
    check(
      Naming(template: value).filename(date, app: nil, title: nil, number: 1) == standard,
      "invalid template uses default")
  }
  let suite = "PointoNamingTest-" + UUID().uuidString
  let store = UserDefaults(suiteName: suite)!
  defer { store.removePersistentDomain(forName: suite) }
  store.set("时间 + 应用 + 标题", forKey: "naming")
  check(
    Naming.load(from: store).template == "{date}_{time}_{app}_{title}",
    "migrate explicit metadata mode")
  let numbered = Naming(template: "{number}_{number}", prefix: "Review")
  numbered.save(to: store)
  _ = numbered.filename(date, app: nil, title: nil, number: 1)
  _ = Naming().next(date, store: store)
  check(
    store.object(forKey: Naming.numberKey) == nil,
    "preview and unnumbered captures do not advance sequence")
  check(
    numbered.next(date, store: store) == "001_001.png" && Naming.load(from: store) == numbered
      && Naming.load(from: store).next(date, store: store) == "002_002.png",
    "allocate one persisted number per screenshot")
  let area = RepeatArea(
    display: "test", size: CGSize(width: 1440, height: 900), scale: 2,
    rect: CGRect(x: 30, y: 50, width: 480, height: 260))
  RepeatArea.last = area
  check(
    RepeatArea.last == area && area.matches("test", size: area.size, scale: 2)
      && !area.matches("other", size: area.size, scale: 2)
      && !area.matches("test", size: area.size, scale: 1),
    "repeat checks display geometry")
  do {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let first = try writeUniquePNG(original, name: title, directory: dir)
    let second = try writeUniquePNG(hidden, name: title, directory: dir)
    let third = try writeUniquePNG(original, name: title, directory: dir)
    check(
      third.lastPathComponent == "微信-聊天窗口-001_002.png",
      "collision suffix distinct from template number")
    let panel = NSSavePanel()
    panel.directoryURL = dir
    check(
      PNGSaveDelegate().panel(
        panel, userEnteredFilename: String(title.dropLast(4)), confirmed: true)
        == "微信-聊天窗口-001_003.png",
      "manual save avoids overwrite before extension is appended")
    check(
      first != second && second.lastPathComponent == "微信-聊天窗口-001_001.png"
        && pixel(readImage(first)!, 200, 70).hex == pixel(original, 200, 70).hex
        && pixel(readImage(second)!, 200, 70).hex == "#333333", "one-key save never overwrites")
  } catch { check(false, "save failure \(error)") }
  let neat = Editor(original, name: title)
  neat.captureArea = area
  check(neat.name == title, "capture name flows into editor")
  neat.choose(.highlight)
  neat.down(CGPoint(x: 100, y: 170), double: false)
  neat.drag(CGPoint(x: 400, y: 180), shift: true)
  neat.endDrag()
  let highlighted = pixel(neat.output()!, 220, 170)
  check(
    neat.sheet.marks.last?.b.y == 170 && highlighted.r == 255 && highlighted.b < 255
      && highlighted.b > 100, "transparent straight highlighter")
  pump()
  capture(neat.hosting!, "highlight")
  neat.choose(.mosaic)
  neat.down(CGPoint(x: 12, y: 4), double: false)
  neat.drag(CGPoint(x: 180, y: 180), shift: false)
  neat.endDrag()
  let mosaic = neat.output()!
  check(
    (40...80).contains(where: { pixel(mosaic, $0, 50).hex != pixel(original, $0, 50).hex })
      && pixel(mosaic, 15, 50).r > 190, "mosaic alters edge")
  neat.choose(.redact)
  neat.down(CGPoint(x: 120.4, y: 150.4), double: false)
  neat.drag(CGPoint(x: 250.1, y: 180.1), shift: false)
  neat.endDrag()
  let covered = neat.output()!
  check(
    pixel(covered, 120, 150).hex == "#333333" && pixel(covered, 250, 180).hex == "#333333"
      && pixel(covered, 200, 170).hex == "#333333",
    "redaction covers fractional edges above highlights")
  pump()
  capture(neat.hosting!, "mask")
  for i in 0..<8 {
    let r = ScreenshotOutline.adjusted(
      neat.renderer.bounds, handle: i, dx: i < 5 ? 11 : -11, dy: [0, 3, 5].contains(i) ? 10 : -10,
      within: neat.renderer.bounds)
    check(neat.renderer.bounds.contains(r) && r != neat.renderer.bounds, "crop handle \(i)")
  }
  let grip = neat.outline.nodes[0]
  let gripPoint = neat.outline.convert(grip, to: neat.window.contentView!)
  check(neat.window.contentView!.hitTest(gripPoint) === neat.outline, "crop node accepts mouse")
  func cropMouse(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
    NSEvent.mouseEvent(
      with: type, location: neat.outline.convert(point, to: nil), modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: neat.window.windowNumber,
      context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
  }
  do {
    let baseSheet = neat.sheet
    let oldFrame = neat.canvas.frame
    let originalWindow = neat.window.frame
    for i in 0..<8 {
      let outside = neat.resizedCrop(neat.renderer.bounds, handle: i, dx: i < 5 ? -25 : 25,
        dy: [0,3,5].contains(i) ? -20 : 20)
      check(outside.contains(neat.renderer.bounds) && outside != neat.renderer.bounds,
        "outward handle \(i)")
    }
    let wide = neat.resizedCrop(neat.renderer.bounds, handle: 7, dx: 2000, dy: 1000)
    check(wide.width == 2960 && wide.height == 1520, "extend beyond original dimensions")
    let huge = neat.resizedCrop(neat.renderer.bounds, handle: 0, dx: -50000, dy: -50000)
    check(huge.width * huge.height <= 48_000_000 && huge.contains(neat.renderer.bounds),
      "large expansion respects pixel budget")
    let start = neat.outline.nodes[0]
    let corner = start.offset(-80 * neat.scale, -60 * neat.scale)
    neat.outline.mouseDown(with: cropMouse(.leftMouseDown, start))
    neat.outline.mouseDragged(with: cropMouse(.leftMouseDragged, corner))
    let sourceOrigin = neat.imagePoint(neat.pan)
    check(neat.expanded && sourceOrigin.distance(.zero) < 1e-9,
      "live top left expansion, source origin \(sourceOrigin)")
    check(abs(neat.window.frame.midX - originalWindow.midX) < 1 &&
      abs(neat.window.frame.maxY - originalWindow.maxY) < 1, "extension keeps top midpoint fixed")
    neat.outline.finishCrop(cancel: true)
    check(neat.sheet == baseSheet && neat.canvas.frame == oldFrame, "cancel extension")
    neat.outline.mouseDown(with: cropMouse(.leftMouseDown, start))
    neat.outline.mouseDragged(with: cropMouse(.leftMouseDragged, corner))
    neat.outline.mouseUp(with: cropMouse(.leftMouseUp, corner))
    let expanded = neat.output()!
    check(expanded.width == 1040 && expanded.height == 580 && pixel(expanded, 20, 20).hex == "#FFFFFF"
      && pixel(expanded, 280, 230).hex == "#333333" && neat.sheet.marks == baseSheet.marks,
      "white margins preserve source and privacy geometry")
    check(RepeatArea.last == area, "extension never expands repeat capture")
    neat.changeFill(.solid("#171C22"))
    check(pixel(neat.output()!, 10, 10).hex == "#171C22", "custom margin color")
    neat.changeFill(.transparent)
    let bitmap = NSBitmapImageRep(data: png(neat.output()!)!)!.cgImage!
    check(sampleRGB(bitmap, x: 20, y: 20) == nil, "transparent PNG margin")
    neat.action("撤销")
    check(neat.canvasFill == .solid("#171C22"), "undo transparent margin")
    neat.choose(.picker)
    neat.sample(CGPoint(x: -30, y: -25), lock: true)
    check(neat.sampled?.hex == "#171C22", "pick negative margin coordinates")
    neat.choose(.text)
    neat.down(CGPoint(x: -65, y: -50), double: false)
    neat.typing?.string = "Note"
    neat.finishText(true)
    check(neat.sheet.marks.last!.a.x < 0 && neat.sheet.marks.last!.a.y < 0, "write in margin")
    neat.setZoom(2)
    neat.setZoom(1)
    check(neat.imagePoint(.zero) == neat.cropRect.origin &&
      neat.pan.distance(CGPoint(x: -neat.cropRect.minX * neat.scale, y: -neat.cropRect.minY * neat.scale)) < 0.001,
      "zoom resets to extended origin")
    let roundTrip = try! JSONDecoder().decode(Sheet.self, from: JSONEncoder().encode(neat.sheet))
    check(roundTrip == neat.sheet, "extended draft round trip")
    neat.setCrop(neat.renderer.bounds)
    check(!neat.expanded && neat.sheet.marginFill == nil && neat.canvas.frame == oldFrame,
      "restore original extent")
    neat.action("撤销")
    check(neat.sheet == roundTrip, "restore margins with undo")
    neat.action("撤销")
    neat.action("撤销")
    neat.action("撤销")
    check(neat.sheet == baseSheet, "undo original expansion")
    neat.setCrop(CGRect(x: 80, y: 50, width: 1000, height: 530))
    neat.changeFill(.solid("#000000"))
    check(pixel(neat.output()!, 999, 529).hex == "#000000" && pixel(neat.output()!, 120, 120).hex == "#333333",
      "mixed crop and bottom right extension")
    neat.action("撤销")
    neat.action("撤销")
  }
  let end = grip.offset(40 * neat.scale, 30 * neat.scale)
  neat.outline.mouseDown(with: cropMouse(.leftMouseDown, grip))
  neat.outline.mouseDragged(with: cropMouse(.leftMouseDragged, end))
  neat.outline.mouseUp(with: cropMouse(.leftMouseUp, end))
  check(neat.cropRect.origin == CGPoint(x: 40, y: 30), "drag adjusts image crop")
  neat.action("撤销")
  neat.setCrop(CGRect(x: 100, y: 120, width: 300, height: 220))
  let cut = neat.output()!
  check(
    cut.width == 300 && cut.height == 220 && pixel(cut, 100, 50).hex == "#333333",
    "cropped output keeps mark coordinates")
  check(
    RepeatArea.last?.rect == CGRect(x: 80, y: 110, width: 150, height: 110),
    "repeat follows cropped source pixels")
  capture(neat.window.contentView!, "crop")
  neat.action("撤销")
  check(neat.sheet.crop == nil && neat.output()!.width == 960, "undo crop")
  neat.action("重做")
  neat.action("清除所有标记")
  check(neat.output()!.width == 300 && neat.dirty, "clear preserves crop")
  neat.action("撤销")
  neat.testPasteboard = pb
  neat.copy(true)
  let copied = NSBitmapImageRep(data: pb.data(forType: .png)!)!
  check(
    copied.pixelsWide == 300
      && URL(string: pb.string(forType: .fileURL)!)!.lastPathComponent == title,
    "named cropped clipboard")
  RepeatArea.last = nil
  controller.editor = e
  let pref = Preferences.shared
  pref.set("箭头", "K")
  pref.set("矩形", "K")
  check(pref.keys["箭头"] == "K" && pref.keys["矩形"] == "R" && !pref.warning.isEmpty, "key collision")
  pref.recording = "箭头"
  let deleteKey = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: [],
    timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
    isARepeat: false, keyCode: 51)!
  pref.record(deleteKey, "箭头")
  check(pref.keys["箭头"] == nil && pref.recording == nil, "Delete clears recorded shortcut")
  pref.reset(1)
  check(
    Flows.parse("Test (0f107330-7a4b-4ef8-841e-abcc8540d551)").first?.name == "Test",
    "shortcut identifier")
  let menu = NSMenu()
  controller.menuNeedsUpdate(menu)
  check(menu.items.first?.title == "框选或窗口截图" && menu.size.width >= 220, "status menu")
  check(menu.item(withTag: 64)?.submenu?.items.filter { !$0.isSeparatorItem }.map(\.tag) == [67, 73, 68, 69, 74],
    "recording options submenu")
  let statusCommands = menu.items.filter { !$0.isSeparatorItem }
  check(statusCommands.allSatisfy { $0.image?.isValid == true }, "status menu symbols")
  if #available(macOS 27.0, *) {
    check(
      statusCommands.allSatisfy { ($0.value(forKey: "preferredImageVisibility") as? Int) == 1 },
      "status symbols explicitly visible including delay submenu")
    // Use an unconstrained menu so the icon column affects layout.
    let probe = NSMenu()
    let item = statusCommands[0].copy() as! NSMenuItem
    probe.addItem(item)
    let withIcon = probe.size.width
    item.image = nil
    check(withIcon > probe.size.width, "AppKit reserves space for the status symbol")
  }
  check(
    menu.items.split(whereSeparator: { $0.isSeparatorItem }).map { $0.map(\.tag) } == [
      [0, 11, 16, 72, 12, 0], [60, 61, 64], [1, 2, 3, 5], [8, 9, 75, 10],
    ], "status menu groups")
  check(statusCommands.map(\.title) == [
    "框选或窗口截图", "全屏截图", "滚动长截图", "区域连续截图", "再截上次区域", "延迟截图",
    "框选或窗口录屏", "全屏录屏", "录屏设置", "标注剪贴板图片", "将剪贴板图片置顶",
    "打开图片并标注…", "返回当前标注窗口", "设置…", "关于 Pointo", "重启 Pointo", "退出 Pointo",
  ], "renamed menu retains actions")
  check(menu.item(withTag: 3)?.keyEquivalent == "o" && Set(globalActions.map(\.tag)).count == globalActions.count,
    "open retains local shortcut and global IDs are distinct")
  pref.keys["打开图片并标注"] = "⌃⌥O"
  controller.menuNeedsUpdate(menu)
  check(menu.item(withTag: 3)?.keyEquivalentModifierMask == [.control, .option] &&
    menu.item(withTag: 6) == nil, "global shortcut replaces menu hint")
  pref.keys["打开图片并标注"] = nil
  RepeatArea.last = area
  controller.menuNeedsUpdate(menu)
  check(menu.item(withTag: 72)?.isEnabled == true && menu.item(withTag: 19) == nil, "start continuous selection")
  RepeatArea.last = nil
  pref.autoRepeat = true
  controller.delayTimer = Timer(timeInterval: 5, repeats: false) { _ in }
  controller.menuNeedsUpdate(menu)
  check(menu.item(withTag: 12)?.title == "再截上次区域" && menu.item(withTag: 12)?.toolTip?.contains("自动保存") == true &&
    menu.items.filter { !$0.isSeparatorItem && $0.isEnabled }.map(\.tag) == [15, 10], "delay restrictions")
  controller.cancelDelay()
  pref.autoRepeat = false
  controller.menuNeedsUpdate(menu)
  do {
    let options = RecordingOptions.load()
    check(!options.audio && !options.microphone && options.delay == 3 && options.automaticID.isEmpty,
      "recording defaults do not share media or capture audio")
    let rows = menu.item(withTag: 64)!.submenu!.items
    let boxes = rows.compactMap { $0.view?.subviews.first as? NSButton }
    check(!options.cameraEnabled && !options.shortcutsEnabled, "camera and shortcut overlays opt in")
    check(boxes.map(\.title) == ["录制麦克风", "摄像头画中画", "录制系统声音", "录制鼠标点击", "录制快捷键"],
      "recording defaults match toolbar order")
    for box in boxes { box.performClick(nil) }
    check(rows.allSatisfy { $0.state == .on } && RecordingOptions.load().clicks &&
      RecordingOptions.load().microphone, "toggle multiple options without rebuilding menu")
    let saved = RecordingOptions.load()
    check(saved.cameraEnabled && saved.shortcutsEnabled && RecordingPreferences.shared.value == saved,
      "camera and shortcut defaults persist and sync")
    for box in boxes where box.tag != 68 { box.performClick(nil) }
    check(!RecordingOptions.load().cameraEnabled && !RecordingOptions.load().shortcutsEnabled,
      "overlay defaults can be disabled independently of system audio")
    controller.menuNeedsUpdate(menu)
    check(RecordingPreferences.shared.value.audio &&
      menu.item(withTag: 64)?.submenu?.item(withTag: 68)?.state == .on, "system audio toggle synced")
    controller.invoke(68)
    var custom = options
    custom.delay = 5
    custom.clicks = true
    custom.hideBorder = true
    custom.save()
    check(RecordingOptions.load() == custom, "persist video settings")
    options.save()
    let scaled = try RecordingSource.pixels(CGSize(width: 3024, height: 1964), scale: 2, quality: 1080)
    check(scaled.height == 1080 && Int(scaled.width) % 2 == 0, "fit high DPI screen to H264 bounds")
    let portrait = try RecordingSource.pixels(CGSize(width: 1400, height: 2600), scale: 2, quality: 2160)
    check(portrait.height == 3840 && portrait.width <= 2160, "portrait 4K")
    check((try? RecordingSource.pixels(CGSize(width: 5, height: 99), scale: 1, quality: 1080)) == nil,
      "reject undersized video selection")
    check(globalActions.contains { $0.tag == 71 && $0.title == "暂停或继续录屏" },
      "pause and resume share a configurable shortcut")
    check(RecordingSession.duration(3691) == "1:01:31", "recording clock")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let movie = try RecordingSession.destination(in: folder, create: true)
    let payload = Data("original".utf8)
    try payload.write(to: movie)
    let next = try RecordingSession.destination(in: folder, create: false)
    check(next != movie && next.pathExtension == "mp4", "never overwrite a recording")
    var staged: URL?
    do {
      try VideoFlow.withCopy(of: movie) { input in
        staged = input
        try Data("replaced".utf8).write(to: input)
        throw Failure("test cancel")
      }
    } catch is Failure {}
    let original = try Data(contentsOf: movie)
    check(original == payload && staged != nil && !FileManager.default.fileExists(atPath: staged!.path),
      "shortcut failure cleans copy and preserves original video")
    let desktop = CGRect(x: -900, y: 0, width: 900, height: 700)
    let area = CGRect(x: -700, y: 150, width: 300, height: 200)
    let guide = CGRect(x: -350, y: 100, width: 200, height: 300)
    var move = RecordingDrag(frame: area, start: .zero, edges: [], guides: [desktop, guide])
    func shift(_ x: CGFloat, bypass: Bool = false) -> CGRect {
      move.update(CGPoint(x: x, y: 0), in: desktop, bypass: bypass)
    }
    check(shift(41).maxX == -359 && shift(42).maxX == -350 && shift(42).size == area.size,
      "snap at eight points preserves size")
    check(shift(39).maxX == -350 && shift(38).maxX == -362,
      "release at twelve points without accumulating drift")
    check(shift(45).maxX == -350 && shift(45, bypass: true).maxX == -355 && move.snapped.isEmpty,
      "Control bypass clears snap")
    check(shift(-193).minX == desktop.minX, "snap on secondary screen")
    var corner = RecordingDrag(frame: area, start: .zero, edges: [.maxXEdge,.maxYEdge], guides: [guide])
    let snapped = corner.update(CGPoint(x: 46,y: 52), in: desktop, bypass: false)
    check(snapped.origin == area.origin && snapped.maxX == -350 && snapped.maxY == 400,
      "corner snaps independently on both axes")
    let display = activeScreen()
    let fullscreen = RecordingSession(target: .region(CGRect(origin: .zero, size: display.frame.size)),
      screen: display, id: CGMainDisplayID())
    fullscreen.present()
    check(!NSApp.windows.contains { ($0.contentView as? RecordingHandle)?.grip == true && $0.isVisible },
      "full screen has no grip")
    fullscreen.beginDrag([], at: .zero)
    fullscreen.drag(to: CGPoint(x: 50,y: 50), bypass: true)
    check(fullscreen.mode == "全屏录屏", "full screen cannot move")
    fullscreen.beginDrag([.minXEdge], at: .zero)
    fullscreen.drag(to: CGPoint(x: 100,y: 0), bypass: true)
    fullscreen.drag(to: CGPoint(x: 130,y: 0), bypass: true)
    fullscreen.endDrag()
    let overlay = NSApp.windows.first { $0.isVisible && $0.contentView is RecordingCanvas }
    check(overlay?.frame.minX == display.frame.minX + 130, "drag flushes final edge on mouse up")
    fullscreen.beginDrag([.minXEdge], at: .zero)
    for x in 1...60 { fullscreen.drag(to: CGPoint(x: x, y: 0), bypass: true) }
    pump()
    check(overlay?.frame.minX == display.frame.minX + 190, "drag settles while pointer rests")
    fullscreen.endDrag()
    check(fullscreen.mode.hasPrefix("区域录屏") && NSApp.windows.contains {
      ($0.contentView as? RecordingHandle)?.grip == true && $0.isVisible
    }, "full screen becomes a movable region in one drag")
    fullscreen.cancel()
    let initial = CGRect(x: 50, y: 60, width: 480, height: 320)
    let series = RecordingSession(target: .region(initial), screen: display,
      id: CGMainDisplayID(), continuous: true)
    controller.video = series
    series.options.cameraEnabled = true
    series.options.shortcutsEnabled = true
    series.present()
    check(!series.camera.enabled && !series.camera.starting && !series.shortcuts,
      "continuous screenshots ignore recording overlay defaults")
    pump()
    controller.menuNeedsUpdate(menu)
    check(menu.items.map(\.tag) == [66, 12, 19, 63] && controller.canInvoke(72)
      && controller.canInvoke(12) && !controller.canInvoke(60), "continuous screenshot commands")
    do {
      let prefs = controller.prefs
      let keys = prefs.keys, failures = prefs.failures
      defer { prefs.keys = keys; prefs.failures = failures }
      prefs.keys["区域连续截图"] = "⌥J"
      prefs.keys["重复上次截图区域"] = "⌥K"
      prefs.failures = []
      controller.menuNeedsUpdate(menu)
      check(prefs.continuousShortcut == "⌥J" && menu.item(withTag: 12)?.keyEquivalent == "j",
        "continuous menu and toolbar prefer the continuous shortcut")
      prefs.failures.insert("区域连续截图")
      controller.menuNeedsUpdate(menu)
      check(prefs.continuousShortcut == "⌥K" && menu.item(withTag: 12)?.keyEquivalent == "k",
        "continuous menu and toolbar fall back to repeat shortcut")
      prefs.failures.insert("重复上次截图区域")
      controller.menuNeedsUpdate(menu)
      check(menu.item(withTag: 12)?.keyEquivalent == "", "hide unavailable continuous shortcuts")
    }
    check(series.savedCount == 0 && series.shotFolder == RecordingSession.defaultShotFolder,
      "no capture before explicit trigger")
    if let panel = NSApp.windows.first(where: { $0.contentView is NSHostingView<RecordingControls> }) {
      capture(panel.contentView!, "continuous-ready")
      verifyGrip(panel) { series.layout() }
    } else { check(false, "continuous controls visible") }
    controller.invoke(19)
    check(controller.selector?.view.continuous == true, "reselect fixed area")
    controller.selector?.view.cancelOperation(nil)
    if case .region(let rect) = series.target {
      check(rect == initial && series.showingTools, "cancel reselect keeps active area")
    } else { check(false, "expected fixed region") }
    series.snapshotFixture = base.makeImage()!
    func waitForShot() {
      let deadline = Date().addingTimeInterval(4)
      while series.savingShot && Date() < deadline { pump() }
    }
    pref.repeatFolder = movie
    controller.invoke(12)
    waitForShot()
    check(series.savedCount == 0 && series.showingTools, "failed save does not count or close")
    pref.repeatFolder = folder
    let clipboardChange = NSPasteboard.general.changeCount
    controller.invoke(12)
    waitForShot()
    check(series.savedCount == 1, "repeat hotkey saves current selection")
    series.proportion((1, 1))
    if case .region(let rect) = series.target {
      check(rect.width == rect.height, "continuous ratio adjustment")
    } else { check(false, "ratio keeps region") }
    series.switchMode()
    if case .region(let rect) = series.target {
      check(rect.size == display.frame.size && series.savedCount == 1, "full screen preserves batch")
    } else { check(false, "expected full screen") }
    series.switchMode()
    guard let picker = controller.selector else { check(false, "full screen returns to picker"); return }
    let testWindow = NSWindow(contentRect: CGRect(x: display.frame.minX + 60,
      y: display.frame.maxY - 340, width: 360, height: 240), styleMask: [.borderless],
      backing: .buffered, defer: false)
    testWindow.isReleasedWhenClosed = false
    testWindow.orderFrontRegardless()
    let windowID = CGWindowID(testWindow.windowNumber)
    picker.view.hovered = SnapWindow(id: windowID, frame: CGRect(x: 60, y: 100, width: 360, height: 240))
    picker.view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
      timestamp: 0, windowNumber: picker.window.windowNumber, context: nil, characters: "\r",
      charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
    series.beginDrag([.maxXEdge], at: .zero)
    series.drag(to: CGPoint(x: 40, y: 0), bypass: true)
    series.endDrag()
    check(testWindow.frame.width == 400, "continuous edge resizes bound window")
    testWindow.setFrameOrigin(CGPoint(x: display.frame.minX + 80, y: testWindow.frame.minY))
    pump()
    if case .window(let window) = series.target {
      check(window.id == windowID && window.frame.minX == 80 && window.frame.width == 400,
        "continuous tracks native window movement and size")
    } else { check(false, "continuous preserves window identity") }
    series.switchMode()
    testWindow.close()
    pump()
    check(series.savedCount == 1 && series.showingTools && controller.selector == nil, "switch releases window tracker")
    controller.invoke(72)
    controller.invoke(63)
    check(series.savingShot && controller.video === series, "close waits for final write")
    waitForShot()
    let shots = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".png") }
    check(series.savedCount == 2 && shots.count == 2 && NSPasteboard.general.changeCount == clipboardChange,
      "continuous saves distinct PNGs without clipboard changes")
    check(controller.video == nil && RepeatArea.last == nil, "exit leaves ordinary repeat area alone")
    pref.repeatFolder = nil
    let video = RecordingSession(target: .region(CGRect(x: 0, y: 0, width: 480, height: 320)),
      screen: activeScreen(), id: CGMainDisplayID())
    checkRecordingPaint(video)
    controller.video = video
    video.present()
    pump()
    controller.menuNeedsUpdate(menu)
    check(menu.item(withTag: 63) != nil && menu.item(withTag: 0) == nil && !controller.canInvoke(11),
      "recording blocks conflicting actions")
    if let panel = NSApp.windows.first(where: { $0.contentView is NSHostingView<RecordingControls> }) {
      capture(panel.contentView!, "record-ready")
      verifyGrip(panel) { video.layout() }
      let space = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
        windowNumber:panel.windowNumber,context:nil,characters:" ",charactersIgnoringModifiers:" ",isARepeat:false,keyCode:49)!
      check(RecordingSession.acceptsSnapshotKey(space,phase:.ready,typing:false)
        && RecordingSession.acceptsSnapshotKey(space,phase:.live,typing:false)
        && !RecordingSession.acceptsSnapshotKey(space,phase:.live,typing:true)
        && !RecordingSession.acceptsSnapshotKey(space,phase:.paused,typing:false)
        && !RecordingSession.acceptsSnapshotKey(space,phase:.pausing,typing:false)
        && !RecordingSession.acceptsSnapshotKey(space,phase:.resuming,typing:false)
        && !RecordingSession.acceptsSnapshotKey(space,phase:.countdown,typing:false), "snapshot space key scope")
      let before = panel.frame
      video.beginDrag([], at: .zero)
      video.drag(to: CGPoint(x: 110, y: -100), bypass: true)
      video.endDrag()
      check(panel.frame.minX > before.minX && panel.frame.minY < before.minY,
        "toolbar follows the selection in two dimensions")
      video.tool = .arrow
      let fixed = panel.frame
      video.beginDrag([], at: .zero)
      video.drag(to: CGPoint(x: 100, y: 0), bypass: true)
      video.endDrag()
      check(panel.frame == fixed, "drawing cannot move the recording")
      video.tool = nil
      let border = NSApp.windows.first { $0.isVisible && $0.contentView is RecordingBorder }
      check((border?.contentView as? RecordingBorder)?.live == false &&
        border?.ignoresMouseEvents == true, "preflight outline uses theme and ignores clicks")
      if let border { capture(border.contentView!, "record-border") }
      if let region = NSApp.windows.first(where: { $0.isVisible && $0.contentView is RecordingCanvas }) {
        let original = region.frame
        check(region.ignoresMouseEvents, "ready canvas passes through to underlying apps")
        let handles = NSApp.windows.filter { $0.isVisible && $0.contentView is RecordingHandle }
        check(handles.count == 9 && !handles.contains { $0.frame.contains(CGPoint(x: original.midX, y: original.midY)) },
          "only eight resize zones and a grip intercept input")
        check(NSApp.windows.contains { $0.isVisible && $0.contentView is RecordingMask && $0.ignoresMouseEvents },
          "outside mask passes clicks through")
        video.beginDrag([.minXEdge,.minYEdge], at: original.origin)
        video.drag(to: CGPoint(x: original.minX+42,y:original.minY+20), bypass: true)
        video.endDrag()
        check(region.frame.width == 438 && region.frame.height == 300, "resize from bottom left")
        let anchor = region.frame
        for (w,h) in RecordingLayout.ratios {
          video.proportion((w,h))
          check(abs(region.frame.minX-anchor.minX)<1 && abs(region.frame.maxY-anchor.maxY)<1 &&
            abs(region.frame.width - region.frame.height*CGFloat(w)/CGFloat(h))<2, "anchored aspect \(w):\(h)")
        }
      }
    }
    video.begin()
    check(!NSApp.windows.contains { $0.isVisible && ($0.contentView is RecordingHandle || $0.contentView is RecordingMask) },
      "countdown removes all selection controls")
    check(video.phase == .countdown, "countdown before recording")
    pump()
    if let controls = NSApp.windows.first(where: { $0.isVisible && $0.contentView is NSHostingView<RecordingControls> }),
      let canvas = NSApp.windows.first(where:{ $0.isVisible && $0.contentView is RecordingCanvas }) {
      print("Countdown frames",controls.frame,canvas.frame)
      check(controls.frame.width > 100 && controls.frame.height >= 44 && abs(controls.frame.midX-canvas.frame.midX)<2 && abs(controls.frame.midY-canvas.frame.midY)<2, "countdown centered on recording")
    }
    video.cancel()
    pump()
    check(controller.video == nil && video.phase == .ended, "cancel before capture releases session")
    let preview = RecordingSession(target: .region(CGRect(x: 90, y: 120, width: 620, height: 300)),
      screen: activeScreen(), id: CGMainDisplayID())
    preview.present()
    preview.previewLiveToolbar(seconds: 72)
    pump()
    if let live = NSApp.windows.first(where: { $0.isVisible && $0.contentView is NSHostingView<RecordingControls> }) {
      capture(live.contentView!, "record-live")
      verifyGrip(live) { preview.layout() }
      let width = live.frame.width
      preview.previewLiveToolbar(seconds: 3691)
      pump()
      check(live.frame.width == width && preview.statusText == "1:01:31", "timer width stable after one hour")
      capture(live.contentView!, "record-hour")
    } else { check(false, "missing live toolbar") }
    if let canvas = NSApp.windows.compactMap({ $0.contentView as? RecordingCanvas })
      .first(where: { $0.session === preview }) {
      let camera = preview.camera
      check(!camera.enabled && camera.controls == nil, "camera opt-in only")
      var style = CameraStyle()
      let oldStyle = try JSONDecoder().decode(CameraStyle.self,
        from: Data(#"{"device":"","size":180,"square":false,"mirror":true}"#.utf8))
      check(oldStyle == style && oldStyle.targetFPS == 30, "2.2.0 camera preferences stay compatible")
      var economy = oldStyle
      economy.lowPower = true
      check(economy.targetFPS == 15 && economy.preset == .vga640x480, "low power camera preference")
      let legacy = try JSONEncoder().encode(RecordingOptions())
      let decoded = try JSONDecoder().decode(RecordingOptions.self, from: legacy)
      check(decoded.camera == nil && decoded.delay == 3, "legacy recording preferences")
      style.device = "offline fixture"
      var prefs = decoded
      prefs.camera = style
      let roundTrip = try JSONDecoder().decode(RecordingOptions.self, from: JSONEncoder().encode(prefs))
      check(roundTrip.camera == style, "camera settings persist")
      camera.preview(in: canvas, style: style)
      pump()
      guard let controls = camera.controls else { check(false, "missing camera controls"); return }
      check(camera.enabled && controls !== canvas.window && controls.isVisible, "camera controls outside recorded canvas")
      check(canvas.cameraRect == CGRect(x: 424, y: 104, width: 180, height: 180), "camera default bottom right")
      canvas.hint = "⌘⇧S"
      check(!canvas.hintArea.intersects(canvas.cameraRect), "shortcut avoids camera")
      camera.drag(to: CGPoint(x: -4000, y: 4000), snap: true)
      check(canvas.cameraRect.origin == CGPoint(x: 16, y: 16), "camera clamped to top left")
      camera.change(0)
      camera.change(1)
      camera.change(2)
      check(canvas.cameraRect.width == 240 && canvas.bounds.contains(canvas.cameraRect), "camera resize")
      camera.close()
      camera.preview(in: canvas, style: style)
      check(camera.controls === controls && canvas.cameraRect.minX == 16, "manual camera restart retains panel and position")
      camera.close()
      check(canvas.cameraRect.isNull && camera.controls == nil && !camera.enabled, "camera detached")
      for size in CameraStyle.sizes {
        style.size = size
        let tiny = CGRect(x: 0, y: 0, width: 32, height: 55)
        check(tiny.contains(style.rect(in: tiny, anchor: CGPoint(x: 1, y: 1))), "small camera region")
      }
    } else { check(false, "missing camera test canvas") }
    preview.dismissPreview()
    controller.menuNeedsUpdate(menu)
  } catch { check(false, "recording tests: \(error)") }
  let release = try! JSONDecoder().decode(
    PublishedRelease.self, from: Data(#"{"tag_name":"v1.0.10","assets":[]}"#.utf8))
  check(
    release.version?.compare("1.0.9", options: .numeric) == .orderedDescending, "GitHub release tag"
  )
  let checksum = "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  func updateFixture(
    _ arch: String, host: String = "github.com", digest: String = "", format: String = "dmg"
  )
    -> PublishedRelease
  {
    let name = "Pointo-1.4.3-macOS-\(arch).\(format)"
    let url = "https://\(host)/hooweiwei/Pointo/releases/download/v1.4.3/\(name)"
    return PublishedRelease(
      tag_name: "v1.4.3",
      assets: [.init(name: name, browser_download_url: url, digest: digest, size: 3)],
      prerelease: false, draft: false)
  }
  for arch in ["arm64", "x86_64"] {
    let fixture = updateFixture(arch, digest: checksum)
    let other = arch == "arm64" ? "x86_64" : "arm64"
    check(
      fixture.installer(for: arch) != nil && fixture.installer(for: other) == nil,
      "match only \(arch) DMG")
    check(
      updateFixture(arch).installer(for: arch) == nil
        && updateFixture(arch, host: "example.org", digest: checksum).installer(for: arch) == nil,
      "reject missing digest or foreign update URL \(arch)")
  }
  let probe = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: probe) }
  let asset = updateFixture("arm64", digest: checksum).installer(for: "arm64")!
  try! Data("abc".utf8).write(to: probe)
  check((try? asset.verify(probe)) != nil, "accept matching update checksum")
  try! Data("abd".utf8).write(to: probe)
  check((try? asset.verify(probe)) == nil, "reject modified update with identical length")
  func checkUpdateInstall() {
    let fm = FileManager.default
    let sandbox = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let target = sandbox.appendingPathComponent("Pointo.app")
    defer { try? fm.removeItem(at: sandbox) }
    for arch in ["arm64", "x86_64"] {
      let zip = updateFixture(arch, digest: checksum, format: "zip")
      check(
        zip.installer(for: arch, zip: true) != nil && zip.installer(for: arch) == nil
          && zip.installer(for: arch == "arm64" ? "x86_64" : "arm64", zip: true) == nil,
        "verified ZIP matches requested architecture " + arch)
      check(
        updateFixture(arch, host: "example.com", digest: checksum, format: "zip").installer(
          for: arch, zip: true) == nil,
        "reject third-party ZIP " + arch)
    }
    check(
      !StagedUpdate.supported(target)
        && !StagedUpdate.supported(URL(fileURLWithPath: "/Volumes/Test/Pointo.app")),
      "reject non-installed and mounted targets")
    let zip = updateFixture("arm64", digest: checksum, format: "zip").installer(
      for: "arm64", zip: true)!
    let invalid = try! StagedUpdate(version: "1.4.3", asset: zip)
    try! Data("abd".utf8).write(to: invalid.archive)
    check(
      (try? invalid.prepare()) == nil && !fm.fileExists(atPath: invalid.replacement.path),
      "changed ZIP rejected before extraction")
    invalid.discard()
    check(!fm.fileExists(atPath: invalid.directory.path), "discard removes update workspace")
    func fixture(_ app: URL, _ version: String) {
      let dir = app.appendingPathComponent("Contents")
      try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
      let data = try! PropertyListSerialization.data(
        fromPropertyList: [
          "CFBundleIdentifier": "com.weiwei.pointo", "CFBundleShortVersionString": version,
          "CFBundleExecutable": "Pointo", "CFBundlePackageType": "APPL",
        ], format: .xml, options: 0)
      try! data.write(to: dir.appendingPathComponent("Info.plist"))
    }
    fixture(target, "1.4.2")
    check(!StagedUpdate.matches(target, version: "1.4.3"), "reject inconsistent update version")
    for success in [false, true] {
      let staged = try! StagedUpdate(version: "1.4.3", asset: zip)
      fixture(staged.replacement, "1.4.3")
      try! staged.exchange(with: target)
      check(
        StagedUpdate.matches(target, version: "1.4.3")
          && StagedUpdate.matches(staged.replacement, version: "1.4.2"),
        "atomic swap preserves previous app")
      let result = (try? staged.finish(launched: success, target: target)) != nil
      check(
        result == success && StagedUpdate.matches(target, version: success ? "1.4.3" : "1.4.2")
          && !fm.fileExists(atPath: staged.directory.path),
        success ? "launch cleans old copy" : "failed launch restores old copy")
    }
  }
  checkUpdateInstall()
  let testScreen = activeScreen()
  for size in [
    CGSize(width: 640, height: 600), CGSize(width: 1440, height: 900),
    CGSize(width: 2560, height: 1440),
  ] {
    let visible = CGRect(origin: CGPoint(x: -size.width, y: 46), size: size)
    let layout = AnnotationLayout(
      screen: visible, compact: Bar.compact(width: size.width, pinned: 0))
    let document = layout.documentArea(toolbarHeight: 175, tagHeight: 36)
    check(document.minY >= visible.minY + 175 + 7 + 10 &&
      document.maxY <= visible.maxY - 36 - 11, "measured toolbar and badge fit on offset screen")
    let local = CGRect(x: visible.midX - 60, y: visible.midY - 60, width: 120, height: 120)
    check(
      layout.preview(pixels: CGSize(width: 240, height: 240), anchor: local).frame
        == local.insetBy(dx: -6, dy: -6), "Retina region at source position")
    for f in [0.45, 0.79, 0.9, 0.91, 1.0] {
      let area = CGRect(
        x: visible.minX, y: visible.minY, width: size.width * f, height: size.height * f)
      let preview = layout.preview(pixels: area.size, anchor: area)
      let placement = layout.position(preview.frame)
      let free =
        placement.below ? placement.frame.minY - visible.minY : visible.maxY - placement.frame.maxY
      check(
        visible.contains(placement.frame)
          && free >= (placement.below ? layout.belowSpace : layout.aboveSpace) - 0.01,
        "external toolbar space at " + String(describing: f))
      if f > 0.9 {
        check(
          abs(preview.frame.midX - visible.midX) < 1 && abs(preview.frame.midY - visible.midY) < 1
            && preview.frame.height - 12 <= visible.height * 0.8 + 0.01,
          "large capture centered within 80 percent")
      }
    }
  }
  let full = Editor(original, anchor: testScreen.frame)
  full.show()
  pump()
  check(
    abs(full.window.frame.midY - testScreen.visibleFrame.midY) <= 1
      && abs(full.window.frame.midX - testScreen.visibleFrame.midX) <= 1
      && full.paletteWindow.frame.maxY < full.window.frame.minY
      && testScreen.visibleFrame.contains(full.paletteWindow.frame),
    "centered preview and external toolbar")
  for tool in [Tool.picker, .arrow, .text, .rect] {
    full.choose(tool)
    pump()
    check(
      !full.paletteWindow.frame.intersects(full.window.frame)
        && testScreen.visibleFrame.contains(full.paletteWindow.frame),
      "toolbar outside large image " + tool.rawValue)
  }
  full.close(restoreFocus: false)
  controller.editor = e
  let overlay = RegionSelector(screen: activeScreen())
  let view = overlay.view
  view.snapping = true
  view.candidates = [
    SnapWindow(id: 7, frame: CGRect(x: 15, y: 15, width: 120, height: 90)),
    SnapWindow(id: 8, frame: CGRect(x: 0, y: 0, width: 230, height: 160)),
  ]
  view.hover(CGPoint(x: 20, y: 20))
  check(view.hovered?.id == 7, "overlap selects front window")
  view.hover(CGPoint(x: 145, y: 20))
  check(view.hovered?.id == 8, "exposed window behind")
  func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.mouseEvent(
      with: type, location: view.convert(CGPoint(x: x, y: y), to: nil), modifierFlags: flags,
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: overlay.window.windowNumber,
      context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
  }
  var target: CaptureTarget?
  view.onFinish = { target = $0 }
  view.mouseDown(with: mouse(.leftMouseDown, 20, 20))
  view.mouseUp(with: mouse(.leftMouseUp, 20, 20))
  if case .window(let selected) = target {
    check(selected.id == 7, "click captures selected window")
  } else {
    check(false, "click target")
  }
  view.mouseDown(with: mouse(.leftMouseDown, 20, 20))
  view.mouseDragged(with: mouse(.leftMouseDragged, 110, 70))
  view.mouseUp(with: mouse(.leftMouseUp, 110, 70))
  if case .region(let box) = target {
    check(box == CGRect(x: 20, y: 20, width: 90, height: 50), "drag overrides window")
  } else {
    check(false, "drag target")
  }
  let modifierCases: [(NSEvent.ModifierFlags, CGRect)] = [
    (.shift, CGRect(x: 100, y: 100, width: 70, height: 70)),
    (.option, CGRect(x: 30, y: 60, width: 140, height: 80)),
    ([.shift, .option], CGRect(x: 30, y: 30, width: 140, height: 140)),
  ]
  for (flags, expected) in modifierCases {
    view.mouseDown(with: mouse(.leftMouseDown, 100, 100))
    view.mouseDragged(with: mouse(.leftMouseDragged, 170, 140, flags))
    check(view.selectionRect == expected, "modified selection preview")
    view.mouseUp(with: mouse(.leftMouseUp, 170, 140, flags))
    if case .region(let box) = target { check(box == expected, "modified selection result") }
    else { check(false, "modified selection target") }
  }
  view.mouseDown(with: mouse(.leftMouseDown, 15, 30))
  view.mouseDragged(with: mouse(.leftMouseDragged, 110, 70, [.shift, .option]))
  check(view.selectionRect == CGRect(x: 0, y: 15, width: 30, height: 30), "centered square at edge")
  let modifierRelease = NSEvent.keyEvent(
    with: .flagsChanged, location: .zero, modifierFlags: [], timestamp: 0,
    windowNumber: overlay.window.windowNumber, context: nil, characters: "",
    charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56)!
  view.flagsChanged(with: modifierRelease)
  check(view.selectionRect == CGRect(x: 15, y: 30, width: 95, height: 40),
        "release modifiers without moving pointer")
  view.mouseDown(with: mouse(.leftMouseDown, 160, 150))
  view.mouseDragged(with: mouse(.leftMouseDragged, 140, 100, .shift))
  check(view.selectionRect == CGRect(x: 110, y: 100, width: 50, height: 50),
        "reverse square keeps drag origin")
  view.long = true
  view.candidates = [SnapWindow(id: 3, frame: CGRect(x: -25, y: 0, width: 200, height: 160))]
  view.mouseDown(with: mouse(.leftMouseDown, 20, 20))
  view.mouseUp(with: mouse(.leftMouseUp, 20, 20))
  if case .region(let r) = target {
    check(
      r == CGRect(x: 0, y: 0, width: 175, height: 160),
      "long capture snaps to visible window region")
  } else {
    check(false, "missing snapped scroll region")
  }
  view.snapping = false
  view.hover(CGPoint(x: 20, y: 20))
  check(view.hovered == nil, "manual selection only")
  let passive = RegionSelector(screen: testScreen)
  let previousKey = NSApp.keyWindow
  passive.begin(keepingFocus: true)
  pump()
  check(!passive.window.canBecomeKey && !passive.window.isKeyWindow
    && NSApp.keyWindow === previousKey, "live screenshot preserves keyboard focus")
  passive.handleHotKey(49)
  check(passive.view.snapping, "passive space toggles snapping")
  passive.handleHotKey(53)
  check(!passive.window.isVisible, "passive escape dismisses selector")
  let confirm = RegionSelector(screen: testScreen)
  confirm.view.snapping = true
  confirm.view.loadWindows = { [SnapWindow(id: 42, frame: testScreen.frame)] }
  confirm.onFinish = { target = $0 }
  target = nil
  confirm.begin(keepingFocus: true)
  confirm.view.hovered = confirm.view.candidates.first
  confirm.handleHotKey(36)
  if case .window(let window) = target {
    check(window.id == 42 && !confirm.window.isVisible, "passive return accepts window")
  } else { check(false, "passive return missed window") }
  check(SelectionKeys() != nil, "selection shortcuts released after dismissal")
  let live = RegionSelector(screen: testScreen)
  live.view.snapping = true
  live.view.loadWindows = { [SnapWindow(id: 9, frame: live.view.bounds)] }
  var cancelled = false
  live.onCancel = { cancelled = true }
  live.begin()
  pump()
  // The lock screen owns global focus and hit testing during unattended runs.
  // Preserve the full desktop assertions by default.
  let localOnly = ProcessInfo.processInfo.environment["POINTO_LOCAL_EVENTS_ONLY"] == "1"
  if localOnly {
    print("SKIP: desktop key window and two global hit tests (local event mode)")
    check(
      live.window.canBecomeKey && live.window.firstResponder === live.view,
      "selector installs local first responder")
  } else {
    check(
      live.window.isKeyWindow && live.window.firstResponder === live.view,
      "selector owns keyboard focus")
  }
  let middle = CGPoint(x: testScreen.frame.midX, y: testScreen.frame.midY)
  func receivesClick(_ point: CGPoint) -> Bool {
    if localOnly {
      let local = live.window.convertPoint(fromScreen: point)
      return !live.window.ignoresMouseEvents && live.view.hitTest(local) === live.view
    }
    return NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
      == live.window.windowNumber
  }
  check(receivesClick(middle), "highlight receives clicks")
  func sendKey(_ code: UInt16) {
    live.window.sendEvent(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: live.window.windowNumber,
        context: nil, characters: code == 49 ? " " : "\u{1b}", charactersIgnoringModifiers: "",
        isARepeat: false, keyCode: code)!)
  }
  sendKey(49)
  check(!live.view.snapping && live.view.hovered == nil, "space enters manual region mode")
  sendKey(49)
  check(live.view.snapping, "space restores snap")
  sendKey(49)
  pump()
  capture(live.view, "manual-prompt")
  sendKey(49)
  live.view.long = true
  sendKey(49)
  pump()
  let outsideHint = CGPoint(x: middle.x - 190, y: middle.y - 180)
  check(
    !live.view.snapping
      && receivesClick(outsideHint),
    "long capture manual mode accepts clicks outside hint")
  capture(live.view, "long-prompt")
  sendKey(49)
  check(live.view.snapping, "long capture space restores snap")
  sendKey(53)
  check(cancelled && !live.window.isVisible, "escape dismisses panel")
  live.view.loadWindows = nil
  for passiveMode in [false, true] {
    for drag in [false, true] {
      let panel = RegionSelector(screen: testScreen)
      panel.view.snapping = true
      let bounds = panel.view.bounds
      panel.view.loadWindows = { [SnapWindow(id: 42, frame: bounds)] }
      target = nil
      panel.onFinish = { target = $0 }
      panel.begin(keepingFocus: passiveMode)
      check(panel.window.canBecomeKey != passiveMode, "requested selection mode")
      pump()
      func dispatchMouse(_ type: NSEvent.EventType, _ p: CGPoint) {
        panel.window.sendEvent(
          NSEvent.mouseEvent(
            with: type, location: panel.view.convert(p, to: nil),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
      }
      let start = CGPoint(x: 200, y: 200)
      let end = drag ? CGPoint(x: 300, y: 280) : start
      dispatchMouse(.leftMouseDown, start)
      if drag { dispatchMouse(.leftMouseDragged, end) }
      dispatchMouse(.leftMouseUp, end)
      switch target {
      case .window(let w): check(!drag && w.id == 42, "panel click dispatch")
      case .region(let r):
        check(drag && r == CGRect(x: 200, y: 200, width: 100, height: 80), "panel drag dispatch")
      default: check(false, "panel dispatch missed")
      }
      check(!panel.window.isVisible, "no leftover selection frame")
    }
  }
  let symbols =
    Tool.allCases.map(\.symbol)
    + "arrow-back-up arrow-forward-up eraser text-recognition language stack-2 hourglass-high pin download copy x bold trash alert-circle chevron-down"
    .components(separatedBy: " ")
  check(symbols.allSatisfy { ToolbarImages.load($0).isValid }, "toolbar icons")
  func allPopups(_ v: NSView) -> [NSPopUpButton] {
    if let p = v as? NSPopUpButton { return [p] }
    return v.subviews.flatMap(allPopups)
  }
  func findPopup(_ view: NSView) -> NSPopUpButton? {
    if let popup = view as? NSPopUpButton { return popup }
    for child in view.subviews { if let found = findPopup(child) { return found } }
    return nil
  }
  if let icon = NSImage(contentsOfFile: "UI/PointoIcons/Pointo-Mist-v2.icns") {
    NSApp.applicationIconImage = icon
  }
  Flows.shared.items = [Flow(id: UUID().uuidString, name: "转换图像")]
  let workArea = CGRect(x: -1500, y: 36, width: 1471, height: 923)
  for (a, b) in [(123, 124), (125, 126)] {
    let first = SettingsWindow.halfFrame(UInt16(a), in: workArea)!
    let second = SettingsWindow.halfFrame(UInt16(b), in: workArea)!
    check(
      first.union(second) == workArea && !first.intersects(second),
      "half frames cover odd-sized display without overlap")
  }
  check(SettingsWindow.halfFrame(0, in: workArea) == nil, "unrelated keys pass through")
  func findSidebar(_ view: NSView) -> NSOutlineView? {
    if let list = view as? NSOutlineView { return list }
    return view.subviews.lazy.compactMap(findSidebar).first
  }
  func centeredInk(_ glyph: NSImageView) -> Bool {
    guard let bitmap = glyph.bitmapImageRepForCachingDisplay(in: glyph.bounds) else { return false }
    glyph.cacheDisplay(in: glyph.bounds, to: bitmap)
    var mass = 0.0
    var moment = 0.0
    for x in 0..<bitmap.pixelsWide {
      for y in 0..<bitmap.pixelsHigh {
        let alpha = bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0
        mass += alpha
        moment += alpha * (Double(x) + 0.5)
      }
    }
    return mass > 0 && abs(moment / mass - Double(bitmap.pixelsWide) / 2) < 0.25
  }
  func checkSidebarTiles(_ window: NSWindow) {
    guard let list = findSidebar(window.contentView!) else {
      check(false, "missing sidebar")
      return
    }
    check(list.numberOfRows == Page.allCases.count, "sidebar contains only categories")
    let square = Page.allCases.indices.allSatisfy { index in
      guard
        let cell = list.view(atColumn: 0, row: index, makeIfNecessary: true) as? NSTableCellView,
        let glyph = cell.imageView, let tile = glyph.superview
      else { return false }
      cell.layoutSubtreeIfNeeded()
      return tile.frame.size == CGSize(width: 15, height: 15)
        && glyph.frame == tile.bounds.insetBy(dx: 2, dy: 2) && centeredInk(glyph)
    }
    check(square, "square sidebar tiles and centered glyphs at \(window.frame.size)")
  }
  weak var settingsHost: NSView?
  check(Page.allCases.map(\.rawValue) == ["通用","截图","录屏","快捷键","关于 Pointo"], "five categories")
  for page in Page.allCases {
    check(
      NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil) != nil,
      "sidebar symbol " + page.rawValue)
    controller.settings(page)
    pump()
    print(page.rawValue, controller.prefsWindow!.frame)
    let w = controller.prefsWindow!
    if page == .general { settingsHost = w.contentView }
    check(w.contentView === settingsHost, "reuse preferences host for " + page.rawValue)
    check(w.frame.size == CGSize(width: 840, height: 720), "fit " + page.rawValue)
    w.appearance = NSAppearance(named: .aqua)
    pump()
    checkSidebarTiles(w)
    check(
      findSidebar(w.contentView!)?.selectedRow == Page.allCases.firstIndex(of: page),
      "sidebar selects " + page.rawValue)
    capture(w.contentView!, page.rawValue)
    if ProcessInfo.processInfo.environment["POINTO_CHECK_DIR"] != nil {
      w.appearance = NSAppearance(named: .darkAqua)
      pump()
      capture(w.contentView!, page.rawValue + "-dark")
    }
    w.appearance = nil
    pump()
    let nav = (w.contentView as! NSHostingView<SettingsView>).rootView.navigation
    if page == .keys {
      func scrollArea(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, scroll.frame.width > 228 { return scroll }
        return view.subviews.lazy.compactMap(scrollArea).first
      }
      guard let scroll = scrollArea(w.contentView!), let document = scroll.documentView else {
        check(false, "missing shortcuts scroll area")
        return
      }
      let viewport = scroll.convert(scroll.bounds, to: w.contentView!)
      check(
        viewport.minX == 228 && viewport.size == CGSize(width: 612, height: 720)
          && scroll.contentInsets.top == SettingsWindow.headerHeight,
        "fixed sidebar and full-height scrolling detail under header")
      pref.recording = globalCommands[0]
      nav.keyTab = .tools
      pump()
      check(pref.recording == nil && nav.keyTab == .tools && document.frame.height > 0, "switching to tools ends recording")
      capture(w.contentView!, "editor-keys")
      nav.keyTab = .reference
      pump()
      check(document.frame.height > viewport.height, "scrollable fixed reference")
      capture(w.contentView!, "reference-keys")
      let original = w.frame
      for size in [w.minSize, CGSize(width: 940, height: 720)] {
        w.setFrame(CGRect(origin: original.origin, size: size), display: true)
        pump()
        checkSidebarTiles(w)
        let area = scroll.convert(scroll.bounds, to: w.contentView!)
        check(
          w.frame.size == size && w.minSize.width == 600 && w.minSize.height >= 346,
          "preferences minimum size")
        check(
          area.minX == 228 && area.height == size.height && area.width == size.width - 228
            && document.frame.width <= scroll.contentSize.width,
          "resizing keeps sidebar fixed without horizontal overflow")
        capture(w.contentView!, "resize-\(Int(size.width))")
      }
      w.setFrame(original, display: true)
      pump()
    }
    if page == .general {
      guard let popup = allPopups(w.contentView!).first(where: { $0.itemTitles == Tool.allCases.map(\.rawValue) }) else {
        check(false, "missing default tool in general")
        return
      }
      check(popup.alignment == .right && abs(popup.frame.width - 178) <= 1, "right aligned annotation menu")
      check(popup.itemTitles == Tool.allCases.map(\.rawValue), "all default tools")
      for tool in Tool.allCases {
        popup.selectItem(withTitle: tool.rawValue)
        popup.sendAction(popup.action, to: popup.target)
        check(
          pref.initial == tool && defaults.string(forKey: "initial") == tool.rawValue,
          "default " + tool.rawValue)
      }
      pref.initial = .arrow
    }
    if page == .screenshot {
      func verifyDestinations() {
        for title in nav.groups {
          nav.destination = title
          pump()
          check(nav.destination == nil, "reveal settings group " + title)
        }
      }
      check(nav.page == .screenshot, "screenshot settings selected initially")
      guard let folder = findPopup(w.contentView!) else { check(false, "missing save folder"); return }
      check(folder.alignment == .right && abs(folder.frame.width - 178) <= 1, "right aligned save selection")
      verifyDestinations()
      controller.invoke(7)
      pump()
      guard let menu = allPopups(w.contentView!).first(where: { $0.itemTitles == RecognitionMode.allCases.map(\.rawValue) }) else {
        check(false, "missing recognition menu")
        return
      }
      check(
        menu.alignment == .right && abs(menu.frame.width - 140) <= 1,
        "right aligned recognition menu"
      )
      check(menu.itemTitles == RecognitionMode.allCases.map(\.rawValue), "language menu")
      for mode in RecognitionMode.allCases.reversed() {
        menu.selectItem(withTitle: mode.rawValue)
        menu.sendAction(menu.action, to: menu.target)
        if mode == .chinese {
          pump()
          capture(w.contentView!, "language-chinese")
        }
        check(RecognitionMode.current == mode, "persist " + mode.rawValue)
      }
      controller.invoke(65)
      pump()
      check(nav.page == .recording, "direct recording settings")
      capture(w.contentView!, "record-settings")
      verifyDestinations()
      capture(w.contentView!, "video-automation")
      let settingsBefore = RecordingOptions.load()
      let imageIDs = Flows.shared.items.map(\.id)
      controller.invoke(7)
      pump()
      let menus = allPopups(w.contentView!)
      let popups = menus.filter { $0.pullsDown && $0.itemTitles.first == "＋ 添加快捷指令" }
      check(nav.page == .screenshot && popups.count == 1 && popups[0].pullsDown
        && abs(popups[0].frame.width - popups[0].attributedTitle.size().width - 38) <= 1,
        "editor opens shortcut management")
      check(RecordingOptions.load() == settingsBefore && Flows.shared.items.map(\.id) == imageIDs,
        "switching settings preserves independent video and image actions")
      check(!popups[0].visibleRect.isEmpty, "shortcut management scrolls to add control")
      capture(w.contentView!, "flows")
    }
    if page == .screenshot {
      nav.page = .recording
      pump()
      nav.page = .screenshot
      pump()
      func template(_ view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.placeholderString == Naming.defaultTemplate {
          return field
        }
        return view.subviews.lazy.compactMap(template).first
      }
      if let field = template(w.contentView!) {
        w.makeFirstResponder(field)
        guard let editor = field.currentEditor() as? NSTextView else {
          check(false, "template editing")
          return
        }
        editor.insertText(
          "test-{date}", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        pump()
        check(
          field.currentEditor() == nil && pref.naming.template == "test-{date}",
          "return saves and ends template editing")
        w.makeFirstResponder(field)
        check(field.currentEditor() != nil, "refocus template")
        let blank = NSEvent.mouseEvent(
          with: .leftMouseDown, location: NSPoint(x: 500, y: 666), modifierFlags: [], timestamp: 0,
          windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        w.sendEvent(blank)
        pump()
        check(
          field.currentEditor() == nil && pref.naming.template == "test-{date}",
          "blank click ends template editing")
      } else {
        check(false, "missing template field")
      }
      pref.naming = rule
      pref.autoRepeat = true
      pref.repeatFolder = URL(fileURLWithPath: "/Users/Shared/Pointo")
      pump()
      if let field = template(w.contentView!) {
        field.scrollToVisible(field.bounds.insetBy(dx: 0, dy: -80))
        pump()
      }
      capture(w.contentView!, "naming-tags")
      pref.naming = Naming()
      pref.autoRepeat = false
      pref.repeatFolder = nil
      nav.locateShortcut("重复上次截图区域")
      pump()
      check(nav.page == .keys && nav.keyTab == .global && nav.highlightedCommand == "重复上次截图区域", "jump to global shortcut")
      capture(w.contentView!, "shortcut-highlight")
    }
    if page == .general {
      let top = w.frame.maxY
      let oldHeight = w.frame.height
      guard let sidebar = findSidebar(w.contentView!) else {
        check(false, "missing sidebar")
        return
      }
      check(
        w.level == .normal && w.styleMask.contains(.resizable)
          && w.collectionBehavior.contains(.fullScreenAllowsTiling),
        "preferences support native tiling")
      let id = CGWindowID(w.windowNumber)
      check(
        CaptureWindows.includes(id, owner: getpid())
          && !CaptureWindows.includes(0, owner: getpid()),
        "only preferences allowed among Pointo windows")
      let display =
        (w.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
        .uint32Value ?? CGMainDisplayID()
      check(
        SnapWindow.candidates(display: CGDisplayBounds(display)).contains { $0.id == id },
        "settings is a snap candidate")
      check(w.firstResponder === sidebar, "sidebar receives keyboard focus")
      // AppKit tracks outline clicks in its own event loop. Verify the hit target
      // and dispatch selection through the same native row without global input.
      func arrow(_ code: UInt16, _ character: String) {
        let event = NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
          context: nil,
          characters: character, charactersIgnoringModifiers: character, isARepeat: false,
          keyCode: code)!
        sidebar.keyDown(with: event)
      }
      arrow(125, "\u{F701}")
      pump()
      check(sidebar.selectedRow == 1, "arrow down selects screenshot settings")
      arrow(126, "\u{F700}")
      pump()
      check(sidebar.selectedRow == 0, "arrow up returns to general")
      let styleRow = Page.allCases.firstIndex(of: .screenshot)!
      let row = sidebar.rect(ofRow: styleRow)
      let point = NSPoint(x: row.maxX - 24, y: row.midY)
      let hit = w.contentView!.hitTest(sidebar.convert(point, to: nil))
      check(
        hit?.isDescendant(of: sidebar) == true && sidebar.row(at: point) == styleRow,
        "sidebar row hit beyond label")
      sidebar.selectRowIndexes(
        IndexSet(integer: sidebar.row(at: point)), byExtendingSelection: false)
      pump()
      pump()
      check(
        findPopup(w.contentView!) != nil && w.frame.height == oldHeight && w.frame.maxY == top,
        "sidebar selection and fixed window top")
    }
  }
  controller.prefsWindow?.close()
  pump()
  check(controller.prefsWindow == nil, "closed preferences released")
  // Scope temporary AppKit references just like one trip through the event loop.
  weak var reopenedHost: NSView?
  autoreleasepool {
    controller.settings(.screenshot)
    pump()
    reopenedHost = controller.prefsWindow!.contentView
    check(findPopup(reopenedHost!) != nil, "preferences reopen")
    controller.prefsWindow?.close()
  }
  pump()
  check(reopenedHost == nil, "reopened settings host released")
  e.testPasteboard = pb
  let count = pb.changeCount
  e.action("拷贝图片")
  check(pb.changeCount > count && e.window.isVisible, "command copy keeps editor")
  let second = pb.changeCount
  e.action("拷贝并关闭")
  check(
    pb.changeCount > second && pb.data(forType: .png) != nil && !e.window.isVisible
      && !e.paletteWindow.isVisible && !e.dimensions.isVisible && controller.editor == nil,
    "toolbar copy closes editor")
  check(
    e.loupe == nil && e.ocr == nil && e.pixels == nil && e.renderer.context == nil
      && e.renderer.blurBytes == 0 && e.glow.contentView == nil && e.dimensions.contentView == nil,
    "close releases panels and renderer caches even while editor is retained")
  controller.pin(composed, name)
  check(controller.pins.count == 1, "pin")
  controller.pins.first?.closePin()
  check(controller.pins.isEmpty, "pin closed")
  check(
    menu.items.first { $0.title == "延迟截图" }?.submenu?.items.filter { !$0.isSeparatorItem }.map(
      \.tag) == [23, 25, 30, 43, 45, 50], "timed menu")
  var fires = 0
  controller.startDelay(1) { fires += 1 }
  controller.cancelDelay()
  controller.startDelay(1) { fires += 1 }
  RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.3))
  check(
    fires == 1 && controller.delayPanel == nil && controller.delayTimer == nil,
    "countdown cancellation and completion")
  let savedStylePrefs = defaults.data(forKey: "styles")
  let savedInk = defaults.string(forKey: "ink")
  let review = Editor(original)
  controller.editor = review
  review.show()
  review.choose(.redact)
  let priorInk = review.ink
  review.apply { $0.color = "#1177AA" }
  review.down(CGPoint(x: 100.4, y: 90.2), double: false)
  review.drag(CGPoint(x: 180.1, y: 140.3), shift: false)
  review.endDrag()
  check(
    review.ink == priorInk && pixel(review.output()!, 100, 90).hex == "#1177AA",
    "custom solid mask color and independent drawing ink")
  review.choose(.select)
  review.down(CGPoint(x: 140, y: 110), double: false)
  review.endDrag()
  review.apply { $0.color = "#FFFFFF" }
  check(pixel(review.output()!, 180, 140).hex == "#FFFFFF", "recolor selected mask")
  review.action("撤销")
  check(pixel(review.output()!, 180, 140).hex == "#1177AA", "undo mask recolor")
  review.setCrop(CGRect(x: 160, y: 110, width: 520, height: 340))
  review.choose(.text)
  review.apply {
    $0.color = "#333333"
    $0.size = 24
    $0.outline = false
  }
  review.down(CGPoint(x: 220, y: 155), double: false)
  let longText = "你好，" + String(repeating: "哈哈", count: 13) + "最后一行"
  let input = review.typing!
  input.insertText(longText, replacementRange: NSRange(location: 0, length: 0))
  let oldHeight = input.frame.height
  func inputMouse(_ type: NSEvent.EventType, x: CGFloat) -> NSEvent {
    NSEvent.mouseEvent(
      with: type, location: input.convert(CGPoint(x: x, y: 10), to: nil),
      modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: review.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
      pressure: 1)!
  }
  input.mouseDown(with: inputMouse(.leftMouseDown, x: input.bounds.width - 2))
  input.mouseDragged(with: inputMouse(.leftMouseDragged, x: 250 * review.scale))
  input.mouseUp(with: inputMouse(.leftMouseUp, x: 250 * review.scale))
  pump()
  check(
    input.frame.height > oldHeight && abs(input.frame.width - 250 * review.scale) < 1,
    "live text resize wraps CJK")
  capture(review.window.contentView!, "inline")
  review.finishText(true)
  let beforeCrop = review.sheet.marks.last!
  review.choose(.select)
  review.down(CGPoint(x: beforeCrop.box.midX, y: beforeCrop.box.midY), double: false)
  review.endDrag()
  pump()
  capture(review.window.contentView!, "text-grips")
  let smaller = CGRect(x: 240, y: 140, width: 180, height: 155)
  review.setCrop(smaller)
  let afterCrop = review.sheet.marks.last!
  check(
    smaller.contains(afterCrop.box) && afterCrop.text == longText && afterCrop.box.height > 50,
    "second crop keeps wrapped text")
  let textPreview = review.output()!
  if let dir = ProcessInfo.processInfo.environment["POINTO_CHECK_DIR"] {
    try! png(textPreview)!.write(
      to: URL(fileURLWithPath: dir).appendingPathComponent("wrapped.png"))
  }
  review.action("撤销")
  check(review.sheet.marks.last == beforeCrop, "undo crop restores text geometry")
  review.action("重做")
  review.choose(.select)
  review.down(CGPoint(x: afterCrop.box.midX, y: afterCrop.box.midY), double: false)
  review.endDrag()
  for scale: CGFloat in [0.5, 1, 2.5] {
    let frame = afterCrop.selectionFrame(scale: scale)
    check(
      afterCrop.handles == [
        CGPoint(x: frame.minX, y: frame.midY), CGPoint(x: frame.maxX, y: frame.midY),
      ],
      "text grips centered on selection sides at scale \(scale)")
  }
  let rightGrip = afterCrop.handles[1]
  let textGripTarget = review.canvas.convert(
    CGPoint(x: rightGrip.x * review.scale, y: rightGrip.y * review.scale),
    to: review.window.contentView!)
  check(
    review.window.contentView!.hitTest(textGripTarget) === review.canvas,
    "text handle reachable at crop edge")
  review.down(afterCrop.handles[1], double: false)
  review.drag(afterCrop.handles[1].offset(-40, 0), shift: false)
  review.endDrag()
  let resized = review.sheet.marks.last!
  check(
    resized.box.width == 140 && smaller.contains(resized.box) && resized.text == longText,
    "drag text handle and fit height")
  pump()
  capture(review.window.contentView!, "resize")
  review.down(CGPoint(x: resized.box.midX, y: resized.box.midY), double: true)
  check(
    review.typing?.string == longText && review.typing!.frame.width <= 140 * review.scale + 1,
    "double click restores wrapped text")
  review.finishText(false)
  review.close(restoreFocus: false)
  defaults.set(savedStylePrefs, forKey: "styles")
  defaults.set(savedInk, forKey: "ink")
  let p1 = Editor(original, name: "Review.png")
  controller.editor = p1
  p1.show()
  pump()
  let badge = p1.dimensions.contentView as! ExportBadge
  check(badge.frame.width > 40 && badge.frame.height >= 15, "drag handle size")
  capture(badge, "drag-label")
  p1.choose(.lens)
  p1.down(CGPoint(x: 0, y: 0), double: false)
  p1.drag(CGPoint(x: 160, y: 120), shift: false)
  p1.endDrag()
  let magnified = p1.output()!
  check(
    pixel(magnified, 47, 60).g > 200 && pixel(original, 47, 60).g < 80,
    "2x lens samples local pixels")
  pump()
  capture(p1.hosting!, "lens-tools")
  p1.choose(.redact)
  p1.down(CGPoint(x: 55, y: 40), double: false)
  p1.drag(CGPoint(x: 65, y: 80), shift: false)
  p1.endDrag()
  check(pixel(p1.output()!, 40, 60).hex == "#333333", "lens preserves privacy cover")
  p1.choose(.select)
  p1.down(CGPoint(x: 20, y: 60), double: false)
  p1.endDrag()
  p1.down(CGPoint(x: 60, y: 50), double: false, additive: true)
  check(p1.selected == [0, 1], "shift multi selection")
  p1.down(CGPoint(x: 60, y: 50), double: false)
  p1.drag(CGPoint(x: 100, y: 80), shift: false)
  p1.endDrag()
  check(
    p1.sheet.marks[0].a == CGPoint(x: 40, y: 30) && p1.sheet.marks[1].a == CGPoint(x: 95, y: 70),
    "group move")
  p1.apply { $0.color = "#398AFF" }
  check(p1.sheet.marks.allSatisfy { $0.style.color == "#398AFF" }, "group style")
  p1.remove()
  check(p1.sheet.marks.isEmpty, "group deletion")
  p1.action("撤销")
  check(p1.sheet.marks.count == 2, "undo group deletion")
  let point = CGPoint(x: 170, y: 140)
  let focus = p1.imagePoint(point)
  p1.setZoom(3, at: point)
  check(p1.imagePoint(point).distance(focus) < 0.01, "zoom around cursor")
  p1.moveView(CGPoint(x: -200, y: -100))
  check(
    p1.imagePoint(.zero).x > 0 && p1.output()!.width == original.width,
    "pan independent from output")
  p1.setZoom(1)
  check(p1.pan == .zero, "zoom reset")
  p1.setCrop(CGRect(x: 15, y: 10, width: 330, height: 250))
  do {
    let url = try badge.prepare()
    check(
      readImage(url)?.width == 330 && url.lastPathComponent == "Review.png",
      "drag exports named cropped PNG")
    badge.complete(success: false)
    check(!FileManager.default.fileExists(atPath: url.path), "cancelled drag cleanup")
  } catch { check(false, "drag export") }
  check(RecentEdit.shared.current == nil, "recovery disabled by default")
  pref.allowRecovery = true
  RecentEdit.shared.remember(p1)
  check(RecentEdit.shared.available, "recovery status active")
  RecentEdit.shared.clearFromSettings()
  check(!RecentEdit.shared.available && RecentEdit.shared.current == nil && pref.allowRecovery,
    "clear immediately keeps recovery enabled")
  RecentEdit.shared.remember(p1, lifetime: 0.03)
  pump()
  check(RecentEdit.shared.current == nil, "draft expires")
  p1.testPasteboard = pb
  p1.copy(true)
  controller.invoke(13)
  check(
    controller.editor?.sheet == p1.sheet
      && controller.editor?.renderer.image.width == original.width,
    "restore editable original and crop")
  pref.allowRecovery = false
  check(RecentEdit.shared.current == nil, "disable clears draft")
  controller.editor!.action("固定")
  let reviewPin = controller.pins.last!
  controller.invoke(4)
  check(!reviewPin.panel.isVisible, "hide pins")
  controller.invoke(4)
  check(reviewPin.panel.isVisible, "show pins")
  reviewPin.performItem(reviewPin.menu!.item(withTag: 3)!)
  check(
    controller.editor?.sheet == p1.sheet && controller.pins.isEmpty,
    "pin opens editable annotations")
  controller.editor?.close(restoreFocus: false)
  let saving = Editor(original)
  controller.editor = saving
  saving.show()
  pref.closeAfterSave = false
  saving.completedExport(saving.sheet, dragged: false)
  check(controller.editor === saving && saving.window.isVisible, "save can keep editor open")
  pref.closeAfterSave = true
  let stale = saving.sheet
  saving.setCrop(CGRect(x: 1, y: 1, width: 280, height: 180))
  saving.completedExport(stale, dragged: false)
  check(saving.dirty && saving.window.isVisible, "new edits survive a stale save")
  saving.completedExport(saving.sheet, dragged: false)
  check(controller.editor == nil && !saving.window.isVisible && hud.isVisible, "save closes with HUD still visible")
  let dragging = Editor(original)
  controller.editor = dragging
  dragging.show()
  let handle = dragging.dimensions.contentView as! ExportBadge
  for shouldClose in [false, true] {
    pref.closeAfterDrag = shouldClose
    let file = try! handle.prepare()
    handle.complete(success: true)
    check(dragging.window.isVisible != shouldClose && FileManager.default.fileExists(atPath:file.path),
      "successful drag preserves file and respects close setting " + String(shouldClose))
    try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
  }
  check(controller.editor == nil, "drag closes active editor")
  let editors = NSHashTable<Editor>.weakObjects()
  let screen = activeScreen().visibleFrame
  let small = original.cropping(to: CGRect(x: 0, y: 0, width: 54, height: 48))!
  for i in 0..<20 {
    autoreleasepool {
      let left = i % 2 == 0
      let top = i % 4 < 2
      let position = CGRect(
        x: left ? screen.minX : screen.maxX - 54, y: top ? screen.maxY - 48 : screen.minY,
        width: 54, height: 48)
      let temp = Editor(small, anchor: position)
      editors.add(temp)
      controller.editor = temp
      temp.layout()
      if temp.paletteWindow.frame.intersects(temp.window.frame) {
        check(false, "toolbar overlaps small image")
      }
      if !screen.insetBy(dx: -1, dy: -1).contains(temp.paletteWindow.frame) {
        check(false, "onscreen toolbar")
      }
      temp.close(restoreFocus: false)
    }
  }
  pump()
  pump()
  print("Open editor references", editors.allObjects.count)
  check(editors.allObjects.isEmpty, "20 edge sessions released")
  print("Pointo checks passed")
}
