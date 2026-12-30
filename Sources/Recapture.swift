import SwiftUI

struct RecaptureBar: View {
  let editor: Editor
  let full: Bool
  let compact: Bool
  @ObservedObject var preferences = Preferences.shared

  private func button(_ scroll: Bool) -> some View {
    let key = scroll ? "S" : "F"
    let label = scroll ? "滚动长截图" : "重新截全屏"
    return Button {
      editor.recapture(scroll: scroll)
    } label: {
      HStack(spacing: 5) {
        Text(label)
        if !preferences.keys.values.contains(key) {
          Text(key).foregroundStyle(.secondary).fontWeight(.semibold)
        }
      }
      .contentShape(Rectangle())
    }
    .help(scroll ? "沿用当前选区，手动或自动滚动" : "重新截取原选区所在的整个屏幕")
  }

  @ViewBuilder var actions: some View {
    if !full { button(false) }
    button(true)
  }

  var body: some View {
    Group {
      if compact {
        Menu {
          actions
        } label: {
          Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton).fixedSize().help("切换截图方式")
      } else {
        HStack(spacing: 10) {
          if !full {
            button(false)
            Divider().frame(height: 12)
          }
          button(true)
        }.buttonStyle(.plain)
      }
    }
    .font(.system(size: 12)).foregroundStyle(.white)
    .padding(.horizontal, 10).frame(height: 23)
    .background(Color.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 6))
    .preferredColorScheme(.dark)
  }
}

extension Editor {
  func layoutRecapture(image: CGRect, badge: CGRect, visible: CGRect) {
    guard let area = captureArea, recaptureID == nil else {
      switches.orderOut(nil)
      return
    }
    let full = area.rect == CGRect(origin: .zero, size: area.size) && cropRect == renderer.bounds
    let compact = dirty || image.width < badge.width + (full ? 125 : 230)
    if let view = switches.contentView as? NSHostingView<RecaptureBar> {
      if view.rootView.compact != compact || view.rootView.full != full {
        view.rootView = RecaptureBar(editor: self, full: full, compact: compact)
      }
    } else {
      switches.contentView = NSHostingView(
        rootView: RecaptureBar(editor: self, full: full, compact: compact))
    }
    let size = switches.contentView!.fittingSize
    let x = min(visible.maxX - size.width, max(badge.maxX + 6, image.maxX - size.width))
    switches.setFrame(
      CGRect(x: x, y: badge.midY - size.height / 2, width: size.width, height: size.height),
      display: true)
    if switches.parent == nil { window.addChildWindow(switches, ordered: .above) }
    if window.isVisible && !switches.isVisible { switches.orderFront(nil) }
  }

  func recapture(scroll: Bool) {
    guard let area = captureArea, recaptureID == nil, !outline.cropping,
      before == nil, typing == nil, desktopPicker == nil
    else { return }
    let crop = cropRect.intersection(renderer.bounds)
    guard !scroll || !crop.isEmpty else {
      notice("请先选择原图区域", .warning, on: self)
      return
    }
    let target = scroll ? area.cropped(crop, pixels: renderer.bounds.size) : area
    if !scroll && area.rect.size == area.size && cropRect == renderer.bounds { return }
    if dirty && pointoAlert("重新截图？", "成功后将替换当前图片和标注。取消或失败会保留原图。", ["重新截图", "取消"]) != 0 { return }
    let id = UUID()
    suspendCapture(id)
    if WindowBridge.child {
      if !WindowBridge.shared.post(.recapture(id, target, scroll)) { resumeCapture(id) }
    } else {
      controller.recapture(id, area: target, scroll: scroll)
    }
  }

  func suspendCapture(_ id: UUID) {
    recaptureID = id
    releaseRenderCaches()
    loupe?.orderOut(nil)
    for panel in [switches, dimensions, paletteWindow, glow] { panel.orderOut(nil) }
    window.orderOut(nil)
    CATransaction.flush()
  }

  func resumeCapture(_ id: UUID) {
    guard recaptureID == id else { return }
    recaptureID = nil
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(canvas)
    glow.order(.below, relativeTo: window.windowNumber)
    dimensions.orderFront(nil)
    paletteWindow.orderFront(nil)
    layout()
  }
}

extension AppController {
  func resumeCapture(_ id: UUID) {
    if editor?.recaptureID == id {
      editor?.resumeCapture(id)
    } else {
      WindowBridge.shared.post(.resumeCapture(id))
    }
  }

  func recapture(_ id: UUID, area: RepeatArea, scroll: Bool) {
    guard video == nil, !capturing, scrolling == nil, selector == nil, delayTimer == nil else {
      resumeCapture(id)
      return
    }
    for screen in NSScreen.screens {
      guard
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
          as? NSNumber,
        area.matches(
          RepeatArea.identity(number.uint32Value), size: screen.frame.size,
          scale: screen.backingScaleFactor)
      else { continue }
      guard ScreenAccess.shared.canCapture() else {
        resumeCapture(id)
        return
      }
      if scroll {
        let session = ScrollSession()
        session.replacing = id
        scrolling = session
        restore()
        session.start(area.rect, screen: screen, id: number.uint32Value)
      } else {
        take(
          .region(CGRect(origin: .zero, size: screen.frame.size)), on: screen,
          id: number.uint32Value, replacing: id)
      }
      return
    }
    resumeCapture(id)
    notice("显示器或缩放已改变，请重新框选", .warning, on: editor)
  }
}
