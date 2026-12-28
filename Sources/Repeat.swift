import AppKit
import ScreenCaptureKit

// Persist geometry only. Never reuse an old rectangle on a different display or scale.
struct RepeatArea: Codable, Equatable {
  let display: String
  let size: CGSize
  let scale: CGFloat
  let rect: CGRect

  static func identity(_ id: CGDirectDisplayID) -> String? {
    guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
    return CFUUIDCreateString(nil, uuid) as String
  }
  func matches(_ uuid: String?, size current: CGSize, scale factor: CGFloat) -> Bool {
    display == uuid && size == current && scale == factor && !rect.isEmpty
      && CGRect(origin: .zero, size: size).contains(rect)
  }
  static var last: Self? {
    get {
      defaults.data(forKey: "repeatArea").flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }
    set { defaults.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "repeatArea") }
  }
  func cropped(_ crop: CGRect, pixels: CGSize) -> Self {
    let sx = rect.width / pixels.width
    let sy = rect.height / pixels.height
    return Self(
      display: display, size: size, scale: scale,
      rect: CGRect(
        x: rect.minX + crop.minX * sx, y: rect.minY + crop.minY * sy,
        width: crop.width * sx, height: crop.height * sy))
  }
}

extension Naming {
  // Snapshot the window at capture time, but allocate a number only when an image is ready.
  func captureName(
    _ date: Date, target: CaptureTarget, display: CGRect, content: SCShareableContent
  ) -> () -> String {
    guard template.contains("{app}") || template.contains("{title}") else {
      return { next(date) }
    }
    let id: CGWindowID?
    switch target {
    case .window(let choice): id = choice.id
    case .region(let r):
      let center = CGPoint(x: r.midX, y: r.midY)
      id = SnapWindow.candidates(display: display).first { $0.frame.contains(center) }?.id
    }
    let window = content.windows.first { $0.windowID == id }
    let app = window?.owningApplication?.applicationName
    let title = template.contains("{title}") ? window?.title : nil
    return { next(date, app: app, title: title) }
  }
}
