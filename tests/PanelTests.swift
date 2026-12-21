import AppKit

@main
struct PanelTests {
  static let screen = NSRect(x: -1440, y: 40, width: 1440, height: 900)
  static let caret = NSRect(x: -1100, y: 500, width: 1, height: 18)

  static func main() {
    _ = NSApplication.shared
    let theme = SquirrelTheme()
    if CommandLine.arguments.contains("--benchmark") {
      benchmark(theme)
      return
    }
    checkPacking(theme)
    checkAlignment()
    checkEdges(theme)
    checkNavigation()
    checkRenderer(theme)
    checkGridReuse(theme)
    checkOptions()
    print("Panel: packing, alignment, edges, navigation, rendering and options passed")
  }

  static func layout(_ candidates: [String], at position: NSRect = caret, preedit: String = "") -> PanelLayout {
    PanelLayout(candidates: candidates, preedit: preedit, selRange: NSRange(location: 0, length: preedit.utf16.count),
                screenRect: screen, position: position)
  }

  static func checkPacking(_ theme: SquirrelTheme) {
    let tail = "👨‍👩‍👧‍👦"
    let long = String(repeating: "候选", count: 60) + tail
    let model = layout([long, "字", "两字", "三字词", "AAA级", "🙂", "末"])
    let extra = [long] + Array(repeating: "词", count: PanelMetrics.gridFetchCount - 1)
    for width: CGFloat in [200, 275, 480] {
      let strip = model.packStrip(theme: theme, budget: width, includeChevron: false)
      precondition(strip.cells.count == 1 && strip.width == width)
      let first = strip.cells[0]
      precondition(first.content.string.hasPrefix("…") && first.content.string.hasSuffix(tail))
      precondition(first.content.size().width <= first.width)
      let rows = model.rows(theme: theme, width: width, stripVisibleCount: 1, pageStart: 0, gridFetched: extra)
      let indices = rows.flatMap { $0.map(\.globalIndex) }
      precondition(indices == Array(1..<(model.candidates.count + extra.count)))
      precondition(indices.contains(143), "The measured yi tail must remain reachable at rank 144")
      precondition(rows.contains { $0.count == 1 && $0[0].globalIndex == 7 && $0[0].content.string.hasSuffix(tail) })
      for row in rows {
        precondition((1...7).contains(row.count))
        let labels = CGFloat(row.count) * (theme.digitWidth + PanelMetrics.labelGap)
        let gaps = CGFloat(row.count - 1) * PanelMetrics.gridGap
        precondition(row.reduce(0) { $0 + $1.width } + labels + gaps <= width - 2 * PanelMetrics.stripContentInset)
      }
    }
    let page = layout([long, "乙", "丙"])
    let start = PanelLayout.pageStart(page: 2, pageSize: 7)
    let rows = page.rows(theme: theme, width: 480, stripVisibleCount: 1, pageStart: start, gridFetched: [])
    precondition(rows.flatMap { $0.map(\.globalIndex) } == [15, 16])
    let short = layout(Array(repeating: "a", count: 9))
    precondition(short.packStrip(theme: theme, budget: 480, includeChevron: false).cells.count == 7)
    let composing = layout(["字"], preedit: String(repeating: "pin", count: 80))
    let packed = composing.packStrip(theme: theme, budget: 200, includeChevron: false)
    precondition(packed.preedit?.content.string.hasPrefix("…") == true && packed.cells.count == 1)
  }

  static func checkAlignment() {
    let limit = PanelMetrics.alignmentLimit(fontSize: 16)
    let short: [CGFloat] = [16, 16, 16, 16, 16, 16]
    let mixed: [CGFloat] = [50, 32, 16, 32, 16, 16, 16]
    let long: [CGFloat] = [51, 32, 16, 32, 16, 16, 16]
    let offsets = PanelLayout.columnOffsets(width: 462, rows: [mixed, short, long], reserve: 15, limit: limit)
    for col in short.indices {
      precondition(abs(offsets[0][col] + mixed[col] / 2 - offsets[1][col] - short[col] / 2) < 0.001)
    }
    precondition(offsets[1].last! + 16 + 15 < 420)
    precondition(offsets[2] == PanelLayout.flowOffsets(width: 462, widths: long, reserve: 15))
    precondition(offsets[1][0] == 17)
  }

