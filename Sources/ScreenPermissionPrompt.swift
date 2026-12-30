import AppKit
import SwiftUI

private struct ScreenPermissionIllustration: View {
  let icon: NSImage
  var body: some View {
    HStack(spacing: 8) {
      Image(nsImage: icon).resizable().frame(width: 34, height: 34)
      Text("Pointo.app").font(.system(size: 15, weight: .medium))
      Spacer()
      ZStack {
        RoundedRectangle(cornerRadius: 18, style: .circular).strokeBorder(Color.blue, lineWidth: 2)
          .frame(width: 66, height: 38)
        Toggle("", isOn: .constant(false))
          .labelsHidden().toggleStyle(.switch).controlSize(.regular)
        Image(nsImage: NSCursor.arrow.image).resizable().scaledToFit()
          .frame(width: 38, height: 38).offset(x: 20, y: 19)
      }.frame(width: 66, height: 38)
    }
    .padding(.leading, 14).padding(.trailing, 16)
    .frame(width: 250, height: 76)
    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 13))
    .overlay(
      RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
    )
    .frame(width: 280, height: 86)
    .allowsHitTesting(false)
    .focusable(false)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("示意图，打开 Pointo.app 右侧的录屏权限开关")
  }
}

enum ScreenPermissionPrompt {
  case first, update, repair, failure
  static let openTitle = "打开系统权限页"

  func present() -> Bool {
    NSApp.activate(ignoringOtherApps: true)
    return dialog.runModal() == .alertFirstButtonReturn
  }

  var dialog: NSAlert {
    let a = NSAlert()
    a.icon = NSApp.applicationIconImage
    switch self {
    case .first, .update:
      a.messageText = self == .first ? "授权屏幕录制权限" : "更新后请重新确认录屏权限"
      let path = "系统设置 → 隐私与安全 → 录屏与系统录音\n请打开 Pointo 右侧的开关。"
      a.informativeText =
        path + "\n\n" + (self == .first ? "若 macOS 提示请求录屏权限，请按提示允许。" : "如果开关已打开，请退出并重新打开 Pointo。")
      let view = NSHostingView(rootView: ScreenPermissionIllustration(icon: a.icon))
      view.frame = NSRect(x: 0, y: 0, width: 280, height: 86)
      a.accessoryView = view
      a.addButton(withTitle: Self.openTitle).keyEquivalent = "\r"
    case .repair:
      a.messageText = "重置 Pointo 的录屏权限？"
      a.informativeText = "这会清除 Pointo 现有的录屏授权记录。重置后，需要在 macOS 中重新授权。其他应用不受影响。"
      a.addButton(withTitle: "重置权限").hasDestructiveAction = true
    case .failure:
      a.messageText = "未能重置录屏权限"
      a.informativeText = "请在系统权限页移除旧的 Pointo，再点按「＋」，添加「应用程序」中的 Pointo。"
      a.addButton(withTitle: Self.openTitle).keyEquivalent = "\r"
    }
    a.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
    if self == .repair {
      a.buttons[0].keyEquivalent = ""
      a.window.defaultButtonCell = nil
    }
    return a
  }
}
