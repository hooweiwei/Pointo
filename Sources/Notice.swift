import SwiftUI

enum NoticeKind {
  case success, info, warning
  var duration: TimeInterval {
    switch self {
    case .success: return 1.2
    case .info: return 1.6
    case .warning: return 2
    }
  }
  var symbol: String {
    switch self {
    case .success: return "checkmark.circle.fill"
    case .info: return "info.circle.fill"
    case .warning: return "exclamationmark.triangle.fill"
    }
  }
  var tint: Color {
    switch self {
    case .success: return .green
    case .info: return .secondary
    case .warning: return .orange
    }
  }
}

struct NoticeContent: View {
  let text: String
  let kind: NoticeKind
  var reveal: URL? = nil
  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: kind.symbol).foregroundStyle(kind.tint)
      Text(text).lineLimit(3).fixedSize(horizontal: false, vertical: true).frame(
        width: min(
          340,
          ceil(
            (text as NSString).size(withAttributes: [
              .font: NSFont.systemFont(ofSize: 14, weight: .medium)
            ]).width) + 3))
      if let reveal {
        Button("在访达中查看") {
          NSWorkspace.shared.activateFileViewerSelecting([reveal])
          Notice.shared.panel.orderOut(nil)
        }.buttonStyle(.link)
      }
    }
    .font(.system(size: 14, weight: .medium))
    .padding(.horizontal, 17).padding(.vertical, 12)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
  }
}

final class Notice {
  static let shared = Notice()
  private weak var owner: Editor?
  private var dismissal: DispatchWorkItem?
  private(set) lazy var panel: NSPanel = {
    let panel = NSPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.isReleasedWhenClosed = false
    panel.ignoresMouseEvents = true
    panel.hidesOnDeactivate = false
    panel.level = .popUpMenu
    panel.collectionBehavior = [.fullScreenAuxiliary, .transient]
    return panel
  }()

  static func frame(size: CGSize, anchor: CGRect?, screen: CGRect) -> CGRect {
    let bounds = screen.insetBy(dx: 8, dy: 8)
    let x = (anchor?.midX ?? screen.midX) - size.width / 2
    var y = screen.maxY - 70
    if let anchor {
      y = anchor.midY - size.height / 2
      if anchor.height < size.height + 16 || anchor.width < size.width + 16 {
        let above = anchor.maxY + 42
        y = above + size.height <= bounds.maxY ? above : anchor.minY - size.height - 10
      }
    }
    return CGRect(
      x: min(max(x, bounds.minX), bounds.maxX - size.width).rounded(),
      y: min(max(y, bounds.minY), bounds.maxY - size.height).rounded(),
      width: size.width, height: size.height)
  }

  func follow(_ editor: Editor) {
    guard owner === editor, panel.isVisible, editor.window.isVisible else { return }
    position(editor.window.convertToScreen(editor.canvas.frame), size: panel.frame.size)
  }

  private func position(_ anchor: CGRect?, size: CGSize) {
    let screen =
      anchor.flatMap { frame in
        NSScreen.screens.first { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }
      } ?? activeScreen()
    panel.setFrame(
      Self.frame(size: size, anchor: anchor, screen: screen.visibleFrame), display: true)
  }

  func present(_ text: String, kind: NoticeKind, editor: Editor?, anchor: CGRect?, reveal: URL? = nil) {
    dismissal?.cancel()
    owner = editor?.window.isVisible == true ? editor : nil
    panel.ignoresMouseEvents = reveal == nil
    let host = NSHostingView(rootView: NoticeContent(text: text, kind: kind, reveal: reveal))
    let size = host.fittingSize
    panel.contentView = host
    position(owner.map { $0.window.convertToScreen($0.canvas.frame) } ?? anchor, size: size)
    panel.orderFrontRegardless()
    let work = DispatchWorkItem { [weak self] in
      self?.panel.orderOut(nil)
      self?.panel.contentView = nil
      self?.owner = nil
    }
    dismissal = work
    DispatchQueue.main.asyncAfter(deadline: .now() + (reveal == nil ? kind.duration : 4), execute: work)
  }
}

func notice(
  _ text: String, _ kind: NoticeKind = .info, on editor: Editor? = nil, anchor: CGRect? = nil
) {
  Notice.shared.present(text, kind: kind, editor: editor, anchor: anchor)
}
