//
//  SquirrelPanel.swift
//  Squirrel
//
//  Created by Leo Liu on 5/10/24.
//

import AppKit

final class SquirrelPanel: NSPanel {
  private let view: SquirrelView
  private let back: NSView
  var inputController: SquirrelInputController?

  var position: NSRect
  private var screenRect: NSRect = .zero
  private var maxHeight: CGFloat = 0

  private var statusMessage: String = ""
  private var statusTimer: Timer?

  private var preedit: String = ""
  private var selRange: NSRange = .empty
  private var caretPos: Int = 0
  private var candidates: [String] = .init()
  private var comments: [String] = .init()
  private var labels: [String] = .init()
  private var index: Int = 0
  private var cursorIndex: Int = 0
  private var scrollDirection: CGVector = .zero
  private var scrollTime: Date = .distantPast
  private var page: Int = 0
  private var pageSize = 0
  // The last page can contain fewer candidates than the engine's page size.
  private var pageStart: Int { PanelLayout.pageStart(page: page, pageSize: pageSize) }
  private var lastPage: Bool = true
  private var pagingUp: Bool?
  private let frameAnimator = SpringPositionAnimator()

  // MARK: - Expanded candidate grid state
  private(set) var expanded = false
  private var gridFetched: [String] = []
  private var gridCells: [[GridCell]] = []
  private let renderer = CandidateRenderer()
  private var layout: PanelLayout {
    PanelLayout(candidates: candidates, preedit: preedit, selRange: selRange, screenRect: screenRect, position: position)
  }
  private var selection: CandidateRenderer.Selection {
    .init(row: selRow, column: selRow == 0 ? index : selCol, horizontalStep: horizontalStep)
  }
  private var stripHighlightRequest: (position: NSRect, theme: SquirrelTheme)?
  private var horizontalStep = 0
  private var stripPack = StripPack()
  private var stripVisibleCount: Int { stripPack.cells.count }
  private var chevronPressed = false
  private var selRow = 0   // 0 = strip row; 1... = grid rows
  private var selCol = 0
  private var expandTransitioning = false

  init(position: NSRect) {
    self.position = position
    self.view = SquirrelView(frame: position)
    self.back = Self.makeBackgroundView()
    super.init(contentRect: position, styleMask: .nonactivatingPanel, backing: .buffered, defer: true)
    self.level = .init(Int(CGShieldingWindowLevel()))
    self.hasShadow = true
    self.isOpaque = false
    self.backgroundColor = .clear
    back.wantsLayer = true
    back.layer?.mask = view.shape
    let contentView = NSView()
    contentView.wantsLayer = true
    view.textView.wantsLayer = true
    contentView.addSubview(back)
    contentView.addSubview(view)
    contentView.addSubview(view.textView)
    self.contentView = contentView
  }

  var linear: Bool {
    view.currentTheme.linear
  }
  var vertical: Bool {
    view.currentTheme.vertical
  }
  var inlinePreedit: Bool {
    view.currentTheme.inlinePreedit
  }
  var inlineCandidate: Bool {
    view.currentTheme.inlineCandidate
  }

