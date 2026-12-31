import AVFoundation
import CoreServices
import ServiceManagement
import SwiftUI

final class SettingsWindow: NSWindow {
  static let headerHeight: CGFloat = 64

  override func sendEvent(_ event: NSEvent) {
    if !styleMask.contains(.fullScreen), attachedSheet == nil {
      // Menu bar apps can receive the key event without AppKit dispatching
      // the system Window menu equivalent. Only handle it in this window.
      if event.type == .keyDown, isKeyWindow, Preferences.shared.recording == nil,
        event.modifierFlags.intersection([.function, .control, .option, .command, .shift]) == [
          .function, .control,
        ],
        let screen, let rect = Self.halfFrame(event.keyCode, in: screen.visibleFrame)
      {
        if !event.isARepeat { setFrame(rect, display: true, animate: true) }
        return
      }
      if event.type == .leftMouseDown, event.clickCount == 2,
        event.locationInWindow.y >= frame.height - Self.headerHeight,
        event.locationInWindow.x > 86
      {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": performMiniaturize(nil)
        case "None": break
        default: performZoom(nil)
        }
        return
      }
    }
    // Let the insertion menu consume the selection before dismissing the field editor.
    if event.type == .leftMouseDown, let editor = firstResponder as? NSTextView,
      let field = editor.delegate as? NSTextField, field.delegate is TemplateField.Coordinator,
      !field.bounds.contains(field.convert(event.locationInWindow, from: nil))
    {
      let before = field.stringValue
      super.sendEvent(event)
      if firstResponder === editor, field.currentEditor() === editor, field.stringValue == before {
        makeFirstResponder(nil)
      }
      return
    }
    super.sendEvent(event)
  }

  static func halfFrame(_ key: UInt16, in area: CGRect) -> CGRect? {
    switch key {
    case 123: return area.divided(atDistance: floor(area.width / 2), from: .minXEdge).slice
    case 124: return area.divided(atDistance: floor(area.width / 2), from: .minXEdge).remainder
    case 125: return area.divided(atDistance: floor(area.height / 2), from: .minYEdge).slice
    case 126: return area.divided(atDistance: floor(area.height / 2), from: .minYEdge).remainder
    default: return nil
    }
  }
}

enum Page: String, CaseIterable {
  case general = "通用"
  case screenshot = "截图"
  case recording = "录屏"
  case keys = "快捷键"
  case about = "关于 Pointo"
  var subtitle: String {
    switch self {
    case .general: return "启动与菜单栏、权限、标注和外观"
    case .keys: return "全局操作、标注工具与操作速查"
    case .screenshot: return "图片保存、识别与翻译和快捷指令"
    case .recording: return "画面、声音、摄像头和快捷指令"
    case .about: return "版本、软件更新与应用信息"
    }
  }
  var symbol: String {
    switch self {
    case .general: return "gearshape"
    case .keys: return "keyboard"
    case .screenshot: return "viewfinder"
    case .recording: return "record.circle"
    case .about: return "info.circle"
    }
  }

  var tile: Color {
    switch self {
    case .general, .about: return .gray
    case .keys: return .blue
    case .screenshot: return .orange
    case .recording: return .red
    }
  }
}

private struct CategoryList: NSViewRepresentable {
  @Binding var page: Page

  // Keep fractional origins when fitting SF Symbols. NSImageView's default
  // alignment can round the artwork toward the leading edge of an odd-sized box.
  private final class Glyph: NSImageView {
    override func draw(_ dirtyRect: NSRect) {
      guard let image else { return }
      let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
      let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
      let rect = NSRect(
        x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
        width: size.width, height: size.height)
      image.draw(
        in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil
      )
    }
  }
  private final class Row: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
      (isEmphasized
        ? NSColor.controlAccentColor : NSColor.unemphasizedSelectedContentBackgroundColor).setFill()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 10, dy: 1), xRadius: 8, yRadius: 8).fill()
    }
  }
  final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    var page: Binding<Page>
    // Use stable object identities so AppKit can preserve the keyboard selection.
    let rows = Page.allCases.map { $0.rawValue as NSString }
    init(_ page: Binding<Page>) { self.page = page }
    func outlineView(_ view: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
      item == nil ? rows.count : 0
    }
    func outlineView(_ view: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
      rows[index]
    }
    func outlineView(_ view: NSOutlineView, isItemExpandable item: Any) -> Bool { false }
    func outlineView(_ view: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? { Row() }
    func outlineViewSelectionDidChange(_ notification: Notification) {
      guard let outline = notification.object as? NSOutlineView,
        Page.allCases.indices.contains(outline.selectedRow)
      else {
        return
      }
      let next = Page.allCases[outline.selectedRow]
      if page.wrappedValue != next { page.wrappedValue = next }
    }
    func outlineView(_ view: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
      guard let name = item as? String, let category = Page(rawValue: name) else { return nil }
      let cell = NSTableCellView()
      let title = NSTextField(labelWithString: name)
      title.translatesAutoresizingMaskIntoConstraints = false
      cell.addSubview(title)
      cell.textField = title
      title.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true
      // SF Symbols have varying alignment insets. Constrain the colored tile
      // independently so its visible frame stays square for every category.
      let tile = NSView()
      tile.translatesAutoresizingMaskIntoConstraints = false
      tile.wantsLayer = true
      tile.layer?.cornerRadius = 4
      tile.layer?.backgroundColor = NSColor(category.tile).cgColor
      tile.setAccessibilityElement(false)
      let glyph = Glyph(frame: NSRect(x: 2, y: 2, width: 11, height: 11))
      glyph.image = NSImage(systemSymbolName: category.symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(
          NSImage.SymbolConfiguration(pointSize: 40, weight: .medium)
            .applying(.init(paletteColors: [.white])))
      glyph.setAccessibilityElement(false)
      tile.addSubview(glyph)
      cell.addSubview(tile)
      cell.imageView = glyph
      NSLayoutConstraint.activate([
        tile.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
        tile.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        tile.widthAnchor.constraint(equalToConstant: 15),
        tile.heightAnchor.constraint(equalToConstant: 15),
        title.leadingAnchor.constraint(equalTo: tile.trailingAnchor, constant: 8),
      ])
      return cell
    }
  }
  private final class Outline: NSOutlineView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window else { return }
      window.initialFirstResponder = self
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.window?.makeFirstResponder(self)
      }
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator($page) }
  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    let list = Outline()
    list.style = .inset
    list.backgroundColor = .clear
    list.headerView = nil
    list.indentationPerLevel = 0
    list.intercellSpacing = .zero
    list.rowHeight = 30
    list.allowsEmptySelection = false
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("category"))
    list.addTableColumn(column)
    list.outlineTableColumn = column

    list.dataSource = context.coordinator
    list.setAccessibilityLabel("偏好设置分类")
    scroll.documentView = list
    list.reloadData()
    list.delegate = context.coordinator

    return scroll
  }
  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.page = $page
    guard let list = scroll.documentView as? NSOutlineView,
      let i = Page.allCases.firstIndex(of: page),
      list.selectedRow != i
    else { return }
    list.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
    list.scrollRowToVisible(i)
  }
}

