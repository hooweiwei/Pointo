import AppKit
import CoreImage

enum Tool: String, CaseIterable, Codable {
  case select = "选择"
  case pen = "手绘"
  case line = "线条"
  case arrow = "箭头"
  case rect = "矩形"
  case round = "圆角矩形"
  case oval = "椭圆"
  case text = "文字"
  case number = "编号"
  case blur = "模糊"
  case picker = "取色"
  case measure = "标尺"
  static let lines: [Tool] = [.line, .arrow], shapes: [Tool] = [.rect, .round, .oval]
  var symbol: String {
    switch self {
    case .select: return "pointer-2"
    case .pen: return "pencil"
    case .line: return "slash"
    case .arrow: return "arrow-up-right"
    case .rect: return "square"
    case .round: return "rectangle"
    case .oval: return "oval-vertical"
    case .text: return "square-letter-t"
    case .number: return "circle-number-1"
    case .blur: return "matrix"
    case .picker: return "color-picker"
    case .measure: return "ruler-2"
    }
  }
  var isLine: Bool { Self.lines.contains(self) || self == .measure }
  var isShape: Bool { Self.shapes.contains(self) || self == .blur }
}
let palette = ["#FF494D", "#FF952B", "#398AFF", "#333333", "#CCCCCC", "#FFFFFF"]
struct RGB {
  var r: Int, g: Int, b: Int
  init(_ hex: String) {
    let n = Int(hex.dropFirst(), radix: 16) ?? 0
    r = n >> 16
    g = (n >> 8) & 255
    b = n & 255
  }
  init(_ c: NSColor) {
    let s = c.usingColorSpace(.sRGB) ?? .black
    func byte(_ n: CGFloat) -> Int { Int((min(max(n, 0), 1) * 255).rounded()) }
    r = byte(s.redComponent)
    g = byte(s.greenComponent)
    b = byte(s.blueComponent)
  }
  var color: NSColor {
    NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
  }
  var hex: String { String(format: "#%02X%02X%02X", r, g, b) }
  var contrast: NSColor { 299 * r + 587 * g + 114 * b > 151000 ? .black : .white }
  func value(_ format: String) -> String {
    let hi = Double(max(r, g, b))
    let lo = Double(min(r, g, b))
    let d = hi - lo
    func pc(_ v: Double) -> String { "\(Int((100*v).rounded()))%" }
    switch format {
    case "RGB": return "\(r), \(g), \(b)"
    case "HSL":
      let phase =
        r == Int(hi) ? Double(g - b) : g == Int(hi) ? Double(b - r) + 2 * d : Double(r - g) + 4 * d
      let h = d == 0 ? 0 : (Int((60 * phase / d).rounded()) + 360) % 360
      return "\(h)° \(pc(d==0 ? 0:d/(255-abs(hi+lo-255)))) \(pc((hi+lo)/510))"
    case "CMYK":
      return ([r, g, b].map { pc(hi == 0 ? 0 : 1 - Double($0) / hi) } + [pc(1 - hi / 255)]).joined(
        separator: " ")
    default: return hex
    }
  }
}
struct Style: Codable, Equatable {
  var color = palette[0], width: CGFloat = 4, size: CGFloat = 24, fill = false, bold = false,
    outline = true, strength = 2
}
extension CGPoint {
  func distance(_ p: CGPoint) -> CGFloat { hypot(x - p.x, y - p.y) }
  func offset(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint { CGPoint(x: x + dx, y: y + dy) }
}
struct Mark: Equatable {
  var tool: Tool, style: Style, a: CGPoint, b: CGPoint, points: [CGPoint] = [], text = "",
    number = 1
  var attributes: [NSAttributedString.Key: Any] {
    let ink = RGB(style.color)
    var at: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: style.size, weight: style.bold ? .bold : .regular),
      .foregroundColor: ink.color,
    ]
    if style.outline {
      at[.strokeColor] = ink.contrast
      at[.strokeWidth] = -3
    }
    return at
  }
  var box: CGRect {
    switch tool {
    case .number:
      let h = style.size
      let w = max(h, h * 0.43 * CGFloat(String(number).count) + h * 0.36)
      return CGRect(x: a.x - w / 2, y: a.y - h / 2, width: w, height: h)
    case .text: return CGRect(origin: a, size: (text as NSString).size(withAttributes: attributes))
    case .pen:
      return points.reduce(CGRect(origin: a, size: .zero)) {
        $0.union(CGRect(origin: $1, size: .zero))
      }
    default:
      return CGRect(
        x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
  }
  var handles: [CGPoint] {
    if tool.isLine { return [a, b] }
    guard tool.isShape else { return [] }
    return [a, CGPoint(x: a.x, y: b.y), b, CGPoint(x: b.x, y: a.y)]
  }
  func hit(_ p: CGPoint, _ t: CGFloat) -> Bool {
    let margin = t + style.width / 2
    if tool.isLine || tool == .pen {
      var start = a
      for end in tool == .pen ? points : [b] {
        let x = end.x - start.x
        let y = end.y - start.y
        let f = max(
          0, min(1, ((p.x - start.x) * x + (p.y - start.y) * y) / max(0.01, x * x + y * y)))
        if p.distance(start.offset(f * x, f * y)) <= margin { return true }
        start = end
      }
      return false
    }
    let r = box
    if tool == .oval {
      let d = hypot((p.x - r.midX) / max(1, r.width / 2), (p.y - r.midY) / max(1, r.height / 2))
      return (style.fill && d < 1) || abs(1 - d) * min(r.width, r.height) / 2 <= margin
    }
    return r.insetBy(dx: -margin, dy: -margin).contains(p)
      && (!tool.isShape || style.fill || tool == .blur
        || !r.insetBy(dx: margin, dy: margin).contains(p))
  }
  mutating func move(_ dx: CGFloat, _ dy: CGFloat, in bounds: CGRect) {
    let r = box
    let x = max(bounds.minX - r.maxX + 1, min(dx, bounds.maxX - r.minX - 1))
    let y = max(bounds.minY - r.maxY + 1, min(dy, bounds.maxY - r.minY - 1))
    a = a.offset(x, y)
    b = b.offset(x, y)
    points = points.map { $0.offset(x, y) }
  }
  mutating func reshape(_ i: Int, _ p: CGPoint) {
    if i == 0 {
      a = p
    } else if i == 2 || tool.isLine {
      b = p
    } else if i == 1 {
      a.x = p.x
      b.y = p.y
    } else {
      b.x = p.x
      a.y = p.y
    }
  }
  func draw(in bounds: CGRect) {
    let c = RGB(style.color)
    let r = box
    let w = style.width
    c.color.set()
    let path = NSBezierPath()
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    path.lineWidth = w
    func label(
      _ str: String, _ center: CGPoint, _ size: CGFloat, _ color: NSColor, _ bg: Bool = false
    ) {
      let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size, weight: .bold), .foregroundColor: color,
      ]
      let s = (str as NSString).size(withAttributes: attrs)
      var origin = center.offset(-s.width / 2, -s.height / 2)
      if bg {
        origin.x = max(7, min(bounds.width - s.width - 7, origin.x))
        origin.y = max(4, min(bounds.height - s.height - 4, origin.y))
        NSColor.black.withAlphaComponent(0.92).setFill()
        NSBezierPath(
          roundedRect: CGRect(origin: origin, size: s).insetBy(dx: -7, dy: -4), xRadius: 5,
          yRadius: 5
        ).fill()
      }
      (str as NSString).draw(at: origin, withAttributes: attrs)
    }
    switch tool {
    case .rect, .round, .oval:
      let radius: CGFloat = tool == .round ? min(20, min(r.width, r.height) / 3) : 0
      let shape =
        tool == .oval
        ? NSBezierPath(ovalIn: r) : NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
      shape.lineWidth = w
      if style.fill { shape.fill() } else { shape.stroke() }
    case .pen:
      path.move(to: a)
      for p in points { path.line(to: p) }
      if points.count <= 1 {
        NSBezierPath(ovalIn: CGRect(origin: a, size: .zero).insetBy(dx: -w / 2, dy: -w / 2)).fill()
      } else {
        path.stroke()
      }
    case .line, .arrow, .measure:
      let d = max(0.001, a.distance(b))
      let x = (b.x - a.x) / d
      let y = (b.y - a.y) / d
      if tool == .arrow {
        let h = min(d * 0.75, 5 * w)
        let base = b.offset(-x * h, -y * h)
        path.lineWidth = min(w, h / 2)
        path.lineCapStyle = .butt
        path.move(to: a)
        path.line(to: base.offset(x * 0.4, y * 0.4))
        path.stroke()
        let radius = path.lineWidth / 2
        NSBezierPath(ovalIn: CGRect(origin: a, size: .zero).insetBy(dx: -radius, dy: -radius))
          .fill()
        path.removeAllPoints()
        path.move(to: b)
        path.line(to: base.offset(y * h * 0.4, -x * h * 0.4))
        path.line(to: base.offset(-y * h * 0.4, x * h * 0.4))
        path.close()
        path.fill()
      } else {
        path.move(to: a)
        path.line(to: b)
        if tool == .measure {
          path.lineWidth = w / 2
          for p in [a, b] {
            path.move(to: p.offset(-y * 12, x * 12))
            path.line(to: p.offset(y * 12, -x * 12))
          }
        }
        path.stroke()
        if tool == .measure {
          let horizontal = abs(x) >= abs(y)
          let mid = CGPoint(x: r.midX, y: r.midY)
          label(
            "\(Int(d.rounded()))px",
            mid.offset(
              horizontal ? 0 : (mid.x > bounds.width - 110 ? -62 : 62),
              horizontal ? (mid.y < 50 ? 30 : -30) : 0), 20, .white, true)
        }
      }
    case .number:
      NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
      label(String(number), a, style.size * 0.59, c.contrast)
    case .text: (text as NSString).draw(at: a, withAttributes: attributes)
    default: break
    }
  }
}
struct Sheet: Equatable {
  var marks: [Mark] = []
  var next = 1
  mutating func renumber(from start: Int) {
    next = start
    for i in marks.indices where marks[i].tool == .number {
      marks[i].number = next
      next += 1
    }
  }
}
struct History {
  var sheet = Sheet(), undo = [Sheet](), redo = [Sheet]()
  mutating func commit(_ old: Sheet) {
    guard old != sheet else { return }
    undo.append(old)
    redo.removeAll()
    if undo.count > 100 { undo.removeFirst() }
  }
  mutating func step(_ forward: Bool) {
    if forward, let new = redo.popLast() {
      undo.append(sheet)
      sheet = new
    } else if !forward, let old = undo.popLast() {
      redo.append(sheet)
      sheet = old
    }
  }
}
final class Renderer {
  let image: CGImage
  let bounds: CGRect
  private lazy var context = CIContext(options: [.cacheIntermediates: false])
  private struct Patch {
    let rect: CGRect
    let strength: Int
    let image: CGImage
    var cost: Int { image.bytesPerRow * image.height }
  }
  private var patches: [Patch] = []
  private(set) var blurBytes = 0

