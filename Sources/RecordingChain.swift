import AVFoundation

// SCRecordingOutput ends when its stream is reconfigured. Finish each file before
// starting a new stream and publish only after all segments have been joined.
final class RecordingChain {
  private var engine = RecordingEngine()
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
    engine = RecordingEngine()
    engine.started = { [weak self] in
      guard let self else { return }
      if files.count == 1 {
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
    guard !stopping, !ended, change == nil else { throw Failure("正在结束录制") }
    try await withCheckedThrowingContinuation { continuation in
      change = continuation
      pending = options
      engine.stop()
    }
  }

  @MainActor func stop(discard: Bool) {
    guard !ended else { return }
    stopping = true
    self.discard = discard
    engine.stop()
  }

  @MainActor private func segmentEnded(_ error: Error?) async {
    guard !ended, let first = files.first else { return }
    do {
      if let error { throw error }
      if let pending, !stopping, let source {
        self.pending = nil
        let next = first.deletingLastPathComponent().appendingPathComponent(
          "Pointo-part-\(UUID().uuidString).mp4")
        try await start(source, options: pending, file: next)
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