private struct SettingsSeparator: View {
  @Environment(\.pixelLength) private var pixel
  let axis: Axis

  var body: some View {
    Color(nsColor: .separatorColor).opacity(0.65)
      .frame(width: axis == .vertical ? pixel : nil, height: axis == .horizontal ? pixel : nil)
      .allowsHitTesting(false).accessibilityHidden(true)
  }
}

private struct SettingsSidebar: View {
  @Binding var page: Page
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Label {
        Text("Pointo").font(.headline)
      } icon: {
        Image(nsImage: NSApp.applicationIconImage).resizable().scaledToFit().frame(
          width: 40, height: 40)
      }.padding(.horizontal, 14).padding(.top, 48).padding(.bottom, 10)
      CategoryList(page: $page)
      Text("Pointo \(appVersion)").font(.caption).foregroundStyle(.secondary)
        .padding(.leading, 20).padding(.bottom, 18)
    }.frame(width: 228).background(.regularMaterial)
      .overlay(alignment: .trailing) { SettingsSeparator(axis: .vertical) }
  }
}
extension View {
  @ViewBuilder fileprivate func observeHeaderOverlap(_ overlap: Binding<Bool>) -> some View {
    if #available(macOS 15, *) {
      onScrollGeometryChange(for: Bool.self) { geometry in
        geometry.contentOffset.y + geometry.contentInsets.top > 1
      } action: { _, value in
        overlap.wrappedValue = value
      }
    } else {
      self
    }
  }
  fileprivate func keyRow(first: Bool, last: Bool) -> some View {
    self.frame(maxWidth: .infinity, minHeight: 40).padding(.horizontal, 10)
      .overlay(alignment: .bottom) { if !last { Divider().padding(.horizontal, 10) } }
      .background(
        Color.primary.opacity(0.035),
        in: UnevenRoundedRectangle(
          topLeadingRadius: first ? 10 : 0, bottomLeadingRadius: last ? 10 : 0,
          bottomTrailingRadius: last ? 10 : 0, topTrailingRadius: first ? 10 : 0))
  }
  fileprivate func settingsTitle() -> some View {
    font(.headline).accessibilityAddTraits(.isHeader)
  }
  fileprivate func settingsNote() -> some View { font(.subheadline).foregroundStyle(.secondary) }
}

private enum FolderChoice: String, CaseIterable {
  case last = "上次保存的文件夹"
  case choose = "选择固定文件夹…"
}
private let optionWidth: CGFloat = 178
struct SettingsPopup<Option: RawRepresentable & CaseIterable>: NSViewRepresentable
where Option.RawValue == String {
  @Binding var selection: Option
  let label: String
  var fixedWidth: CGFloat? = nil
  final class Coordinator: NSObject {
    var selection: Binding<Option>
    init(_ selection: Binding<Option>) { self.selection = selection }
    @objc func changed(_ sender: NSPopUpButton) {
      guard let title = sender.titleOfSelectedItem, let tool = Option(rawValue: title) else {
        return
      }
      selection.wrappedValue = tool
      sender.selectItem(withTitle: selection.wrappedValue.rawValue)
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator($selection) }
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context)
    -> CGSize?
  {
    CGSize(
      width: fixedWidth ?? max(optionWidth, nsView.intrinsicContentSize.width),
      height: nsView.intrinsicContentSize.height)
  }
  func makeNSView(context: Context) -> NSPopUpButton {
    let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    popup.alignment = .right
    popup.addItems(withTitles: Option.allCases.map(\.rawValue))
    popup.setAccessibilityLabel(label)
    popup.target = context.coordinator
    popup.action = #selector(Coordinator.changed(_:))
    return popup
  }
  func updateNSView(_ popup: NSPopUpButton, context: Context) {
    context.coordinator.selection = $selection
    popup.selectItem(withTitle: selection.rawValue)
  }
}
private struct AddFlowPopup: NSViewRepresentable {
  let choices: [Flow]
  let loading: Bool
  final class Coordinator: NSObject {
    @objc func picked(_ sender: NSPopUpButton) {
      if let flow = sender.selectedItem?.representedObject as? Flow { Flows.shared.add(flow) }
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeNSView(context: Context) -> NSPopUpButton {
    let popup = NSPopUpButton(frame: .zero, pullsDown: true)
    popup.autoenablesItems = false
    popup.setAccessibilityLabel("添加快捷指令")
    popup.target = context.coordinator
    popup.action = #selector(Coordinator.picked(_:))
    return popup
  }
  func updateNSView(_ popup: NSPopUpButton, context: Context) {
    popup.removeAllItems()
    popup.addItem(withTitle: "＋ 添加快捷指令")
    for item in choices {
      let row = NSMenuItem(title: item.name, action: nil, keyEquivalent: "")
      row.representedObject = item
      popup.menu?.addItem(row)
    }
    if choices.isEmpty {
      popup.addItem(withTitle: loading ? "正在读取…" : "没有可添加的快捷指令")
      popup.lastItem?.isEnabled = false
    }
  }
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context)
    -> CGSize?
  {
    // Ignore the width of shortcuts in the menu when sizing the pull-down label.
    let labelWidth = nsView.attributedTitle.size().width
    return CGSize(width: ceil(labelWidth) + 38, height: nsView.intrinsicContentSize.height)
  }
}

// Keep the native field editor's selection when a variable is inserted from the menu.
private struct TemplateField: NSViewRepresentable {
  @Binding var value: String
  let field: NSTextField

