import AVFoundation
import ScreenCaptureKit

struct RecordingSource {
  let filter: SCContentFilter
  let size: CGSize
  let region: CGRect?

  @MainActor static func resolve(
    _ target: CaptureTarget, screen: NSScreen, displayID: CGDirectDisplayID,
    panels: [NSPanel], ink: CGWindowID?
  ) async throws -> Self {
    switch target {
    case .window(let choice):
      let content = try await SCShareableContent.excludingDesktopWindows(
        false, onScreenWindowsOnly: true)
      guard
        let window = content.windows.first(where: {
          $0.windowID == choice.id
            && CaptureWindows.includes(choice.id, owner: $0.owningApplication?.processID)
        })
      else { throw Failure("找不到所选窗口，请重新选择。") }
      let filter = SCContentFilter(desktopIndependentWindow: window)
      return Self(filter: filter, size: window.frame.size, region: nil)
    case .region(let rect):
      let (filter, content) = try await CaptureWindows.scrollingFilter(
        displayID: displayID, panels: panels, ink: ink)
      guard let display = content.displays.first(where: { $0.displayID == displayID }),
        display.frame.size == screen.frame.size,
        CGRect(origin: .zero, size: screen.frame.size).contains(rect)
      else { throw Failure("屏幕尺寸已改变，请重新选择录屏区域。") }
      return Self(filter: filter, size: rect.size, region: rect)
    }
  }

  static func pixels(_ size: CGSize, scale: CGFloat, quality: Int) throws -> CGSize {
    guard size.width >= 8, size.height >= 8, scale > 0 else { throw Failure("录屏区域太小，请重新框选。") }
    let short = quality == 2160 ? 2160.0 : 1080.0
    let ratio = min(
      scale, short / min(size.width, size.height), short * 16 / 9 / max(size.width, size.height))
    let result = CGSize(
      width: floor(size.width * ratio / 2) * 2, height: floor(size.height * ratio / 2) * 2)
    guard min(result.width, result.height) >= 16 else { throw Failure("录屏区域过窄，请重新框选。") }
    return result
  }

  func configuration(_ options: RecordingOptions) throws -> SCStreamConfiguration {
    let cfg = SCStreamConfiguration()
    let pixels = try Self.pixels(
      size, scale: CGFloat(filter.pointPixelScale), quality: options.quality)
    cfg.width = Int(pixels.width)
    cfg.height = Int(pixels.height)
    if let region { cfg.sourceRect = region } else { cfg.ignoreShadowsSingleWindow = true }
    cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
    cfg.pixelFormat = kCVPixelFormatType_32BGRA
    cfg.showsCursor = options.cursor
    cfg.showMouseClicks = options.clicks
    cfg.capturesAudio = options.audio
    cfg.excludesCurrentProcessAudio = true
    cfg.captureMicrophone = options.microphone
    if options.microphone && !options.device.isEmpty {
      cfg.microphoneCaptureDeviceID = options.device
    }
    return cfg
  }
}

// The file is consumable only after SCRecordingOutput confirms finalization.
final class RecordingEngine: NSObject, SCRecordingOutputDelegate, SCStreamDelegate {
  private var stream: SCStream?
  private var output: SCRecordingOutput?
  private var terminal = false
  private var stopping = false
  private var didStart = false
  var started: () -> Void = {}
  var completed: (Error?) -> Void = { _ in }

  @MainActor func start(_ source: RecordingSource, options: RecordingOptions, file: URL)
    async throws
  {
    let config = SCRecordingOutputConfiguration()
    config.outputURL = file
    config.outputFileType = .mp4
    config.videoCodecType = .h264
    let output = SCRecordingOutput(configuration: config, delegate: self)
    let stream = SCStream(
      filter: source.filter, configuration: try source.configuration(options), delegate: self)
    try stream.addRecordingOutput(output)
    self.output = output
    self.stream = stream
    do { try await stream.startCapture() } catch {
      finish(error)
      return
    }
    if terminal {
      try? await stream.stopCapture()
    } else {
      DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
        guard let self, !self.terminal, !self.didStart else { return }
        self.finish(Failure("系统未能启动录屏，请检查录屏权限和可用空间。"))
      }
    }
  }

  @MainActor func stop() {
    guard let stream, !terminal, !stopping else { return }
    stopping = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
      self?.finish(Failure("视频写入未能及时完成，请检查保存位置。"))
    }
    Task {
      do { try await stream.stopCapture() } catch {
        // The system stop button can race our own stop request.
        try? await Task.sleep(for: .seconds(3))
        if !terminal { finish(error) }
      }
    }
  }

  @MainActor private func finish(_ error: Error?) {
    guard !terminal else { return }
    terminal = true
    if let stream, !stopping || error != nil { stream.stopCapture(completionHandler: nil) }
    stream = nil
    output = nil
    completed(error)
  }

  func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
    DispatchQueue.main.async {
      guard !self.terminal, !self.didStart else { return }
      self.didStart = true
      self.started()
    }
  }
  func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
    DispatchQueue.main.async { self.finish(nil) }
  }
  func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
    DispatchQueue.main.async { self.finish(error) }
  }
  func stream(_ stream: SCStream, didStopWithError error: Error) {
    // An external stop can precede the file delegate. Give it time to finish writing.
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { self.finish(error) }
  }
}