  // swiftlint:disable:next cyclomatic_complexity
  override func sendEvent(_ event: NSEvent) {
    switch event.type {
    case .leftMouseDown:
      if linear && !vertical && !candidates.isEmpty {
        chevronPressed = false
        if let hit = renderer.customHitTest(mousePosition()) {
          if hit.row == -1 {
            chevronPressed = true
          } else if hit.row == 0 {
            self.index = hit.col
          } else {
            selRow = hit.row
            selCol = hit.col
            renderer.refresh(selection, theme: view.currentTheme)
          }
        }
        break
      }
      let (index, _, pagingUp) =  view.click(at: mousePosition())
      if let pagingUp {
        self.pagingUp = pagingUp
      } else {
        self.pagingUp = nil
      }
      if let index, index >= 0 && index < candidates.count {
        self.index = index
      }
    case .leftMouseUp:
      if linear && !vertical && !candidates.isEmpty {
        if let hit = renderer.customHitTest(mousePosition()) {
          if hit.row == -1 {
            if chevronPressed { setExpanded(true) }
          } else if hit.row == 0 {
            if hit.col == self.index { _ = inputController?.selectCandidate(hit.col) }
          } else {
            selRow = hit.row
            selCol = hit.col
            commitGridSelection()
          }
        }
        chevronPressed = false
        break
      }
      let (index, preeditIndex, pagingUp) = view.click(at: mousePosition())

      if let pagingUp, pagingUp == self.pagingUp {
        _ = inputController?.page(up: pagingUp)
      } else {
        self.pagingUp = nil
      }
      if let preeditIndex, preeditIndex >= 0 && preeditIndex < preedit.utf16.count {
        if preeditIndex < caretPos {
          _ = inputController?.moveCaret(forward: true)
        } else if preeditIndex > caretPos {
          _ = inputController?.moveCaret(forward: false)
        }
      }
      if let index, index == self.index && index >= 0 && index < candidates.count {
        _ = inputController?.selectCandidate(index)
      }
    case .mouseEntered:
      acceptsMouseMovedEvents = true
    case .mouseExited:
      acceptsMouseMovedEvents = false
      if cursorIndex != index {
        refreshPanel(highlighted: index)
      }
      pagingUp = nil
    case .mouseMoved:
      if linear && !vertical && !candidates.isEmpty {
        if let hit = renderer.customHitTest(mousePosition()) {
          if hit.row == 0 {
            if selRow != 0 || cursorIndex != hit.col {
              cursorIndex = hit.col
              self.index = hit.col
              selRow = 0
              renderer.refresh(selection, theme: view.currentTheme)
            }
          } else if hit.row > 0 && (selRow != hit.row || selCol != hit.col) {
            selRow = hit.row
            selCol = hit.col
            renderer.refresh(selection, theme: view.currentTheme)
          }
        }
        break
      }
      let (index, _, _) = view.click(at: mousePosition())
      if let index = index, cursorIndex != index && index >= 0 && index < candidates.count {
        refreshPanel(highlighted: index)
      }
    case .scrollWheel:
      if expanded && linear && !vertical {
        // Scroll the unified list (strip row included) instead of paging when expanded.
        renderer.scroll(by: event.scrollingDeltaY, rows: gridCells.count)
        break
      }
      if event.phase == .began {
        scrollDirection = .zero
      } else if event.phase == .ended || (event.phase == .init(rawValue: 0) && event.momentumPhase != .init(rawValue: 0)) {
        if abs(scrollDirection.dx) > abs(scrollDirection.dy) && abs(scrollDirection.dx) > 10 {
          _ = inputController?.page(up: (scrollDirection.dx < 0) == vertical)
        } else if abs(scrollDirection.dx) < abs(scrollDirection.dy) && abs(scrollDirection.dy) > 10 {
          _ = inputController?.page(up: scrollDirection.dy > 0)
        }
        scrollDirection = .zero
      } else if event.phase == .init(rawValue: 0) && event.momentumPhase == .init(rawValue: 0) {
        if scrollTime.timeIntervalSinceNow < -1 {
          scrollDirection = .zero
        }
        scrollTime = .now
        if (scrollDirection.dy >= 0 && event.scrollingDeltaY > 0) || (scrollDirection.dy <= 0 && event.scrollingDeltaY < 0) {
          scrollDirection.dy += event.scrollingDeltaY
        } else {
          scrollDirection = .zero
        }
        if abs(scrollDirection.dy) > 10 {
          _ = inputController?.page(up: scrollDirection.dy > 0)
          scrollDirection = .zero
        }
      } else {
        scrollDirection.dx += event.scrollingDeltaX
        scrollDirection.dy += event.scrollingDeltaY
      }
    default:
      break
    }
    super.sendEvent(event)
  }

  func hide() {
    renderer.clearPill()
    statusTimer?.invalidate()
    statusTimer = nil
    frameAnimator.stop()
    orderOut(nil)
    maxHeight = 0
    expanded = false
    selRow = 0
    selCol = 0
  }

