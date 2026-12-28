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
  let base = CGContext(
    data: nil, width: 960, height: 520, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  base.setFillColor(NSColor.white.cgColor)
  base.fill(CGRect(x: 0, y: 0, width: 960, height: 520))
  base.setFillColor(NSColor.red.cgColor)
  base.fill(CGRect(x: 0, y: 400, width: 60, height: 120))
  let original = base.makeImage()!
  let e = Editor(original)
  controller.editor = e
  e.show()
  pump()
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
  capture(e.hosting!, "bar")
  draw(.line, 100, 200, 400, 200)
  e.choose(.select)
  e.down(CGPoint(x: 100, y: 200), double: false)
  e.endDrag()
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
  for i in 0..<12 {
    autoreleasepool {
      let mark = Mark(
        tool: .blur, style: Style(strength: i % 3 + 1), a: CGPoint(x: i, y: 0),
        b: CGPoint(x: 900, y: 500))
      check(renderer.output([mark]) != nil && renderer.blurBytes <= 8 * 1024 * 1024, "blur budget")
    }
  }
  _ = renderer.output([Mark(tool: .arrow, style: Style(), a: .zero, b: CGPoint(x: 15, y: 15))])
  check(renderer.blurBytes == 0, "unused blur patches discarded")
  e.sample(CGPoint(x: 10, y: 20), lock: false)
  let preview = e.loupe.contentView
  e.sample(CGPoint(x: 800, y: 300), lock: false)
  check(preview === e.loupe.contentView && e.loupe.isVisible, "picker reuses preview")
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
  let worker = e.ocr
  worker.begin(e, translate: false)
  pump()
  check(worker.panel != nil, "OCR panel opens")
  e.action("撤销")
  check(worker.panel == nil && worker.original.isEmpty, "editing invalidates OCR")
  pump()
  check(worker.panel == nil, "stale OCR completion dropped")
  let pref = Preferences.shared
  pref.set("箭头", "K")
  pref.set("矩形", "K")
  check(pref.keys["箭头"] == "K" && pref.keys["矩形"] == "R" && !pref.warning.isEmpty, "key collision")
  pref.reset(1)
  check(
    Flows.parse("Test (0f107330-7a4b-4ef8-841e-abcc8540d551)").first?.name == "Test",
    "shortcut identifier")
  let menu = NSMenu()
  controller.menuNeedsUpdate(menu)
  check(menu.items.first?.title == "截图并标注" && menu.size.width >= 220, "status menu")
  let symbols =
    Tool.allCases.map(\.symbol)
    + "arrow-back-up arrow-forward-up eraser text-recognition language stack-2 hourglass-high pin download copy x bold trash alert-circle chevron-down"
    .components(separatedBy: " ")
  check(symbols.allSatisfy { ToolbarImages.load($0).isValid }, "toolbar icons")
  func findPopup(_ view: NSView) -> NSPopUpButton? {
    if let popup = view as? NSPopUpButton { return popup }
    for child in view.subviews { if let found = findPopup(child) { return found } }
    return nil
  }
  if let icon = NSImage(contentsOfFile: "UI/PointoIcons/Pointo-Mist-v2.icns") {
    NSApp.applicationIconImage = icon
  }
  Flows.shared.items = [Flow(id: UUID().uuidString, name: "转换图像")]
  for page in Page.allCases {
    controller.settings(page)
    pump()
    print(page.rawValue, controller.prefsWindow!.frame)
    let w = controller.prefsWindow!
    check(w.frame.size == CGSize(width: 580, height: 520), "fit " + page.rawValue)
    capture(w.contentView!, page.rawValue)
    if page == .style {
      guard let popup = findPopup(w.contentView!) else {
        check(false, "missing popup")
        return
      }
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
    if page == .general {
      let top = w.frame.maxY
      let oldHeight = w.frame.height
      let point = NSPoint(x: 249, y: w.frame.height - 42)
      func click(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
      }
      let down = click(.leftMouseDown)
      NSApp.sendEvent(down)
      NSApp.sendEvent(click(.leftMouseUp))
      pump()
      pump()
      check(
        findPopup(w.contentView!) != nil && w.frame.height == oldHeight && w.frame.maxY == top,
        "tab corner click and fixed window top")
    }
  }
  controller.prefsWindow?.close()
  check(controller.prefsWindow == nil, "closed preferences released")
  controller.settings(.style)
  pump()
  check(findPopup(controller.prefsWindow!.contentView!) != nil, "preferences reopen")
  controller.prefsWindow?.close()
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
  controller.pin(composed, name)
  check(controller.pins.count == 1, "pin")
  controller.pins.first?.closePin()
  check(controller.pins.isEmpty, "pin closed")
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
