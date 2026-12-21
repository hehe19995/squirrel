import Foundation

/// Row zero is the strip. Rows may have different lengths; the list never wraps.
enum PanelNavigation {
  static func horizontal(row: Int, col: Int, step: Int, counts: [Int]) -> (row: Int, col: Int)? {
    guard counts.indices.contains(row), (0..<counts[row]).contains(col) else { return nil }
    let next = col + step
    if next >= 0 && next < counts[row] { return (row, next) }
    let adjacent = row + step
    guard counts.indices.contains(adjacent), counts[adjacent] > 0 else { return nil }
    return (adjacent, step > 0 ? 0 : counts[adjacent] - 1)
  }

  static func visibleColumn(_ column: Int, count: Int) -> Int? {
    guard count > 0 else { return nil }
    return min(max(column, 0), count - 1)
  }

  static func scrollOffset(for row: Int, height: CGFloat, viewport: CGFloat, current: CGFloat) -> CGFloat {
    let top = CGFloat(row) * height
    return min(top, max(current, top + height - viewport))
  }
}