  // swiftlint:disable:next function_parameter_count
  func update(preedit: String, selRange: NSRange, caretPos: Int, candidates: [String], comments: [String], labels: [String], highlighted index: Int, page: Int, pageSize: Int, lastPage: Bool) {
    // Ordinary typing can change later pages even if the visible candidates match.
    // Only reuse the grid during a synchronous highlight-only request.
    if let request = stripHighlightRequest, isVisible, request.position == position,
       request.theme === view.currentTheme, stripPack.cells.indices.contains(index),
       self.page == page, self.pageSize == pageSize, self.lastPage == lastPage,
       self.preedit == preedit, self.selRange == selRange, self.caretPos == caretPos,
       self.candidates == candidates, self.comments == comments, self.labels == labels {
      self.index = index
      cursorIndex = index
      moveSelection(row: 0, col: index)
      return
    }
    let previousPage = self.page
    self.preedit = preedit
    self.selRange = selRange
    self.caretPos = caretPos
    self.candidates = candidates.map { $0.precomposedStringWithCanonicalMapping }
    self.comments = comments.map { $0.precomposedStringWithCanonicalMapping }
    self.labels = labels
    self.index = index
    self.page = page
    self.pageSize = pageSize
    self.lastPage = lastPage
    selRow = 0
    selCol = 0
    renderer.scrollOffset = 0
    refreshPanel(highlighted: index, previousPage: previousPage)
  }

  // Local hover and expansion changes reuse the current engine snapshot.
  private func refreshPanel(highlighted index: Int, previousPage: Int? = nil, prepared: StripPack? = nil) {
    cursorIndex = index

    if !candidates.isEmpty || !preedit.isEmpty {
      statusMessage = ""
      statusTimer?.invalidate()
      statusTimer = nil
    } else {
      if !statusMessage.isEmpty {
        show(status: statusMessage)
        statusMessage = ""
      } else if statusTimer == nil {
        hide()
      }
      return
    }

    currentScreen()
    let customStrip = linear && !vertical && !candidates.isEmpty
    if customStrip && expanded && !lastPage, let inputController {
      gridFetched = inputController.fetchCandidates(from: pageStart + candidates.count, count: PanelMetrics.gridFetchCount)
    } else {
      gridFetched = []
    }

    view.suppressPills = customStrip
    // A separate preedit background still needs TextKit's line geometry.
    if customStrip && (preedit.isEmpty || view.currentTheme.preeditBackgroundColor == nil) {
      view.drawView(candidateRanges: [], hilightedIndex: -1, preeditRange: .empty,
                    highlightedPreeditRange: .empty, canPageUp: false, canPageDown: false)
    } else {
      PanelTextKit(view: view, inputController: inputController, candidates: candidates, labels: labels, comments: comments,
                   preedit: preedit, selRange: selRange, page: page, lastPage: lastPage, screenRect: screenRect)
        .prepare(highlighted: index, customStrip: customStrip, textWidth: maxTextWidth())
    }
    if let previousPage, page != previousPage && isVisible {
      PanelAnimation.slideContent(view, linear: linear, forward: page > previousPage)
    }
    show(customStrip: customStrip, prepared: prepared)
  }

  func updateStatus(long longMessage: String, short shortMessage: String) {
    let theme = view.currentTheme
    switch theme.statusMessageType {
    case .mix:
      statusMessage = shortMessage.isEmpty ? longMessage : shortMessage
    case .long:
      statusMessage = longMessage
    case .short:
      if !shortMessage.isEmpty {
        statusMessage = shortMessage
      } else if let initial = longMessage.first {
        statusMessage = String(initial)
      } else {
        statusMessage = ""
      }
    }
  }

  func load(config: SquirrelConfig, forDarkMode isDark: Bool) {
    if isDark {
      view.darkTheme = SquirrelTheme()
      view.darkTheme.load(config: config, dark: true)
    } else {
      view.lightTheme = SquirrelTheme()
      view.lightTheme.load(config: config, dark: isDark)
    }
  }
}

private extension SquirrelPanel {
  func mousePosition() -> NSPoint {
    var point = NSEvent.mouseLocation
    point = self.convertPoint(fromScreen: point)
    return view.convert(point, from: nil)
  }

  func currentScreen() {
    if let screen = NSScreen.main {
      screenRect = screen.frame
    }
    for screen in NSScreen.screens where screen.frame.contains(position.origin) {
      screenRect = screen.frame
      break
    }
  }

  func maxTextWidth() -> CGFloat {
    let theme = view.currentTheme
    let font: NSFont = theme.font
    let fontScale = font.pointSize / 12
    let textWidthRatio = min(1, 1 / (vertical ? 4 : 3) + fontScale / 12)
    let maxWidth = if vertical {
      screenRect.height * textWidthRatio - theme.edgeInset.height * 2
    } else {
      screenRect.width * textWidthRatio - theme.edgeInset.width * 2
    }
    return maxWidth
  }

