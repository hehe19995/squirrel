import AppKit

struct GridCell {
  let content: NSAttributedString
  let globalIndex: Int
  let width: CGFloat
}

/// Row-0 packing. The strip row keeps as many leading cells as fit the budget;
/// cell 0 always shows (truncated to a fixed slot if it alone is too wide).
/// Candidates that don't fit continue into the flow rows below — nothing is
/// dropped from the stream, only from this row. Budget = the row's usable
/// content width (collapsed: space right of the caret; expanded: panel width).
struct StripPack {
  struct Item {
    let content: NSAttributedString
    let width: CGFloat   // Truncated text keeps its full slot.
  }
  var preedit: Item?
  var cells: [Item] = []
  var width: CGFloat = 0
}

/// Immutable input for one layout pass. No Rime session or window is needed.
struct PanelLayout {
  let candidates: [String]
  let preedit: String
  let selRange: NSRange
  let screenRect: NSRect
  let position: NSRect

  static func pageStart(page: Int, pageSize: Int) -> Int {
    page * pageSize
  }

  func placed(_ proposed: NSRect, placementHeight: CGFloat, vertical: Bool) -> NSRect {
    var panelRect = proposed
    if panelRect.maxX > screenRect.maxX { panelRect.origin.x = screenRect.maxX - panelRect.width }
    if panelRect.minX < screenRect.minX { panelRect.origin.x = screenRect.minX }
    if panelRect.maxY - placementHeight < screenRect.minY {
      if vertical { panelRect.origin.y = screenRect.minY } else { panelRect.origin.y = position.maxY + SquirrelTheme.offsetHeight }
    }
    if panelRect.maxY > screenRect.maxY { panelRect.origin.y = screenRect.maxY - panelRect.height }
    if panelRect.minY < screenRect.minY { panelRect.origin.y = screenRect.minY }

    return panelRect
  }

  // Keep the compact arrow's breathing room out of the expanded column budget.
  private func compactOverhead(theme: SquirrelTheme) -> CGFloat {
    2 * max(PanelMetrics.stripContentInset, theme.edgeInset.width) + PanelMetrics.chevronSize.width + PanelMetrics.chevronSpacing
  }

  /// Flow layout: the candidates are ONE ordered stream — page candidates that
  /// didn't fit the strip row, then the fetched continuation — packed greedily
  /// into rows of at most `PanelMetrics.maxColumns` cells by natural width. A cell wider than a
  /// whole row truncates to the row and takes it alone.
  func rows(theme: SquirrelTheme, width fullWidth: CGFloat, stripVisibleCount: Int,
            pageStart: Int, gridFetched: [String]) -> [[GridCell]] {
    let inset = PanelMetrics.stripContentInset
    let gap = PanelMetrics.gridGap
    let cellPad = theme.digitWidth + PanelMetrics.labelGap
    let rowW = fullWidth - inset * 2
    // Flat stream, engine order: the strip row's overflow first, then fetched.
    var flat: [(text: String, index: Int)] = []
    for i in stripVisibleCount..<candidates.count {
      flat.append((candidates[i], pageStart + i))
    }
    for (i, text) in gridFetched.enumerated() {
      flat.append((text, pageStart + candidates.count + i))
    }
    var rows: [[GridCell]] = []
    var cur: [GridCell] = []
    var curW: CGFloat = 0
    for item in flat {
      let content = NSAttributedString(string: item.text, attributes: theme.attrs)
      let wordWidth = content.size().width
      if wordWidth + cellPad > rowW {
        // Lone-wide cell: truncate to the row (keep the tail — raw input reads
        // right-to-left from the caret) and occupy the row alone.
        let display = truncatedTextTail(item.text, attrs: theme.attrs, maxWidth: rowW - cellPad)
        if !cur.isEmpty { rows.append(cur); cur = []; curW = 0 }
        rows.append([GridCell(content: display, globalIndex: item.index, width: display.size().width)])
        continue
      }
      if !cur.isEmpty && (cur.count == PanelMetrics.maxColumns || curW + gap + cellPad + wordWidth > rowW) {
        rows.append(cur); cur = []; curW = 0
      }
      curW += (cur.isEmpty ? 0 : gap) + cellPad + wordWidth
      cur.append(GridCell(content: content, globalIndex: item.index, width: wordWidth))
    }
    if !cur.isEmpty { rows.append(cur) }
    return rows
  }

