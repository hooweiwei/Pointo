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

enum Naming: String, CaseIterable {
  case standard = "默认时间"
  case app = "时间 + 应用"
  case title = "时间 + 应用 + 标题"

  static func clean(_ raw: String?, limit: Int) -> String {
    let invalid = CharacterSet.controlCharacters.union(.illegalCharacters)
      .union(.whitespacesAndNewlines).union(CharacterSet(charactersIn: "/:\\?*|\"<>"))
    let value = (raw ?? "").components(separatedBy: invalid).filter { !$0.isEmpty }.joined(
      separator: " ")
    var result = ""
    for c in value {
      guard result.utf8.count + c.utf8.count <= limit else { break }
      result.append(c)
    }
    return result.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
  }
  func filename(_ date: Date, app: String?, title: String?) -> String {
    guard self != .standard else { return makeName(date) }
    let application = Self.clean(app, limit: 48)
    guard !application.isEmpty else { return makeName(date) }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH.mm.ss.SSS"
    let page = self == .title ? Self.clean(title, limit: 128) : ""
    let suffix = page.isEmpty || page == application ? "" : " - " + page
    return f.string(from: date) + " - " + application + suffix + ".png"
  }
  func captureName(
    _ date: Date, target: CaptureTarget, display: CGRect, content: SCShareableContent
  ) -> String {
    guard self != .standard else { return makeName(date) }
    let id: CGWindowID?
    switch target {
    case .window(let choice): id = choice.id
    case .region(let r):
      let center = CGPoint(x: r.midX, y: r.midY)
      id = SnapWindow.candidates(display: display).first { $0.frame.contains(center) }?.id
    }
    let window = content.windows.first { $0.windowID == id }
    return filename(
      date, app: window?.owningApplication?.applicationName,
      title: self == .title ? window?.title : nil)
  }
}

func writeUniquePNG(_ image: CGImage, name: String, directory: URL) throws -> URL {
  guard let data = png(image) else { throw Failure("无法编码图片") }
  let base = String(name.dropLast(4))
  for index in 1...10000 {
    let file = directory.appendingPathComponent(index == 1 ? name : "\(base) (\(index)).png")
    do {
      try data.write(to: file, options: .withoutOverwriting)
      return file
    } catch CocoaError.fileWriteFileExists { continue }
  }
  throw Failure("同名截图过多，请更换文件夹。")
}