  // swiftlint:disable:next cyclomatic_complexity
  private func show(customStrip: Bool = false, prepared: StripPack? = nil) {
    let theme = view.currentTheme
    if theme.native || view.darkTheme.available {
      self.appearance = NSApp.effectiveAppearance
    } else {
      // user configured only a light theme, set window appearance to light.
      self.appearance = NSAppearance(named: .aqua)
    }

    let needsTextLayout = !customStrip || view.preeditRange.length > 0
    var textWidth: CGFloat = 0
    var contentRect = NSRect.zero
    if needsTextLayout {
      view.textView.textContainerInset = theme.edgeInset
      textWidth = maxTextWidth()
      view.textContainer.size = NSSize(width: textWidth, height: .greatestFiniteMagnitude)
      // Do not let NSTextView shrink the container to the current view width.
      view.textContainer.widthTracksTextView = false
      view.textContainer.heightTracksTextView = false
      view.textLayoutManager.ensureLayout(for: view.textLayoutManager.documentRange)
      view.textView.bounds.origin = .zero
      if !customStrip { contentRect = view.contentRect }
    }

    var naturalPanelSize = NSSize.zero
    if customStrip {
      renderer.stripHeight = layout.stripLineHeight(theme: theme)
      if expanded {
        let targetW = layout.expandedPanelWidth(theme: theme)
        stripPack = prepared ?? layout.packStrip(theme: theme, budget: targetW, includeChevron: false)
        gridCells = layout.rows(theme: theme, width: targetW, stripVisibleCount: stripVisibleCount,
                               pageStart: pageStart, gridFetched: gridFetched)
        if selRow > 0 {
          selRow = min(selRow, gridCells.count)
          selCol = selRow == 0 ? 0 : min(selCol, gridCells[selRow - 1].count - 1)
        }
        naturalPanelSize.width = targetW
        // Unified scrolling list: visible window = strip row + up to 4 grid rows, one pitch.
        naturalPanelSize.height = renderer.stripHeight * CGFloat(1 + min(gridCells.count, PanelMetrics.gridVisibleRows))
      } else {
        stripPack = prepared ?? layout.compactStripPack(theme: theme)
        naturalPanelSize.width = stripPack.width
        naturalPanelSize.height = renderer.stripHeight
      }
    } else if vertical {
      naturalPanelSize.width = contentRect.height + theme.edgeInset.height * 2
      naturalPanelSize.height = contentRect.width + theme.edgeInset.width * 2 + theme.pagingOffset
    } else {
      naturalPanelSize.width = contentRect.width + theme.edgeInset.width * 2 + theme.pagingOffset
      naturalPanelSize.height = contentRect.height + theme.edgeInset.height * 2
    }

    let maxAllowedWidth = screenRect.width * PanelMetrics.screenFraction
    let maxAllowedHeight = screenRect.height * PanelMetrics.screenFraction

    let requiresFullScreen = naturalPanelSize.width > maxAllowedWidth || naturalPanelSize.height > maxAllowedHeight

    if requiresFullScreen && !customStrip {
      // Expand line length before fullscreen scaling to avoid wasting screen space on narrow text.
      let area = contentRect.width * contentRect.height
      let screenRatio = maxAllowedWidth / maxAllowedHeight

      let optimalTextWidth: CGFloat
      if vertical {
        // Width = screen height in vertical mode
        optimalTextWidth = sqrt(area / screenRatio)
      } else {
        optimalTextWidth = sqrt(area * screenRatio)
      }

      // If there's extra room for text, tighten the layout
      if optimalTextWidth > textWidth {
        textWidth = optimalTextWidth
        view.textContainer.size = NSSize(width: textWidth, height: .greatestFiniteMagnitude)
        view.textLayoutManager.ensureLayout(for: view.textLayoutManager.documentRange)

        contentRect = view.contentRect

        if vertical {
          naturalPanelSize.width = contentRect.height + theme.edgeInset.height * 2
          naturalPanelSize.height = contentRect.width + theme.edgeInset.width * 2 + theme.pagingOffset
        } else {
          naturalPanelSize.width = contentRect.width + theme.edgeInset.width * 2 + theme.pagingOffset
          naturalPanelSize.height = contentRect.height + theme.edgeInset.height * 2
        }
      }
    }

    var panelRect = NSRect.zero

    if requiresFullScreen {
      let scaleX = maxAllowedWidth / naturalPanelSize.width
      let scaleY = maxAllowedHeight / naturalPanelSize.height
      let scale = min(scaleX, scaleY)

      panelRect.size = NSSize(width: naturalPanelSize.width * scale, height: naturalPanelSize.height * scale)

      panelRect.origin = NSPoint(
        x: screenRect.minX + (screenRect.width - panelRect.width) / 2,
        y: screenRect.minY + (screenRect.height - panelRect.height) / 2
      )

      maxHeight = 0
    } else {
      if theme.memorizeSize && (vertical && position.midY / screenRect.height < 0.5) ||
          (vertical && position.minX + max(contentRect.width, maxHeight) + theme.edgeInset.width * 2 > screenRect.maxX) {
        if contentRect.width >= maxHeight {
          maxHeight = contentRect.width
        } else {
          contentRect.size.width = maxHeight
          if vertical {
            naturalPanelSize.height = contentRect.width + theme.edgeInset.width * 2 + theme.pagingOffset
          } else {
            naturalPanelSize.width = contentRect.width + theme.edgeInset.width * 2 + theme.pagingOffset
          }
        }
      }

      panelRect.size = naturalPanelSize

      if vertical {
        // Anchor vertical panels on one side of the cursor to avoid jumping while typing.
        if position.midY / screenRect.height >= 0.5 {
          panelRect.origin.y = position.minY - SquirrelTheme.offsetHeight - panelRect.height + theme.pagingOffset
        } else {
          panelRect.origin.y = position.maxY + SquirrelTheme.offsetHeight
        }
        panelRect.origin.x = position.minX - panelRect.width - SquirrelTheme.offsetHeight
        if view.preeditRange.length > 0, let preeditTextRange = view.convert(range: view.preeditRange) {
          let preeditRect = view.contentRect(range: preeditTextRange)
          panelRect.origin.x += preeditRect.height + theme.edgeInset.width
        }
      } else {
        panelRect.origin = NSPoint(x: position.minX - theme.pagingOffset, y: position.minY - SquirrelTheme.offsetHeight - panelRect.height)
      }

      // Choose a side for the whole expanded viewport, not the current result count.
      let placementHeight = customStrip && expanded
        ? renderer.stripHeight * CGFloat(1 + PanelMetrics.gridVisibleRows) : panelRect.height
      panelRect = layout.placed(panelRect, placementHeight: placementHeight, vertical: vertical)
    }

    if isVisible {
      let animateHeight = customStrip && !requiresFullScreen
      if !animateHeight && frame.size.height != panelRect.size.height {
        var instant = frame
        instant.origin.y += instant.size.height - panelRect.size.height   // pin the top edge
        instant.size.height = panelRect.size.height
        self.setFrame(instant, display: true)
      }
      frameAnimator.animate(window: self, to: panelRect.origin, width: panelRect.size.width,
                            height: animateHeight ? panelRect.height : nil,
                            anchorBottom: animateHeight && panelRect.minY >= position.maxY)
    } else {
      frameAnimator.stop()
      self.setFrame(panelRect, display: true)
    }

    layoutSubviews(theme: theme, naturalPanelSize: naturalPanelSize, needsTextLayout: needsTextLayout,
                   customStrip: customStrip, requiresFullScreen: requiresFullScreen)
    // Keep transition timing across re-entrant updates until the spring settles.
    frameAnimator.onSettle = { [weak self] in
      self?.expandTransitioning = false
    }

    alphaValue = theme.alpha
    invalidateShadow()
    let wasVisible = isVisible
    orderFront(nil)
    if !wasVisible {
      PanelAnimation.popIn(contentView)
    }
  }

