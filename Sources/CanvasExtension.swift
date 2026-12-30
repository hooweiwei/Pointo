import AppKit

// Store the margin colour with the editable sheet. An absent value is white,
// including for sheets created before canvas extension was available.
enum CanvasFill: Codable, Equatable {
  case solid(String)
  case transparent

  var color: NSColor? {
    switch self {
    case .solid(let hex): return RGB(hex).color
    case .transparent: return nil
    }
  }
}

extension Renderer {
  // Fill only the new margins. An imported PNG's own alpha stays intact.
  func paintMargins(_ rect: CGRect, fill: CanvasFill, preview: Bool = false) {
    guard !bounds.contains(rect), let cg = NSGraphicsContext.current?.cgContext else { return }
    guard let color = fill.color ?? (preview ? Self.checker : nil) else { return }
    cg.saveGState()
    cg.clip(to: rect)
    cg.addRect(rect)
    cg.addRect(bounds)
    cg.clip(using: .evenOdd)
    color.setFill()
    rect.fill()
    cg.restoreGState()
  }

  private static let checker = NSColor(
    patternImage: NSImage(
      size: NSSize(width: 16, height: 16),
      flipped: false
    ) { rect in
      NSColor(white: 0.84, alpha: 1).setFill()
      rect.fill()
      NSColor(white: 0.7, alpha: 1).setFill()
      CGRect(x: 0, y: 0, width: 8, height: 8).fill()
      CGRect(x: 8, y: 8, width: 8, height: 8).fill()
      return true
    })
}

extension Editor {
  var canvasExtent: CGRect { renderer.bounds.union(cropRect) }
  var expanded: Bool { canvasExtent != renderer.bounds }
  var canvasFill: CanvasFill { sheet.marginFill ?? .solid("#FFFFFF") }

  func changeFill(_ fill: CanvasFill) {
    guard expanded, !outline.cropping, before == nil, canvasFill != fill else { return }
    mutate { $0.marginFill = fill == .solid("#FFFFFF") ? nil : fill }
  }

  func chooseMarginColor() {
    let panel = NSColorPanel.shared
    panel.setTarget(nil)
    panel.showsAlpha = false
    panel.color = canvasFill.color ?? .white
    panel.setTarget(self)
    panel.setAction(#selector(marginColorChanged(_:)))
    panel.isContinuous = false
    panel.orderFront(nil)
  }
  @objc private func marginColorChanged(_ panel: NSColorPanel) {
    changeFill(.solid(RGB(panel.color).hex))
  }

  // Constrain a single drag before allocating a bitmap. Existing large originals
  // remain editable, and a corner drag can never exceed the pixel budget.
  func resizedCrop(_ rect: CGRect, handle: Int, dx: CGFloat, dy: CGFloat) -> CGRect {
    if handle == 8 {
      return ScreenshotOutline.adjusted(
        rect, handle: handle, dx: dx, dy: dy,
        within: renderer.bounds.union(rect))
    }
    let source = renderer.bounds
    let budget = max(48_000_000, source.width * source.height)
    let maxWidth = min(max(32768, source.width), floor(budget / rect.height))
    let horizontal = CGRect(
      x: rect.maxX - maxWidth, y: rect.minY,
      width: 2 * maxWidth - rect.width, height: rect.height)
    // Only constrain inward motion. Keep at least one original pixel visible.
    let x = handle <= 2 ? min(source.maxX - 1 - rect.minX, dx) : max(1 - rect.maxX, dx)
    let width = ScreenshotOutline.adjusted(rect, handle: handle, dx: x, dy: 0, within: horizontal)
      .width
    let maxHeight = min(max(32768, source.height), floor(budget / width))
    let limit = CGRect(
      x: horizontal.minX, y: rect.maxY - maxHeight,
      width: horizontal.width, height: 2 * maxHeight - rect.height)
    let y =
      [0, 3, 5].contains(handle) ? min(source.maxY - 1 - rect.minY, dy) : max(1 - rect.maxY, dy)
    return ScreenshotOutline.adjusted(rect, handle: handle, dx: x, dy: y, within: limit)
  }
}
