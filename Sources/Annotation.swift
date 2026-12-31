import AppKit

// All layout calculations use AppKit screen points. Keep the canvas scale independent
// of the source pixels used by Renderer and by repeat capture.
struct AnnotationLayout {
  let screen: CGRect
  let compact: Bool
  static let gap: CGFloat = 17
  static let tagSpace: CGFloat = 36
  static let topPadding: CGFloat = 10
  static let margin = ScreenshotOutline.margin
  var barHeight: CGFloat { (compact ? 144 : 94) + Self.topPadding + 2 }
  var belowSpace: CGFloat { barHeight + Self.gap - Self.margin - Self.topPadding }
  var aboveSpace: CGFloat { barHeight + Self.gap - Self.margin - 2 }

  // Bounds for the image itself. Keep both toolbar rows available even when
  // switching to a tool with fewer options. visibleFrame already excludes the Dock.
  func documentArea(toolbarHeight: CGFloat, tagHeight: CGFloat) -> CGRect {
    let top = ceil(max(24, tagHeight)) + Self.margin + 5 + 10
    let bottom = ceil(max(barHeight, toolbarHeight)) + Self.gap - Self.topPadding + 12
    return CGRect(x: screen.minX + Self.margin, y: screen.minY + bottom,
      width: max(1, screen.width - 2 * Self.margin), height: max(1, floor(screen.height - top - bottom)))
  }

  func preview(pixels: CGSize, anchor: CGRect?) -> (frame: CGRect, scale: CGFloat) {
    let native = anchor.map { $0.width / pixels.width } ?? 1
    let large =
      pixels.width * native > screen.width * 0.9
      || pixels.height * native > screen.height * 0.9
    let fraction: CGFloat = large ? 0.8 : 1
    let reservedTop = large ? belowSpace : Self.tagSpace
    let maxHeight = screen.height - belowSpace - reservedTop - 2 * Self.margin - 2
    let scale = min(
      native, screen.width * fraction / pixels.width,
      max(1, min(screen.height * fraction, maxHeight)) / pixels.height)
    let size = CGSize(width: pixels.width * scale, height: pixels.height * scale)
    let center = large || anchor == nil || scale < native
    let centered = CGPoint(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2)
    let origin = center ? centered : anchor?.origin ?? centered
    let frame = CGRect(origin: origin, size: size).insetBy(dx: -Self.margin, dy: -Self.margin)
    return (position(frame, preferBelow: center).frame, scale)
  }

  func position(_ frame: CGRect, preferBelow: Bool = false) -> (frame: CGRect, below: Bool) {
    // Choose the side requiring the least displacement. Reserve both rows even
    // while picking a color so switching tools never moves the screenshot.
    let lower = screen.minY + belowSpace
    let upper = screen.maxY - aboveSpace - frame.height
    let bottomLimit = screen.minY + Self.tagSpace
    let topLimit = screen.maxY - Self.tagSpace - frame.height
    let belowY = max(lower, min(frame.minY, topLimit))
    let aboveY = max(bottomLimit, min(frame.minY, upper))
    let below =
      preferBelow || upper < bottomLimit || abs(belowY - frame.minY) <= abs(aboveY - frame.minY)
    var adjusted = frame
    adjusted.origin.y = below ? belowY : aboveY
    adjusted.origin.x = max(screen.minX, min(frame.minX, screen.maxX - frame.width))
    return (adjusted, below)
  }
}

// A separate click-through surface keeps even the faintest halo pixels out of
// the editor's mouse target. Only the exterior rings are drawn, never a backing.
final class AnnotationGlow: NSView {
  static let reach: CGFloat = 32
  let tint: NSColor

  init(image: CGImage) {
    tint = Self.dominantColor(image)
    super.init(frame: .zero)
    wantsLayer = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay
  }
  required init?(coder: NSCoder) { nil }

