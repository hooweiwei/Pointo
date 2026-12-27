import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
for scale in [1, 2] {
  let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 560 * scale, pixelsHigh: 320 * scale, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
    bitsPerPixel: 0)!
  bitmap.size = NSSize(width: 560, height: 320)
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)!
  let bounds = NSRect(origin: .zero, size: bitmap.size)
  let accent = NSColor(srgbRed: 119 / 255, green: 145 / 255, blue: 165 / 255, alpha: 1)
  NSGradient(starting: NSColor(srgbRed: 0.87, green: 0.91, blue: 0.94, alpha: 1), ending: .white)!
    .draw(in: bounds, angle: 90)
  func label(_ text: String, _ y: CGFloat, _ size: CGFloat, _ weight: NSFont.Weight) {
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: size, weight: weight),
      .foregroundColor: NSColor(srgbRed: 0.19, green: 0.26, blue: 0.33, alpha: 1),
    ]
    let width = (text as NSString).size(withAttributes: attrs).width
    (text as NSString).draw(at: NSPoint(x: (560 - width) / 2, y: y), withAttributes: attrs)
  }
  label("安装 Pointo", 253, 23, .medium)
  label("将左侧的 Pointo 拖到右侧的「应用程序」文件夹", 224, 13, .regular)
  let arrow = NSBezierPath()
  arrow.move(to: NSPoint(x: 250, y: 146))
  arrow.line(to: NSPoint(x: 310, y: 146))
  arrow.move(to: NSPoint(x: 293, y: 163))
  arrow.line(to: NSPoint(x: 310, y: 146))
  arrow.line(to: NSPoint(x: 293, y: 129))
  arrow.lineCapStyle = .round
  arrow.lineJoinStyle = .round
  arrow.lineWidth = 4
  accent.setStroke()
  arrow.stroke()
  NSGraphicsContext.restoreGraphicsState()
  try bitmap.representation(using: .png, properties: [:])!.write(
    to: output.appendingPathComponent(scale == 1 ? "Install.png" : "Install@2x.png"))
}