  // MARK: Layout math

  static func flowOffsets(width: CGFloat, widths: [CGFloat], reserve: CGFloat) -> [CGFloat] {
    guard widths.count > 1 else { return widths.map { _ in 0 } }
    let occupied = widths.reduce(0, +) + reserve * CGFloat(widths.count)
    let gap = max(PanelMetrics.gridGap, (width - occupied) / CGFloat(widths.count - 1))
    var offset: CGFloat = 0
    return widths.map { wordWidth in
      defer { offset += reserve + wordWidth + gap }
      return offset
    }
  }

  // Measure all aligned rows together, including offscreen rows so scrolling
  // doesn't move the columns. Long-word rows keep their own flow spacing.
  static func columnOffsets(width: CGFloat, rows: [[CGFloat]], reserve: CGFloat, limit: CGFloat) -> [[CGFloat]] {
    var aligned = Set<Int>()
    var widest: [CGFloat] = []
    for (index, row) in rows.enumerated() where !row.isEmpty {
      guard row.allSatisfy({ $0 <= limit }) else { continue }
      var proposed = widest
      for (col, wordWidth) in row.enumerated() {
        if col == proposed.count {
          proposed.append(wordWidth)
        } else {
          proposed[col] = max(proposed[col], wordWidth)
        }
      }
      let needed = proposed.reduce(0, +) + CGFloat(proposed.count) * (reserve + PanelMetrics.gridGap) - PanelMetrics.gridGap
      guard needed <= width else { continue }
      widest = proposed
      aligned.insert(index)
    }

    // Aim for equal center spacing. Bound each position by the previous word
    // and the space needed for all remaining words, labels and minimum gaps.
    var starts = Array(repeating: CGFloat.zero, count: widest.count)
    if widest.count > 1, let first = widest.first, let last = widest.last {
      // Keep the seven-column rhythm even when only a partial row qualifies.
      let pitch = (width - reserve - (first + last) / 2) / CGFloat(PanelMetrics.maxColumns - 1)
      var remaining = widest.reduce(0, +) + CGFloat(widest.count) * (reserve + PanelMetrics.gridGap) - PanelMetrics.gridGap
      var minimum: CGFloat = 0
      for (col, wordWidth) in widest.enumerated() {
        let ideal = CGFloat(col) * pitch + (first - wordWidth) / 2
        starts[col] = max(minimum, min(ideal, width - remaining))
        let advance = wordWidth + reserve + PanelMetrics.gridGap
        remaining -= advance
        minimum = starts[col] + advance
      }
    }
    return rows.enumerated().map { index, row in
      guard aligned.contains(index) else { return flowOffsets(width: width, widths: row, reserve: reserve) }
      return row.indices.map { starts[$0] + (widest[$0] - row[$0]) / 2 }
    }
  }

  /// Keep the most recent input at the caret end, with a leading ellipsis.
  func truncatedTextTail(_ text: String, attrs: [NSAttributedString.Key: Any], maxWidth: CGFloat) -> NSAttributedString {
    let full = NSAttributedString(string: text, attributes: attrs)
    guard maxWidth.isFinite, full.size().width > maxWidth else { return full }
    var lower = 0, upper = text.count
    while lower < upper {
      let mid = (lower + upper + 1) / 2
      let trial = "…" + String(text.suffix(mid))
      if NSAttributedString(string: trial, attributes: attrs).size().width <= maxWidth {
        lower = mid
      } else {
        upper = mid - 1
      }
    }
    return NSAttributedString(string: "…" + String(text.suffix(lower)), attributes: attrs)
  }