  static func checkEdges(_ theme: SquirrelTheme) {
    let bottomRight = NSRect(x: -2, y: 105, width: 1, height: 18)
    let model = layout([String(repeating: "长", count: 80)], at: bottomRight)
    precondition(model.expandedPanelWidth(theme: theme) == 200)
    let compact = model.compactStripPack(theme: theme)
    precondition(compact.cells.count == 1 && compact.cells[0].width == 40)
    precondition(layout(["字"]).expandedPanelWidth(theme: theme) == 480)
    for height: CGFloat in [30, 60, 150] {
      let rect = NSRect(x: -2, y: 100 - height, width: 200, height: height)
      let placed = model.placed(rect, placementHeight: 150, vertical: false)
      precondition(placed.maxX == screen.maxX && placed.minY == bottomRight.maxY + SquirrelTheme.offsetHeight)
      precondition(screen.contains(placed))
    }
    let topLeft = NSRect(x: -1500, y: 900, width: 480, height: 80)
    let clamped = model.placed(topLeft, placementHeight: 80, vertical: false)
    precondition(clamped.minX == screen.minX && clamped.maxY == screen.maxY)
  }

  static func checkNavigation() {
    let counts = [1, 7, 3, 1, 5]
    let path = counts.indices.flatMap { row in (0..<counts[row]).map { (row, $0) } }
    for step in [-1, 1] {
      for (index, cell) in path.enumerated() {
        let result = PanelNavigation.horizontal(row: cell.0, col: cell.1, step: step, counts: counts)
        if path.indices.contains(index + step) {
          precondition(result?.row == path[index + step].0 && result?.col == path[index + step].1)
        } else {
          precondition(result == nil)
        }
      }
    }
    precondition(PanelNavigation.visibleColumn(3, count: 2) == 1)
    precondition(PanelNavigation.visibleColumn(1, count: 4) == 1)
    precondition(PanelNavigation.visibleColumn(0, count: 0) == nil)
    precondition(PanelNavigation.scrollOffset(for: 5, height: 30, viewport: 150, current: 0) == 30)
    precondition(PanelNavigation.scrollOffset(for: 1, height: 30, viewport: 150, current: 75) == 30)
  }

  static func checkOptions() {
    var options = GlobalOptions()
    options.configure(" emoji, ascii_punct, ,emoji,")
    precondition(options.names == ["emoji", "ascii_punct"])
    options.record("emoji", previous: true, current: false)
    options.record("ascii_punct", previous: false, current: true)
    options.configure("emoji,traditionalization")
    precondition(options.states == ["emoji": false])
    options.configure(nil)
    precondition(options.names.isEmpty && options.states.isEmpty)
  }

