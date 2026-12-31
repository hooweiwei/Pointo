import AVFoundation

protocol RecordingSegment: AnyObject {
  var started: () -> Void { get set }
  var completed: (Error?) -> Void { get set }
  @MainActor func start(_ source: RecordingSource, options: RecordingOptions, file: URL) async throws
  @MainActor func stop()
}

extension RecordingEngine: RecordingSegment {}

// SCRecordingOutput ends when its stream is reconfigured. Finish each file before
// starting a new stream and publish only after all segments have been joined.
final class RecordingChain {
  private let makeSegment: () -> RecordingSegment
  private var engine: RecordingSegment?
  private enum State { case active, pausing, paused, resuming }
  private var state = State.active
  var paused: () -> Void = {}
  var resumed: () -> Void = {}

  init(makeSegment: @escaping () -> RecordingSegment = { RecordingEngine() }) {
    self.makeSegment = makeSegment
  }
  private var source: RecordingSource?
  private var files = [URL]()
  private var pending: RecordingOptions?
  private var change: CheckedContinuation<Void, Error>?
  private var stopping = false
  private var discard = false
  private var ended = false
  var started: () -> Void = {}
  var completed: (Error?) -> Void = { _ in }

  @MainActor func start(_ source: RecordingSource, options: RecordingOptions, file: URL)
    async throws
  {
    self.source = source
    files.append(file)
    let engine = makeSegment()
    self.engine = engine
    engine.started = { [weak self] in
      guard let self else { return }
      if state == .resuming {
        state = .active
        resumed()
      } else if files.count == 1 {
        started()
      } else {
        change?.resume()
        change = nil
      }
    }
    engine.completed = { [weak self] error in
      Task { @MainActor in await self?.segmentEnded(error) }
    }
    try await engine.start(source, options: options, file: file)
  }

  @MainActor func update(_ options: RecordingOptions) async throws {
    guard !stopping, !ended, state == .active, change == nil, let engine else { throw Failure("正在结束录制") }
    try await withCheckedThrowingContinuation { continuation in
      change = continuation
      pending = options
      engine.stop()
    }
  }

  @MainActor func pause() {
    guard state == .active, change == nil, !stopping, !ended, let engine else { return }
    state = .pausing
    engine.stop()
  }

  @MainActor private func nextSegment(_ options: RecordingOptions) async throws {
    guard let first = files.first, let source else { throw Failure("找不到原录屏会话") }
    let next = first.deletingLastPathComponent().appendingPathComponent(
      "Pointo-part-\(UUID().uuidString).mp4")
    try await start(source, options: options, file: next)
  }

  @MainActor func resume(_ options: RecordingOptions) async {
    guard state == .paused, !stopping, !ended else { return }
    state = .resuming
    do { try await nextSegment(options) }
    catch { await segmentEnded(error) }
  }

  @MainActor func stop(discard: Bool) async {
    guard !ended, !stopping else { return }
    stopping = true
    self.discard = discard
    if state == .paused {
      await segmentEnded(nil)
    } else {
      engine?.stop()
    }
  }

  @MainActor private func segmentEnded(_ error: Error?) async {
    guard !ended, let first = files.first else { return }
    do {
      if let error { throw error }
      engine = nil
      // Wait for the native output to finish before signalling that capture is off.
      if state == .pausing, !stopping {
        state = .paused
        paused()
        return
      }
      if let pending, !stopping {
        self.pending = nil
        try await nextSegment(pending)
        return
      }
      ended = true
      change?.resume(throwing: CancellationError())
      change = nil
      if discard {
        for part in files.dropFirst() {
          try FileManager.default.trashItem(at: part, resultingItemURL: nil)
        }
      } else if files.count > 1 {
        try await Self.combine(files, first: first)
      }
      completed(nil)
    } catch {
      ended = true
      change?.resume(throwing: error)
      change = nil
      let paths = files.filter { FileManager.default.fileExists(atPath: $0.path) }
      completed(
        files.count > 1
          ? Failure(
            error.localizedDescription + "\n请检查录屏分段文件：\n"
              + paths.map(\.path).joined(separator: "\n")) : error)
    }
  }

  private static func combine(_ files: [URL], first: URL) async throws {
    let fm = FileManager.default
    let temp = first.deletingLastPathComponent().appendingPathComponent(
      "Pointo-export-\(UUID().uuidString).mp4")
    defer { try? fm.removeItem(at: temp) }
    let composition = AVMutableComposition()
    var offset = CMTime.zero
    var tracks = [AVMediaType: [AVMutableCompositionTrack]]()
    for url in files {
      let asset = AVURLAsset(url: url)
      let duration = try await asset.load(.duration)
      guard duration.isNumeric, duration.seconds > 0 else { throw Failure("分段视频时长无效") }
      for kind in [AVMediaType.video, .audio] {
        let inputs = try await asset.loadTracks(withMediaType: kind)
        if kind == .video && inputs.isEmpty { throw Failure("录屏分段缺少画面") }
        for (index, input) in inputs.enumerated() {
          if index >= tracks[kind, default: []].count {
            guard
              let track = composition.addMutableTrack(
                withMediaType: kind, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw Failure("无法创建媒体轨道") }
            tracks[kind, default: []].append(track)
          }
          let range = try await input.load(.timeRange)
          try tracks[kind]![index].insertTimeRange(range, of: input, at: offset + range.start)
        }
      }
      offset = offset + duration
    }
    guard
      let export = AVAssetExportSession(
        asset: composition, presetName: AVAssetExportPresetPassthrough)
    else { throw Failure("无法合并录屏") }
    try await export.export(to: temp, as: .mp4)
    let result = AVURLAsset(url: temp)
    guard try await result.load(.duration).seconds >= offset.seconds - 0.1,
      try await !result.loadTracks(withMediaType: .video).isEmpty
    else { throw Failure("合并后的视频不完整") }
    _ = try fm.replaceItemAt(first, withItemAt: temp)
    for part in files.dropFirst() { try? fm.removeItem(at: part) }
  }
}
