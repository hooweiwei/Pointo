import SwiftUI
import Translation
import Vision

enum RecognitionMode: String, CaseIterable {
  case automatic = "自动识别"
  case chinese = "简体中文优先"
  case english = "英语优先"

  static var current: Self {
    Self(rawValue: defaults.string(forKey: "recognitionMode") ?? "") ?? .automatic
  }
}

func recognitionRequest(_ mode: RecognitionMode) -> VNRecognizeTextRequest {
  let request = VNRecognizeTextRequest()
  request.recognitionLevel = .accurate
  request.automaticallyDetectsLanguage = mode == .automatic
  request.recognitionLanguages = mode == .english ? ["en-US", "zh-Hans"] : ["zh-Hans", "en-US"]
  return request
}
func recognize(_ image: CGImage, mode: RecognitionMode = .current) throws -> String {
  let request = recognitionRequest(mode)
  try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
  return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(
    separator: "\n")
}
@available(macOS 14.4, *)
struct SystemTranslation: View {
  var text: String
  @State var opened = false
  var body: some View {
    Button("显示系统翻译") { opened = true }.translationPresentation(isPresented: $opened, text: text)
      .onAppear { opened = true }
  }
}
final class TextService: NSObject, NSWindowDelegate {
  weak var editor: Editor?
  var panel: NSPanel?
  var content: NSTextView?
  var token = UUID()
  var original = ""
  func invalidate() {
    token = UUID()
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
    content = nil
    original = ""
  }
  func windowWillClose(_ notification: Notification) { invalidate() }
  func begin(_ owner: Editor, translate: Bool) {
    if !original.isEmpty {
      panel?.makeKeyAndOrderFront(nil)
      if translate { showTranslation() }
      return
    }
    guard let cg = owner.output() else { return }
    invalidate()
    editor = owner
    let id = token
    let mode = RecognitionMode.current
    present("正在本机识别文字…", ready: false)
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let result = Result { try recognize(cg, mode: mode) }
      DispatchQueue.main.async {
        guard let self, self.token == id else { return }
        switch result {
        case .failure(let e): self.present(e.localizedDescription, ready: false)
        case .success(let text):
          self.original = text
          self.present(text.isEmpty ? "没有识别到文字" : text, ready: !text.isEmpty)
          if translate && !text.isEmpty { self.showTranslation() }
        }
      }
    }
  }
  func present(_ s: String, ready: Bool) {
    let w =
      panel
      ?? NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
        styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    if panel == nil { w.center() }
    panel = w
    w.isReleasedWhenClosed = false
    w.title = "Pointo · 识别文字"
    w.level = .floating
    w.hidesOnDeactivate = false
    w.delegate = self
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.spacing = 10
    stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
    let scroll = NSTextView.scrollableTextView()
    let text = scroll.documentView as! NSTextView
    text.isEditable = false
    text.isSelectable = true
    text.font = .systemFont(ofSize: 15)
    text.string = s
    text.textContainerInset = NSSize(width: 8, height: 8)
    content = text
    let buttons = NSStackView()
    for (label, sel) in [
      ("重试", #selector(retry)), ("拷贝文本", #selector(copyResult)), ("翻译", #selector(showTranslation)),
    ] {
      let b = NSButton(title: label, target: self, action: sel)
      b.isEnabled = ready || label == "重试"
      buttons.addArrangedSubview(b)
    }
    w.contentView = stack
    stack.addArrangedSubview(scroll)
    stack.addArrangedSubview(buttons)
    scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true
    w.minSize = NSSize(width: 330, height: 200)
    w.makeKeyAndOrderFront(nil)
  }
  func selected() -> String {
    if let r = content?.selectedRange(), r.length > 0, r.location != NSNotFound {
      return (original as NSString).substring(with: r)
    }
    return original
  }
  @objc func retry() {
    guard let editor else { return }
    invalidate()
    begin(editor, translate: false)
  }
  @objc func copyResult() { copyString(selected()) }
  @objc func showTranslation() {
    guard let w = panel, let stack = w.contentView as? NSStackView, !original.isEmpty else {
      return
    }
    if !defaults.bool(forKey: "translationApproved") {
      guard
        pointoAlert(
          "交给 macOS 翻译？", "只传递所选文字或识别全文。系统可能使用 Apple 服务器。离线翻译请在系统设置 → 通用 → 语言与地区下载语言并启用设备端模式。",
          ["继续", "取消"]) == 0
      else { return }
      defaults.set(true, forKey: "translationApproved")
    }
    if #available(macOS 14.4, *) {
      if stack.arrangedSubviews.count > 2 { stack.arrangedSubviews.last?.removeFromSuperview() }
      stack.addArrangedSubview(NSHostingView(rootView: SystemTranslation(text: selected())))
    } else {
      pointoAlert("请在识别文字上选中一段内容，右键选择「翻译」", "系统翻译浮层需要 macOS 14.4 或更高版本。")
    }
  }
}
