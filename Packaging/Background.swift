import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let lines = try String(contentsOfFile: "Packaging/首次打开必读.txt", encoding: .utf8)
  .split(separator: "\n").map(String.init)
// Keep the lower right column clear for Finder's hidden volume assets.
// The title, path and status bars can consume about 90 pt of the 620 pt window.
let guidance = [
  "首次打开时遇到拦截",
  "本版使用临时签名，未经 Developer ID 签名和 Apple 公证。",
  "若提示「已损坏」或「无法验证开发者」，请点「取消」，不要移到废纸篓。",
  "请核对官方发布页的 SHA-256。校验不符或系统提示恶意软件时，请停止安装。",
  "先试试系统设置",
  "打开「系统设置 → 隐私与安全性」，向下滚动至「安全性」。",
  "找到 Pointo，点「仍要打开」，用密码或 Touch ID 验证后点「打开」。",
  "没有「仍要打开」或仍被拦截？",
  "双击上方的「打开指南.html」，在浏览器中点「复制命令」。",
  "指南会带你打开终端并完成操作。若已推出安装盘，重新打开 DMG 即可。",
]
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
    let maxWidth: CGFloat = centered ? bounds.width - 64 : 562
    precondition(size.width <= maxWidth && top + size.height <= (centered ? 76 : 512), text)
    let x = centered ? (bounds.width - size.width) / 2 : 32
    (text as NSString).draw(at: NSPoint(x: x, y: bounds.height - top - size.height), withAttributes: attrs)
  }
  label(lines[0], top: 16, font: .systemFont(ofSize: 22, weight: .semibold), centered: true)
  label(lines[1], top: 51, font: .systemFont(ofSize: 14), centered: true)
  var top: CGFloat = 204
  for (index, line) in guidance.enumerated() {
    let heading = [0, 4, 7].contains(index)
    if heading { top += 15 }
    label(line, top: top, font: .systemFont(ofSize: heading ? 16 : 14, weight: heading ? .semibold : .regular))
    top += heading ? 28 : 22
  }
  let arrow = NSBezierPath()
  arrow.move(to: NSPoint(x: 153, y: 490))
  arrow.line(to: NSPoint(x: 213, y: 490))
  arrow.move(to: NSPoint(x: 196, y: 507))
  arrow.line(to: NSPoint(x: 213, y: 490))
  arrow.line(to: NSPoint(x: 196, y: 473))
  arrow.lineCapStyle = .round
  arrow.lineJoinStyle = .round
  arrow.lineWidth = 4
  accent.setStroke()
  arrow.stroke()
  NSGraphicsContext.restoreGraphicsState()
  try bitmap.representation(using: .png, properties: [:])!.write(
    to: output.appendingPathComponent(scale == 1 ? "Install.png" : "Install@2x.png"))
}
