import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let lines = try String(contentsOfFile: "Packaging/首次打开必读.txt", encoding: .utf8)
  .split(separator: "\n").map(String.init)
for scale in [1, 2] {
  let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 800 * scale, pixelsHigh: 620 * scale, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
    bitsPerPixel: 0)!
  bitmap.size = NSSize(width: 800, height: 620)
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)!
  let bounds = NSRect(origin: .zero, size: bitmap.size)
  let accent = NSColor(srgbRed: 119 / 255, green: 145 / 255, blue: 165 / 255, alpha: 1)
  NSGradient(starting: NSColor(srgbRed: 0.87, green: 0.91, blue: 0.94, alpha: 1), ending: .white)!
    .draw(in: bounds, angle: 90)
  func label(_ text: String, top: CGFloat, font: NSFont, centered: Bool = false) {
    let attrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: NSColor(srgbRed: 0.14, green: 0.21, blue: 0.28, alpha: 1),
    ]
    let size = (text as NSString).size(withAttributes: attrs)
    precondition(size.width <= bounds.width - 64 && top + size.height <= bounds.height, text)
    let x = centered ? (bounds.width - size.width) / 2 : 32
    (text as NSString).draw(at: NSPoint(x: x, y: bounds.height - top - size.height), withAttributes: attrs)
  }
  label(lines[0], top: 16, font: .systemFont(ofSize: 22, weight: .semibold), centered: true)
  label(lines[1], top: 51, font: .systemFont(ofSize: 14), centered: true)
  var top: CGFloat = 210
  for line in lines.dropFirst(2) {
    let heading = line.hasPrefix("首次") || line.hasPrefix("方法")
    let command = line.contains("xattr -dr")
    if heading { top += 10 }
    let font: NSFont = command ? .monospacedSystemFont(ofSize: 15, weight: .medium)
      : .systemFont(ofSize: heading ? 16 : 14, weight: heading ? .semibold : .regular)
    label(line, top: top, font: font)
    top += heading || command ? 28 : 22
  }
  let arrow = NSBezierPath()
  arrow.move(to: NSPoint(x: 200, y: 490))
  arrow.line(to: NSPoint(x: 260, y: 490))
  arrow.move(to: NSPoint(x: 243, y: 507))
  arrow.line(to: NSPoint(x: 260, y: 490))
  arrow.line(to: NSPoint(x: 243, y: 473))
  arrow.lineCapStyle = .round
  arrow.lineJoinStyle = .round
  arrow.lineWidth = 4
  accent.setStroke()
  arrow.stroke()
  NSGraphicsContext.restoreGraphicsState()
  try bitmap.representation(using: .png, properties: [:])!.write(
    to: output.appendingPathComponent(scale == 1 ? "Install.png" : "Install@2x.png"))
}
