import CoreGraphics
import Foundation

// Only the last viewport participates in matching. Keep the accumulated pixels
// separately, with a hard limit so capture cannot grow indefinitely.
final class ScrollStitch {
  enum Step: Equatable { case added, still, mismatch, limit }
  // Track a reverse scroll with one small grayscale viewport, never a frame history.
  private var live = [UInt8]()
  private(set) var rewind = 0
  private(set) var goingUp = false
  private(set) var movingCenter: CGPoint?
  static let maxPixels = 24_000_000
  static let maxHeight = 30_000
  static func heightLimit(width: Int) -> Int { min(maxHeight, maxPixels / max(1, width)) }
  private let color = CGColorSpace(name: CGColorSpace.sRGB)!
  private let format = CGImageAlphaInfo.premultipliedLast.rawValue
  private var pixels = Data()
  private var previous = [UInt8]()
  private(set) var width = 0, height = 0

  // Compare only points that changed at their screen position. Static sidebars
  // otherwise look like bad matches at every nonzero vertical displacement.
  static let columns = 64
  struct Match {
    let shift: Int
    let seam: Int
    let error: Double
    let center: CGPoint
  }

  // Overlay scrollbars fade out after the content stops moving. Ignore changes
  // restricted to the outer gutter or a very narrow strip (e.g. a caret).
  static func stationary(_ old: [UInt8], _ next: [UInt8]) -> Bool {
    let n = columns
    var left = n
    var right = 0
    var changed = 0
    for y in 0..<(old.count / n) {
      for x in 2..<(n - 2) {
        let i = y * n + x
        guard abs(Int(old[i]) - Int(next[i])) > 6 else { continue }
        left = min(left, x)
        right = max(right, x)
        changed += 1
        if right - left >= 2 && changed >= 32 { return false }
      }
    }
    return true
  }

  static func match(_ old: [UInt8], _ next: [UInt8]) -> Match? {
    let n = columns
    let h = old.count / n
    guard old.count == next.count, h >= 80 else { return nil }
    return old.withUnsafeBufferPointer { a in
      next.withUnsafeBufferPointer { b in
        var points = [Int]()
        var rows = [Int]()
        for y in 0..<h {
          let start = points.count
          for x in 2..<(n - 2) {
            let i = y * n + x
            if abs(Int(a[i]) - Int(b[i])) > 6 { points.append(i) }
          }
          // Ignore a blinking caret, scrollbar or an isolated noisy sample.
          if points.count - start >= 2 {
            rows.append(y)
          } else {
            points.removeLast(points.count - start)
          }
        }
        guard rows.count >= 8, points.count >= 32 else { return nil }
        // Estimate the moving band, excluding fixed headers and toolbars.
        let inset = rows.count / 50
        let top = rows[inset]
        let bottom = rows[rows.count - 1 - inset] + 1
        let span = bottom - top
        guard span >= 24 else { return nil }
        func score(_ shift: Int, every step: Int) -> Double {
          let trim = (span - shift) / 16
          let first = (top + trim) * n
          let end = (bottom - shift - trim) * n
          var total = 0
          var error = 0
          var firstRow = h
          var lastRow = 0
          for p in stride(from: 0, to: points.count, by: step) {
            let i = points[p]
            // Compare both sides of the seam. A changed pixel may be in
            // blank space on one side, creating a false perfect match.
            let delta = shift * n
            if i >= first && i < end {
              firstRow = min(firstRow, i / n)
              lastRow = max(lastRow, i / n)
              error += min(24, max(0, abs(Int(b[i]) - Int(a[i + delta])) - 3))
              total += 1
            }
            if i >= first + delta && i < end + delta {
              firstRow = min(firstRow, i / n - shift)
              lastRow = max(lastRow, i / n - shift)
              error += min(24, max(0, abs(Int(a[i]) - Int(b[i - delta])) - 3))
              total += 1
            }
          }
          guard total >= max(16, points.count / step / 10), lastRow - firstRow >= span / 10 else {
            return 1
          }
          return Double(error) / Double(total * 24)
        }
        let step = max(1, points.count / 1800)
        var best = 1.0
        var second = 1.0
        var offset = 0
        for shift in 1...(span * 4 / 5) {
          let value = score(shift, every: step)
          if value < best {
            second = best
            best = value
            offset = shift
          } else if value < second {
            second = value
          }
        }
        guard best < 0.14, second > best * 1.35 + 0.008, score(offset, every: 1) < 0.14 else {
          return nil
        }
        // Use the median active column so a stationary sidebar does not steer the wheel.
        var histogram = [Int](repeating: 0, count: n)
        for p in stride(from: 0, to: points.count, by: step) { histogram[points[p] % n] += 1 }
        var remaining = histogram.reduce(0, +) / 2
        var column = 0
        while column < n - 1 && remaining >= histogram[column] {
          remaining -= histogram[column]
          column += 1
        }
        let center = CGPoint(
          x: (CGFloat(column) + 0.5) / CGFloat(n), y: CGFloat(top + bottom) / CGFloat(2 * h))
        return Match(shift: offset, seam: top + (span - offset) / 2, error: best, center: center)
      }
    }
  }