  private func layoutSubviews(theme: SquirrelTheme, naturalPanelSize: NSSize, needsTextLayout: Bool,
                              customStrip: Bool, requiresFullScreen: Bool) {
    // NSWindow resets contentView on resize. Pin the strip root, not the content view.
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    contentView!.frame = NSRect(origin: .zero, size: frame.size)
    // In custom-strip mode the bounds must match the frame: a bounds≠frame size
    // would scale every subview's coordinates. Legacy TextKit mode needs the
    // natural-size bounds as its layout space.
    if customStrip {
      contentView!.bounds = NSRect(origin: .zero, size: frame.size)
    } else {
      contentView!.bounds = NSRect(origin: .zero, size: naturalPanelSize)
    }

    if vertical {
      contentView!.boundsRotation = -90
      contentView!.setBoundsOrigin(NSPoint(x: 0, y: naturalPanelSize.width))
    } else {
      contentView!.boundsRotation = 0
      contentView!.setBoundsOrigin(.zero)
    }

    // Subviews must read the post-rotation bounds; Cocoa adjusts the origin and swaps dimensions in vertical mode.
    let subviewFrame = contentView!.bounds
    view.frame = subviewFrame

    if needsTextLayout {
      view.textView.boundsRotation = 0
      view.textView.setBoundsOrigin(.zero)
      var textFrame = subviewFrame
      textFrame.size.width -= theme.pagingOffset
      textFrame.origin.x += theme.pagingOffset
      view.textView.frame = textFrame
    }

    if theme.translucency {
      var backFrame = subviewFrame
      backFrame.size.width += theme.pagingOffset
      back.frame = backFrame
      back.appearance = NSApp.effectiveAppearance
      back.isHidden = false
    } else {
      back.isHidden = true
    }
    CATransaction.commit()

    // Unified custom strip assembly (horizontal mode); legacy TextKit rendering elsewhere.
    if customStrip {
      view.textView.isHidden = true
      let snapshot = CandidateRenderer.Snapshot(strip: stripPack, rows: gridCells, expanded: expanded, transition: expandTransitioning)
      renderer.assemble(in: self, snapshot: snapshot, selection: selection, theme: theme, panelSize: naturalPanelSize)
      // view.frame was just set to the (window-sized) subviewFrame above; keep
      // bounds matching it — any bounds≠frame mismatch scales the drawing.
      view.bounds = NSRect(origin: .zero, size: view.frame.size)
      let targetSize = naturalPanelSize
      if requiresFullScreen {
        frameAnimator.resizeObserver = nil
      } else {
        frameAnimator.resizeObserver = { [weak self] size in
          guard let self, self.contentView != nil else { return }
          // The animator commits these changes and setFrame in one transaction.
          if let root = self.renderer.customRoot {
            // Pin the rows to the top and let the window reveal or clip them.
            let rootW = max(size.width, targetSize.width)
            let rootH = max(size.height, targetSize.height)
            root.frame = NSRect(x: 0, y: size.height - rootH, width: rootW, height: rootH)
          }
          // Keep the background at the current window size without scaling.
          self.view.frame = NSRect(origin: .zero, size: size)
          self.view.bounds = NSRect(origin: .zero, size: size)
          self.view.needsDisplay = true
        }
      }
    } else {
      view.textView.isHidden = false
      renderer.detach()
      frameAnimator.resizeObserver = nil
    }
  }

