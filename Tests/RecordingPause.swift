import AVFoundation
import ScreenCaptureKit
import SwiftUI

// Replace only the capture device. Use real session controls, MP4 files and AVFoundation export.
private final class FixtureSegment: RecordingSegment {
  let fixture: URL
  var started: () -> Void = {}
  var completed: (Error?) -> Void = { _ in }
  var stops = 0
  init(_ fixture: URL) { self.fixture = fixture }
  @MainActor func start(_ source: RecordingSource, options: RecordingOptions, file: URL) async throws {
    try FileManager.default.copyItem(at: fixture, to: file)
    started()
  }
  @MainActor func stop() {
    stops += 1
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.completed(nil) }
  }
}

func runChecks() {
  setbuf(stdout, nil)
  NSApp.setActivationPolicy(.accessory)
  Task { @MainActor in
    do {
      let dir = URL(fileURLWithPath: CommandLine.arguments[1])
      let file = dir.appendingPathComponent("output.mp4")
      var segments = [FixtureSegment]()
      let chain = RecordingChain {
        let color = ["blue", "green", "red"][segments.count]
        let segment = FixtureSegment(dir.appendingPathComponent(color + ".mp4"))
        segments.append(segment)
        return segment
      }
      let rect = CGRect(x: 100, y: 100, width: 480, height: 320)
      let session = RecordingSession(target: .region(rect), screen: activeScreen(),
        id: CGMainDisplayID(), engine: chain)
      let source = RecordingSource(filter: SCContentFilter(), size: rect.size, region: nil)
      controller.video = session
      let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
      controller.status = status
      controller.prefs.hidden = true
      session.present()
      guard let canvas = NSApp.windows.compactMap({ $0.contentView as? RecordingCanvas })
        .first(where: { $0.session === session }) else { throw Failure("Missing recording canvas") }
      session.camera.preview(in: canvas, style: CameraStyle())
      let originalPosition = canvas.cameraRect
      try await session.start(source, file: file)
      @MainActor func waitFor(_ state: RecordingSession.Phase) async throws {
        for _ in 0..<500 where session.phase != state { try await Task.sleep(for: .milliseconds(20)) }
        guard session.phase == state else { throw Failure("Expected \(state), got \(session.phase)") }
      }
      let menu = NSMenu()
      @MainActor func checkMenu(_ label: String) {
        controller.menuNeedsUpdate(menu)
        precondition(menu.item(withTag: 71)?.title == label && controller.canInvoke(71))
        precondition(controller.canInvoke(62) && controller.canInvoke(70))
      }
      @MainActor func capture(_ name: String) {
        guard let view = NSApp.windows.first(where: {
          $0.isVisible && $0.contentView is NSHostingView<RecordingControls>
        })?.contentView, let dir = ProcessInfo.processInfo.environment["POINTO_CHECK_DIR"],
          let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try! rep.representation(using: .png, properties: [:])!.write(
          to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
      }
      checkMenu("暂停录制")
      session.tool = .pen
      try await Task.sleep(for: .milliseconds(650))
      capture("pause-live")
      controller.invoke(71)
      controller.invoke(71)
      precondition(session.phase == .pausing && !controller.canInvoke(71))
      try await waitFor(.paused)
      checkMenu("继续录制")
      precondition(canvas.cameraRect.isNull && session.camera.controls == nil)
      let frozen = session.timeText
      try await Task.sleep(for: .milliseconds(1300))
      precondition(status.isVisible && status.button!.title.contains("Ⅱ") && session.tool == nil)
      precondition(session.timeText == frozen && segments.count == 1 && segments[0].stops == 1)
      precondition(NSApp.windows.contains { ($0.contentView as? RecordingBorder)?.paused == true })
      capture("pause-idle")
      print("PASS frozen clock, orange border, paused menu, repeated pause ignored")
      controller.invoke(70)
      precondition(!session.showingTools)
      controller.invoke(71)
      controller.invoke(71)
      try await waitFor(.live)
      try await Task.sleep(for: .milliseconds(650))
      precondition(canvas.cameraRect == originalPosition && session.camera.enabled)
      precondition(!session.showingTools && segments.count == 2 && status.button!.title.contains("●"))
      controller.invoke(70)
      session.toggle(\.clicks)
      controller.invoke(71)
      precondition(session.updating && session.phase == .live)
      for _ in 0..<150 where session.updating { try await Task.sleep(for: .milliseconds(20)) }
      precondition(session.options.clicks && segments.count == 3)
      session.togglePause()
      try await waitFor(.paused)
      precondition(session.timeText == "00:01")
      print("PASS resume with hidden tools, fractional seconds retained, live option interlock")
      controller.invoke(62)
      controller.invoke(62)
      try await waitFor(.ended)
      precondition(!status.isVisible && controller.video == nil && segments.allSatisfy { $0.stops == 1 })
      precondition(!session.camera.enabled && session.camera.controls == nil)
      print("PASS simulated camera suspended, resumed and released")
      let asset = AVURLAsset(url: file)
      let duration = try await asset.load(.duration).seconds
      let audio = try await asset.loadTracks(withMediaType: .audio)
      let video = try await asset.loadTracks(withMediaType: .video)
      precondition(abs(duration - 3) < 0.1 && audio.count == 1 && video.count == 1)
      let frames = AVAssetImageGenerator(asset: asset)
      frames.requestedTimeToleranceBefore = .zero
      frames.requestedTimeToleranceAfter = .zero
      for index in 0..<3 {
        let (image, _) = try await frames.image(at: CMTime(value: Int64(index * 30 + 15), timescale: 30))
        let color = NSBitmapImageRep(cgImage: image).colorAt(x: 30, y: 30)!.usingColorSpace(.sRGB)!
        let rgb = [color.blueComponent, color.greenComponent, color.redComponent]
        precondition(rgb[index] > 0.35 && rgb[index] == rgb.max())
      }
      let remaining = try FileManager.default.contentsOfDirectory(atPath: dir.path)
      precondition(!remaining.contains { $0.hasPrefix("Pointo-") })
      print("PASS stop while paused, one MP4 with ordered video and audio tracks", duration)
      RecordingResult.dismiss()
      NSStatusBar.system.removeStatusItem(status)
      for failResume in [false, true] {
        var attempt = 0
        let single = RecordingChain {
          attempt += 1
          return FixtureSegment(dir.appendingPathComponent(attempt == 1 ? "blue.mp4" : "missing.mp4"))
        }
        var paused = false
        var results: [Bool] = []
        single.paused = { paused = true }
        single.completed = { results.append($0 == nil) }
        let original = dir.appendingPathComponent(failResume ? "failed.mp4" : "single.mp4")
        try await single.start(source, options: RecordingOptions(), file: original)
        single.pause()
        for _ in 0..<100 where !paused { try await Task.sleep(for: .milliseconds(20)) }
        precondition(paused && results.isEmpty)
        if failResume { await single.resume(RecordingOptions()) }
        await single.stop(discard: false)
        await single.stop(discard: false)
        let expected = try Data(contentsOf: dir.appendingPathComponent("blue.mp4"))
        let saved = try Data(contentsOf: original)
        precondition(results == [!failResume] && saved == expected)
      }
      print("PASS direct save without resume and preservation of first segment after resume failure")
      exit(0)
    } catch { print("FAIL", error); exit(1) }
  }
  DispatchQueue.main.asyncAfter(deadline: .now() + 25) { print("FAIL timeout"); exit(1) }
  NSApp.run()
}