  private static func dominantColor(_ image: CGImage) -> NSColor {
    // Sample once, favoring chromatic pixels over white document backgrounds.
    let n = 32
    guard
      let ctx = CGContext(
        data: nil, width: n, height: n, bitsPerComponent: 8,
        bytesPerRow: 4 * n, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = ctx.data
    else {
      return ScreenshotOutline.color
    }
    ctx.interpolationQuality = .none
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: n, height: n))
    let bytes = data.assumingMemoryBound(to: UInt8.self)
    var counts = [Int: Int]()
    var best = 0
    var score = 0
    for i in stride(from: 0, to: n * n * 4, by: 4) where bytes[i + 3] > 220 {
      let r = Int(bytes[i])
      let g = Int(bytes[i + 1])
      let b = Int(bytes[i + 2])
      let spread = max(r, g, b) - min(r, g, b)
      guard spread > 20 else { continue }
      let bin = (r >> 5) * 64 + (g >> 5) * 8 + (b >> 5)
      counts[bin, default: 0] += spread
      if counts[bin, default: 0] > score {
        best = i
        score = counts[bin, default: 0]
      }
    }
    guard score > 0 else { return ScreenshotOutline.color }
    return NSColor(
      srgbRed: CGFloat(bytes[best]) / 255, green: CGFloat(bytes[best + 1]) / 255,
      blue: CGFloat(bytes[best + 2]) / 255, alpha: 1)
  }

  // Only the corners vary along both axes. Stretch the constant strips,
  // keeping the transparent centre independent of the screenshot resolution.
  override var wantsUpdateLayer: Bool { true }
  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsDisplay = true
  }
  // Beyond the stretch caps, Core Animation can reuse the existing layer contents.
  private func tileSize(_ size: CGSize) -> CGSize {
    CGSize(width: min(size.width, 82), height: min(size.height, 82))
  }
  override func setFrameSize(_ size: NSSize) {
    let previous = tileSize(bounds.size)
    super.setFrameSize(size)
    if previous != tileSize(bounds.size) { needsDisplay = true }
  }
  override func updateLayer() {
    guard let layer else { return }
    let size = tileSize(bounds.size)
    let scale = window?.backingScaleFactor ?? 1
    guard size.width > 64, size.height > 64,
      let bitmap = CGContext(
        data: nil,
        width: Int(ceil(size.width * scale)), height: Int(ceil(size.height * scale)),
        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return }
    bitmap.scaleBy(x: scale, y: scale)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
    paint(CGRect(origin: .zero, size: size))
    NSGraphicsContext.restoreGraphicsState()
    let x = size.width == 82 ? 40 / size.width : 0
    let y = size.height == 82 ? 40 / size.height : 0
    layer.contentsScale = scale
    layer.contentsCenter = CGRect(x: x, y: y, width: 1 - 2 * x, height: 1 - 2 * y)
    layer.contents = bitmap.makeImage()
  }

  override func draw(_ dirtyRect: NSRect) { paint(bounds) }
  private func paint(_ bounds: CGRect) {
    let image = bounds.insetBy(dx: Self.reach, dy: Self.reach)
    let radius = min(8, image.width / 2, image.height / 2)
    let neutral = RGB("#05080B").color
    // Rasterize the curves on a small square. A full-size even-odd path
    // makes Quartz allocate a screen-sized coverage mask for every ring.
    let cap = Self.reach + radius
    let template = CGRect(x: Self.reach, y: Self.reach, width: 2 * radius, height: 2 * radius)
    let dx = bounds.width - 2 * cap
    let dy = bounds.height - 2 * cap
    let corners = [(false, false), (true, false), (false, true), (true, true)]
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    // Composite neutral (12%) and a single tint (3.5%) at zero offset.
    // Adjacent rings avoid stacking low-alpha fills and rounding their opacity.
    for i in 0..<32 {
      let d = CGFloat(i)
      let fade = 1 - d / Self.reach
      let ambient = 0.035 * fade
      let alpha = 0.12 * fade * (1 - ambient) + ambient
      let color = neutral.blended(withFraction: ambient / alpha, of: tint) ?? neutral
      color.withAlphaComponent(alpha).setFill()
      let ring = NSBezierPath(
        roundedRect: template.insetBy(dx: -d - 1, dy: -d - 1),
        xRadius: radius + d + 1, yRadius: radius + d + 1)
      ring.append(
        NSBezierPath(
          roundedRect: template.insetBy(dx: -d, dy: -d),
          xRadius: radius + d, yRadius: radius + d))
      ring.windingRule = .evenOdd
      let inset = Self.reach - d - 1
      for strip in [
        CGRect(x: cap, y: inset, width: dx, height: 1),
        CGRect(x: cap, y: bounds.height - inset - 1, width: dx, height: 1),
        CGRect(x: inset, y: cap, width: 1, height: dy),
        CGRect(x: bounds.width - inset - 1, y: cap, width: 1, height: dy),
      ] { context.fill(strip) }
      for (right, top) in corners {
        let clip = CGRect(x: right ? cap + dx : 0, y: top ? cap + dy : 0, width: cap, height: cap)

        context.saveGState()
        context.clip(to: clip)
        context.translateBy(x: right ? dx : 0, y: top ? dy : 0)
        ring.fill()
        context.restoreGState()
      }
    }
  }
}

extension Editor {
  func placeAccessory(image: CGRect, badge: CGRect, visible: CGRect) {
    guard let size = switches.contentView?.fittingSize else { return }
    let x = min(visible.maxX - size.width, max(badge.maxX + 8, image.maxX - size.width))
    switches.place(at: CGRect(x: x, y: badge.midY - size.height / 2, width: size.width, height: size.height))
    if switches.parent == nil { window.addChildWindow(switches, ordered: .above) }
    if window.isVisible && !switches.isVisible { switches.orderFront(nil) }
  }
}
