import AppKit

enum PanelMetrics {
  // Engine page size is independent of the visual column limit.
  static let maxColumns = 7
  static let gridVisibleRows = 4
  static let gridFetchCount = 150
  static let expandedWidth: CGFloat = 480
  static let minimumExpandedWidth: CGFloat = 200
  static let minimumSlot: CGFloat = 40
  static let screenFraction: CGFloat = 0.95
  static let chevronSize = NSSize(width: 16, height: 16)
  static let chevronSpacing: CGFloat = 16
  static let pillPadX: CGFloat = 7
  static let pillPadY: CGFloat = 2
  static let pillMargin: CGFloat = 2
  static let labelGap: CGFloat = 6
  static let digitScale: CGFloat = 0.875
  static let preeditGap: CGFloat = 10
  static let minimumGap: CGFloat = 12
  static let gridGap = pillPadX + 1
  static let stripContentInset = pillPadX + pillMargin
  static let rowPadding: CGFloat = 4

  static func alignmentLimit(fontSize: CGFloat) -> CGFloat {
    // Allow small differences in mixed Latin/CJK glyph widths.
    fontSize * 3 + 2
  }
}

enum PanelMotion {
  static let initialScale = 0.4
  static let popDuration = 0.10
  static let popCurve = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.45, 1)
  static let navigationDuration = 0.09
  static let highlightFraction = 0.55
  static let typingDuration = 0.12
  static let transitionDuration = 0.18
  static let chevronDuration = 0.15
  static let wrapTravel: CGFloat = 64
  static let wrapClearance: CGFloat = 16
  static let wrapBuffer: CGFloat = 8
  static let pagingOffset: CGFloat = 26
  static let pagingStiffness: CGFloat = 420
  static let pagingDamping: CGFloat = 32
  static let pagingCap = 0.22
  static let positionStiffness: CGFloat = 500
  static let positionDamping: CGFloat = 45
  static let widthStiffness: CGFloat = 400
  static let widthDamping: CGFloat = 40
  static let widthCap = 0.4
  static let heightStiffness: CGFloat = 350
  static let heightDamping: CGFloat = 38
  static let heightCap = 0.45
}