  func show(status message: String) {
    currentScreen()
    view.suppressPills = false
    let theme = view.currentTheme
    let text = NSMutableAttributedString(string: message, attributes: theme.attrs)
    text.addAttribute(.paragraphStyle, value: theme.paragraphStyle, range: NSRange(location: 0, length: text.length))
    view.textContentStorage.attributedString = text
    view.textView.setLayoutOrientation(vertical ? .vertical : .horizontal)
    view.drawView(candidateRanges: [NSRange(location: 0, length: text.length)], hilightedIndex: -1,
                  preeditRange: .empty, highlightedPreeditRange: .empty, canPageUp: false, canPageDown: false)
    show()

    statusTimer?.invalidate()
    statusTimer = Timer.scheduledTimer(withTimeInterval: SquirrelTheme.showStatusDuration, repeats: false) { _ in
      self.hide()
    }
  }

  static func makeBackgroundView() -> NSView {
    if #available(macOS 26.0, *) {
      let glassView = NSGlassEffectView()
      glassView.style = .regular
      return glassView
    } else {
      let visualEffectView = NSVisualEffectView()
      visualEffectView.blendingMode = .behindWindow
      visualEffectView.material = .hudWindow
      visualEffectView.state = .active
      return visualEffectView
    }
  }
}

extension SquirrelPanel {
  var gridKeysActive: Bool {
    linear && !vertical && isVisible && !candidates.isEmpty
  }