  func expandedPanelWidth(theme: SquirrelTheme) -> CGFloat {
    let spaceRight = screenRect.maxX - (position.minX - theme.pagingOffset)
    return min(PanelMetrics.expandedWidth, max(PanelMetrics.minimumExpandedWidth, spaceRight))
  }

  func compactStripPack(theme: SquirrelTheme) -> StripPack {
    let spaceRight = screenRect.maxX - (position.minX - theme.pagingOffset)
    let budget = min(PanelMetrics.expandedWidth, screenRect.width * PanelMetrics.screenFraction, spaceRight)
    return packStrip(theme: theme, budget: budget, includeChevron: true)
  }

  func packStrip(theme: SquirrelTheme, budget: CGFloat, includeChevron: Bool) -> StripPack {
    var pack = StripPack(width: includeChevron ? compactOverhead(theme: theme) : PanelMetrics.stripContentInset * 2)
    if !preedit.isEmpty {
      let content = preeditCellContent(theme: theme)
      let width = content.size().width
      let cap = max(PanelMetrics.minimumSlot, budget - pack.width - PanelMetrics.minimumSlot)
      let display = width > cap ? preeditCellContent(theme: theme, cap: cap) : content
      pack.preedit = .init(content: display, width: min(width, cap))
      pack.width += min(width, cap) + PanelMetrics.preeditGap
    }
    let gap = includeChevron ? Self.collapsedGap(theme: theme) : PanelMetrics.gridGap
    let labelWidth = theme.digitWidth + PanelMetrics.labelGap
    for text in candidates.prefix(PanelMetrics.maxColumns) {
      let content = NSAttributedString(string: text, attributes: theme.attrs)
      let width = content.size().width
      let spacing = pack.cells.isEmpty ? 0 : gap
      let available = budget - pack.width - spacing - labelWidth
      if width > available {
        guard pack.cells.isEmpty else { break }
        let slot = max(PanelMetrics.minimumSlot, available)
        let display = truncatedTextTail(text, attrs: theme.attrs, maxWidth: slot)
        pack.cells.append(.init(content: display, width: slot))
        pack.width += labelWidth + min(width, slot)
        break
      }
      pack.cells.append(.init(content: content, width: width))
      pack.width += spacing + labelWidth + width
    }
    return pack
  }

  func preeditCellContent(theme: SquirrelTheme, cap: CGFloat? = nil) -> NSAttributedString {
    let text = truncatedTextTail(preedit, attrs: theme.preeditAttrs, maxWidth: cap ?? .infinity)
    // Selection offsets refer to the original, untruncated preedit.
    guard text.string == preedit, selRange.length > 0, selRange.upperBound <= text.length else { return text }
    let line = NSMutableAttributedString(attributedString: text)
    line.addAttributes(theme.preeditHighlightedAttrs, range: selRange)
    return line
  }

  /// Collapsed-mode inter-candidate gap: at least one full character wide.
  static func collapsedGap(theme: SquirrelTheme) -> CGFloat {
    max(PanelMetrics.minimumGap, ceil(theme.font.pointSize))
  }

  /// Measured height of a representative candidate line (font metrics alone overestimate
  /// because leading/descender reserves are never painted).
  func lineProbeHeight(theme: SquirrelTheme) -> CGFloat {
    NSAttributedString(string: "啊Ag1", attributes: theme.attrs).size().height
  }

  func stripLineHeight(theme: SquirrelTheme) -> CGFloat {
    // Compact strip: measured text height + 4pt breathing on each side. The pill adds
    // its own +2pt pad inside, leaving ~2pt clearance to the panel edge.
    ceil(lineProbeHeight(theme: theme)) + 2 * PanelMetrics.rowPadding
  }

}
