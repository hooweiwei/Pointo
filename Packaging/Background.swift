import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let lines = try String(contentsOfFile: "Packaging/首次打开必读.txt", encoding: .utf8)
  .split(separator: "\n").map(String.init)
// Keep the lower right column clear for Finder's hidden volume assets.
// The title, path and status bars can consume about 90 pt of the 620 pt window.
let commands = lines.filter { $0.contains("xattr -dr") }
precondition(commands.count == 2)
let guidance = [
  "首次打开时遇到拦截",
  "本版使用临时签名，未经 Developer ID 签名和 Apple 公证。",
  "若提示「已损坏」或「无法验证开发者」，请点「取消」，不要移到废纸篓。",
  "请核对官方发布页的 SHA-256。校验不符或系统提示恶意软件时，请停止安装。",
  "方法一　系统设置（推荐）",
  "在「系统设置 → 隐私与安全性 → 安全性」中找到 Pointo，点「仍要打开」。",
  "输入密码或使用 Touch ID 验证，再点「打开」。",
  "方法二　终端（没有「仍要打开」或仍被拦截时）",
  "仅移除 Pointo 的隔离标记，不改变 SIP 或全局 Gatekeeper 设置。",
  commands[0],
  "仅在权限不足时执行下行命令。输入管理员密码时，终端不显示字符属正常现象。",
  commands[1],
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
  for line in guidance {
    let heading = line.hasPrefix("首次") || line.hasPrefix("方法")
    let command = line.contains("xattr -dr")
    if heading { top += 9 }
    let font: NSFont = command ? .monospacedSystemFont(ofSize: 15, weight: .medium)
      : .systemFont(ofSize: heading ? 16 : 14, weight: heading ? .semibold : .regular)
    label(line, top: top, font: font)
    top += heading || command ? 25 : 21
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
