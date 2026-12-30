// Standalone benchmark. Compile only with Sources/Stitch.swift.
import AppKit

struct Failure: Error {
  let message: String
  init(_ message: String) { self.message = message }
}

@main
struct ScrollCost {
  static func main() throws {
    let mode = CommandLine.arguments[1]
    let up = CommandLine.arguments[2] == "up"
    let stitch = ScrollStitch()
    let w = 1920
    let h = 1080
    let step = 200
    let count = 58
    let color = CGColorSpace(name: CGColorSpace.sRGB)!
    func context(_ width: Int, _ height: Int) -> CGContext {
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: color,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }
    var history = [CGImage]()
    var preview: CGImage?
    var times = [Double]()
    var elapsed = 0.0
    for index in 0..<count {
      try autoreleasepool {
        let top = (up ? count - 1 - index : index) * step
        let frame = context(w, h)
        let data = frame.data!.assumingMemoryBound(to: UInt32.self)
        for y in 0..<h {
          for x in 0..<w {
            var v = UInt32((top + y) * w + x / 30) &* 2_654_435_761
            v ^= v >> 16
            data[y * w + x] = 0xff00_0000 | ((v &* 2_246_822_519) & 0xffffff)
          }
        }
        let image = frame.makeImage()!
        let start = CACurrentMediaTime()
        let result = try stitch.append(image, upward: up, track: mode == "live")
        precondition(result == .added && stitch.height == h + index * step)
        switch mode {
        case "live": preview = stitch.preview(back: 0, maxHeight: 1440)?.image
        case "base": preview = stitch.thumbnail()
        case "panel", "history":
          let scale = min(288.0 / Double(w), 1440.0 / Double(stitch.height))
          let width = Int(Double(w) * scale)
          let height = Int(Double(stitch.height) * scale)
          let c = context(width, height)
          c.interpolationQuality = .low
          c.draw(stitch.image()!, in: CGRect(x: 0, y: 0, width: width, height: height))
          preview = c.makeImage()
          if mode == "history" {
            history.append(image)
            if history.count > 8 { history.removeFirst() }
          }
        default: fatalError("unknown mode")
        }
        times.append(CACurrentMediaTime() - start)
        elapsed += times.last!
        precondition(preview != nil)
      }
    }
    var info = task_vm_info_data_t()
    var size = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size)
      }
    }
    precondition(result == KERN_SUCCESS)
    print(
      mode, up ? "up" : "down", history.count,
      String(
        format: "%.2f %.2f %.2f", 1000 * elapsed / Double(count),
        1000 * times.sorted()[Int(ceil(0.95 * Double(count))) - 1],
        Double(info.ledger_phys_footprint_peak) / 1_048_576))
  }
}
