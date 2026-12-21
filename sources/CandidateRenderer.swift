import AppKit

/// Owns the transient AppKit hierarchy, including rows retained during collapse.
final class CandidateRenderer {
  private(set) var customRoot: NSView?
  private var stripRowView: NSView?
  private var gridRowViews: [GridRowView] = []
  private var gridClipView: NSView?
  private var chevronView: NSView?
  private let selectionPill = CALayer()
  private let exitingPill = CALayer()
  private var pillSelection: (row: Int, col: Int)?
  private weak var highlightedCell: CellView?
  private weak var numberedRow: NSView?
  private var pendingHighlight: DispatchWorkItem?
  private var gridGeneration = 0
  var stripHeight: CGFloat = 0
  var scrollOffset: CGFloat = 0

  private var selRow = 0
  private var selCol = 0
  private var horizontalStep = 0
  private var expanded = false

  func detach() {
    gridGeneration += 1
    customRoot?.removeFromSuperview()
    customRoot = nil
    stripRowView = nil
    clearPill()
    gridRowViews = []
    gridClipView = nil
    chevronView = nil
  }

  func scroll(by delta: CGFloat, rows: Int) {
    guard let clip = gridClipView else { return }
    let maxScroll = max(0, CGFloat(1 + rows) * stripHeight - clip.frame.height)
    scrollOffset = min(max(scrollOffset - delta, 0), maxScroll)
    applyScroll()
  }

  struct Snapshot {
    let strip: StripPack
    let rows: [[GridCell]]
    let expanded: Bool
    let transition: Bool
  }

  struct Selection {
    let row: Int
    let column: Int
    let horizontalStep: Int
  }
}