  // MARK: Toggle

  private enum ExpansionTarget { case current, below, next }

  private func setExpanded(_ shouldExpand: Bool, target: ExpansionTarget = .current) {
    guard linear && !vertical else { return }
    guard shouldExpand != expanded else { return }
    guard !candidates.isEmpty else { return }
    // Nothing to expand into: no fetched rows AND every page cell fits the strip.
    if shouldExpand && lastPage && stripVisibleCount >= candidates.count { return }
    expanded = shouldExpand
    // Select before assembly so opening via Down never paints a first-row stop.
    // buildGridModel clamps this against the newly packed rows.
    selRow = target == .below ? 1 : 0
    selCol = selRow == 1 ? max(0, index) : 0
    renderer.scrollOffset = 0
    expandTransitioning = true
    var prepared: StripPack?
    if target == .next {
      // Removing the chevron may bring the next candidate onto the first row.
      let next = stripVisibleCount
      currentScreen()
      let theme = view.currentTheme
      let pack = layout.packStrip(theme: theme, budget: layout.expandedPanelWidth(theme: theme), includeChevron: false)
      prepared = pack
      if next < pack.cells.count {
        if inputController?.highlightCandidateOnPage(next) == true { return }
      } else {
        selRow = 1
        selCol = next - pack.cells.count
      }
    } else if !shouldExpand {
      currentScreen()
      let pack = layout.compactStripPack(theme: view.currentTheme)
      prepared = pack
      let visible = pack.cells.count
      // Highlighting through Rime also refreshes the panel. Don't redraw with
      // the old index or let Space commit a candidate hidden by the chevron.
      if let fallback = PanelNavigation.visibleColumn(index, count: visible), fallback != index,
         inputController?.highlightCandidateOnPage(fallback) == true {
        return
      }
    }
    refreshPanel(highlighted: index, prepared: prepared)
  }

  // MARK: Keyboard navigation

  func gridKeyHorizontal(left: Bool) {
    // Keep direction through the synchronous Rime refresh when returning to row 0.
    horizontalStep = left ? -1 : 1
    defer { horizontalStep = 0 }
    let column = selRow == 0 ? index : selCol
    if !expanded && !left && column == stripVisibleCount - 1 {
      setExpanded(true, target: .next)
      return
    }
    let counts = [stripVisibleCount] + (expanded ? gridCells.map(\.count) : [])
    guard let next = PanelNavigation.horizontal(row: selRow, col: column, step: horizontalStep, counts: counts) else { return }
    moveSelection(row: next.row, col: next.col)
  }

  private func moveSelection(row: Int, col: Int) {
    if row == 0 && col != index {
      stripHighlightRequest = (position, view.currentTheme)
      defer { stripHighlightRequest = nil }
      _ = inputController?.highlightCandidateOnPage(col)
      return
    }
    selRow = row
    selCol = col
    // Commit the highlight and scroll together to avoid a frame outside the clip.
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    renderer.refresh(selection, theme: view.currentTheme)
    renderer.ensureGridRowVisible(selRow)
    CATransaction.commit()
  }

  func gridKeyDown() {
    if !expanded {
      setExpanded(true, target: .below)
      return
    }
    guard selRow < gridCells.count else { return }
    let column = selRow == 0 ? index : selCol
    moveSelection(row: selRow + 1, col: min(column, gridCells[selRow].count - 1))
  }

  func gridKeyUp() {
    if selRow == 0 {
      setExpanded(false)   // selection back at the strip row: ↑ collapses
      return
    }
    let count = selRow == 1 ? stripVisibleCount : gridCells[selRow - 2].count
    guard let column = PanelNavigation.visibleColumn(selCol, count: count) else { return }
    moveSelection(row: selRow - 1, col: column)
  }

  var gridSelectionActive: Bool { selRow > 0 }

  func commitGridSelection() {
    selectGridColumn(selCol)
  }

  /// Digit key while the pill is inside the grid: commit column `col` of the selected row.
  func selectGridColumn(_ col: Int) {
    guard gridCells.indices.contains(selRow - 1), gridCells[selRow - 1].indices.contains(col) else { return }
    _ = inputController?.selectGlobalCandidate(gridCells[selRow - 1][col].globalIndex)
  }

}
