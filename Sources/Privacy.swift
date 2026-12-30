import Vision

enum PrivacyScan {
  // Allow separators commonly inserted by OCR or by formatted card/phone fields.
  static let pattern = try! NSRegularExpression(
    pattern:
      #"(?i)[a-z0-9._%+\-]+\s*[@＠]\s*[a-z0-9.\-]+\s*[.。]\s*[a-z]{2,}|[+＋]?(?:\d[\s()（）.\-]*){9,}\d[xX]?"#
  )

  static func ranges(_ text: String) -> [Range<String.Index>] {
    pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
      Range($0.range, in: text)
    }
  }

  static func scan(_ image: CGImage, mode: RecognitionMode) throws -> [CGRect] {
    var boxes = [CGRect]()
    let width = image.width
    let height = image.height
    for y in stride(from: 0, to: height, by: 2560) {
      try Task.checkCancellation()
      let h = min(3072, height - y)
      try autoreleasepool {
        guard let tile = image.cropping(to: CGRect(x: 0, y: y, width: width, height: h))
        else { throw Failure("无法读取图片") }
        let text = recognitionRequest(mode)
        let faces = VNDetectFaceRectanglesRequest()
        let codes = VNDetectBarcodesRequest()
        try VNImageRequestHandler(cgImage: tile, options: [:]).perform([text, faces, codes])
        func add(_ box: CGRect, padding: CGFloat) {
          let r = VNImageRectForNormalizedRect(box, width, h)
          let top = CGRect(x: r.minX, y: CGFloat(y + h) - r.maxY, width: r.width, height: r.height)
          let pad = max(3, r.height * padding)
          let rect = top.insetBy(dx: -pad, dy: -pad).integral
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
          guard !rect.isEmpty else { return }
          if let i = boxes.firstIndex(where: {
            let overlap = $0.intersection(rect)
            return overlap.width * overlap.height > min(
              $0.width * $0.height, rect.width * rect.height) * 0.75
          }) {
            boxes[i] = boxes[i].union(rect)
          } else {
            boxes.append(rect)
          }
        }
        for observation in text.results ?? [] {
          guard let candidate = observation.topCandidates(1).first else { continue }
          for range in ranges(candidate.string) {
            let box = try? candidate.boundingBox(for: range)
            add(box?.boundingBox ?? observation.boundingBox, padding: 0.18)
          }
        }
        for face in faces.results ?? [] { add(face.boundingBox, padding: 0.22) }
        for code in codes.results ?? [] { add(code.boundingBox, padding: 0.08) }
      }
      if y + h == height { break }
    }
    return boxes
  }
}

extension Editor {
  func scanPrivacy() {
    if let privacyTask {
      privacyTask.cancel()
      self.privacyTask = nil
      refresh()
      return
    }
    guard let image = output() else { return }
    invalidateText()
    let snapshot = sheet
    let mode = RecognitionMode.current
    privacyTask = Task { @MainActor [weak self] in
      let worker = Task.detached(priority: .userInitiated) {
        try PrivacyScan.scan(image, mode: mode)
      }
      let result = await withTaskCancellationHandler(
        operation: { await worker.result },
        onCancel: { worker.cancel() })
      guard let self, !Task.isCancelled else { return }
      self.privacyTask = nil
      self.refresh()
      guard self.sheet == snapshot, self.before == nil, self.typing == nil, !self.outline.cropping
      else {
        notice("图片已修改，请重新识别", .warning, on: self)
        return
      }
      switch result {
      case .success(let boxes):
        self.applyPrivacy(boxes)
        notice(boxes.isEmpty ? "未发现可识别的隐私信息，请人工核对" : "已遮挡 \(boxes.count) 处 · 请检查遗漏，⌘Z 撤销", boxes.isEmpty ? .warning : .info, on: self)
      case .failure(let error): notice("隐私识别失败 · " + error.localizedDescription, .warning, on: self)
      }
    }
    refresh()
  }

  func applyPrivacy(_ boxes: [CGRect]) {
    guard !boxes.isEmpty else { return }
    let crop = cropRect
    let style = redactionStyle
    let marks = boxes.map { box in
      let r = box.offsetBy(dx: crop.minX, dy: crop.minY)
      return Mark(tool: .redact, style: style, a: r.origin, b: CGPoint(x: r.maxX, y: r.maxY))
    }
    choose(.select)
    mutate { $0.marks.append(contentsOf: marks) }
  }
}