  static func window() -> NSWindow {
    NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 150), styleMask: .borderless, backing: .buffered, defer: false)
  }

  static func snapshot(count: Int, theme: SquirrelTheme, words: [String] = ["字"]) -> CandidateRenderer.Snapshot {
    let model = layout(Array(repeating: "字", count: 7))
    let strip = model.packStrip(theme: theme, budget: 480, includeChevron: false)
    let extra = (0..<(count - 7)).map { words[$0 % words.count] }
    let rows = model.rows(theme: theme, width: 480, stripVisibleCount: strip.cells.count, pageStart: 0, gridFetched: extra)
    return .init(strip: strip, rows: rows, expanded: true, transition: false)
  }

  static func checkRenderer(_ theme: SquirrelTheme) {
    let host = window()
    let renderer = CandidateRenderer()
    renderer.stripHeight = 30
    let model = snapshot(count: 7 + PanelMetrics.gridFetchCount, theme: theme)
    renderer.assemble(in: host, snapshot: model, selection: .init(row: 0, column: 0, horizontalStep: 0),
                      theme: theme, panelSize: host.frame.size)
    let strip = renderer.customRoot!.subviews[0]
    let cell = strip.subviews[0] as! CellView
    let digit = cell.digitLabel
    precondition(digit != nil && renderer.customHitTest(NSPoint(x: cell.frame.midX, y: 15))?.col == 0)
    renderer.refresh(.init(row: 0, column: 1, horizontalStep: 1), theme: theme)
    precondition(cell.digitLabel === digit)
    renderer.refresh(.init(row: 1, column: 0, horizontalStep: 1), theme: theme)
    precondition(cell.digitLabel == nil)
    renderer.ensureGridRowVisible(5)
    precondition(renderer.scrollOffset == 30)
    renderer.detach()
    precondition(renderer.customRoot == nil)
  }

  static func checkGridReuse(_ theme: SquirrelTheme) {
    let host = window()
    let renderer = CandidateRenderer()
    renderer.stripHeight = 30
    let full = snapshot(count: 7 + PanelMetrics.gridFetchCount, theme: theme)
    let short = snapshot(count: 9, theme: theme, words: ["换词", "新"])
    func render(_ model: CandidateRenderer.Snapshot, row: Int = 1) {
      renderer.assemble(in: host, snapshot: model, selection: .init(row: row, column: 0, horizontalStep: 0),
                        theme: theme, panelSize: host.frame.size)
    }
    func rows() -> [GridRowView] {
      renderer.customRoot!.subviews.flatMap { $0.subviews.compactMap { $0 as? GridRowView } }
    }

    render(full)
    let firstRow = rows()[0]
    let firstCell = firstRow.cells[0]
    let removed = firstRow.cells.last!
    renderer.refresh(.init(row: 1, column: 1, horizontalStep: 1), theme: theme)
    renderer.ensureGridRowVisible(6)
    render(short)
    precondition(rows().count == 1 && rows()[0] === firstRow && firstRow.cells[0] === firstCell)
    precondition(renderer.scrollOffset == 0 && removed.superview == nil && removed.digitLabel == nil)
    precondition(firstRow.cells.count == 2 && firstRow.subviews.count == 4)
    precondition(firstCell.content.string == "换词" && firstCell.frame.width == short.rows[0][0].width)
    let digit = firstRow.cells[1].digitLabel!
    let hit = renderer.customHitTest(NSPoint(x: digit.frame.midX + PanelMetrics.pillMargin, y: 45))
    precondition(hit?.row == 1 && hit?.col == 1)

    let collapsed = CandidateRenderer.Snapshot(strip: short.strip, rows: [], expanded: false, transition: true)
    render(collapsed, row: 0)
    precondition(firstCell.digitLabel == nil && firstCell.labelExtent == 0)
    render(full)
    RunLoop.main.run(until: Date().addingTimeInterval(PanelMotion.heightCap + 0.05))
    precondition(rows().count == full.rows.count && rows()[0] === firstRow)
    precondition(firstRow.cells[0] === firstCell && firstCell.content.string == "字")
    precondition(firstRow.cells[1].content === firstRow.cells[1].normalContent)
    for (row, items) in zip(rows(), full.rows) {
      precondition(row.cells.map(\.selectableIndex) == items.map { Optional($0.globalIndex) })
      precondition(row.subviews.count == items.count * (row === firstRow ? 2 : 1))
    }
    renderer.detach()
  }

  // Measure main-thread view updates with premeasured models. No visible
  // window, engine lookup, on-screen drawing or compositor time is included.
  static func benchmark(_ theme: SquirrelTheme) {
    let host = window()
    let renderer = CandidateRenderer()
    renderer.stripHeight = 30
    let maximum = 7 + PanelMetrics.gridFetchCount
    let mixed = [snapshot(count: maximum, theme: theme, words: ["声", "声音", "生活", "生成器", "🙂"]),
                 snapshot(count: 105, theme: theme, words: ["生活方式", "生成", "生", "生日快乐"]),
                 snapshot(count: 135, theme: theme, words: ["生", "声", "升"])]
    var scenarios = [7, 35, 127, maximum].map { ("\($0) candidates", [snapshot(count: $0, theme: theme)]) }
    scenarios.append(("mixed reflow", mixed))
    for (name, models) in scenarios {
      var times: [Double] = []
      for iteration in 0..<220 {
        let model = models[iteration % models.count]
        let start = CACurrentMediaTime()
        autoreleasepool {
          renderer.assemble(in: host, snapshot: model, selection: .init(row: 0, column: 0, horizontalStep: 0),
                            theme: theme, panelSize: host.frame.size)
          CATransaction.flush()
        }
        if iteration >= 20 { times.append((CACurrentMediaTime() - start) * 1000) }
      }
      times.sort()
      print(name, String(format: "P50 %.3f ms, P95 %.3f ms", times[99], times[189]))
    }
  }
}