  func append(_ frame: CGImage, upward: Bool = false, track: Bool = false, detect: Bool = false)
    throws -> Step
  {
    let w = frame.width
    let h = frame.height
    let strideBytes = w * 4
    guard w >= 64, h >= 80, w * h <= Self.maxPixels, h <= Self.maxHeight,
      previous.isEmpty || (w == width && h * Self.columns == previous.count)
    else { throw Failure("选区尺寸无效，请重新框选正文区域。") }
    let n = Self.columns
    guard
      let gray = CGContext(
        data: nil, width: n, height: h, bitsPerComponent: 8, bytesPerRow: n,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
      let data = gray.data
    else { throw Failure("无法处理长截图") }
    gray.interpolationQuality = .low
    gray.draw(frame, in: CGRect(x: 0, y: 0, width: n, height: h))
    let rows = withExtendedLifetime(gray) {
      Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: n * h))
    }
    var shift = 0
    var seam = 0
    var upward = upward
    if !previous.isEmpty {
      let last = rewind == 0 ? previous : live
      if rows == last || Self.stationary(last, rows) { return .still }
      func compare(_ ref: [UInt8], up: Bool) -> Match? {
        up ? Self.match(rows, ref) : Self.match(ref, rows)
      }
      var forward = compare(last, up: upward)
      if track || detect, (forward?.error ?? 1) > 0.008,
        let back = compare(last, up: !upward), back.error + 0.008 < (forward?.error ?? 1)
      {
        if detect && height == h {
          upward.toggle()
          forward = back
        } else if track && rewind + back.shift <= height - h {
          rewind += back.shift
          live = rows
          return .still
        }
      }
      if rewind > 0 {
        if let move = forward, move.shift < rewind {
          rewind -= move.shift
          live = rows
          return .still
        }
        if rows == previous || Self.stationary(previous, rows) {
          rewind = 0
          live = []
          return .still
        }
        forward = compare(previous, up: upward)
      }
      guard let match = forward else { return .mismatch }
      shift = match.shift
      movingCenter = match.center
      seam = match.seam
      guard height + shift <= Self.heightLimit(width: w) else {
        return .limit
      }
    }
    guard
      let c = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8,
        bytesPerRow: strideBytes, space: color, bitmapInfo: format), let buffer = c.data
    else { throw Failure("无法分配长截图内存。") }
    defer { withExtendedLifetime(c) {} }
    c.draw(frame, in: CGRect(x: 0, y: 0, width: w, height: h))
    let bytes = buffer.assumingMemoryBound(to: UInt8.self)
    if shift > 0 {
      // Cut near the middle of the overlap to avoid repeating sticky headers/footers.
      if upward {
        // The new viewport is above the previous one. Keep the existing
        // footer and replace only the prefix above the common seam.
        let prefix = UnsafeBufferPointer(start: bytes, count: (shift + seam) * strideBytes)
        pixels.replaceSubrange(0..<(seam * strideBytes), with: prefix)
      } else {
        pixels.removeLast((h - shift - seam) * strideBytes)
        pixels.append(bytes + seam * strideBytes, count: (h - seam) * strideBytes)
      }
      height += shift
    } else {
      width = w
      height = h
      pixels.append(bytes, count: h * strideBytes)
    }
    previous = rows
    goingUp = upward
    rewind = 0
    live = []
    return .added
  }

  func image() -> CGImage? {
    guard height > 0, let provider = CGDataProvider(data: pixels as CFData) else { return nil }
    return CGImage(
      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
      bytesPerRow: width * 4, space: color, bitmapInfo: CGBitmapInfo(rawValue: format),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }

  func output(trim: Int) -> CGImage? {
    guard trim > 0 else { return image() }
    guard trim <= height - previous.count / Self.columns else { return nil }
    return image()?.cropping(
      to: CGRect(x: 0, y: goingUp ? trim : 0, width: width, height: height - trim))
  }

  // Keep the viewport legible even when fitting the whole strip would make it a few pixels wide.
  struct Preview {
    let image: CGImage
    let rows: Range<Int>
  }

  static func previewRows(
    width: Int, height: Int, viewport: Int, upward: Bool,
    back: Int, maxPreview: Int
  ) -> Range<Int> {
    let span = min(height, max(viewport, width * maxPreview / 240))
    let top = upward ? back : height - viewport - back
    let start = max(0, min(height - span, top - (span - viewport) / 2))
    return start..<(start + span)
  }

  func preview(back: Int, maxHeight: Int) -> Preview? {
    let rows = Self.previewRows(
      width: width, height: height, viewport: previous.count / Self.columns,
      upward: goingUp, back: back, maxPreview: maxHeight)
    guard let image = thumbnail(maxWidth: 288, maxHeight: maxHeight, rows: rows) else { return nil }
    return Preview(image: image, rows: rows)
  }

  func thumbnail(maxWidth: Int = 96, maxHeight: Int = 96, rows: Range<Int>? = nil) -> CGImage? {
    guard var original = image() else { return nil }
    if let rows, rows.count < height {
      guard
        let crop = original.cropping(
          to: CGRect(x: 0, y: rows.lowerBound, width: width, height: rows.count))
      else { return nil }
      original = crop
    }
    let height = original.height
    let scale = min(CGFloat(maxWidth) / CGFloat(width), CGFloat(maxHeight) / CGFloat(height))
    let w = max(1, Int(CGFloat(width) * scale))
    let h = max(1, Int(CGFloat(height) * scale))
    guard
      let c = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
        space: color, bitmapInfo: format)
    else { return nil }
    c.interpolationQuality = .low
    c.draw(original, in: CGRect(x: 0, y: 0, width: w, height: h))
    return c.makeImage()
  }
}
