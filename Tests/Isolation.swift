import AppKit

// Standalone CHECKS harness. Only a fixed-size synthetic RGBA frame crosses
// the process boundary. No public pasteboard or real capture requests.
private let width = 3840
private let height = 2160
private let byteCount = width * height * 4
private func now() -> Double { ProcessInfo.processInfo.systemUptime }
private func pump(_ seconds: Double) {
  autoreleasepool { RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds)) }
}
private func footprint(_ pid: pid_t = getpid()) -> Double {
  var usage = rusage_info_v4()
  let result = withUnsafeMutablePointer(to: &usage) {
    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
      proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
    }
  }
  return result == 0 ? Double(usage.ri_phys_footprint) / 1_048_576 : 0
}
private func frameDescriptor() -> FileHandle {
  let name = "/pt-" + String(UUID().uuidString.prefix(20))
  let fd = pointoCreateFrame(name)
  precondition(fd >= 0 && shm_unlink(name) == 0 && ftruncate(fd, off_t(byteCount)) == 0)
  let ptr = mmap(nil, byteCount, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0)!
  precondition(ptr != MAP_FAILED)
  for y in 0..<height {
    let pixels = ptr.advanced(by: y * width * 4).assumingMemoryBound(to: UInt32.self)
    pixels.initialize(repeating: 0xffc0_8000 | UInt32(y % 256), count: width)
  }
  precondition(munmap(ptr, byteCount) == 0)
  return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
}
private func image(_ fd: Int32) -> CGImage {
  let ptr = mmap(nil, byteCount, PROT_READ, MAP_SHARED, fd, 0)!
  precondition(ptr != MAP_FAILED)
  let provider = CGDataProvider(dataInfo: nil, data: ptr, size: byteCount) {
    _, data, size in munmap(UnsafeMutableRawPointer(mutating: data), size)
  }!
  return CGImage(
    width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
    bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}
private func exercise(_ role: String, start: Double, fd: Int32) {
  var times = [Double]()
  if role == "settings" {
    for page in Page.allCases {
      autoreleasepool {
        controller.settings(page)
        let w = controller.prefsWindow!
        w.contentView!.layoutSubtreeIfNeeded()
        w.displayIfNeeded()
        precondition(w.isVisible)
        if times.isEmpty { times.append((now() - start) * 1000) }
      }
      pump(0.18)
    }
    autoreleasepool { controller.prefsWindow!.close() }
  } else {
    precondition(role == "editor")
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    for i in 0..<6 {
      let begin = i == 0 ? start : now()
      autoreleasepool {
        precondition(controller.open(image(fd)))
        let editor = controller.editor!
        editor.window.displayIfNeeded()
        editor.paletteWindow.displayIfNeeded()
        precondition(editor.window.isVisible)
        times.append((now() - begin) * 1000)
      }
      pump(0.06)
      autoreleasepool {
        let e = controller.editor!
        let blur = i % 3 == 2
        e.choose(blur ? .blur : .arrow)
        for j in 1...(blur ? 3 : 1) {
          e.down(CGPoint(x: 100, y: j * 300), double: false)
          e.drag(CGPoint(x: 700, y: j * 300 + 200), shift: false)
          e.endDrag()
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
    }
  }
  pump(0.3)
  print(
    role, "first_ms", String(format: "%.1f", times[0]), "warm_ms",
    times.dropFirst().map { String(format: "%.1f", $0) }.joined(separator: ","), "owner_MiB",
    String(format: "%.2f", footprint()))
}
private func isolated(_ role: String, input: FileHandle?) {
  let child = Process()
  child.executableURL = Bundle.main.executableURL!
  child.standardInput = input ?? FileHandle.nullDevice
  child.arguments = [role, String(now())]
  try! child.run()
  var peak = 0.0
  while child.isRunning {
    peak = max(peak, footprint() + footprint(child.processIdentifier))
    pump(0.01)
  }
  child.waitUntilExit()
  precondition(child.terminationStatus == 0 && child.terminationReason == .exit)
  print(role, "combined_sample_peak", String(format: "%.2f", peak))
}
func runChecks() {
  setbuf(stdout, nil)
  defaults.set(true, forKey: "migrated")
  let mode = CommandLine.arguments[1]
  if mode == "editor" || mode == "settings" || mode == "ui" {
    NSApp.setActivationPolicy(.accessory)
    let start = Double(CommandLine.arguments[2])!
    if mode == "ui" {
      exercise("settings", start: start, fd: -1)
      pump(1)
      exercise("editor", start: now(), fd: STDIN_FILENO)
    } else {
      exercise(mode, start: start, fd: STDIN_FILENO)
    }
    return
  }
  precondition(
    ["single", "settingsOnly", "editorOnly", "split", "combined", "plain", "remote"].contains(mode))
  controller.applicationDidFinishLaunching(
    Notification(name: NSApplication.didFinishLaunchingNotification))
  pump(1)
  print(mode, "cold", String(format: "%.2f", footprint()))
  // Sample local work on a separate queue, including synchronous rendering.
  let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
  let samples = Samples()
  timer.schedule(deadline: .now(), repeating: .milliseconds(10))
  timer.setEventHandler { samples.record(footprint()) }
  timer.activate()
  let roles =
    mode == "combined"
    ? ["ui"] : ["plain", "remote"].contains(mode) ? ["editor"] : ["settings", "editor"]
  for role in roles {
    autoreleasepool {
      let file = role == "settings" ? nil : frameDescriptor()
      if ["split", "combined", "remote"].contains(mode) || mode == role + "Only" {
        isolated(role, input: file)
      } else {
        exercise(role, start: now(), fd: file?.fileDescriptor ?? -1)
      }
    }
    pump(1)
    print(role, "parent_after", String(format: "%.2f", footprint()))
  }
  timer.cancel()
  pump(5)
  print(
    mode, "idle", String(format: "%.2f", footprint()), "parent_sample_peak",
    String(format: "%.2f", samples.maxValue))
}
private final class Samples: @unchecked Sendable {
  private let lock = NSLock()
  private var peak = 0.0
  func record(_ value: Double) { lock.withLock { peak = max(peak, value) } }
  var maxValue: Double { lock.withLock { peak } }
}