extension CandidateRenderer {
  func assemble(in window: NSWindow, snapshot: Snapshot, selection: Selection, theme: SquirrelTheme, panelSize: NSSize) {
    let stripPack = snapshot.strip
    let gridCells = snapshot.rows
    if expanded != snapshot.expanded { gridGeneration += 1 }
    expanded = snapshot.expanded
    let transition = snapshot.transition
    let frame = window.frame
    CATransaction.begin()
    CATransaction.setDisableActions(true)   // see resizeObserver: no implicit frame animations
    defer { CATransaction.commit() }
    guard let contentView = window.contentView else { return }
    // Layout geometry comes from the TARGET panel size, never from view.bounds:
    // during springs the SquirrelView is continuously resized to follow the window
    // (so the white panel edge and the wipe edge coincide), which would corrupt
    // any layout measurement read from it mid-flight.
    let bounds = NSRect(origin: .zero, size: panelSize)
    let stripW = bounds.width

    if customRoot == nil {
      let root = FlippedView(frame: bounds)
      root.wantsLayer = true
      contentView.addSubview(root)
      customRoot = root
    }
    guard let root = customRoot else { return }
    // One formula for all states (same as the resizeObserver): the root never
    // shrinks below the CURRENT window size, and its top edge is pinned to the
    // window's top edge in window-filled contentView coords (origin.y = winH - rootH).
    // Expand: root stays target-sized, hanging below the window for the reveal.
    // Collapse: root stays window-sized so the grid rows keep their positions
    // while the rising bottom edge wipes them. Steady state: both sizes agree.
    let rootW = max(bounds.width, frame.size.width)
    let rootH = max(bounds.height, frame.size.height)
    root.frame = NSRect(x: 0, y: frame.size.height - rootH, width: rootW, height: rootH)

    // ---- strip row ----
    let stripRow = stripRowView ?? FlippedView()
    if stripRow.superview == nil { root.addSubview(stripRow) }
    stripRow.frame = NSRect(x: 0, y: 0, width: stripW, height: stripHeight)
    stripRowView = stripRow

    // Capture current LEFT EDGES for the FLIP before rebuilding cells — always,
    // not only on expand/collapse: typing updates also re-layout the strip and
    // the pill/cells should glide rather than teleport. Track minX, not midX:
    // a cell's leading edge is flow-pinned, so when only its own text widened
    // the leading edge must stay put — a center-based slide would displace it
    // by Δw/2 and ease it back, a phantom left-edge wobble per keystroke.
    // Read the PRESENTATION frame (the in-flight visual position), not
    // frame.minX: on rapid typing a slide is often still mid-flight when the
    // cells are rebuilt, and measuring from the committed position would
    // restart each new slide from a further offset — a backward hop.
    let oldLefts = leadingEdges(in: stripRow)

    // A reused slot can now represent another candidate or theme. Do not let
    // the previous navigation's delayed color change paint the new content.
    pendingHighlight?.cancel()
    pendingHighlight = nil
    if numberedRow === stripRow { numberedRow = nil }
    stripRow.subviews.forEach { $0.removeFromSuperview() }
    let inset = PanelMetrics.stripContentInset
    var cursorX = inset
    if let item = stripPack.preedit {
      let cell = CellView()
      cell.content = item.content
      cell.selectableIndex = nil
      cell.frame = NSRect(x: cursorX, y: 0, width: item.width, height: stripHeight)
      stripRow.addSubview(cell)
      cursorX += cell.frame.width + PanelMetrics.preeditGap
    }
    let stripCount = stripPack.cells.count
    let reserve = theme.digitWidth + PanelMetrics.labelGap
    let widths = stripPack.cells.map(\.width)
    let minimumGap = PanelLayout.collapsedGap(theme: theme)
    let startX = cursorX
    var offsets: [[CGFloat]] = []
    if expanded {
      let gridWidths = gridCells.map { $0.map(\.width) }
      // A non-inline preedit leaves less space for the first row only.
      let rows = [stripPack.preedit == nil ? widths : []] + gridWidths
      offsets = PanelLayout.columnOffsets(width: stripW - 2 * inset, rows: rows, reserve: reserve,
                              limit: PanelMetrics.alignmentLimit(fontSize: theme.font.pointSize))
      if stripPack.preedit != nil {
        offsets[0] = PanelLayout.flowOffsets(width: stripW - inset - startX, widths: widths, reserve: reserve)
      }
    }
    var cellLefts: [Int: CGFloat] = [:]
    for i in 0..<stripCount {
      let cell = CellView()
      cell.selectableIndex = i
      // Labels are external sibling views (added by refreshGridSelection); the pill
      // still covers their zone via labelExtent. Strip shows labels only while the
      // pill is on the strip row.
      cell.normalContent = stripPack.cells[i].content
      cell.content = cell.normalContent
      // Capped cells keep the reserved slot width (not the truncated text width):
      // the panel stays pinned at the cap instead of collapsing below it.
      let cellWidth = widths[i]
      let left = expanded ? startX + offsets[0][i] : cursorX
      cell.frame = NSRect(x: left + reserve, y: 0,
                          width: cellWidth, height: stripHeight)
      cursorX = cell.frame.maxX + (i < stripCount - 1 ? minimumGap : 0)
      stripRow.addSubview(cell)
      cellLefts[i] = cell.frame.minX
    }

    updateChevron(in: stripRow, end: cursorX, width: bounds.width, transition: transition)
    updateGrid(snapshot: snapshot, offsets: offsets, reserve: reserve, bounds: bounds)
    let slideDuration = transition ? PanelMotion.transitionDuration : PanelMotion.typingDuration
    refresh(selection, theme: theme, slideDuration: slideDuration)
    slideStrip(stripRow, oldLefts: oldLefts, cellLefts: cellLefts, stripW: stripW, slideDuration: slideDuration)
  }

  private func leadingEdges(in stripRow: NSView) -> [Int: CGFloat] {
    var edges: [Int: CGFloat] = [:]
    for case let cell as CellView in stripRow.subviews {
      if let index = cell.selectableIndex {
        edges[index] = cell.layer?.presentation()?.frame.minX ?? cell.frame.minX
      }
    }
    return edges
  }