  private func blurred(_ rect: CGRect, strength: Int) -> CGImage? {
    if let cached = patches.first(where: { $0.rect == rect && $0.strength == strength }) {
      return cached.image
    }
    let sigma = CGFloat(6 * strength)
    // Keep surrounding pixels for the Gaussian kernel, including at display edges.
    let input = rect.insetBy(dx: -4 * sigma, dy: -4 * sigma).intersection(bounds)
    guard let crop = image.cropping(to: input) else { return nil }
    let filter = CIImage(cgImage: crop).clampedToExtent().applyingGaussianBlur(sigma: Double(sigma))
    let output = CGRect(
      x: rect.minX - input.minX, y: input.maxY - rect.maxY, width: rect.width, height: rect.height)
    guard let result = context.createCGImage(filter, from: output) else { return nil }
    let patch = Patch(rect: rect, strength: strength, image: result)
    let budget = 8 * 1024 * 1024
    if patch.cost <= budget {
      while blurBytes + patch.cost > budget || patches.count >= 32 {
        blurBytes -= patches.removeFirst().cost
      }
      patches.append(patch)
      blurBytes += patch.cost
    }
    return result
  }
  init(_ image: CGImage) {
    self.image = image
    bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
  }
  func paint(_ marks: [Mark]) {
    guard let cg = NSGraphicsContext.current?.cgContext else { return }
    func draw(_ bitmap: CGImage, in rect: CGRect) {
      cg.saveGState()
      cg.translateBy(x: rect.minX, y: rect.maxY)
      cg.scaleBy(x: 1, y: -1)
      cg.draw(bitmap, in: CGRect(origin: .zero, size: rect.size), byTiling: false)
      cg.restoreGState()
    }
    if !patches.isEmpty && !marks.contains(where: { $0.tool == .blur }) {
      patches.removeAll()
      blurBytes = 0
    }
    draw(image, in: bounds)
    for m in marks where m.tool == .blur {
      let rect = m.box.integral.intersection(bounds)
      guard !rect.isEmpty, rect.intersects(cg.boundingBoxOfClipPath) else { continue }
      NSGraphicsContext.saveGraphicsState()
      NSBezierPath(rect: m.box).addClip()
      if let blur = blurred(rect, strength: m.style.strength) {
        cg.setBlendMode(.copy)
        draw(blur, in: rect)
      } else {
        NSColor.black.setFill()
        m.box.fill()
      }
      NSGraphicsContext.restoreGraphicsState()
    }
    for m in marks where m.tool != .blur { m.draw(in: bounds) }
  }
  func output(_ marks: [Mark]) -> CGImage? {
    if marks.isEmpty { return image }
    return composite(marks, in: bounds)
  }

  func composite(_ marks: [Mark], in rect: CGRect) -> CGImage? {
    guard
      let c = CGContext(
        data: nil, width: Int(rect.width), height: Int(rect.height), bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    c.translateBy(x: -rect.minX, y: rect.maxY)
    c.scaleBy(x: 1, y: -1)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
    paint(marks)
    NSGraphicsContext.restoreGraphicsState()
    return c.makeImage()
  }
}

func sampleRGB(_ image: CGImage, x: Int, y: Int) -> RGB? {
  let region = CGRect(
    x: min(max(0, x), image.width - 1), y: min(max(0, y), image.height - 1), width: 1, height: 1)
  guard let pixel = image.cropping(to: region),
    let c = CGContext(
      data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = c.data
  else { return nil }
  c.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
  let rgba = data.assumingMemoryBound(to: UInt8.self)
  guard rgba[3] > 0 else { return nil }
  func channel(_ i: Int) -> Int {
    min(255, Int((Double(rgba[i]) * 255 / Double(rgba[3])).rounded()))
  }
  return RGB(String(format: "#%02X%02X%02X", channel(0), channel(1), channel(2)))
}