  final class Coordinator: NSObject, NSTextFieldDelegate {
    var value: Binding<String>
    init(_ value: Binding<String>) { self.value = value }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool
    {
      guard command == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else {
        return false
      }
      value.wrappedValue = control.stringValue
      return control.window?.makeFirstResponder(nil) == true
    }

    func controlTextDidChange(_ notification: Notification) {
      if let field = notification.object as? NSTextField {
        value.wrappedValue = field.stringValue
      }
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator($value) }
  func makeNSView(context: Context) -> NSTextField {
    field.delegate = context.coordinator
    field.setAccessibilityLabel("文件名模板")
    field.placeholderString = Naming.defaultTemplate
    field.usesSingleLineMode = true
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return field
  }
  func updateNSView(_ field: NSTextField, context: Context) {
    context.coordinator.value = $value
    if field.stringValue != value { field.stringValue = value }
  }
}

private struct NamingSettings: View {
  @Binding var naming: Naming
  @State private var field = NSTextField()
  @AppStorage(Naming.numberKey, store: defaults) private var sequence = 0

  private static let variables = [
    ("{Screenshot}", "文件名前缀"), ("{date}", "日期 · 年月日"), ("{time}", "时间 · 时分秒"),
    ("{app}", "应用名"), ("{title}", "窗口标题"), ("{number}", "自增序号"),
  ]

  private func insert(_ token: String) {
    // Asking an already active field to become first responder selects all its text.
    let selection = field.currentEditor()?.selectedRange
    if selection == nil { field.window?.makeFirstResponder(field) }
    if let editor = field.currentEditor() as? NSTextView {
      let end = NSRange(location: editor.string.utf16.count, length: 0)
      editor.insertText(token, replacementRange: selection ?? end)
    } else {
      naming.template += token
    }
  }