  private func updateChevron(in stripRow: NSView, end: CGFloat, width: CGFloat, transition: Bool) {
    if expanded {
      chevronView?.removeFromSuperview()
      chevronView = nil
    } else {
      let chevron = chevronView ?? ChevronView()
      let chevronX = (end + width - PanelMetrics.chevronSize.width) / 2
      chevron.frame = NSRect(x: chevronX, y: (stripHeight - PanelMetrics.chevronSize.height) / 2, width: PanelMetrics.chevronSize.width, height: PanelMetrics.chevronSize.height)
      if chevron.superview == nil {
        stripRow.addSubview(chevron)
        if transition {
          chevron.alphaValue = 0
          NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = PanelMotion.chevronDuration
            chevron.animator().alphaValue = 1
          }
        }
      }
      chevron.needsDisplay = true
      chevronView = chevron
    }

  }

  private func updateGrid(snapshot: Snapshot, offsets: [[CGFloat]], reserve: CGFloat, bounds: NSRect) {
    guard let root = customRoot, let stripRow = stripRowView else { return }
    let gridCells = snapshot.rows
    let stripW = bounds.width
    let inset = PanelMetrics.stripContentInset
    let transition = snapshot.transition
    // ---- grid rows (expanded only) ----
    if expanded && !gridCells.isEmpty {
      // Unified scrolling list: content row 0 is the strip, grid rows continue below,
      // all sharing one row pitch (stripHeight). scrollOffset scrolls EVERYTHING —
      // the strip row rides up and away like any other row. The clip spans the full
      // panel height; the strip lives outside the clip but is clipped by the root.
      root.layer?.masksToBounds = true
      let clip = gridClipView ?? FlippedView()
      clip.wantsLayer = true
      clip.layer?.masksToBounds = true
      let clipX = inset - PanelMetrics.pillPadX
      clip.frame = NSRect(x: clipX, y: 0, width: stripW - inset * 2 + PanelMetrics.pillPadX * 2, height: bounds.height)
      clip.alphaValue = 1   // reset in case a rapid collapse→expand interrupted the fade-out
      if clip.superview == nil { root.addSubview(clip) }
      gridClipView = clip

      // Recreate only the numbered row's labels after its new frames are set.
      clearDigitLabels()
      while gridRowViews.count > gridCells.count {
        gridRowViews.removeLast().removeFromSuperview()
      }
      let totalContentH = CGFloat(1 + gridCells.count) * stripHeight
      let maxScroll = max(0, totalContentH - bounds.height)
      scrollOffset = min(max(scrollOffset, 0), maxScroll)
      stripRow.frame = NSRect(x: 0, y: -scrollOffset, width: stripW, height: stripHeight)
      for (rowIdx, row) in gridCells.enumerated() {
        let rowView = rowIdx < gridRowViews.count ? gridRowViews[rowIdx] : GridRowView()
        let target = NSRect(x: 0, y: CGFloat(rowIdx + 1) * stripHeight - scrollOffset,
                            width: clip.frame.width, height: stripHeight)
        if rowView.frame != target { rowView.frame = target }
        rowView.update(row, offsets: offsets[rowIdx + 1], reserve: reserve)
        if rowView.superview == nil {
          clip.addSubview(rowView)
          gridRowViews.append(rowView)
        }
      }
    } else if !expanded && transition {
      // Collapsing: keep the rows at FULL opacity — the rising window bottom edge
      // wipes through them (roll-up blind). A fade-out here finishes long before the
      // height spring does, which is what produced the empty white flash.
      if let clip = gridClipView {
        // Retained rows keep their scrolled positions and can overlap the strip
        // zone — the strip must composite above them while they wipe away.
        root.addSubview(stripRow, positioned: .above, relativeTo: clip)
        let generation = gridGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + PanelMotion.heightCap) { [weak self] in
          guard let self, self.gridGeneration == generation else { return }
          self.gridClipView?.removeFromSuperview()
          self.gridClipView = nil
          self.gridRowViews = []
        }
      }
    } else {
      gridClipView?.removeFromSuperview()
      gridClipView = nil
      gridRowViews = []
    }
  }

  private func slideStrip(_ stripRow: NSView, oldLefts: [Int: CGFloat], cellLefts: [Int: CGFloat], stripW: CGFloat, slideDuration: CFTimeInterval) {
    // FLIP: slide each strip cell (AND its digit label — they move as one unit) from
    // its previous position to the new one. Runs for every rebuild — typing updates
    // get a quicker slide than expand/collapse. Edge guard: a cell whose slide path
    // ends or starts beyond the final strip width would read as "sliding in from
    // outside the container" — it appears in place instead of sliding.
    for case let cell as CellView in stripRow.subviews where !cell.isDigitLabel {
      guard let sel = cell.selectableIndex, let old = oldLefts[sel], let new = cellLefts[sel] else { continue }
      let deltaX = old - new
      if abs(deltaX) < 1 { continue }
      guard max(old, new) <= stripW else { continue }
      for target in [cell] + (cell.digitLabel.map { [$0] } ?? []) {
        target.wantsLayer = true   // must precede accessing .layer, otherwise it is nil
        guard let layer = target.layer else { continue }
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = deltaX
        slide.toValue = 0
        slide.duration = slideDuration
        slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
        slide.isRemovedOnCompletion = true
        layer.add(slide, forKey: "flipSlide")
        layer.transform = CATransform3DIdentity
      }
    }
  }

  // MARK: Hit testing & geometry

  private func candidateCells(in row: NSView) -> [CellView] {
    if let gridRow = row as? GridRowView { return gridRow.cells }
    return row.subviews.compactMap { subview in
      guard let cell = subview as? CellView, cell.selectableIndex != nil else { return nil }
      return cell
    }
  }

  private func clearDigitLabels() {
    guard let previous = numberedRow else { return }
    for cell in candidateCells(in: previous) {
      cell.digitLabel?.removeFromSuperview()
      cell.digitLabel = nil
      cell.labelExtent = 0
    }
    numberedRow = nil
  }

  private func syncDigitLabels(_ cells: [CellView], in row: NSView, theme: SquirrelTheme) {
    guard numberedRow !== row else { return }
    clearDigitLabels()
    numberedRow = row
    for (col, cell) in cells.enumerated() {
      cell.labelExtent = theme.digitWidth + PanelMetrics.labelGap
      let label = CellView()
      label.isDigitLabel = true
      label.normalContent = NSAttributedString(string: "\(col + 1)", attributes: theme.digitAttrs)
      label.content = label.normalContent
      label.frame = NSRect(x: cell.frame.minX - cell.labelExtent, y: 0, width: theme.digitWidth, height: stripHeight)
      row.addSubview(label)
      cell.digitLabel = label
    }
  }

  func clearPill() {
    pendingHighlight?.cancel()
    pendingHighlight = nil
    exitingPill.removeAllAnimations()
    exitingPill.removeFromSuperlayer()
    selectionPill.removeAllAnimations()
    selectionPill.removeFromSuperlayer()
    pillSelection = nil
  }

  private func animateRowWrap(from oldRow: Int, oldFrame: CGRect, into row: NSView) {
    let source: NSView?
    if oldRow == 0 {
      source = stripRowView
    } else {
      source = gridRowViews.indices.contains(oldRow - 1) ? gridRowViews[oldRow - 1] : nil
    }
    let forward = horizontalStep > 0
    // Give the outgoing pill time to reach its edge before the next one
    // appears. Bound the lead-in for sparse rows and interrupted slides.
    let clearance = source.map { forward ? $0.bounds.width - oldFrame.maxX : oldFrame.minX } ?? 0
    let leadIn = min(PanelMotion.wrapClearance, max(0, clearance)) + PanelMotion.wrapBuffer
    // A long candidate should fade near its edge rather than sweep across the row.
    func slide(_ layer: CALayer, distance: CGFloat, entering: Bool) {
      let travel = min(PanelMotion.wrapTravel, max(-PanelMotion.wrapTravel, distance)) + (entering ? (forward ? -leadIn : leadIn) : 0)
      let shift = CABasicAnimation(keyPath: "transform.translation.x")
      shift.fromValue = entering ? travel : 0
      shift.toValue = entering ? 0 : travel
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = entering ? 0 : 1
      fade.toValue = entering ? 1 : 0
      let group = CAAnimationGroup()
      group.animations = [shift, fade]
      group.duration = PanelMotion.navigationDuration
      group.timingFunction = CAMediaTimingFunction(name: .easeOut)
      layer.add(group, forKey: "rowWrap")
    }

    if let source {
      source.wantsLayer = true
      exitingPill.removeFromSuperlayer()
      exitingPill.backgroundColor = selectionPill.backgroundColor
      exitingPill.cornerRadius = selectionPill.cornerRadius
      exitingPill.frame = oldFrame
      exitingPill.zPosition = -1
      exitingPill.opacity = 0
      source.layer?.insertSublayer(exitingPill, at: 0)
      slide(exitingPill, distance: forward ? source.bounds.width - oldFrame.minX : -oldFrame.maxX, entering: false)
    }
    let frame = selectionPill.frame
    slide(selectionPill, distance: forward ? -frame.maxX : row.bounds.width - frame.minX, entering: true)
  }

  private func movePill(to cell: CellView, column: Int, theme: SquirrelTheme, slideDuration: CFTimeInterval) {
    guard let row = cell.superview, let color = theme.highlightedBackColor else {
      clearPill()
      return
    }
    row.wantsLayer = true
    let pill = cell.pillFrame(for: cell.content.size())
    let layer = selectionPill
    let previous = pillSelection
    let moving = previous.map { $0.row != selRow || $0.col != column } ?? false
    let visible = layer.presentation() ?? layer
    let oldFrame = visible.frame
    let oldX = visible.position.x + ((previous?.row ?? 0) == 0 ? 0 : PanelMetrics.pillMargin) - (selRow == 0 ? 0 : PanelMetrics.pillMargin)
    let oldWidth = visible.bounds.width
    // Reparent into the selected row so scrolling carries the pill with it.
    // Convert the previous position to this row's local layer coordinates.
    let rowDelta = CGFloat((previous?.row ?? selRow) - selRow) * stripHeight
    let target = row.convertToLayer(NSPoint(x: pill.minX, y: stripHeight / 2))
    let source = row.convertToLayer(NSPoint(x: 0, y: stripHeight / 2 + rowDelta))
    let oldY = visible.position.y + source.y - target.y
    if layer.superlayer !== row.layer {
      layer.removeFromSuperlayer()
      layer.anchorPoint = NSPoint(x: 0, y: 0.5)
      layer.zPosition = -1
      row.layer?.insertSublayer(layer, at: 0)
    }
    layer.backgroundColor = color.cgColor
    layer.cornerRadius = max(2, theme.hilitedCornerRadius)
    layer.position = target
    layer.bounds = NSRect(origin: .zero, size: pill.size)
    pillSelection = (selRow, column)
    guard let previous else { return }
    if moving {
      layer.removeAnimation(forKey: "rowWrap")
      exitingPill.removeFromSuperlayer()
    }
    if horizontalStep != 0 && selRow - previous.row == horizontalStep {
      layer.removeAllAnimations()
      animateRowWrap(from: previous.row, oldFrame: oldFrame, into: row)
      return
    }
    let duration = moving ? PanelMotion.navigationDuration : slideDuration
    for (key, from, destination) in [("position.x", oldX, target.x), ("position.y", oldY, target.y),
                            ("bounds.size.width", oldWidth, pill.width)] {
      layer.removeAnimation(forKey: key)
      guard abs(from - destination) > 0.5 else { continue }
      let animation = CABasicAnimation(keyPath: key)
      animation.fromValue = from
      animation.toValue = destination
      animation.duration = duration
      animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
      layer.add(animation, forKey: key)
    }
  }

  func refresh(_ selection: Selection, theme: SquirrelTheme, slideDuration: CFTimeInterval = PanelMotion.typingDuration) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)   // label frames must not implicitly animate
    defer { CATransaction.commit() }
    selRow = selection.row
    selCol = selection.column
    horizontalStep = selection.horizontalStep
    let gridRow = gridRowViews.indices.contains(selRow - 1) ? gridRowViews[selRow - 1] : nil
    guard let row = selRow == 0 ? stripRowView : gridRow else { clearPill(); return }
    let cells = candidateCells(in: row)
    let column = selCol
    let selected = cells.indices.contains(column) ? cells[column] : nil
    if highlightedCell !== selected {
      pendingHighlight?.cancel()
      pendingHighlight = nil
      highlightedCell?.setHighlighted(false, theme: theme)
      highlightedCell = selected
    }
    syncDigitLabels(cells, in: row, theme: theme)
    guard let selected else { clearPill(); return }
    if let previous = pillSelection, previous.row != selRow || previous.col != column {
      // Cancel the old color change if another key arrives before the pill.
      let change = DispatchWorkItem { [weak selected] in
        selected?.setHighlighted(true, theme: theme)
      }
      pendingHighlight = change
      DispatchQueue.main.asyncAfter(deadline: .now() + PanelMotion.navigationDuration * PanelMotion.highlightFraction, execute: change)
    } else {
      selected.setHighlighted(true, theme: theme)
    }
    movePill(to: selected, column: column, theme: theme, slideDuration: slideDuration)
  }

  func ensureGridRowVisible(_ row: Int) {
    guard row >= 0, let clip = gridClipView else { return }
    let previousOffset = scrollOffset
    scrollOffset = PanelNavigation.scrollOffset(for: row, height: stripHeight, viewport: clip.frame.height, current: scrollOffset)
    if previousOffset != scrollOffset { applyScroll() }
  }

  private func applyScroll() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    stripRowView?.frame = NSRect(x: stripRowView?.frame.origin.x ?? 0, y: -scrollOffset,
                                 width: stripRowView?.frame.width ?? 0, height: stripHeight)
    for (rowIdx, rowView) in gridRowViews.enumerated() {
      rowView.frame = NSRect(x: 0, y: CGFloat(rowIdx + 1) * stripHeight - scrollOffset,
                        width: rowView.frame.width, height: stripHeight)
    }
    CATransaction.commit()
  }

  /// Hit-test the custom strip/grid in view coords (flipped). Unified scrolling list:
  /// content row r occupies [r*stripHeight - scrollOffset, ...); row 0 is the strip.
  /// Returns (row, col): row -1 = chevron, row 0 = strip (col = engine page index), row >0 = grid (col = column).
  func customHitTest(_ point: NSPoint) -> (row: Int, col: Int)? {
    guard point.y >= 0, stripHeight > 0 else { return nil }
    let contentRow = Int((point.y + scrollOffset) / stripHeight)
    if contentRow == 0 {
      guard let stripRowView else { return nil }
      let localX = point.x - stripRowView.frame.minX
      let stripLocalY = point.y + scrollOffset
      if let chevron = chevronView, chevron.frame.contains(NSPoint(x: localX, y: stripLocalY)) {
        return (-1, -1)
      }
      return hitColumn(in: stripRowView, at: localX).map { (0, $0) }
    }
    guard expanded, let clip = gridClipView else { return nil }
    let rowIdx = contentRow - 1
    guard rowIdx < gridRowViews.count else { return nil }
    let localX = point.x - clip.frame.origin.x
    return hitColumn(in: gridRowViews[rowIdx], at: localX).map { (contentRow, $0) }
  }

  private func hitColumn(in row: NSView, at localX: CGFloat) -> Int? {
    candidateCells(in: row).firstIndex { $0.containsCandidate(x: localX) }
  }
}
