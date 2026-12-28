import CoreGraphics
import Foundation

// Only the last viewport participates in matching. Keep the accumulated pixels
// separately, with a hard limit so capture cannot grow indefinitely.
final class ScrollStitch {
  enum Step: Equatable { case added, still, mismatch, limit }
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
        return Match(shift: offset, seam: top + (span - offset) / 2)
      }
    }
  }

  func append(_ frame: CGImage, upward: Bool = false) throws -> Step {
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
    if !previous.isEmpty {
      if rows == previous || Self.stationary(previous, rows) { return .still }
      guard let match = upward ? Self.match(rows, previous) : Self.match(previous, rows) else {
        return .mismatch
      }
      shift = match.shift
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
    return .added
  }

  func image() -> CGImage? {
    guard height > 0, let provider = CGDataProvider(data: pixels as CFData) else { return nil }
    return CGImage(
      width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
      bytesPerRow: width * 4, space: color, bitmapInfo: CGBitmapInfo(rawValue: format),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }

  func thumbnail() -> CGImage? {
    guard let original = image(),
      let c = CGContext(
        data: nil, width: 96, height: 96, bitsPerComponent: 8, bytesPerRow: 0,
        space: color, bitmapInfo: format)
    else { return nil }
    let scale = 96 / CGFloat(max(width, height))
    let w = CGFloat(width) * scale
    let h = CGFloat(height) * scale
    c.interpolationQuality = .low
    c.draw(original, in: CGRect(x: (96 - w) / 2, y: (96 - h) / 2, width: w, height: h))
    return c.makeImage()
  }
}
