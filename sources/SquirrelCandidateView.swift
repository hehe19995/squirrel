import AppKit

/// Flipped-coordinate container (y grows downward, matching SquirrelView).
class FlippedView: NSView {
  override var isFlipped: Bool { true }
}

/// Slots belong to a visual row, not to a particular engine candidate.
/// Digit labels are siblings, so subview indices are not a reliable slot map.
final class GridRowView: FlippedView {
  private(set) var cells: [CellView] = []

  func update(_ items: [GridCell], offsets: [CGFloat], reserve: CGFloat) {
    while cells.count > items.count {
      cells.removeLast().removeFromSuperview()
    }
    for (column, item) in items.enumerated() {
      let cell: CellView
      if column < cells.count {
        cell = cells[column]
      } else {
        cell = CellView()
        cells.append(cell)
        addSubview(cell)
      }
      cell.selectableIndex = item.globalIndex
      cell.normalContent = item.content
      cell.content = item.content
      let left = PanelMetrics.pillPadX + offsets[column] + reserve
      let target = NSRect(x: left, y: 0, width: item.width, height: bounds.height)
      if cell.frame != target { cell.frame = target }
      cell.needsDisplay = true
    }
  }
}

/// Candidate, preedit or label text. The selection layer is shared across rows.
final class CellView: NSView {
  var content = NSAttributedString()
  var normalContent = NSAttributedString()
  var selectableIndex: Int?   // nil = preedit / digit label / decoration
  var isDigitLabel = false
  var labelExtent: CGFloat = 0   // width(+gap) of the external digit-label zone to the left; the pill covers it
  var digitLabel: CellView?   // text cell -> its sibling label view (for coupled FLIP animation)

  func setHighlighted(_ active: Bool, theme: SquirrelTheme) {
    content = active ? NSAttributedString(string: normalContent.string, attributes: theme.highlightedAttrs) : normalContent
    needsDisplay = true
    if let label = digitLabel {
      label.content = active ? NSAttributedString(string: label.normalContent.string, attributes: theme.highlightedDigitAttrs) : label.normalContent
      label.needsDisplay = true
    }
  }

  func pillFrame(for size: NSSize) -> NSRect {
    let height = size.height + 2 * PanelMetrics.pillPadY
    return NSRect(x: frame.minX - PanelMetrics.pillPadX - labelExtent,
                  y: (frame.height - height) / 2,
                  width: size.width + 2 * PanelMetrics.pillPadX + labelExtent, height: height)
  }

  func containsCandidate(x pointX: CGFloat) -> Bool {
    return pointX >= frame.minX - 5 - labelExtent && pointX <= frame.maxX + 5
  }

  override var isFlipped: Bool { true }

  override func draw(_ dirtyRect: NSRect) {
    let size = content.size()
    content.draw(at: NSPoint(x: 0, y: (frame.height - size.height) / 2))
  }
}

/// The expand chevron at the trailing end of the strip (collapsed mode only).
final class ChevronView: FlippedView {
  override func draw(_ dirtyRect: NSRect) {
    let path = NSBezierPath()
    path.move(to: NSPoint(x: 4, y: 5.2))
    path.line(to: NSPoint(x: 8, y: 10))
    path.line(to: NSPoint(x: 12, y: 5.2))
    path.lineWidth = 1.6
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    NSColor.secondaryLabelColor.setStroke()
    path.stroke()
  }
}
