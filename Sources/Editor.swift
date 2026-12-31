import SwiftUI

class KeyWindow: NSWindow {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { true }
}
final class ToolPanel: NSPanel { override var canBecomeKey: Bool { true } }

private struct ColorPreview: View {
  let rgb: RGB
  var body: some View {
    HStack {
      Circle().fill(Color(nsColor: rgb.color)).frame(width: 14, height: 14)
      Text(rgb.hex).bold()
    }.padding(7).background(Color(white: 0.13)).clipShape(RoundedRectangle(cornerRadius: 8))
  }
}

final class Editor: NSObject, ObservableObject, NSWindowDelegate {
  let renderer: Renderer, canvas = Canvas()
  let window: KeyWindow
  let glow = NSPanel(
    contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
    backing: .buffered, defer: false)
  let toolbarPosition = ToolbarPosition()
  let paletteWindow = ToolPanel(
    contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered,
    defer: false)
  var recaptureID: UUID?
  let switches = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
    backing: .buffered, defer: false)
  let dimensions = NSPanel(
    contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered,
    defer: false)
  private(set) var loupe: NSPanel?
  private func colorPreviewPanel() -> NSPanel {
    if let loupe { return loupe }
    let panel = NSPanel(
      contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
      backing: .buffered, defer: false)
    configurePanel(panel)
    panel.ignoresMouseEvents = true
    loupe = panel
    return panel
  }
  let source: URL?, name: String
  private let initialScale: CGFloat
  let isDocument: Bool
  var zoomPercent: Int { Int(((isDocument ? scale : zoom) * 100).rounded()) }
  private var overviewFocus: CGPoint?
  private var overviewFrame: CGRect?
  private var viewportLimit: CGFloat {
    screenRect.width * Self.documentFraction
  }
  private static let documentFraction: CGFloat = 0.85
  private var documentWidth: CGFloat {
    Self.readingWidth(canvasExtent.width, on: screenRect)
  }
  private static func readingWidth(_ width: CGFloat, on screen: CGRect) -> CGFloat {
    min(width, screen.width * documentFraction)
  }

  private struct ZoomTransition {
    let target: CGFloat
    let focus: CGPoint
    var timer: Timer?
  }
  private var transition: ZoomTransition?
  var isZooming: Bool { transition != nil }

  func showOverview() {
    finishZoom()
    finishText(true)
    guard isDocument, zoom > 1, before == nil, !outline.cropping else { return }
    let focus = imagePoint(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
    overviewFocus = focus
    animateZoom(to: 1, focus: focus)
  }

  func focusDocument(at point: CGPoint) {
    guard isDocument, zoom == 1, before == nil, typing == nil, !outline.cropping,
      !isZooming else { return }
    overviewFocus = nil
    animateZoom(to: documentWidth / canvasExtent.width / fitScale, focus: point)
  }

  private func animateZoom(to target: CGFloat, focus: CGPoint) {
    let initial = zoom
    let initialY = focus.y * scale + pan.y
    let started = ProcessInfo.processInfo.systemUptime
    transition = ZoomTransition(target: target, focus: focus)
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, window.isVisible else {
      finishZoom()
      return
    }
    let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
      guard let self else { timer.invalidate(); return }
      let t = (ProcessInfo.processInfo.systemUptime - started) / 0.22
      if t >= 1 { finishZoom(); return }
      let progress = CGFloat(1 - pow(1 - t, 3))
      let y = initialY + (canvas.bounds.midY - initialY) * progress
      applyZoom(initial + (target - initial) * progress, focus: focus,
        anchor: CGPoint(x: canvas.bounds.midX, y: y))
    }
    transition?.timer = timer
    RunLoop.main.add(timer, forMode: .common)
    layout()
  }

  private func cancelZoom() {
    transition?.timer?.invalidate()
    transition = nil
  }

  func finishZoom() {
    guard let transition else { return }
    cancelZoom()
    applyZoom(transition.target, focus: transition.focus,
      anchor: CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
    layout()
  }

  func fitWidth() {
    setZoom(documentWidth / canvasExtent.width / fitScale)
  }

  // Zoom only changes the horizontal viewport. Layout owns the vertical limits.
  private func resizeDocument() {
    let visible = screenRect
    let margin = ScreenshotOutline.margin
    let width = min(viewportLimit, canvasExtent.width * scale)
    // Derive every animation frame from the same anchor. Clamping and AppKit
    // pixel rounding must never feed back into the next zoom step.
    let original = overviewFrame ?? window.frame
    var frame = window.frame
    frame.size.width = width + 2 * margin
    let ratio = documentWidth / canvasExtent.width / fitScale
    let progress = min(1, max(0, (zoom - 1) / max(0.001, ratio - 1)))
    let center = isZooming ? original.midX + (visible.midX - original.midX) * progress : visible.midX
    frame.origin.x = center - frame.width / 2
    if zoom == 1 {
      frame.origin = CGPoint(x: original.midX - frame.width / 2, y: original.maxY - frame.height)
      overviewFrame = nil
    }
    guard frame != window.frame || width != canvas.frame.width else { return }
    // AppKit can synchronously send windowDidMove before the canvas has its new size.
    positioning = true
    window.setFrame(frame, display: false)
    positioning = false
    canvas.setFrameSize(CGSize(width: width, height: canvas.frame.height))
    outline.frame = window.contentView!.bounds
  }
  private var displayedExtent: CGRect
  private(set) var fitScale: CGFloat
  private(set) var zoom: CGFloat = 1
  private(set) var pan: CGPoint = .zero
  var scale: CGFloat { fitScale * zoom }
  func imagePoint(_ p: CGPoint) -> CGPoint {
    // At full fit the view starts exactly at the extent origin, including
    // negative margins. Avoid a scale round trip at the top and left edges.
    if zoom == 1 { return displayedExtent.origin.offset(p.x / scale, p.y / scale) }
    return CGPoint(x: (p.x - pan.x) / scale, y: (p.y - pan.y) / scale)
  }
  func moveView(_ point: CGPoint) {
    guard before == nil, !outline.cropping, typing == nil else { return }
    updatePan(point, scaleChanged: false)
  }

  private func updatePan(_ point: CGPoint, scaleChanged: Bool) {
    let b = canvas.bounds
    let image = cropRect.applying(CGAffineTransform(scaleX: scale, y: scale))
    let extent = canvasExtent.applying(CGAffineTransform(scaleX: scale, y: scale))
    let next = zoom == 1 ? CGPoint(x: -extent.minX, y: -extent.minY) : CGPoint(
      x: min(-extent.minX, b.width - image.minX - 1, max(point.x, b.width - extent.maxX, 1 - image.maxX)),
      y: min(-extent.minY, b.height - image.minY - 1, max(point.y, b.height - extent.maxY, 1 - image.maxY)))
    guard scaleChanged || next != pan else { return }
    pan = next
    canvas.needsDisplay = true
    outline.needsDisplay = true
    loupe?.orderOut(nil)
  }
  func setZoom(_ value: CGFloat, at point: CGPoint? = nil) {
    finishZoom()
    guard before == nil, !outline.cropping, typing == nil else { return }
    let p = point ?? CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
    var focus = imagePoint(p)
    if isDocument {
      if value <= 1 && zoom > 1 {
        overviewFocus = imagePoint(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
      } else if value > 1 {
        if zoom == 1, point == nil, let overviewFocus { focus = overviewFocus }
        overviewFocus = nil
      }
    }
    applyZoom(value, focus: focus, anchor: p)
  }

  private func applyZoom(_ value: CGFloat, focus: CGPoint, anchor p: CGPoint) {
    let oldWidth = canvas.bounds.width
    if isDocument, zoom == 1, value > 1 { overviewFrame = window.frame }
    zoom = min(isDocument ? max(16, 4 / fitScale) : 16, max(1, value))
    if isDocument { resizeDocument() }
    let x = p.x + (canvas.bounds.width - oldWidth) / 2
    updatePan(CGPoint(x: x - focus.x * scale, y: p.y - focus.y * scale), scaleChanged: true)
    if !isZooming {
      updateDimensions()
      refresh()
    } else {
      layout()
    }
  }
  var history = History()
  var sheet: Sheet {
    get { history.sheet }
    set { history.sheet = newValue }
  }
  var saved = Sheet()
  var captureArea: RepeatArea?
  private var lastAppliedArea: RepeatArea?
  var pen: Tool = .pen, mask: Tool = .blur
  @Published private(set) var linkedNumbers = false
  var numbering: Bool { linkedNumbers && tool.supportsNumbering }
  func toggleNumbering() {
    guard tool.supportsNumbering, before == nil else { return }
    finishText(true)
    linkedNumbers.toggle()
    window.makeFirstResponder(canvas)
    refreshToolbar()
  }

  private func badge(at point: CGPoint) -> Mark {
    var style = styles[Tool.number.rawValue] ?? Style()
    style.color = ink
    var badge = Mark(tool: .number, style: style, a: point, b: point, number: sheet.next)
    let box = badge.box
    let area = cropRect
    badge.a.x = max(area.minX + box.width / 2, min(point.x, area.maxX - box.width / 2))
    badge.a.y = max(area.minY + box.height / 2, min(point.y, area.maxY - box.height / 2))
    badge.b = badge.a
    return badge
  }
  let outline = ScreenshotOutline()
  var cropRect: CGRect { sheet.crop ?? renderer.bounds }
  var tool: Tool = .arrow, last: Tool = .arrow, line: Tool = .arrow, shape: Tool = .round
  var selected = [Int]()
  var selection: Int? {
    get { selected.last }
    set { selected = newValue.map { [$0] } ?? [] }
  }
  var editingIndex: Int?
  var start: CGPoint = .zero, before: Sheet?, handleIndex: Int?
  var typing: InlineText?
  var sampled: RGB?, format = "HEX", pixels: CGImage?
  var desktopPicker: DesktopPicker?
  private var sampleRect = CGRect.zero
  var styles: [String: Style] = [:], ink = palette[0]
  var privacyTask: Task<Void, Never>?
  private(set) var ocr: TextService?
  func invalidateText() {
    ocr?.invalidate()
    ocr = nil
  }
  var refreshQueued = false
  var hosting: NSHostingView<Bar>?
  var screenRect: CGRect { window.screen?.visibleFrame ?? NSScreen.main!.visibleFrame }
  var settings: Preferences { Preferences.shared }
  var dirty: Bool { sheet.marks != saved.marks || sheet.crop != saved.crop || sheet.marginFill != saved.marginFill }
  var kind: Tool {
    if textDraft != nil { return .text }
    if let i = selection, sheet.marks.indices.contains(i) { return sheet.marks[i].tool }
    return tool
  }
  var redactionStyle: Style { styles[Tool.redact.rawValue] ?? Style(color: "#333333") }
  var style: Style {
    if let textDraft { return textDraft.style }
    if let i = selection, sheet.marks.indices.contains(i) { return sheet.marks[i].style }
    if tool == .redact { return redactionStyle }
    if tool == .highlight {
      return styles[tool.rawValue] ?? Style(color: "#FFE44D", width: 22)
    }
    var st = styles[tool.rawValue] ?? Style()
    st.color = ink
    return st
  }
  private func configurePanel(_ p: NSPanel) {
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = true
    p.hidesOnDeactivate = false
    p.isReleasedWhenClosed = false
    p.level = .floating
    p.appearance = NSAppearance(named: .darkAqua)
  }

  init(_ cg: CGImage, source: URL? = nil, anchor: CGRect? = nil, name: String? = nil) {
    renderer = Renderer(cg)
    self.source = source
    self.name = name ?? makeName()
    let screen =
      (anchor.flatMap { r in
        NSScreen.screens.first { $0.frame.contains(CGPoint(x: r.midX, y: r.midY)) }
      } ?? activeScreen())
    let visible = screen.visibleFrame
    let compact = Bar.compact(
      width: visible.width, pinned: Flows.shared.pinnedCount)
    let size = renderer.bounds.size
    let (frame, scale) = AnnotationLayout(screen: visible, compact: compact)
      .preview(pixels: size, anchor: anchor)
    isDocument = anchor == nil && size.height >= 2 * size.width
      && scale < Self.readingWidth(size.width, on: visible) / size.width
    initialScale = scale
    displayedExtent = renderer.bounds
    fitScale = scale
    let margin = ScreenshotOutline.margin
    window = KeyWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    super.init()
    if settings.remember {
      ink = defaults.string(forKey: "ink") ?? ink
      if let data = defaults.data(forKey: "styles") {
        styles = (try? JSONDecoder().decode([String: Style].self, from: data)) ?? [:]
      }
    }
    window.isReleasedWhenClosed = false
    window.delegate = self
    if isDocument {
      NotificationCenter.default.addObserver(self, selector: #selector(windowDidChangeScreen(_:)),
        name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }
    window.level = .floating
    window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
    window.acceptsMouseMovedEvents = true
    window.hasShadow = false
    window.isOpaque = false
    window.backgroundColor = .clear
    let container = NSView(frame: CGRect(origin: .zero, size: window.frame.size))
    window.contentView = container
    canvas.frame = CGRect(
      x: margin, y: margin, width: size.width * scale, height: size.height * scale)
    canvas.owner = self
    // Composite the rounded image and glint without per-redraw bitmap masks.
    container.wantsLayer = true
    canvas.wantsLayer = true
    canvas.layer?.masksToBounds = true
    canvas.layer?.cornerRadius = 8
    canvas.layer?.borderWidth = 0.6
    canvas.layer?.borderColor = NSColor.white.withAlphaComponent(0.06).cgColor
    container.addSubview(canvas)
    outline.wantsLayer = true
    outline.frame = container.bounds
    outline.owner = self
    container.addSubview(outline)
    for p in [paletteWindow, dimensions, switches, glow] { configurePanel(p) }
    glow.hasShadow = false
    glow.ignoresMouseEvents = true
    glow.contentView = AnnotationGlow(image: cg)
    paletteWindow.hasShadow = false
    paletteWindow.acceptsMouseMovedEvents = true
    dimensions.contentView = ExportBadge(owner: self)
    updateDimensions()
    switches.becomesKeyOnlyIfNeeded = true
    paletteWindow.becomesKeyOnlyIfNeeded = true
    hosting = NSHostingView(rootView: Bar(editor: self))
    hosting?.sizingOptions = [.intrinsicContentSize]
    paletteWindow.contentView = hosting
    choose(settings.initial)
  }
  // Anchor regular canvas extensions at the top midpoint of the original window.
  func fitCanvasExtent(anchor: CGPoint? = nil) {
    let extent = canvasExtent
    guard extent != displayedExtent else { return }
    let old = window.frame
    let margin = ScreenshotOutline.margin
    let visible = screenRect
    let compact = Bar.compact(width: visible.width, pinned: Flows.shared.pinnedCount)
    let layout = AnnotationLayout(screen: visible, compact: compact)
    let origin = anchor ?? CGPoint(x: old.midX, y: old.maxY)
    let roomAbove = visible.maxY - origin.y
    let reserveBelow = captureArea == nil && roomAbove >= layout.aboveSpace
      ? AnnotationLayout.tagSpace : layout.belowSpace
    let maxHeight = origin.y - visible.minY - reserveBelow - 2 * margin
    let next: CGFloat
    if isDocument {
      let area = layout.documentArea(toolbarHeight: hosting?.fittingSize.height ?? 0,
        tagHeight: dimensions.contentView?.fittingSize.height ?? 0)
      next = min(documentWidth / extent.width, area.height / extent.height)
    } else {
      // Scale down as the lower edge reaches the toolbar instead of moving the top edge.
      next = min(initialScale, (visible.width - 2 * margin) / extent.width, max(1, maxHeight) / extent.height)
    }
    let reading = isDocument && zoom > 1
    let previousScale = scale
    let previousExtent = displayedExtent
    displayedExtent = extent
    fitScale = next
    zoom = reading ? max(1, previousScale / next) : 1
    let size = CGSize(
      width: reading ? min(viewportLimit, extent.width * scale) : extent.width * next,
      height: extent.height * next)
    var offset = CGPoint(x: -extent.minX * scale, y: -extent.minY * scale)
    if reading {
      // Keep the visible edge attached to the handle during a margin drag.
      func adjusted(_ value: CGFloat, _ start: CGFloat, _ end: CGFloat,
        _ oldStart: CGFloat, _ oldEnd: CGFloat, _ length: CGFloat, _ oldLength: CGFloat) -> CGFloat {
        if abs(value + oldStart * previousScale) < 1 { return -start * scale }
        if abs(value + oldEnd * previousScale - oldLength) < 1 { return length - end * scale }
        return min(-start * scale, max(value, length - end * scale))
      }
      offset.x = adjusted(pan.x, extent.minX, extent.maxX, previousExtent.minX,
        previousExtent.maxX, size.width, canvas.bounds.width)
      offset.y = adjusted(pan.y, extent.minY, extent.maxY, previousExtent.minY,
        previousExtent.maxY, size.height, canvas.bounds.height)
    }
    let center = reading ? visible.midX : origin.x
    let frame = CGRect(x: center - size.width / 2 - margin,
      y: origin.y - size.height - 2 * margin,
      width: size.width + 2 * margin, height: size.height + 2 * margin)
    pan = offset
    positioning = true
    window.setFrame(layout.position(frame, preferBelow: isDocument).frame, display: false)
    positioning = false
    canvas.frame = CGRect(origin: CGPoint(x: margin, y: margin), size: size)
    outline.frame = window.contentView!.bounds
    canvas.needsDisplay = true
    outline.needsDisplay = true
    self.layout()
  }

  func setCrop(_ rect: CGRect) {
    let next = rect.integral
    guard !next.isEmpty, next.intersects(renderer.bounds) else { return }
    selection = nil
    finishText(true)
    mutate { sheet in
      sheet.crop = next == renderer.bounds ? nil : next
      if renderer.bounds.contains(next) { sheet.marginFill = nil }
      for i in sheet.marks.indices
      where sheet.marks[i].tool == .text && next.intersects(sheet.marks[i].box) {
        sheet.marks[i].fitText(in: next)
      }
    }
    cropChanged()
  }
  func cropChanged() {
    fitCanvasExtent()
    moveView(pan)
    outline.needsDisplay = true
    updateDimensions()
    if let captureArea, RepeatArea.last == (lastAppliedArea ?? captureArea) {
      let realPixels = cropRect.intersection(renderer.bounds)
      guard !realPixels.isEmpty else { return }
      let updated = captureArea.cropped(realPixels, pixels: renderer.bounds.size)
      if updated != RepeatArea.last {
        lastAppliedArea = updated
        RepeatArea.last = updated
      }
    }
  }
  func updateDimensions() {
    let caption = String(Int(cropRect.width)) + " × " + String(Int(cropRect.height)) + " px"
    if let badge = dimensions.contentView as? ExportBadge {
      let label = "⠿  " + caption + (zoom > 1 && !isDocument ? "   \(zoomPercent)%" : "")
      guard badge.stringValue != label else { return }
      badge.stringValue = label
      badge.invalidateIntrinsicContentSize()
    }
  }
  func show() {
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(canvas)
    layout()
    window.addChildWindow(glow, ordered: .below)
    window.addChildWindow(paletteWindow, ordered: .above)
    window.addChildWindow(dimensions, ordered: .above)
    refresh()
  }
  // Refit after screen, Dock or toolbar changes, preserving the row being edited.
  private func layoutDocument(in area: CGRect) {
    let extent = canvasExtent
    let nextFit = min(documentWidth / extent.width, area.height / extent.height)
    let oldScale = scale
    let oldCenter = imagePoint(CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
    let reading = zoom > 1
    let refit = nextFit != fitScale
    if refit {
      fitScale = nextFit
      zoom = reading ? max(1, oldScale / nextFit) : 1
    }
    let size = CGSize(width: min(viewportLimit, extent.width * scale),
      height: min(area.height, extent.height * fitScale))
    let margin = ScreenshotOutline.margin
    let old = window.frame
    let x = reading && !isZooming ? area.midX : old.midX
    let y = min(area.maxY - size.height, max(area.minY, old.midY - size.height / 2))
    let image = CGRect(x: min(area.maxX - size.width, max(area.minX, x - size.width / 2)),
      y: y, width: size.width, height: size.height)
    let frame = image.insetBy(dx: -margin, dy: -margin)
    if frame != old { window.setFrame(frame, display: false) }
    guard refit || canvas.frame.size != size else { return }
    canvas.frame = CGRect(origin: CGPoint(x: margin, y: margin), size: size)
    outline.frame = window.contentView!.bounds
    updatePan(CGPoint(x: size.width / 2 - oldCenter.x * scale,
      y: size.height / 2 - oldCenter.y * scale), scaleChanged: true)
    if typing != nil { layoutText() }
  }

  private var positioning = false
  func layout() {
    guard !positioning, let host = hosting else { return }
    positioning = true
    defer { positioning = false }
    let visible = screenRect
    let compact = Bar.compact(
      width: visible.width, pinned: Flows.shared.pinnedCount)
    let layout = AnnotationLayout(screen: visible, compact: compact)
    let size = host.fittingSize
    let tagSize = dimensions.contentView?.fittingSize
    let below: Bool
    if isDocument {
      layoutDocument(in: layout.documentArea(toolbarHeight: size.height, tagHeight: tagSize?.height ?? 0))
      below = true
    } else {
      let placement = layout.position(window.frame, preferBelow: captureArea != nil)
      if placement.frame.origin != window.frame.origin { window.setFrameOrigin(placement.frame.origin) }
      below = placement.below
    }
    let frame = window.frame
    Notice.shared.follow(self)
    let image = window.convertToScreen(canvas.frame)
    let halo = image.insetBy(dx: -AnnotationGlow.reach, dy: -AnnotationGlow.reach)
    glow.place(at: halo)
    func left(_ width: CGFloat) -> CGFloat {
      max(visible.minX, min(frame.midX - width / 2, visible.maxX - width))
    }
    if let tag = tagSize {
      let y = below ? frame.maxY + 5 : frame.minY - tag.height - 5
      let x = max(visible.minX, min(image.minX, visible.maxX - tag.width - (captureArea == nil ? 0 : 65)))
      let badge = CGRect(origin: CGPoint(x: x, y: y), size: tag)
      dimensions.place(at: badge)
      if isDocument {
        layoutDocumentZoom(image: image, badge: badge, visible: visible)
      } else {
        layoutRecapture(image: image, badge: badge, visible: visible)
      }
    }
    let y =
      below
      ? image.minY - AnnotationLayout.gap + AnnotationLayout.topPadding - size.height
      : image.maxY + AnnotationLayout.gap - (kind == .picker && sampled == nil ? 10 : 2)
    let automatic = CGRect(origin: CGPoint(x: left(size.width), y: y), size: size)
    paletteWindow.place(at: toolbarPosition.frame(default: automatic))
  }
  func refresh() {
    canvas.needsDisplay = true
    refreshToolbar()
  }
  func refreshToolbar() {
    guard !refreshQueued else { return }
    window.invalidateCursorRects(for: canvas)
    refreshQueued = true
    objectWillChange.send()
    DispatchQueue.main.async { [weak self] in
      self?.refreshQueued = false
      self?.layout()
    }
  }
  func changed() {
    pixels = nil
    sampled = nil
    invalidateText()
    refresh()
  }
  func mutate(_ f: (inout Sheet) -> Void) {
    let old = sheet
    f(&history.sheet)
    history.commit(old)
    changed()
  }
  func apply(_ edit: (inout Style) -> Void) {
    if var draft = textDraft {
      edit(&draft.style)
      textDraft = draft
      layoutText()
      refresh()
    } else if selection != nil {
      let indices = selected
      let bounds = cropRect
      mutate { sheet in
        for i in indices {
          edit(&sheet.marks[i].style)
          if sheet.marks[i].tool == .text { sheet.marks[i].fitText(in: bounds) }
        }
      }
    } else {
      var st = style
      edit(&st)
      if tool != .highlight && tool != .redact { ink = st.color }
      styles[tool.rawValue] = st
      if settings.remember {
        defaults.set(ink, forKey: "ink")
        defaults.set(try? JSONEncoder().encode(styles), forKey: "styles")
      }
      refreshToolbar()
    }
  }
  func customColor() {
    let p = NSColorPanel.shared
    p.setTarget(nil)
    p.showsAlpha = false
    p.color = RGB(style.color).color
    p.setTarget(self)
    p.setAction(#selector(customChanged(_:)))
    p.isContinuous = false
    p.orderFront(nil)
  }
  @objc func customChanged(_ panel: NSColorPanel) { apply { $0.color = RGB(panel.color).hex } }
  func choose(_ next: Tool) {
    canvas.clearClick()
    finishZoom()
    desktopPicker?.stop()
    finishText(true)
    endDrag()
    if selection != nil { canvas.needsDisplay = true }
    if tool != .picker { last = tool }
    selection = nil
    tool = next
    if next == .number && linkedNumbers { linkedNumbers = false }
    sampled = nil
    loupe?.orderOut(nil)
    pixels = nil
    if next.isPen { pen = next }
    if next.isMask { mask = next }
    if Tool.lines.contains(next) { line = next }
    if Tool.shapes.contains(next) { shape = next }
    window.makeFirstResponder(canvas)
    refreshToolbar()
  }
  private func pickScreenColor() {
    guard desktopPicker == nil else { return }
    let previous = tool
    if tool != .picker { choose(.picker) }
    loupe?.orderOut(nil)
    desktopPicker = DesktopPicker(self, previous: previous)
    desktopPicker?.start()
  }
  func sample(_ p: CGPoint, lock: Bool) {
    let x = min(max(Int(canvasExtent.minX), Int(floor(p.x))), Int(canvasExtent.maxX) - 1)
    let y = min(max(Int(canvasExtent.minY), Int(floor(p.y))), Int(canvasExtent.maxY) - 1)
    if pixels == nil || !sampleRect.contains(CGPoint(x: x, y: y)) {
      if sheet.marks.isEmpty && !expanded {
        sampleRect = renderer.bounds
        pixels = renderer.image
      } else {
        sampleRect = CGRect(x: x - 64, y: y - 64, width: 128, height: 128).intersection(
          canvasExtent)
        pixels = renderer.composite(sheet.marks, in: sampleRect, fill: canvasFill, canvas: canvasExtent)
      }
    }
    guard let bitmap = pixels,
      let rgb = sampleRGB(bitmap, x: x - Int(sampleRect.minX), y: y - Int(sampleRect.minY))
    else {
      loupe?.orderOut(nil)
      if lock { notice("该像素透明", .warning, on: self) }
      return
    }
    if lock {
      sampled = rgb
      loupe?.orderOut(nil)
      refreshToolbar()
      return
    }
    preview(rgb)
  }
  func preview(_ rgb: RGB) {
    let loupe = colorPreviewPanel()
    loupe.level = desktopPicker == nil ? .floating : .screenSaver
    let view: NSHostingView<ColorPreview>
    if let current = loupe.contentView as? NSHostingView<ColorPreview> {
      view = current
      if current.rootView.rgb.hex != rgb.hex { current.rootView = ColorPreview(rgb: rgb) }
    } else {
      view = NSHostingView(rootView: ColorPreview(rgb: rgb))
      loupe.contentView = view
    }
    let location = NSEvent.mouseLocation
    let size = view.fittingSize
    let screenRect = NSScreen.screens.first { $0.frame.contains(location) }?.frame ?? self.screenRect
    loupe.setFrame(
      CGRect(
        x: min(screenRect.maxX - size.width, location.x + 15),
        y: min(screenRect.maxY - size.height, location.y + 15), width: size.width,
        height: size.height), display: true)
    if !loupe.isVisible { loupe.orderFrontRegardless() }
  }
  private var copySource: [Int]?
  private var copyBase: Sheet?
  func down(_ p: CGPoint, double: Bool, additive: Bool = false, copying: Bool = false) {
    if before != nil { endDrag() }
    if typing != nil {
      finishText(true)
      return
    }
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(canvas)
    // Only selection and inline text editing inspect existing marks.
    let hit =
      tool == .select || tool == .text
      ? sheet.topMark(at: p, tolerance: 6 / scale) : nil
    start = p
    if tool == .picker {
      sample(p, lock: true)
      return
    }
    if let i = hit, sheet.marks[i].tool == .text, tool == .text || (tool == .select && double && !copying) {
      start = sheet.marks[i].a
      beginText(i)
      return
    }
    if tool == .select {
      handleIndex = nil
      if copying, let hit {
        if !selected.contains(hit) { selection = hit }
        copySource = selected
        before = sheet
      } else if additive, let hit {
        if selected.contains(hit) { selected.removeAll { $0 == hit } } else { selected.append(hit) }
      } else {
        if selected.count == 1, let i = selection {
          handleIndex = sheet.marks[i].handles.firstIndex { $0.distance(p) < 9 / scale }
        }
        if handleIndex == nil && !selected.contains(hit ?? -1) { selection = hit }
        if selection != nil { before = sheet }
      }
      refresh()
      return
    }
    if tool == .text {
      beginText(nil)
      return
    }
    var mark = Mark(tool: tool, style: style, a: p, b: p)
    if tool == .number {
      mark.number = sheet.next
      if sheet.marks.contains(where: { $0.tool == .number && $0.number == mark.number }) {
        notice("已有编号 \(mark.number)", on: self)
      }
      mutate { $0.addNumber(mark) }
      return
    }
    if tool.isPen { mark.points = [p] }
    before = sheet
    sheet.marks.append(mark)
    changed()
  }
  func drag(_ p: CGPoint, shift: Bool) {
    var dirty: CGRect?
    guard let original = before else { return }
    if let copySource {
      if copyBase == nil {
        guard p.distance(start) * scale >= 3 else { return }
        selected = history.sheet.duplicate(copySource)
        copyBase = sheet
        refreshToolbar()
      }
      if let copyBase {
        history.sheet.moveGroup(selected, from: copyBase, by: p.offset(-start.x, -start.y), within: canvasExtent)
      }
    } else if selected.count > 1 {
      history.sheet.moveGroup(
        selected, from: original, by: p.offset(-start.x, -start.y), within: canvasExtent)
    } else if let i = selection {
      var m = original.marks[i]
      if let h = handleIndex {
        if m.tool == .text {
          m.resizeText(left: h == 0, to: p.x, in: cropRect)
        } else {
          m.reshape(h, p)
        }
      } else {
        m.move(p.x - start.x, p.y - start.y, in: canvasExtent)
        if m.tool == .text { m.fitText(in: cropRect) }
      }
      history.sheet.marks[i] = m
    } else {
      let i = sheet.marks.count - 1
      var q = p
      if shift {
        let dx = p.x - start.x
        let dy = p.y - start.y
        if tool == .measure {
          if abs(dx) > abs(dy) { q.y = start.y } else { q.x = start.x }
        } else if tool.isLine {
          let angle = (atan2(dy, dx) * 4 / CGFloat.pi).rounded() * CGFloat.pi / 4
          let d = p.distance(start)
          q = start.offset(d * cos(angle), d * sin(angle))
        } else if tool.isShape {
          let d = min(abs(dx), abs(dy))
          q = start.offset(dx < 0 ? -d : d, dy < 0 ? -d : d)
        }
      }
      if tool == .highlight && shift {
        let delta = q.offset(-start.x, -start.y)
        if abs(delta.x) >= abs(delta.y) { q.y = start.y } else { q.x = start.x }
        history.sheet.marks[i].points = [start, q]
      } else if tool.isPen {
        // Only the newest segment and its round join change for a pen stroke.
        // Shift-highlighting can replace the entire stroke, so repaint it in full.
        if tool == .pen {
          let last = history.sheet.marks[i].b
          let pad = history.sheet.marks[i].style.width * scale + 2
          dirty =
            CGRect(
              x: min(last.x, q.x) * scale + pan.x, y: min(last.y, q.y) * scale + pan.y,
              width: abs(q.x - last.x) * scale, height: abs(q.y - last.y) * scale
            )
            .insetBy(dx: -pad, dy: -pad).integral
        }
        history.sheet.marks[i].points.append(q)
      }
      history.sheet.marks[i].b = q
    }
    // Dragging changes geometry without changing the toolbar layout.
    invalidateText()
    if let dirty { canvas.setNeedsDisplay(dirty) } else { canvas.needsDisplay = true }
  }
  func endDrag() {
    guard let old = before else { return }
    before = nil
    if let copySource {
      self.copySource = nil
      copyBase = nil
      if zip(copySource, selected).allSatisfy({ old.marks[$0.0].a == sheet.marks[$0.1].a }) {
        sheet = old
        selected = copySource
      }
      history.commit(old)
      changed()
      return
    }
    handleIndex = nil
    if let m = selection.map({ sheet.marks[$0] }) ?? sheet.marks.last,
      (m.tool.isLine && m.a.distance(m.b) < 1)
        || (m.tool.isShape && min(m.box.width, m.box.height) < 1)
    {
      sheet = old
    } else if numbering, selection == nil, sheet.marks.count == old.marks.count + 1 {
      let number = badge(at: start)
      history.sheet.addNumber(number)
    }
    history.commit(old)
    refresh()
  }
  private var textDraft: Mark?
  private var manualWidth = false
  func beginText(_ i: Int?) {
    selection = nil
    editingIndex = i
    let existing = i.map { sheet.marks[$0] }
    var draft = existing ?? Mark(tool: .text, style: style, a: start, b: start)
    manualWidth = existing != nil
    if !manualWidth {
      // Keep the badge on the click and reserve the start of the line for it.
      var right = cropRect.maxX
      if numbering {
        let box = badge(at: start).box
        let gap = 5 / scale
        if right - box.maxX >= 80 / scale || box.minX - cropRect.minX < 80 / scale {
          draft.a.x = min(right - 1, box.maxX + gap)
        } else {
          right = box.minX - gap
          draft.a.x = max(cropRect.minX, right - 380 / scale)
        }
        draft.a.y = max(cropRect.minY, box.midY - draft.style.size * 0.6)
      }
      draft.textWidth = min(380 / scale, max(80 / scale, right - draft.a.x))
    }
    textDraft = draft
    let editor = InlineText(frame: canvas.bounds)
    editor.isRichText = false
    editor.allowsUndo = true
    editor.string = draft.text
    editor.textContainer?.lineFragmentPadding = 0
    editor.textContainer?.widthTracksTextView = true
    editor.isHorizontallyResizable = false
    editor.isVerticallyResizable = false
    editor.finish = { [weak self] save in self?.finishText(save) }
    editor.relayout = { [weak self] in self?.layoutText() }
    editor.resize = { [weak self, weak editor] width in
      guard let self, let editor else { return }
      let left = self.imagePoint(editor.frame.origin).x
      self.textDraft?.a.x = left
      self.manualWidth = true
      self.textDraft?.textWidth = max(
        24 / self.scale, min(width / self.scale, self.cropRect.maxX - left))
      self.layoutText()
    }
    typing = editor
    canvas.addSubview(editor)
    layoutText()
    window.makeFirstResponder(editor)
    refresh()
  }
  private func layoutText() {
    guard let editor = typing, var m = textDraft else { return }
    m.text = editor.string + (editor.string.isEmpty || editor.string.hasSuffix("\n") ? " " : "")
    let visible = CGRect(
      x: -pan.x / scale, y: -pan.y / scale, width: canvas.bounds.width / scale,
      height: canvas.bounds.height / scale
    ).intersection(cropRect)
    guard !visible.isEmpty else { return }
    m.fitText(in: visible)
    let font = NSFont.systemFont(
      ofSize: m.fontSize * scale, weight: m.style.bold ? .bold : .regular)
    if editor.font != font { editor.font = font }
    editor.textColor = RGB(m.style.color).color
    editor.backgroundColor = RGB(m.style.color).contrast.withAlphaComponent(0.85)
    var frame = m.box.applying(CGAffineTransform(scaleX: scale, y: scale)).offsetBy(
      dx: pan.x, dy: pan.y)
    let bottom = visible.maxY * scale + pan.y
    frame.size.height = min(visible.height * scale, max(26, ceil(frame.height) + 3))
    frame.origin.y = min(frame.minY, bottom - frame.height)
    editor.frame = frame
    window.invalidateCursorRects(for: editor)
    editor.needsDisplay = true
  }
  func finishText(_ save: Bool) {
    guard let field = typing, var m = textDraft else { return }
    m.text = field.string
    let i = editingIndex
    typing = nil
    editingIndex = nil
    textDraft = nil
    field.removeFromSuperview()
    window.makeFirstResponder(canvas)
    if save, !m.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      if !manualWidth, let width = m.textWidth {
        m.textWidth = min(width, m.measureText(width: width).width + 1)
      }
      m.fitText(in: cropRect)
      let number = i == nil && numbering ? badge(at: start) : nil
      mutate {
        if let i { $0.marks[i] = m } else { $0.marks.append(m) }
        if let number { $0.addNumber(number) }
      }
    } else {
      refresh()
    }
  }
  func remove() {
    guard !selected.isEmpty else { return }
    let indices = selected.sorted(by: >)
    selection = nil
    mutate { sheet in for i in indices { sheet.marks.remove(at: i) } }
  }
  func action(_ n: String) {
    canvas.clearClick()
    finishZoom()
    if n != Tool.picker.rawValue { desktopPicker?.stop() }
    outline.finishCrop(cancel: false)
    finishText(true)
    endDrag()
    switch n {
    case "撤销", "重做":
      selection = nil
      history.step(n == "重做")
      cropChanged()
      changed()
    case "清除所有标记":
      selection = nil
      mutate { $0 = Sheet(crop: $0.crop, marginFill: $0.marginFill) }
      notice("已清除所有标记 · ⌘Z 撤销", on: self)
    case "关闭": if confirm() { close() }
    case "拷贝并关闭": copy(true)
    case "拷贝图片": copy(false)
    case "保存": save()
    case "固定":
      if let image = output() {
        let draft = try? Draft(self)
        if draft == nil { notice("原图暂存失败，贴图只能继续添加标注", .warning, on: self) }
        controller.pins.append(Pin(image, name, draft: draft))
        RecentEdit.shared.remember(self, existing: draft)
        close()
      }
    case "识别文字", "翻译":
      if ocr == nil { ocr = TextService() }
      ocr?.begin(self, translate: n == "翻译")
    case "快捷指令": controller.workflowMenu(self)
    case Tool.picker.rawValue: pickScreenColor()
    default: if let t = Tool(rawValue: n) { choose(t) }
    }
  }
  func handle(_ e: NSEvent) -> Bool {
    finishZoom()
    if e.keyCode == 53, let desktopPicker {
      desktopPicker.cancel()
      return true
    }
    if outline.cropping {
      if e.keyCode == 53 { outline.finishCrop(cancel: true) }
      return true
    }
    if isDocument, before == nil, typing == nil,
      e.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
      let page = canvas.bounds.height * 0.9
      let destination: CGFloat?
      switch e.keyCode {
      case 116: destination = pan.y + page
      case 121: destination = pan.y - page
      case 115: destination = -canvasExtent.minY * scale
      case 119: destination = canvas.bounds.height - canvasExtent.maxY * scale
      default: destination = nil
      }
      if let destination {
        moveView(CGPoint(x: pan.x, y: destination))
        return true
      }
    }
    if e.isARepeat && ![123, 124, 125, 126].contains(Int(e.keyCode)) { return true }
    if before != nil && e.keyCode != 53 { return true }
    if e.modifierFlags.contains(.command) {
      let flags = e.modifierFlags.intersection([.command, .shift, .option, .control])
      if let key = [2: "d", 33: "[", 30: "]"][Int(e.keyCode)],
        let action = MarkAction.allCases.first(where: { $0.key == key && $0.flags == flags }),
        selection != nil {
        performMarkAction(action)
        return true
      }
      switch e.keyCode {
      case 24, 69:
        setZoom(zoom * 1.25)
        return true
      case 27, 78:
        setZoom(zoom / 1.25)
        return true
      case 18 where isDocument:
        setZoom(1 / fitScale)
        return true
      case 29, 82:
        if isDocument { showOverview() } else { setZoom(1) }
        return true
      case 0:
        choose(.select)
        selected = Array(sheet.marks.indices)
        refresh()
        return true
      default: break
      }
    }
    switch e.keyCode {
    case 49: canvas.hand = true
    case 53:
      if privacyTask != nil {
        scanPrivacy()
        return true
      }
      if let old = before {
        before = nil
        if let copySource { selected = copySource }
        copySource = nil
        copyBase = nil
        sheet = old
        changed()
      } else if selection != nil {
        selection = nil
        refresh()
      } else if tool == .picker {
        choose(last)
      } else {
        action("关闭")
      }
    case 36, 76: action("拷贝并关闭")
    case 51, 117: remove()
    case 123...126:
      let delta: [CGPoint] = [
        CGPoint(x: -1, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 0, y: -1),
      ]
      let d = delta[Int(e.keyCode) - 123]
      guard selection != nil else {
        guard sheet.crop != nil else { return false }
        let step: CGFloat = e.modifierFlags.contains(.shift) ? 10 : 1
        setCrop(
          ScreenshotOutline.adjusted(
            cropRect, handle: 8, dx: d.x * step, dy: d.y * step, within: canvasExtent))
        return true
      }
      let old = sheet
      let extent = canvasExtent
      mutate { $0.moveGroup(selected, from: old, by: d, within: extent) }
    default:
      let k = chord(e)
      if (k == "F" || k == "S"), captureArea != nil, !settings.keys.values.contains(k),
        desktopPicker == nil, typing == nil {
        recapture(scroll: k == "S")
        return true
      }
      let fixed = ["⌘Z": "撤销", "⇧⌘Z": "重做", "⌘C": "拷贝图片", "⌘S": "保存", "⌘W": "关闭"]
      guard
        let n = fixed[k] ?? editorCommands.first(where: { !k.isEmpty && settings.keys[$0] == k })
      else { return false }
      action(n)
    }
    return true
  }
  func output() -> CGImage? {
    guard privacyTask == nil else {
      notice("正在识别隐私，请等待识别完成或取消识别", on: self)
      return nil
    }
    outline.finishCrop(cancel: false)
    finishText(true)
    let result: CGImage?
    if let rect = sheet.crop {
      result = renderer.composite(sheet.marks, in: rect, fill: canvasFill)
    } else {
      result = renderer.output(sheet.marks)
    }
    guard let cg = result else {
      pointoAlert("无法合成图片")
      return nil
    }
    return cg
  }
  #if CHECKS
    var testPasteboard: NSPasteboard?
  #endif
  func copy(_ done: Bool) {
    #if CHECKS
      guard let board = testPasteboard else {
        preconditionFailure("Tests require a private pasteboard")
      }
    #else
      let board = NSPasteboard.general
    #endif
    guard let cg = output(), deliver(cg, name, pasteboard: board) else { return }
    saved = sheet
    RecentEdit.shared.remember(self)
    if done { close() } else { notice("已拷贝图片", .success, on: self) }
  }
  func save() {
    guard let cg = output() else { return }
    let current = sheet
    if savePNG(cg, name, source) {
      completedExport(current, dragged: false)
    }
  }
  func completedExport(_ exported: Sheet, dragged: Bool) {
    guard controller.editor === self, recaptureID == nil else { return }
    notice(dragged ? "已拖出图片" : "已保存图片", .success, on: self)
    guard sheet == exported, typing == nil, before == nil, !outline.cropping else { return }
    saved = exported
    RecentEdit.shared.remember(self)
    if dragged ? settings.closeAfterDrag : settings.closeAfterSave {
      close(restoreFocus: !dragged)
    }
  }
  func confirm() -> Bool {
    finishText(true)
    if !dirty { return true }
    switch pointoAlert("关闭这张标注？", "未输出的修改将丢失。", ["拷贝并关闭", "继续编辑", "放弃"]) {
    case 0:
      guard let image = output() else { return false }
      guard deliver(image, name) else { return false }
      RecentEdit.shared.remember(self)
      return true
    case 2: return true
    default: return false
    }
  }
  func windowDidResignKey(_ notification: Notification) { desktopPicker?.cancel() }
  func windowDidMove(_ notification: Notification) { layout() }
  func windowDidChangeScreen(_ notification: Notification) { layout() }
  func windowDidResize(_ notification: Notification) {
    if isDocument { layout() }
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if confirm() { close() }
    return false
  }
  func releaseRenderCaches() {
    pixels = nil
    renderer.releaseCaches()
  }
  func close(restoreFocus: Bool = true) {
    cancelZoom()
    desktopPicker?.stop()
    if NSColorPanel.sharedColorPanelExists {
      NSColorPanel.shared.setTarget(nil)
      NSColorPanel.shared.orderOut(nil)
    }
    privacyTask?.cancel()
    privacyTask = nil
    invalidateText()
    loupe?.orderOut(nil)
    loupe?.contentView = nil
    loupe = nil
    releaseRenderCaches()
    paletteWindow.orderOut(nil)
    window.removeChildWindow(glow)
    glow.orderOut(nil)
    window.removeChildWindow(paletteWindow)
    if switches.parent != nil { window.removeChildWindow(switches) }
    switches.orderOut(nil)
    switches.contentView = nil
    window.removeChildWindow(dimensions)
    dimensions.orderOut(nil)
    paletteWindow.contentView = nil
    hosting = nil
    window.orderOut(nil)
    window.delegate = nil
    NotificationCenter.default.removeObserver(self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
    glow.contentView = nil
    dimensions.contentView = nil
    window.contentView = nil
    controller.editor = nil
    if restoreFocus { controller.restore() }
  }
}
