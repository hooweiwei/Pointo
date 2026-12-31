import AVFoundation
import ScreenCaptureKit
import SwiftUI

// Capture only this test's generated window. Never fall back to a display or request TCC access.
func runChecks() {
  setbuf(stdout, nil)
  guard CGDisplayIsAsleep(CGMainDisplayID()) == 0 else {
    print("Recording smoke requires an awake display. No capture attempted.")
    exit(1)
  }
  NSApp.setActivationPolicy(.accessory)
  let alerts = Timer(timeInterval: 0.2, repeats: true) { _ in
    guard let window = NSApp.modalWindow else { return }
    func labels(_ view: NSView) -> [String] {
      if let text = view as? NSTextField { return [text.stringValue] }
      return view.subviews.flatMap(labels)
    }
    print("Unexpected alert:", window.contentView.map(labels) ?? [])
    NSApp.abortModal()
  }
  RunLoop.main.add(alerts, forMode: .common)
  Task { @MainActor in
    do {
      let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: dir) }
      let url = try RecordingSession.destination(in: dir, create: true)
      let window = NSWindow(
        contentRect: NSRect(x: 50, y: 50, width: 440, height: 300),
        styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.backgroundColor = .systemBlue
      window.isOpaque = true
      let fixture = RecordingCanvas(frame: CGRect(origin: .zero, size: window.frame.size))
      window.contentView = fixture
      window.orderFrontRegardless()
      let camera = RecordingCamera()
      camera.preview(in: fixture, style: CameraStyle())
      defer { camera.shutdown() }
      let overlay = NSPanel(
        contentRect: window.frame, styleMask: .borderless, backing: .buffered, defer: false)
      overlay.backgroundColor = .systemRed
      overlay.level = .floating
      overlay.isReleasedWhenClosed = false
      overlay.orderFrontRegardless()
      defer {
        overlay.close()
        window.close()
      }
      try await Task.sleep(for: .milliseconds(350))
      let screen = activeScreen()
      let session = RecordingSession(
        target: .region(CGRect(x: 100, y: 100, width: 440, height: 300)),
        screen: screen, id: CGMainDisplayID())
      controller.video = session
      let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
      controller.status = status
      status.button?.image = NSImage(systemSymbolName: "scope", accessibilityDescription: "Pointo")
      controller.prefs.hidden = true
      session.present()
      try await Task.sleep(for: .milliseconds(150))
      let content = try await SCShareableContent.currentProcess
      guard
        let own = content.windows.first(where: {
          $0.windowID == CGWindowID(window.windowNumber)
            && $0.owningApplication?.processID == getpid()
        })
      else { throw Failure("Test window not shareable") }
      let source = RecordingSource(
        filter: SCContentFilter(desktopIndependentWindow: own),
        size: own.frame.size, region: nil)
      guard
        let ink = NSApp.windows.first(where: { $0.isVisible && ($0.contentView as? RecordingCanvas)?.session === session }),
        content.windows.contains(where: {
          $0.windowID == CGWindowID(ink.windowNumber)
        })
      else { throw Failure("Missing annotation window in ScreenCaptureKit") }
      print("PASS ScreenCaptureKit sees the empty annotation layer")
      try await session.start(source, file: url)
      for _ in 0..<100 where session.phase == .starting {
        try await Task.sleep(for: .milliseconds(50))
      }
      guard session.phase == .live, session.showingTools, status.isVisible,
        status.button?.title.hasPrefix(" ● ") == true,
        status.button?.imagePosition == .imageLeading,
        NSApp.windows.contains(where: {
          $0.isVisible && ($0.contentView as? RecordingBorder)?.live == true
        })
      else { throw Failure("Live indicator or outline missing") }
      try await Task.sleep(for: .milliseconds(700))
      controller.invoke(71)
      for _ in 0..<200 where session.phase == .pausing { try await Task.sleep(for: .milliseconds(50)) }
      guard session.phase == .paused, status.button?.title.hasPrefix(" Ⅱ ") == true else {
        throw Failure("Pause failed")
      }
      let frozen = session.timeText
      window.backgroundColor = .systemYellow
      window.display()
      try await Task.sleep(for: .seconds(2))
      guard session.timeText == frozen else { throw Failure("Paused clock advanced") }
      window.backgroundColor = .systemBlue
      window.display()
      controller.invoke(71)
      for _ in 0..<200 where session.phase == .resuming { try await Task.sleep(for: .milliseconds(50)) }
      guard session.phase == .live else { throw Failure("Resume failed") }
      try await Task.sleep(for: .milliseconds(700))
      print("PASS pause, frozen clock and resume")
      session.toggle(\.clicks)
      for _ in 0..<120 where session.updating { try await Task.sleep(for: .milliseconds(50)) }
      guard session.options.clicks else { throw Failure("Could not change click indicator live") }
      print("PASS changed mouse clicks during recording")
      if let toolbar = NSApp.windows.first(where: {
        $0.isVisible && $0.contentView is NSHostingView<RecordingControls>
      })?.contentView,
        let directory = ProcessInfo.processInfo.environment["POINTO_CHECK_DIR"],
        let bitmap = toolbar.bitmapImageRepForCachingDisplay(in: toolbar.bounds)
      {
        toolbar.cacheDisplay(in: toolbar.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(
          to: URL(fileURLWithPath: directory).appendingPathComponent("record-live.png"))
      }
      session.tool = .pen
      guard session.showingTools,
        NSApp.windows.contains(where: {
          $0.isVisible && ($0.contentView as? RecordingCanvas)?.session === session && !$0.ignoresMouseEvents
        })
      else { throw Failure("Annotation input unavailable") }
      let mark = Mark(
        tool: .rect, style: Style(color: "#FF453A"), a: CGPoint(x: 10, y: 10),
        b: CGPoint(x: 120, y: 80))
      session.addMark(mark)
      controller.invoke(70)
      guard session.marks.map(\.mark) == [mark], ink.ignoresMouseEvents, !session.showingTools,
        session.tool == nil
      else { throw Failure("Tools still active") }
      print("PASS status temporarily visible, red border and live tools")
      for i in 0...14 {
        window.backgroundColor = i.isMultiple(of: 2) ? .systemBlue : .systemTeal
        window.display()
        try await Task.sleep(for: .milliseconds(100))
      }
      session.togglePause()
      for _ in 0..<200 where session.phase == .pausing { try await Task.sleep(for: .milliseconds(50)) }
      guard session.phase == .paused else { throw Failure("Second pause failed") }
      session.stop()
      session.stop()
      for _ in 0..<200 where session.phase != .ended {
        try await Task.sleep(for: .milliseconds(50))
      }
      guard session.phase == .ended, !status.isVisible, controller.video == nil else {
        throw Failure("Status visibility or session not restored")
      }
      NSStatusBar.system.removeStatusItem(status)
      print("PASS restored hidden status")
      let asset = AVURLAsset(url: url)
      let duration = try await asset.load(.duration)
      let audio = try await asset.loadTracks(withMediaType: .audio)
      let video = try await asset.loadTracks(withMediaType: .video)
      guard duration.seconds > 1.9, video.count == 1, audio.isEmpty else {
        throw Failure("Unexpected tracks or duration")
      }
      let (frame, _) = try await AVAssetImageGenerator(asset: asset).image(at: .zero)
      let color = NSBitmapImageRep(cgImage: frame).colorAt(x: frame.width / 2, y: frame.height / 2)?
        .usingColorSpace(.sRGB)
      guard let color, color.blueComponent > color.redComponent else {
        throw Failure("Overlay entered movie")
      }
      let sample = NSBitmapImageRep(cgImage: frame).colorAt(x: frame.width * 334 / 440,
        y: frame.height * 194 / 300)?.usingColorSpace(.sRGB)
      guard let sample, sample.greenComponent > color.greenComponent + 0.08 else {
        throw Failure("Missing simulated camera layer in MP4")
      }
      print("PASS simulated camera layer in native MP4")
      print(
        "PASS native MP4", duration.seconds, frame.width, frame.height, "muted, overlay excluded")
      try await Task.sleep(for: .milliseconds(500))
      guard
        let preview = NSApp.windows.first(where: {
          $0.isVisible && $0.contentView is NSHostingView<RecordingResult>
        })?.contentView
      else { throw Failure("Missing preview") }
      if let directory = ProcessInfo.processInfo.environment["POINTO_CHECK_DIR"],
        let bitmap = preview.bitmapImageRepForCachingDisplay(in: preview.bounds)
      {
        preview.cacheDisplay(in: preview.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(
          to: URL(fileURLWithPath: directory).appendingPathComponent("record-preview.png"))
      }
      RecordingResult.dismiss()
      print("PASS recording preview")
      exit(0)
    } catch {
      print("Recording smoke failed:", error)
      exit(1)
    }
  }
  DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
    print("Timed out")
    exit(1)
  }
  NSApp.run()
}
