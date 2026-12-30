import AppKit

enum MarkAction: String, CaseIterable {
  case duplicate = "复制一份"
  case front = "置于顶层"
  case up = "上移一层"
  case down = "下移一层"
  case back = "置于底层"

  var key: String {
    switch self {
    case .duplicate: return "d"
    case .front, .up: return "]"
    case .back, .down: return "["
    }
  }
  var flags: NSEvent.ModifierFlags {
    self == .front || self == .back ? [.shift, .command] : .command
  }
}

extension Mark {
  // Match Renderer.paint. Solid redaction always wins, even over a lens.
  var paintPass: Int {
    switch tool {
    case .blur, .mosaic: return 0
    case .lens: return 1
    case .redact: return 3
    default: return 2
    }
  }
}

extension Sheet {
  func topMark(at point: CGPoint, tolerance: CGFloat) -> Int? {
    var hit: Int?
    for i in marks.indices.reversed() {
      if let hit, marks[hit].paintPass >= marks[i].paintPass { continue }
      if marks[i].hit(point, tolerance) { hit = i }
    }
    return hit
  }

  mutating func duplicate(_ selection: [Int]) -> [Int] {
    var copies = [Int: Int]()
    for index in selection.sorted() {
      var mark = marks[index]
      copies[index] = marks.count
      if mark.tool == .number {
        mark.number = next
        addNumber(mark)
      } else {
        marks.append(mark)
      }
    }
    return selection.map { copies[$0]! }
  }

  // Return original indices in their new drawing order. Preserve both the
  // relative order of selected marks and the user's active selection.
  func order(_ action: MarkAction, selection: [Int]) -> [Int] {
    let chosen = Set(selection)
    var result = Array(marks.indices)
    let passes = Dictionary(grouping: marks.indices) { marks[$0].paintPass }
    for slots in passes.values {
      var ids = slots
      switch action {
      case .front, .back:
        let movable = ids.filter { chosen.contains($0) }
        let others = ids.filter { !chosen.contains($0) }
        ids = action == .front ? others + movable : movable + others
      case .up:
        for i in ids.indices.dropLast().reversed()
        where chosen.contains(ids[i]) && !chosen.contains(ids[i + 1]) { ids.swapAt(i, i + 1) }
      case .down:
        for i in ids.indices.dropFirst()
        where chosen.contains(ids[i]) && !chosen.contains(ids[i - 1]) { ids.swapAt(i, i - 1) }
      case .duplicate: break
      }
      for (slot, id) in zip(slots, ids) { result[slot] = id }
    }
    return result
  }
}

extension Editor {
  func performMarkAction(_ action: MarkAction) {
    guard !selected.isEmpty, before == nil, typing == nil, !outline.cropping else { return }
    let old = sheet
    if action == .duplicate {
      selected = history.sheet.duplicate(selected)
      let base = sheet
      let rect = selected.reduce(CGRect.null) { $0.union(base.marks[$1].box) }
      let step = max(1, (12 / scale).rounded())
      let delta = CGPoint(
        x: rect.maxX + step <= cropRect.maxX ? step : -step,
        y: rect.maxY + step <= cropRect.maxY ? step : -step)
      history.sheet.moveGroup(selected, from: base, by: delta, within: cropRect)
    } else {
      let ids = old.order(action, selection: selected)
      guard !ids.elementsEqual(old.marks.indices) else { return }
      history.sheet.marks = ids.map { old.marks[$0] }
      let positions = Dictionary(uniqueKeysWithValues: zip(ids, ids.indices))
      selected = selected.map { positions[$0]! }
    }
    history.commit(old)
    changed()
  }

  func markMenu(at point: CGPoint) -> NSMenu? {
    guard before == nil, typing == nil, !outline.cropping,
      let hit = sheet.topMark(at: point, tolerance: 6 / scale)
    else { return nil }
    if tool != .select { choose(.select) }
    if !selected.contains(hit) { selection = hit }
    window.makeFirstResponder(canvas)
    refresh()
    let menu = NSMenu()
    menu.autoenablesItems = false
    for action in MarkAction.allCases {
      if action == .front { menu.addItem(.separator()) }
      let item = menu.addItem(
        withTitle: action.rawValue, action: #selector(markCommand(_:)),
        keyEquivalent: action.key)
      item.keyEquivalentModifierMask = action.flags
      item.target = self
      item.isEnabled =
        action == .duplicate
        || !sheet.order(action, selection: selected).elementsEqual(sheet.marks.indices)
    }
    return menu
  }

  @objc private func markCommand(_ item: NSMenuItem) {
    if let action = MarkAction(rawValue: item.title) { performMarkAction(action) }
  }
}