  var body: some View {
    Section {
      TextField("文件名前缀", text: $naming.prefix, prompt: Text("留空可省略")).accessibilityLabel("文件名前缀")
      VStack(alignment: .leading, spacing: 7) {
        HStack {
          Text("文件名模板")
          Spacer()
          Menu("插入变量") {
            ForEach(Self.variables, id: \.0) { token, label in
              Button("\(label)  \(token)") { insert(token) }
            }
          }.fixedSize()
        }
        let parts = naming.templateParts
        if !parts.isEmpty {
          ScrollView(.horizontal) {
            HStack(spacing: 4) {
              ForEach(parts.indices, id: \.self) { index in
                let part = parts[index]
                let variable = Self.variables.first { $0.0 == part.text }
                Button {
                  field.window?.makeFirstResponder(field)
                  if let editor = field.currentEditor() as? NSTextView,
                    editor.string == naming.template
                  {
                    editor.setSelectedRange(part.range)
                    editor.scrollRangeToVisible(part.range)
                  }
                } label: {
                  Text(variable?.1 ?? part.text).lineLimit(1)
                    .padding(.horizontal, 6).padding(.vertical, 4)
                    .background(
                      variable == nil
                        ? Color.secondary.opacity(0.1) : Color.accentColor.opacity(0.15),
                      in: RoundedRectangle(cornerRadius: 5))
                }.buttonStyle(.plain).help("在模板中选中" + part.text)
              }
            }
          }
        }
        TemplateField(value: $naming.template, field: field)
        Text(parts.isEmpty ? "输入文字或插入变量，自动添加 .png。" : "点选上方标签可替换对应内容。可输入文字和分隔符，自动添加 .png。")
          .settingsNote()
      }
      LabeledContent("文件名预览") {
        Text(naming.filename(Date(), app: "Safari", title: "订单详情", number: sequence + 1))
          .font(.callout.monospaced()).textSelection(.enabled).fixedSize(
            horizontal: false, vertical: true)
      }
      if naming.template.contains("{title}") {
        Text("窗口标题可能包含隐私，分享前请检查文件名。").settingsNote()
      }
    } header: {
      HStack {
        SettingsGroupTitle("文件命名")
        Spacer()
        Button("恢复默认") { naming = Naming() }.buttonStyle(.bordered)
          .disabled(naming == Naming()).accessibilityLabel("恢复默认命名模板和前缀")
      }
    }
  }
}

final class SettingsNavigation: ObservableObject {
  enum KeyTab: String, CaseIterable {
    case global = "全局操作"
    case tools = "标注工具"
    case reference = "操作速查"
  }
  @Published var highlightedCommand: String?
  func locateShortcut(_ command: String) {
    keyTab = .global
    highlightedCommand = command
    page = .keys
  }
  @Published var keyTab = KeyTab.global
  @Published var destination: String?
  var groups: [String] {
    switch page {
    case .screenshot: return ["图片保存", "区域连续截图", "文件命名", "自动关闭标注窗口", "编辑恢复", "识别与翻译", "截图快捷指令"]
    case .recording: return ["录制画面", "声音", "摄像头", "视频与快照", "录屏快捷指令"]
    default: return []
    }
  }
  @Published var page: Page
  init(_ page: Page) { self.page = page }
}

// Grouped macOS Forms do not consistently expose Section IDs to ScrollViewReader.
// Locate the actual section heading after the native document has laid out.
private struct SectionAnchor: NSViewRepresentable {
  @EnvironmentObject var navigation: SettingsNavigation
  let title: String
  func makeNSView(context: Context) -> NSView { NSView() }
  func updateNSView(_ view: NSView, context: Context) {
    guard navigation.destination == title else { return }
    DispatchQueue.main.async { [weak view] in
      guard let view, let scroll = view.enclosingScrollView, let document = scroll.documentView,
        navigation.groups.contains(title), navigation.destination == title else { return }
      scroll.window?.contentView?.layoutSubtreeIfNeeded()
      let rect = view.convert(view.bounds, to: document)
      let clip = scroll.contentView
      let top = rect.minY - SettingsWindow.headerHeight - 14
      var bounds = clip.bounds
      bounds.origin.y = top
      clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
      scroll.reflectScrolledClipView(clip)
      navigation.destination = nil
    }
  }
}

struct SettingsGroupTitle: View {
  let title: String
  init(_ title: String) { self.title = title }
  var body: some View {
    Text(title).settingsTitle().background(SectionAnchor(title: title))
  }
}

struct SettingsView: View {
  @ObservedObject private var recent = RecentEdit.shared
  @ObservedObject var p = Preferences.shared
  @ObservedObject var flows = Flows.shared
  @ObservedObject var navigation: SettingsNavigation
  private var page: Page { navigation.page }
  private let headerHeight = SettingsWindow.headerHeight
  @State private var overlapsHeader = false
  @ObservedObject private var access = ScreenAccess.shared
  @State private var cameraAllowed = false
  @State private var microphoneAllowed = false
  @State private var accessibilityAllowed = false
  @State private var automationAllowed: Bool?
  @State private var requestingAutomation = false
  @State var login = SMAppService.mainApp.status
  @State var folder = defaults.url(forKey: "folder")
  @State var fixed = defaults.bool(forKey: "fixedFolder")
  @ObservedObject var updates = UpdateChecker.shared
  var body: some View {
    HStack(spacing: 0) {
      SettingsSidebar(page: $navigation.page)
      Group {
        if page == .keys {
          ScrollViewReader { proxy in
            ScrollView { LazyVStack(alignment: .leading, spacing: 0) { keys }.padding(20) }
              .task(id: navigation.highlightedCommand) {
                guard let name = navigation.highlightedCommand else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                proxy.scrollTo(name, anchor: .center)
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { navigation.highlightedCommand = nil }
              }
          }
        } else {
          Form {
            switch page {
            case .screenshot:
              screenshot
              language
              workflow
            case .recording: RecordingSettings()
            case .general: general
            case .about: about
            case .keys: EmptyView()
            }
          }.formStyle(.grouped)
        }
      }.id(page)
        .scrollContentBackground(.hidden)
        .contentMargins(.top, headerHeight, for: .scrollContent)
        .contentMargins(.top, headerHeight, for: .scrollIndicators)
        .observeHeaderOverlap($overlapsHeader)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .top) {
          VStack(alignment: .leading, spacing: 2) {
            HStack {
              Text(page.rawValue).font(.title3.bold()).accessibilityAddTraits(.isHeader)
              if !navigation.groups.isEmpty {
                Spacer()
                Menu("前往分组") {
                  ForEach(navigation.groups, id: \.self) { title in
                    Button(title) { navigation.destination = title }
                  }
                }.menuStyle(.borderlessButton).fixedSize()
              }
            }
            Text(page.subtitle).settingsNote()
          }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20)
            .frame(height: headerHeight)
            .background {
              if overlapsHeader {
                Color(nsColor: .windowBackgroundColor)
                  .overlay(alignment: .bottom) { SettingsSeparator(axis: .horizontal) }
              } else {
                Color(nsColor: .windowBackgroundColor)
              }
            }
            .contentShape(Rectangle())
        }.frame(maxWidth: .infinity)
    }.frame(minWidth: 600, minHeight: 346).ignoresSafeArea()
      .environmentObject(navigation)
      .toggleStyle(.switch)
      .onAppear { access.refresh() }
      .onChange(of: navigation.keyTab) {
        p.recording = nil
        p.warning = ""
      }
      .onChange(of: page) {
        if let target = navigation.destination, !navigation.groups.contains(target) { navigation.destination = nil }
        if page != .keys { navigation.highlightedCommand = nil }
        overlapsHeader = false
        p.recording = nil
        p.warning = ""
      }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in
        access.refresh()
        login = SMAppService.mainApp.status
      }
  }
  func setting<V: View>(
    _ title: String, _ note: String = "", statusColor: Color? = nil,
    @ViewBuilder control: () -> V
  ) -> some View {
    LabeledContent {
      control().labelsHidden().fixedSize()
    } label: {
      Text(title)
      if !note.isEmpty {
        HStack(spacing: 5) {
          if let statusColor {
            Circle().fill(statusColor).frame(width: 7, height: 7).accessibilityHidden(true)
          }
          Text(note).settingsNote().fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }
  func switchRow(_ title: String, _ note: String, _ binding: Binding<Bool>) -> some View {
    Toggle(isOn: binding) {
      Text(title)
      if !note.isEmpty { Text(note).settingsNote().fixedSize(horizontal: false, vertical: true) }
    }.accessibilityLabel(title).accessibilityHint(note)
  }
  func card<V: View>(_ title: String = "", detail: String = "", @ViewBuilder _ content: () -> V)
    -> some View
  {
    Section {
      content()
    } header: {
      if !title.isEmpty {
        HStack {
          SettingsGroupTitle(title)
          Spacer()
          if !detail.isEmpty { Text(detail).settingsNote() }
        }
      }
    }
  }
  func info(_ message: String) -> some View {
    Label(message, systemImage: "info.circle").settingsNote().fixedSize(
      horizontal: false, vertical: true
    )
    .listRowBackground(Color.clear)
  }
  private func updateLogin(_ enabled: Bool) {
    let service = SMAppService.mainApp
    defer { login = service.status }
    let app = Bundle.main.bundleURL.resolvingSymlinksInPath()
    if enabled && (app.path.hasPrefix("/Volumes/") || app.path.contains("/AppTranslocation/")) {
      pointoAlert("请先安装 Pointo", "退出当前副本，将 Pointo 拖到「应用程序」，再从那里打开并设置登录项。")
      return
    }
    do {
      if enabled {
        if service.status == .requiresApproval {
          SMAppService.openSystemSettingsLoginItems()
        } else if service.status != .enabled {
          try service.register()
        }
      } else if service.status == .enabled || service.status == .requiresApproval {
        try service.unregister()
      }
    } catch {
      if enabled && service.status == .enabled { return }
      let error = error as NSError
      let guidance =
        enabled
        ? "请在「系统设置 → 通用 → 登录项与扩展」检查旧的 Pointo 登录项，再点「＋」选择当前应用。"
        : "请在「系统设置 → 通用 → 登录项与扩展」中移除 Pointo。"
      let detail =
        "\(guidance)\n\n当前应用  \(app.path)\n\(error.localizedDescription)（\(error.domain) \(error.code)）"
      if pointoAlert(enabled ? "macOS 未能添加登录项" : "macOS 未能移除登录项", detail, ["打开登录项", "取消"]) == 0 {
        SMAppService.openSystemSettingsLoginItems()
      }
    }
  }
  private func refreshPermissions() {
    cameraAllowed = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    microphoneAllowed = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    accessibilityAllowed = AXIsProcessTrusted() && CGPreflightPostEventAccess()
    if !requestingAutomation { checkAutomation(request: false) }
  }

  private func mediaPermission(_ type: AVMediaType, enabled: Bool) {
    guard enabled, AVCaptureDevice.authorizationStatus(for: type) == .notDetermined else {
      openSettings(type == .video ? "Privacy_Camera" : "Privacy_Microphone")
      return
    }
    Task { @MainActor [weak window = controller.prefsWindow] in
      _ = await AVCaptureDevice.requestAccess(for: type)
      guard let window, window === controller.prefsWindow else { return }
      refreshPermissions()
      // The system prompt can hand focus back to the menu process.
      if !window.isMiniaturized {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
      }
    }
  }

  private func checkAutomation(request: Bool) {
    let id = "com.apple.shortcuts.events"
    requestingAutomation = true
    Task { @MainActor in
      defer { requestingAutomation = false }
      // Only launch Shortcuts Events in response to an explicit request.
      if request, NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty,
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
      }
      let status = await Task.detached {
        let target = NSAppleEventDescriptor(bundleIdentifier: id)
        return AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, request)
      }.value
      switch status {
      case noErr: automationAllowed = true
      case OSStatus(errAEEventNotPermitted), OSStatus(errAEEventWouldRequireUserConsent): automationAllowed = false
      default: automationAllowed = nil
      }
      if request && status != noErr { openSettings("Privacy_Automation") }
    }
  }

  private func permission(_ title: String, _ note: String, allowed: Bool,
                          change: @escaping (Bool) -> Void) -> some View {
    setting(title, note, statusColor: allowed ? .green : .orange) {
      Toggle(title, isOn: Binding(get: { allowed }, set: change))
    }
  }

  @ViewBuilder var general: some View {
    card("启动与菜单栏") {
      switchRow(
        "登录时启动 Pointo", login == .requiresApproval ? "等待你在系统设置中允许启动。" : "登录 macOS 后在后台启动 Pointo。",
        Binding(get: { login == .enabled }, set: updateLogin)
      )
      if login == .requiresApproval {
        Button("在系统设置中允许") { SMAppService.openSystemSettingsLoginItems() }.padding(.bottom, 10)
      }
      switchRow(
        "在菜单栏显示 Pointo", "录屏期间始终显示。隐藏后可从「应用程序」重新打开 Pointo 进入设置。",
        Binding(
          get: { !p.hidden },
          set: { visible in
            if !visible && !p.hasGlobalShortcut {
              let choice = pointoAlert(
                "隐藏菜单栏图标？", "当前没有可用的全局快捷键，隐藏后将无法从菜单栏启动截图。",
                ["设置快捷键…", "取消", "仍然隐藏"])
              if choice == 0 {
                navigation.keyTab = .global
                navigation.page = .keys
              }
              guard choice == 2 else { return }
            }
            p.hidden = !visible
          }))
    }
    card("截图与录屏权限", detail: "关闭权限需前往系统设置") {
      permission("屏幕录制权限", access.statusText, allowed: access.allowed) { enabled in
        if enabled { access.authorize() } else { access.openPermissions() }
      }.disabled(access.resetting)
      permission("摄像头", "录屏时显示画中画。", allowed: cameraAllowed) {
        mediaPermission(.video, enabled: $0)
      }
      permission("麦克风", "录制讲解声音。", allowed: microphoneAllowed) {
        mediaPermission(.audio, enabled: $0)
      }
      permission("辅助功能", "联动调整其他应用窗口、长截图自动滚动和录制快捷键。", allowed: accessibilityAllowed) { _ in
        if !CGPreflightPostEventAccess() { _ = CGRequestPostEventAccess() }
        openSettings("Privacy_Accessibility")
      }
      permission("自动化", automationAllowed == nil
        ? "读取快捷指令原始图标。打开开关可连接快捷指令并检查授权。"
        : "读取快捷指令原始图标。", allowed: automationAllowed == true) { enabled in
        if enabled { checkAutomation(request: true) } else { openSettings("Privacy_Automation") }
      }.disabled(requestingAutomation)
      if access.needsRestart && !access.resetting {
        setting("已授权但仍无法截图？", "请先重启 Pointo，仍无法截图时再重置权限。") {
          HStack {
            Button("重启 Pointo…") { controller.restart() }
            Button("重置权限…") { access.confirmRepair() }
          }
        }
      }
    }
    .onAppear { refreshPermissions() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      refreshPermissions()
    }
    card("选区与图片标注") {
      switchRow("自动识别窗口", "空格切换窗口吸附。拖动时按 ⇧ 画正方形，按 ⌥ 从中心绘制，可组合使用。", $p.snapWindows)
      setting("默认标注工具") {
        SettingsPopup(selection: $p.initial, label: "默认标注工具")
      }
      switchRow("记住上次使用的标注样式", "沿用上次标注图片时的颜色、线宽等设置。", $p.remember)
    }
    card("外观") {
      switchRow("使用系统强调色", "", $p.theme.followsSystem)
      ThemeControls()
    }
  }
  @ViewBuilder var keys: some View {
    Picker("快捷键类别", selection: $navigation.keyTab) {
      ForEach(SettingsNavigation.KeyTab.allCases, id: \.self) { tab in
        Text(tab.rawValue).tag(tab)
      }
    }.labelsHidden().pickerStyle(.segmented).padding(.bottom, 16)
    switch navigation.keyTab {
    case .global:
      keyGroup("全局快捷键", "使用其他应用时，也可以通过这些快捷键启动 Pointo。", group: 0, commands: globalCommands)
      HStack {
        VStack(alignment: .leading) {
          Text("系统截屏快捷键")
          Text("系统设置 → 键盘 → 键盘快捷键 → 截屏").settingsNote()
        }.padding(.vertical, 8)
        Spacer()
        Button("打开系统设置…") { openSettings("keyboard") }
      }.keyRow(first: true, last: true).padding(.bottom, 24)
    case .tools:
      keyGroup("标注工具", "工具栏与图片操作，输入文字时暂停工具切换。", group: 1, commands: editorCommands)
    case .reference:
      HStack {
        Text("操作速查").settingsTitle()
        Spacer()
        Text("固定键位，无法修改").settingsNote()
      }.padding(.bottom, 8)
      let reference = self.reference
      ForEach(reference.indices, id: \.self) { i in
        let (label, value) = reference[i]
        HStack {
          Text(label)
          Spacer()
          Text(value).font(.system(size: 13))
        }.accessibilityElement(children: .combine).keyRow(
          first: i == 0, last: i == reference.count - 1)
      }
    }
  }
  private var reference: [(String, String)] {
    var items = [("截图或录屏选区时切换窗口识别", "空格"), ("连续截图选区时复用上次区域（有可用记录时）", "R"), ("连续截图或录制前切换全屏与框选模式", "F"), ("连续截图工具栏聚焦时截图并保存", "空格"), ("录屏工具栏或选区聚焦时拍摄快照", "空格")]
    if !p.keys.values.contains("F") { items.append(("框选后改截全屏", "F")) }
    if !p.keys.values.contains("S") { items.append(("框选后开始长截图", "S")) }
    return items + [
      ("拷贝图片并关闭窗口", "↩"), ("拷贝图片并保留窗口", "⌘C"), ("图片另存为…", "⌘S"), ("撤销 / 重做", "⌘Z / ⇧⌘Z"),
      ("删除选中标注", "Delete"),
      ("取消或关闭", "Esc"),
      ("复制选中的标注", "⌘D / ⌥ 拖动"), ("上移 / 下移一层", "⌘] / ⌘["), ("置顶 / 置底", "⇧⌘] / ⇧⌘["),
      ("多选 / 全选标注", "⇧ 单击 / ⌘A"), ("放大 / 缩小 / 适应画布", "⌘+ / ⌘− / ⌘0"), ("移动窗口", "选择工具拖动空白处"),
      ("平移放大视图", "空格 + 拖动"), ("拖出图片文件", "拖动图片上方尺寸标签"), ("插入换行", "⇧↩"), ("设置", "⌘,"),
    ]
  }
  func keyGroup(_ title: String, _ note: String, group: Int, commands: [String]) -> some View {
    let recording = p.recording.map(commands.contains) ?? false
    let columns = group + 1
    // LazyVStack shares one identity space across both groups. Row indices would collide.
    let rows = stride(from: 0, to: commands.count, by: columns).map {
      Array(commands.dropFirst($0).prefix(columns))
    }
    return Group {
      VStack(alignment: .leading, spacing: 3) {
        HStack {
          Text(title).settingsTitle()
          Spacer()
          Button("恢复本组默认") { p.reset(group) }.buttonStyle(.bordered).accessibilityLabel(
            group == 0 ? "恢复全局快捷键默认值" : "恢复编辑器快捷键默认值")
        }
        Text(recording ? (p.warning.isEmpty ? "请按下组合键，Esc 取消，Delete 清除。" : p.warning) : note)
          .font(.callout).foregroundStyle(
            recording && !p.warning.isEmpty ? Color.orange : Color.secondary)
      }.padding(.bottom, 8)

      ForEach(rows, id: \.self) { row in
        HStack(spacing: 12) {
          shortcut(row[0], global: group == 0)
          if columns == 2 {
            Divider().frame(height: 20)
            if row.count > 1 {
              shortcut(row[1], global: false)
            } else {
              Color.clear.frame(maxWidth: .infinity)
            }
          }
        }.keyRow(first: row == rows.first, last: row == rows.last)
          .overlay {
            if navigation.highlightedCommand == row.first {
              RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 2)
                .allowsHitTesting(false)
            }
          }.id(row[0])
      }
      Spacer().frame(height: 20).accessibilityHidden(true)
    }
  }
  func shortcut(_ n: String, global: Bool) -> some View {
    let recording = p.recording == n
    let label = commandLabel(n)
    return HStack(spacing: 0) {
      Text(label)
      Spacer(minLength: 2)
      if p.failures.contains(n) {
        Image(systemName: "exclamationmark.triangle").help("注册失败，请重新设置").accessibilityLabel(
          "注册失败，请重新设置")
      }
      Button {
        p.warning = ""
        p.recording = recording ? nil : n
      } label: {
        Text(recording ? "请按键…" : p.keys[n] ?? "录制…")
          .font(.system(size: 13)).lineLimit(1).fixedSize()
          .foregroundStyle(
            recording ? Color.accentColor : p.keys[n] == nil ? Color.secondary : Color.primary
          )
          .frame(minWidth: global ? 76 : 58)
      }.accessibilityLabel("录制" + label).accessibilityValue(recording ? "请按键" : p.keys[n] ?? "未设置")
        .help("点击录制，按 Delete 清除，按 Esc 取消")
        .accessibilityHint("开始录制后按 Delete 清除，按 Esc 取消")
    }.frame(maxWidth: .infinity)
  }
  @ViewBuilder var language: some View {
    card("识别与翻译") {
      setting("优先识别语言", "使用 Apple Vision 在本机识别图片中的文字。") {
        SettingsPopup(selection: $p.recognition, label: "优先识别语言", fixedWidth: 140)
      }
      setting("系统翻译", "在翻译浮层中选择目标语言。离线使用需下载语言并启用设备端模式，否则文字可能发送给 Apple。") {
        Button("管理翻译语言…") { openSettings("language") }
      }
    }
  }
  func chooseRepeatFolder(enable: Bool = false) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.directoryURL = p.repeatFolder ?? folder
    panel.prompt = enable ? "选择并开启自动保存" : "选择"
    if panel.runModal() == .OK, let url = panel.url {
      p.repeatFolder = url
      if enable { p.autoRepeat = true }
    }
  }
  @ViewBuilder var screenshot: some View {
    card("图片保存") {
      setting("手动保存时默认打开", fixed ? folder?.path ?? "" : "按 ⌘S 保存时使用，可临时更改。") {
        SettingsPopup(
          selection: Binding<FolderChoice>(
            get: { fixed ? .choose : .last },
            set: { option in
              if option == .last {
                fixed = false
                defaults.set(false, forKey: "fixedFolder")
              } else {
                let pane = NSOpenPanel()
                pane.canChooseDirectories = true
                pane.canChooseFiles = false
                pane.canCreateDirectories = true
                pane.directoryURL = folder
                if pane.runModal() == .OK, let url = pane.url {
                  folder = url
                  fixed = true
                  defaults.set(true, forKey: "fixedFolder")
                  defaults.set(url, forKey: "folder")
                }
              }
            }), label: "手动保存时默认打开")
      }
    }
    card("区域连续截图") {
      let destination = p.repeatFolder ?? RecordingSession.defaultShotFolder
      setting("保存到  ·  " + destination.lastPathComponent, "框选一次，每次截图自动保存一张 PNG，不修改剪贴板。") {
        Button("选择文件夹…") { chooseRepeatFolder() }.help(destination.path)
      }
      setting("区域连续截图", "首次按快捷键框选，之后每按一次保存一张。") {
        Button(p.keys["区域连续截图"] ?? "设置快捷键…") {
          navigation.locateShortcut("区域连续截图")
        }
      }
      switchRow(
        "再截上次区域时也自动保存", "开启后使用上方文件夹，跳过标注。关闭不影响连续截图。",
        Binding(
          get: { p.autoRepeat },
          set: { value in
            if value && p.repeatFolder == nil { chooseRepeatFolder(enable: true) } else { p.autoRepeat = value }
          }))
      setting("上次截图区域") {
        Button("重置区域") {
          RepeatArea.last = nil
          notice("下次再截时重新框选")
        }
      }
      setting("再截上次区域", "连续截图期间，此快捷键截取当前固定区域。") {
        Button(p.keys["重复上次截图区域"] ?? "设置快捷键…") {
          navigation.locateShortcut("重复上次截图区域")
        }
      }
    }
    NamingSettings(naming: $p.naming)
    card("自动关闭标注窗口") {
      switchRow("保存图片后", "取消保存或保存失败时保留窗口。", $p.closeAfterSave)
      switchRow("成功拖出图片后", "适用于 Finder 和支持接收图片文件的输入框。", $p.closeAfterDrag)
      Text("回车或点击拷贝按钮会拷贝并关闭窗口，按 ⌘C 拷贝可保留窗口。").settingsNote()
    }
    card("编辑恢复") {
      switchRow(
        "允许继续编辑上次图片", "暂存最近一次输出的原图和标注，最多保留 10 分钟。原图包含隐私遮挡前的内容。关闭此选项或退出 Pointo 后清除。",
        $p.allowRecovery)
      if p.allowRecovery {
        setting(recent.available ? "已暂存 1 张图片" : "暂无可恢复的图片", "清除仅影响恢复记录，已打开的图片和贴图不受影响。") {
          Button("立即清除") { recent.clearFromSettings() }.disabled(!recent.available)
        }
      }
    }
  }
  @ViewBuilder var workflow: some View {
    card("截图快捷指令", detail: "传入标注后的 PNG") {
      switchRow(
        "显示快捷指令原始图标", "读取图标需自动化权限，无法读取时显示名称缩写。",
        Binding(
          get: { p.native },
          set: { v in
            p.native = v
            if v { flows.askIcons() } else { flows.icons.removeAll() }
          }))
    }
    Section {
      if flows.items.isEmpty {
        Text("从 macOS「快捷指令」添加可处理图片的指令，用于转换格式、压缩或归档。固定后可从工具栏运行。")
      }
      ForEach(Array(flows.items.enumerated()), id: \.element.id) { i, item in
        HStack(spacing: 0) {
          if p.native, let icon = flows.icons[item.id] {
            Image(nsImage: icon).resizable().frame(width: 24, height: 24)
          } else {
            Image(systemName: "square.2.layers.3d").foregroundStyle(.white).frame(
              width: 24, height: 24
            ).background(Color.accentColor, in: RoundedRectangle(cornerRadius: 7))
          }
          Text(item.name).padding(.leading, 10).lineLimit(1).truncationMode(.middle).help(
            item.name)
          if flows.listed && !flows.available.contains(where: { $0.id == item.id }) {
            Text("找不到此快捷指令").foregroundStyle(.orange)
          }
          Spacer()
          smallButton("arrow.up", "上移") { flows.items.swapAt(i, i - 1) }.disabled(i == 0)
          smallButton("arrow.down", "下移") { flows.items.swapAt(i, i + 1) }.disabled(
            i + 1 == flows.items.count)
          smallButton(item.pinned ? "pin.fill" : "pin", item.pinned ? "从工具栏取消固定" : "固定到工具栏") {
            if !item.pinned && flows.pinnedCount >= 3 {
              flows.message = "最多固定三项"
              return
            }
            flows.items[i].pinned.toggle()
          }.foregroundStyle(item.pinned ? Color.accentColor : Color.primary)
          smallButton("xmark", "从 Pointo 移除") {
            flows.items.remove(at: i)
            flows.icons[item.id] = nil
            defaults.removeObject(forKey: "trusted." + item.id)
          }
        }.accessibilityElement(children: .contain).accessibilityLabel(item.name)
      }
      HStack {
        AddFlowPopup(
          choices: flows.available.filter { v in !flows.items.contains { $0.id == v.id } },
          loading: flows.loading)
        Spacer()
        Button("打开「快捷指令」应用 ↗") {
          NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Shortcuts.app"))
        }.buttonStyle(.link)
      }
      if !flows.message.isEmpty { Text(flows.message).settingsNote().padding(.bottom, 10) }
    } header: {
      HStack {
        Text("已添加的快捷指令").settingsTitle()
          .onScrollVisibilityChange(threshold: 0.01) { visible in
            #if !CHECKS
              if visible && !flows.listed { flows.reload() }
            #endif
          }
        Text("已固定到工具栏 \(flows.pinnedCount) / 3").settingsNote()
        Spacer()
        Button("刷新列表") { flows.reload() }.buttonStyle(.bordered).disabled(flows.loading)
      }
    }
    info("从 Pointo 移除指令不会删除系统里的快捷指令。视频自动化请前往「设置 → 录屏 → 录屏快捷指令」配置。")
  }
  func smallButton(_ icon: String, _ label: String, _ run: @escaping () -> Void) -> some View {
    Button(action: run) {
      Image(systemName: icon).font(.system(size: icon.hasPrefix("pin") ? 12 : 13)).frame(
        width: 26, height: 26
      ).contentShape(Rectangle())
    }.buttonStyle(.plain).help(label).accessibilityLabel(label)
  }
  @ViewBuilder var about: some View {
    VStack(spacing: 0) {
      Image(nsImage: asset("Logo") ?? NSApp.applicationIconImage).resizable().scaledToFit()
        .frame(width: 92, height: 92).accessibilityHidden(true).padding(.top, 16)
      Text("Pointo").font(.largeTitle.bold()).padding(.top, 8)
      Text(
        "版本 \(appVersion) (\(Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "1"))"
      )
      .settingsNote().padding(.top, 4)
      Text("为 macOS 设计的截图标注与录屏工具。").padding(.top, 20)
      Text("支持框选、窗口和全屏录制，可联动快捷指令。")
        .font(.body).foregroundStyle(.secondary).padding(.top, 5)
    }.frame(maxWidth: .infinity).padding(.bottom, 12).listRowBackground(Color.clear)
    card("软件更新") {
      setting("检查更新") {
        Button {
          updates.check()
        } label: {
          Text(updates.checking ? "正在检查…" : "检查更新…")
        }.disabled(updates.checking || updates.downloading || updates.ready)
      }
      switchRow(
        "自动检查更新", "每天向 GitHub 查询一次正式版，仅提醒，不自动下载。",
        Binding(
          get: { updates.automatic },
          set: {
            if WindowBridge.child {
              WindowBridge.shared.post(.automatic($0))
            } else {
              updates.automatic = $0
            }
          }))
      if !updates.message.isEmpty {
        HStack {
          Text(updates.message).settingsNote().fixedSize(horizontal: false, vertical: true)
          Spacer()
          if updates.available != nil, let url = updates.releasePage {
            if updates.installing {
              ProgressView().controlSize(.small)
            } else if updates.ready {
              Button("取消") { updates.discardDownload() }.help("删除已下载的更新")
              Button("重启并更新") { updates.restart() }
            } else if updates.downloading {
              ProgressView().controlSize(.small)
              Button("取消") { updates.cancelDownload() }
            } else {
              Link("发布页 ↗", destination: url)
              Button("下载更新") { updates.download() }.help("下载并校验，确认重启后安装")
            }
          }
        }
      }
    }
    card("应用信息") {
      setting("开发者") { Text("hooweiwei") }
      if let raw = Bundle.main.object(forInfoDictionaryKey: "PointoGitHubURL") as? String,
        let url = URL(string: raw), url.scheme == "https", url.host == "github.com"
      {
        setting("GitHub") {
          Link("github.com" + url.path + " ↗", destination: url).buttonStyle(.link)
        }
      }
    }
    card("诊断") {
      setting("诊断信息", "只包含版本、屏幕尺寸和缩放比例，不含截图。") {
        Button("拷贝诊断信息") {
          let s = activeScreen()
          copyString(
            "Pointo \(appVersion) · \(Int(s.frame.width)) × \(Int(s.frame.height)) pt · \(s.backingScaleFactor)×"
          )
        }
      }
    }
  }
}
