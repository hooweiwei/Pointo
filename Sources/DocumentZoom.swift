import SwiftUI

private struct DocumentZoomBar: View {
  @ObservedObject var editor: Editor

  private func button(_ title: String, _ hint: String, width: CGFloat, action: @escaping () -> Void) -> some View {
    Button {
      editor.finishText(true)
      action()
    } label: {
      Text(title).frame(width: width, height: 24).contentShape(Rectangle())
    }.help(hint).accessibilityLabel(hint)
  }

  var body: some View {
    HStack(spacing: 0) {
      button("−", "缩小 ⌘−", width: 26) { editor.setZoom(editor.zoom / 1.25) }
      button("\(editor.zoomPercent)%", "原图尺寸 ⌘1", width: 48) { editor.setZoom(1 / editor.fitScale) }
      button("＋", "放大 ⌘+", width: 26) { editor.setZoom(editor.zoom * 1.25) }
      Divider().frame(height: 13)
      Button {
        editor.showOverview()
      } label: {
        Label("全图", systemImage: "arrow.down.right.and.arrow.up.left")
          .padding(.horizontal, 9).frame(height: 24).contentShape(Rectangle())
      }.help("查看全图 ⌘0")
    }
    .buttonStyle(.plain).font(.system(size: 12, weight: .medium)).monospacedDigit()
    .foregroundStyle(.white).padding(.horizontal, 3)
    .background(Color.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 6))
    .preferredColorScheme(.dark)
  }
}

extension Editor {
  // Imported documents have no recapture actions, so share their accessory panel.
  func layoutDocumentZoom(image: CGRect, badge: CGRect, visible: CGRect) {
    guard zoom > 1, !isZooming else {
      if switches.parent != nil { window.removeChildWindow(switches) }
      if switches.isVisible { switches.orderOut(nil) }
      return
    }
    if !(switches.contentView is NSHostingView<DocumentZoomBar>) {
      let host = NSHostingView(rootView: DocumentZoomBar(editor: self))
      host.sizingOptions = [.intrinsicContentSize]
      switches.contentView = host
    }
    placeAccessory(image: image, badge: badge, visible: visible)
  }
}
