import AppKit

// Compile instead of Checks.swift. Exercise real windows without reading the screen.
func runChecks() {
  setbuf(stdout, nil)
  let mode = CommandLine.arguments.last!
  func report(_ phase: String) {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    precondition(result == KERN_SUCCESS)
    print(
      phase,
      String(
        format: "%.2f MiB, peak %.2f MiB", Double(info.phys_footprint) / 1_048_576,
        Double(info.ledger_phys_footprint_peak) / 1_048_576))
  }
  func pump(_ seconds: Double) {
    autoreleasepool { RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds)) }
  }
  defaults.set(true, forKey: "migrated")
  autoreleasepool {
    controller.applicationDidFinishLaunching(
      Notification(name: NSApplication.didFinishLaunchingNotification))
  }
  pump(1)
  report("cold")
  if mode == "selection" {
    let session = RecordingSession(target: .region(CGRect(x: 80, y: 100, width: 640, height: 360)),
      screen: activeScreen(), id: CGMainDisplayID())
    session.present()
    pump(0.5)
    report("ready")
    func measure(_ label: String, _ body: () -> Void) {
      let start = ProcessInfo.processInfo.systemUptime
      let cpu = clock()
      body()
      print(label, String(format: "%.2f ms wall, %.2f ms CPU",
        (ProcessInfo.processInfo.systemUptime - start) * 1000,
        Double(clock() - cpu) * 1000 / Double(CLOCKS_PER_SEC)))
    }
    measure("idle") { pump(3) }
    measure("layout-500") {
      for _ in 0..<500 { autoreleasepool { session.layout() } }
    }
    measure("move-200") {
      session.beginDrag([], at: .zero)
      for i in 1...200 {
        autoreleasepool { session.drag(to: CGPoint(x: i % 100, y: i % 80), bypass: true) }
      }
      session.endDrag()
    }
    pump(0.3)
    report("active")
    session.cancel()
    pump(0.5)
    report("closed")
    return
  }
  if mode == "document" {
    let source = CGContext(data: nil, width: 1362, height: 5261, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    source.setFillColor(NSColor.white.cgColor)
    source.fill(CGRect(x: 0, y: 0, width: source.width, height: source.height))
    let editor = Editor(source.makeImage()!)
    editor.show()
    editor.choose(.arrow)
    editor.fitWidth()
    pump(0.3)
    func measure(_ name: String, _ count: Int, _ work: (Int) -> Void) {
      let start = ProcessInfo.processInfo.systemUptime
      for i in 0..<count { autoreleasepool { work(i) } }
      let elapsed = ProcessInfo.processInfo.systemUptime - start
      print(name, count, String(format: "%.3f ms total", elapsed * 1000))
    }
    report("open")
    measure("layout", 300) { _ in editor.layout() }
    measure("scroll", 1000) { i in editor.moveView(CGPoint(x: 0, y: -CGFloat(i))) }
    measure("edge", 1000) { _ in editor.moveView(CGPoint(x: 0, y: -100000)) }
    measure("zoom", 12) { i in
      if i.isMultiple(of: 2) { editor.setZoom(1) } else { editor.fitWidth() }
      editor.layout()
    }
    pump(0.4)
    report("active")
    editor.close(restoreFocus: false)
    pump(0.5)
    report("closed")
    return
  }
  if mode == "recording" {
    // Exercise the real overlay without starting capture, sound or global monitors.
    let rect = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let session = RecordingSession(target: .region(rect), screen: activeScreen(), id: CGMainDisplayID())
    let canvas = RecordingCanvas(frame: rect)
    canvas.session = session
    for i in 0..<80 {
      var samples = [CGPoint]()
      for j in 0..<160 {
        let y = Double((i / 10) * 120 + 60) + 24.0 * sin(Double(j) / 14.0)
        samples.append(CGPoint(x: Double((i % 10) * 180 + j), y: y))
      }
      session.addMark(Mark(tool: .pen, style: Style(color: "#FF453A", width: 3),
        a: samples.first!, b: samples.last!, points: samples))
    }
    let context = CGContext(data: nil, width: 3840, height: 2160, bitsPerComponent: 8,
      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.translateBy(x: 0, y: 2160)
    context.scaleBy(x: 2, y: -2)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    defer { NSGraphicsContext.restoreGraphicsState() }
    func paint(_ area: CGRect) {
      context.saveGState()
      context.clip(to: area)
      canvas.draw(area)
      context.restoreGState()
    }
    paint(rect)
    for area in [rect, CGRect(x: 1700, y: 990, width: 220, height: 90),
      CGRect(x: 60, y: 30, width: 100, height: 80)] {
      let start = ProcessInfo.processInfo.systemUptime
      for i in 0..<60 {
        autoreleasepool {
          canvas.hint = i.isMultiple(of: 2) ? "⌘⇧S" : ""
          paint(area)
        }
      }
      let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000 / 60
      print("overlay", area, String(format: "%.3f ms/redraw", ms))
    }
    report("overlay")
    return
  }
  let mixed = mode == "mixed" || mode == "longMixed"
  if mixed || mode == "pages" || mode == "scrollPages" {
    func detailScroll(_ view: NSView) -> NSScrollView? {
      if let scroll = view as? NSScrollView, scroll.frame.width > 228 { return scroll }
      return view.subviews.lazy.compactMap(detailScroll).first
    }
    for round in 1...3 {
      for page in Page.allCases {
        autoreleasepool { controller.settings(page) }
        pump(0.25)
        if mode == "scrollPages" && page == .keys {
          autoreleasepool {
            guard let scroll = detailScroll(controller.prefsWindow!.contentView!),
              let document = scroll.documentView
            else { preconditionFailure("Missing shortcut list") }
            for y in [500, document.frame.height - scroll.bounds.height] {
              scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
              pump(0.25)
            }
            precondition(scroll.contentView.bounds.minY > scroll.bounds.height)
          }
        }
      }
      autoreleasepool { controller.prefsWindow!.close() }
      pump(1)
      report("closed-\(round)")
    }
  }
  if mode == "settings" {
    autoreleasepool { controller.settings(.general) }
    pump(0.5)
    autoreleasepool { controller.prefsWindow!.close() }
  } else if mode != "pages" && mode != "scrollPages" {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let count = mode == "longMixed" ? 60 : mixed ? 12 : mode == "repeat" ? 101 : 1
    for i in 1...count {
      let blur = mode == "blur" || (mixed && i % 3 == 0)
      autoreleasepool {
        let c = CGContext(
          data: nil, width: mode == "small" ? 1200 : 3840, height: mode == "small" ? 800 : 2160,
          bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for y in 0..<216 {
          c.setFillColor(red: CGFloat(y % 11) / 11, green: 0.5, blue: 0.6, alpha: 1)
          c.fill(CGRect(x: 0, y: y * 10, width: 3840, height: 10))
        }
        controller.open(c.makeImage()!)
      }
      pump(0.06)
      autoreleasepool {
        let e = controller.editor!
        for j in 1...(blur ? 3 : 1) {
          e.choose(blur ? .blur : .arrow)
          if blur { e.apply { $0.strength = j } }
          e.down(CGPoint(x: 100, y: 300 * j), double: false)
          e.drag(CGPoint(x: 700, y: 300 * j + 200), shift: false)
          e.endDrag()
        }
        if mode == "picker" {
          e.choose(.picker)
          e.sample(CGPoint(x: 230, y: 340), lock: true)
        }
      }
      pump(0.06)
      autoreleasepool {
        let e = controller.editor!
        e.testPasteboard = board
        e.copy(true)
        precondition(controller.editor == nil && board.data(forType: .png) != nil)
      }
      pump(0.08)
      if i == 1 || i == count || (mixed && (i == 4 || i == 8 || i % 12 == 0)) {
        pump(2)
        report("closed-\(i)")
      }
    }
  }
  pump(3)
  report("idle")
  if let wait = ProcessInfo.processInfo.environment["IDLE_SECONDS"].flatMap(Double.init) {
    pump(wait)
    report("end")
  }
}
