import Foundation

struct Naming: Equatable {
  static let defaultTemplate = "{Screenshot}_{date}_{time}"
  static let numberKey = "screenshotSequence"
  var template = defaultTemplate
  var prefix = "Screenshot"

  static func load(from store: UserDefaults) -> Self {
    let template: String
    if let saved = store.string(forKey: "filenameTemplate") {
      template = saved
    } else {
      // Carry forward explicit choices without enabling window metadata by default.
      switch store.string(forKey: "naming") {
      case "时间 + 应用": template = "{date}_{time}_{app}"
      case "时间 + 应用 + 标题": template = "{date}_{time}_{app}_{title}"
      default: template = defaultTemplate
      }
    }
    return Self(template: template, prefix: store.string(forKey: "filenamePrefix") ?? "Screenshot")
  }

  func save(to store: UserDefaults) {
    store.set(template, forKey: "filenameTemplate")
    store.set(prefix, forKey: "filenamePrefix")
  }

  private static let invalid = CharacterSet.controlCharacters.union(.illegalCharacters)
    .union(CharacterSet(charactersIn: #"/\:*?"<>|"#))
  private static let separators = CharacterSet.whitespacesAndNewlines.union(
    CharacterSet(charactersIn: "._-"))
  private static let token = try! NSRegularExpression(pattern: #"\{[^{}]*\}"#)

  // Ranges match NSTextView UTF-16 offsets, including emoji in literal text.
  var templateParts: [(text: String, range: NSRange)] {
    let source = template as NSString
    var result: [(String, NSRange)] = []
    var cursor = 0
    func append(_ range: NSRange) {
      if range.length > 0 { result.append((source.substring(with: range), range)) }
    }
    for match in Self.token.matches(
      in: template, range: NSRange(location: 0, length: source.length))
    {
      append(NSRange(location: cursor, length: match.range.location - cursor))
      append(match.range)
      cursor = NSMaxRange(match.range)
    }
    append(NSRange(location: cursor, length: source.length - cursor))
    return result
  }

  private static func filter(_ text: String) -> String {
    text.components(separatedBy: invalid).joined(separator: "_")
  }

  static func limited(_ text: String, bytes: Int) -> String {
    var result = ""
    for c in text {
      guard result.utf8.count + c.utf8.count <= bytes else { break }
      result.append(c)
    }
    return result
  }

  private static func value(_ text: String?, placeholder: String, bytes: Int) -> String {
    let clean = filter(text ?? "").trimmingCharacters(in: separators)
    let result = limited(clean, bytes: bytes).trimmingCharacters(in: separators)
    return result.isEmpty ? placeholder : result
  }

  // Substituted text is never parsed again, even if a window title contains braces.
  func filename(_ date: Date, app: String?, title: String?, number: Int) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    let day = String(format: "%04d%02d%02d", c.year!, c.month!, c.day!)
    let time = String(format: "%02d%02d%02d", c.hour!, c.minute!, c.second!)
    let start = Self.value(prefix, placeholder: "", bytes: 128)
    var stem = ""
    var cursor = template.startIndex
    var skipSeparator = false
    func literal(_ slice: Substring) {
      var text = Self.filter(String(slice))
      if skipSeparator {
        text = String(text.drop(while: { $0.isWhitespace || "._-".contains($0) }))
        skipSeparator = false
      }
      stem += text
    }
    for match in Self.token.matches(
      in: template, range: NSRange(template.startIndex..., in: template))
    {
      guard let range = Range(match.range, in: template) else { continue }
      literal(template[cursor..<range.lowerBound])
      let token = template[range]
      switch token {
      case "{Screenshot}":
        if start.isEmpty {
          skipSeparator =
            stem.isEmpty || stem.last.map { $0.isWhitespace || "._-".contains($0) } == true
        } else {
          stem += start
        }
      case "{date}": stem += day
      case "{time}": stem += time
      case "{app}": stem += Self.value(app, placeholder: "app", bytes: 64)
      case "{title}": stem += Self.value(title, placeholder: "title", bytes: 140)
      case "{number}": stem += String(format: "%03ld", number)
      default: stem += Self.filter(String(token))
      }
      cursor = range.upperBound
    }
    literal(template[cursor...])
    stem = Self.limited(stem.trimmingCharacters(in: Self.separators), bytes: 232)
      .trimmingCharacters(in: Self.separators)
    if stem.isEmpty {
      stem = [start, day, time].filter { !$0.isEmpty }.joined(separator: "_")
    }
    return stem + ".png"
  }

  // Called on the main thread once per new image. Exporting or re-opening it reuses the name.
  func next(_ date: Date, app: String? = nil, title: String? = nil, store: UserDefaults = defaults)
    -> String
  {
    var number = 1
    if template.contains("{number}") {
      number = store.integer(forKey: Self.numberKey) + 1
      store.set(number, forKey: Self.numberKey)
    }
    return filename(date, app: app, title: title, number: number)
  }
}
