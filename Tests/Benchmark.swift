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
