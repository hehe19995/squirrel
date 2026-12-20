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
  private var lastPage: Bool = true
  private var pagingUp: Bool?
  private let frameAnimator = SpringPositionAnimator()

  // MARK: - Expanded candidate grid state
  private(set) var expanded = false
  private var gridFetched: [String] = []
  private var gridCells: [[GridCell]] = []
  private var customRoot: NSView?
  private var stripRowView: NSView?
  private var gridRowViews: [NSView] = []
  private var gridClipView: NSView?
  private var chevronView: NSView?
  private let selectionPill = CALayer()
  private let exitingPill = CALayer()
  private var pillSelection: (row: Int, col: Int)?
  private let navigationDuration: CFTimeInterval = 0.09
  private var horizontalStep = 0
  private var collapsedCaps: [Int: CGFloat] = [:]   // per-candidate fixed slots when the strip overflows (see packStrip)
  private var collapsedPreeditCap: CGFloat?
  private var stripVisibleCount = 0   // how many leading candidates fit row 0; the rest flow into the grid rows
  private var gridGeneration = 0
  private var chevronPressed = false
  private var stripHeight: CGFloat = 0
  private var gridRowHeight: CGFloat = 0   // == stripHeight: unified row pitch
  private let gridVisibleRows = 4
  private var scrollOffset: CGFloat = 0
  private var selRow = 0   // 0 = strip row; 1... = grid rows
  private var selCol = 0
  private var expandTransitioning = false
  private let expandedWidth: CGFloat = 480
  private let gridFetchCount = 120
  private let chevronSize = NSSize(width: 16, height: 16)
  private let chevronGap: CGFloat = 6
  private let pillPadX: CGFloat = 7   // horizontal outset of the highlight pill beyond its text
  private let pillMargin: CGFloat = 2   // pill edge -> panel edge, matching the vertical clearance
  private let labelGap: CGFloat = 6
  private let maxColumns = 7
  private var gridGap: CGFloat { pillPadX + 1 }

  private var stripContentInset: CGFloat { pillPadX + pillMargin }

  // Keep the compact arrow's breathing room out of the expanded column budget.
  private func compactOverhead(theme: SquirrelTheme) -> CGFloat {
    2 * max(stripContentInset, theme.edgeInset.width) + chevronSize.width + 16
  }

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
        if let hit = customHitTest(mousePosition()) {
          if hit.row == -1 {
            chevronPressed = true
          } else if hit.row == 0 {
            self.index = hit.col
          } else {
            selRow = hit.row
            selCol = hit.col
            refreshGridSelection()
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
        if let hit = customHitTest(mousePosition()) {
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
        update(preedit: preedit, selRange: selRange, caretPos: caretPos, candidates: candidates, comments: comments, labels: labels, highlighted: index, page: page, lastPage: lastPage, update: false)
      }
      pagingUp = nil
    case .mouseMoved:
      if linear && !vertical && !candidates.isEmpty {
        if let hit = customHitTest(mousePosition()) {
          if hit.row == 0 {
            if selRow != 0 || cursorIndex != hit.col {
              cursorIndex = hit.col
              self.index = hit.col
              selRow = 0
              refreshGridSelection()
            }
          } else if hit.row > 0 && (selRow != hit.row || selCol != hit.col) {
            selRow = hit.row
            selCol = hit.col
            refreshGridSelection()
          }
        }
        break
      }
      let (index, _, _) = view.click(at: mousePosition())
      if let index = index, cursorIndex != index && index >= 0 && index < candidates.count {
        update(preedit: preedit, selRange: selRange, caretPos: caretPos, candidates: candidates, comments: comments, labels: labels, highlighted: index, page: page, lastPage: lastPage, update: false)
      }
    case .scrollWheel:
      if expanded && linear && !vertical {
        // Scroll the unified list (strip row included) instead of paging when expanded.
        if let clip = gridClipView {
          let maxScroll = max(0, CGFloat(1 + gridCells.count) * stripHeight - clip.frame.height)
          scrollOffset = min(max(scrollOffset - event.scrollingDeltaY, 0), maxScroll)
          applyScroll()
        }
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
    clearPill()
    statusTimer?.invalidate()
    statusTimer = nil
    frameAnimator.stop()
    orderOut(nil)
    maxHeight = 0
    expanded = false
    selRow = 0
    selCol = 0
  }

  // swiftlint:disable:next cyclomatic_complexity function_parameter_count
  func update(preedit: String, selRange: NSRange, caretPos: Int, candidates: [String], comments: [String], labels: [String], highlighted index: Int, page: Int, lastPage: Bool, update: Bool) {
    let previousPage = self.page
    if update {
      self.preedit = preedit
      self.selRange = selRange
      self.caretPos = caretPos
      self.candidates = candidates.map { $0.precomposedStringWithCanonicalMapping }
      self.comments = comments
      self.labels = labels
      self.index = index
      self.page = page
      self.lastPage = lastPage
      // Real content changes (typing/paging) reset the grid selection and scroll back
      // to the top; highlight-only updates (update == false) preserve them.
      selRow = 0
      selCol = 0
      scrollOffset = 0
    }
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

    let theme = view.currentTheme
    currentScreen()

    let text = NSMutableAttributedString()
    let preeditRange: NSRange
    let highlightedPreeditRange: NSRange

    if !preedit.isEmpty {
      preeditRange = NSRange(location: 0, length: preedit.utf16.count)
      highlightedPreeditRange = selRange

      let line = NSMutableAttributedString(string: preedit)
      line.addAttributes(theme.preeditAttrs, range: preeditRange)
      line.addAttributes(theme.preeditHighlightedAttrs, range: selRange)
      text.append(line)

      text.addAttribute(.paragraphStyle, value: theme.preeditParagraphStyle, range: NSRange(location: 0, length: text.length))
      if !candidates.isEmpty {
        text.append(NSAttributedString(string: "\n", attributes: theme.preeditAttrs))
      }
    } else {
      preeditRange = .empty
      highlightedPreeditRange = .empty
    }

    var candidateRanges = [NSRange]()
    for i in 0..<candidates.count {
      let attrs = i == index ? theme.highlightedAttrs : theme.attrs
      let labelAttrs = i == index ? theme.labelHighlightedAttrs : theme.labelAttrs
      var commentAttrs = i == index ? theme.commentHighlightedAttrs : theme.commentAttrs

      let label = if theme.candidateFormat.contains(/\[label\]/) {
        if labels.count > 1 && i < labels.count {
          labels[i]
        } else if labels.count == 1 && i < labels.first!.count {
          String(labels.first![labels.first!.index(labels.first!.startIndex, offsetBy: i)])
        } else {
          "\(i+1)"
        }
      } else {
        ""
      }

      let candidate = candidates[i].precomposedStringWithCanonicalMapping
      let comment = comments[i].precomposedStringWithCanonicalMapping

      let line = NSMutableAttributedString(string: theme.candidateFormat, attributes: labelAttrs)
      let candidateText = NSMutableAttributedString(string: candidate, attributes: attrs)
      if candidate.count <= 5 {
        preventLineBreaks(in: candidateText)
      }
      // Apply semantic accent/warning colors only for non-highlighted rows
      if let inputController, !inputController.specialCommentIndices.isEmpty && i != index {
        if let accent = inputController.specialCommentIndices[.commentHighlight], accent.contains(i) {
          commentAttrs[.foregroundColor] = theme.accentCommentTextColor
        } else if let warning = inputController.specialCommentIndices[.commentWarning], warning.contains(i) {
          commentAttrs[.foregroundColor] = theme.warningCommentTextColor
        }
      }
      let labelText = NSAttributedString(string: label, attributes: labelAttrs)
      let commentText = NSAttributedString(string: comment, attributes: commentAttrs)
      replace(placeholder: "[label]", in: line, with: labelText)
      let labeledLine = line.copy() as! NSAttributedString
      replace(placeholder: "[candidate]", in: line, with: candidateText)
      replace(placeholder: "[comment]", in: line, with: commentText)

      if line.length <= 10 {
        preventLineBreaks(in: line)
      }

      let lineSeparator = NSAttributedString(string: linear ? "  " : "\n", attributes: attrs)
      if i > 0 {
        text.append(lineSeparator)
      }
      let str = lineSeparator.mutableCopy() as! NSMutableAttributedString
      if vertical {
        str.addAttribute(.verticalGlyphForm, value: 1, range: NSRange(location: 0, length: str.length))
      }
      view.separatorWidth = str.boundingRect(with: .zero).width

      let paragraphStyleCandidate = (i == 0 ? theme.firstParagraphStyle : theme.paragraphStyle).mutableCopy() as! NSMutableParagraphStyle
      if linear {
        paragraphStyleCandidate.paragraphSpacingBefore -= theme.linespace
        paragraphStyleCandidate.lineSpacing = theme.linespace
      }
      if !linear, let labelEnd = labeledLine.string.firstMatch(of: /\[(candidate|comment)\]/)?.range.lowerBound {
        let labelString = labeledLine.attributedSubstring(from: NSRange(location: 0, length: labelEnd.utf16Offset(in: labeledLine.string)))
        let labelWidth = labelString.boundingRect(with: .zero, options: [.usesLineFragmentOrigin]).width
        paragraphStyleCandidate.headIndent = labelWidth
      }
      line.addAttribute(.paragraphStyle, value: paragraphStyleCandidate, range: NSRange(location: 0, length: line.length))

      candidateRanges.append(NSRange(location: text.length, length: line.length))
      text.append(line)
    }

    // Expanded grid: stream the candidates after the current page (no session state mutation).
    if expanded && !candidates.isEmpty, let inputController {
      let pageSize = max(candidates.count, 1)
      let startIndex = page * pageSize + candidates.count
      gridFetched = inputController.fetchCandidates(from: startIndex, count: gridFetchCount)
    } else {
      gridFetched = []
    }

    view.textView.textContentStorage?.attributedString = text
    view.textView.setLayoutOrientation(vertical ? .vertical : .horizontal)

    // Force TextKit 2 layout before measuring wrapped text and highlight bounds.
    let textWidth = maxTextWidth()
    let maxTextHeight = vertical ? screenRect.width - theme.edgeInset.width * 2 : screenRect.height - theme.edgeInset.height * 2
    view.textContainer.size = NSSize(width: textWidth, height: maxTextHeight)
    view.textLayoutManager.ensureLayout(for: view.textLayoutManager.documentRange)

    // Keep very tall wrapped text from auto-scrolling past the first line.
    view.textView.scrollToBeginningOfDocument(nil)

    let customStripMode = linear && !vertical && !candidates.isEmpty
    view.suppressPills = customStripMode   // custom strip draws its own pills
    view.drawView(candidateRanges: candidateRanges, hilightedIndex: index, preeditRange: preeditRange, highlightedPreeditRange: highlightedPreeditRange,
                  canPageUp: customStripMode ? false : page > 0, canPageDown: customStripMode ? false : !lastPage)
    if update && page != previousPage && isVisible {
      slideContent(forward: page > previousPage)
    }
    show()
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
  func show() {
    currentScreen()
    let theme = view.currentTheme
    if theme.native || view.darkTheme.available {
      self.appearance = NSApp.effectiveAppearance
    } else {
      // user configured only a light theme, set window appearance to light.
      self.appearance = NSAppearance(named: .aqua)
    }

    view.textView.textContainerInset = theme.edgeInset

    var textWidth = maxTextWidth()
    // Measure natural text height before constraining the panel.
    view.textContainer.size = NSSize(width: textWidth, height: .greatestFiniteMagnitude)

    // Do not let NSTextView shrink the container to the current view width; it can loop or hide text.
    view.textContainer.widthTracksTextView = false
    view.textContainer.heightTracksTextView = false

    view.textLayoutManager.ensureLayout(for: view.textLayoutManager.documentRange)
    view.textView.bounds.origin = .zero

    var contentRect = view.contentRect

    // Compute the largest size possible for a giant panel
    var naturalPanelSize = NSSize.zero
    if vertical {
      naturalPanelSize.width = contentRect.height + theme.edgeInset.height * 2
      naturalPanelSize.height = contentRect.width + theme.edgeInset.width * 2 + theme.pagingOffset
    } else {
      naturalPanelSize.width = contentRect.width + theme.edgeInset.width * 2 + theme.pagingOffset
      naturalPanelSize.height = contentRect.height + theme.edgeInset.height * 2
    }

    // Horizontal mode: unified custom strip drives measurement directly (TextKit layout
    // only renders vertical mode / status messages now). Both modes share a width cap; the edge-flip
    // logic below uses the expanded target height (flip first, then expand).
    let customStrip = linear && !vertical && !candidates.isEmpty
    if customStrip {
      stripHeight = stripLineHeight(theme: theme)
      if expanded {
        let targetW = expandedPanelWidth(theme: theme)
        storeStripPack(packStrip(theme: theme, budget: targetW, includeChevron: false))
        buildGridModel(theme: theme, availWidth: targetW)
        naturalPanelSize.width = targetW
        // Unified scrolling list: visible window = strip row + up to 4 grid rows, one pitch.
        naturalPanelSize.height = stripHeight * CGFloat(1 + min(gridCells.count, gridVisibleRows))
      } else {
        storeStripPack(compactStripPack(theme: theme))
        naturalPanelSize.width = stripContentWidth(theme: theme)
        naturalPanelSize.height = stripHeight
      }
    }

    let maxAllowedWidth = screenRect.width * 0.95
    let maxAllowedHeight = screenRect.height * 0.95

    let requiresFullScreen = naturalPanelSize.width > maxAllowedWidth || naturalPanelSize.height > maxAllowedHeight

    if requiresFullScreen {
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

      if panelRect.maxX > screenRect.maxX { panelRect.origin.x = screenRect.maxX - panelRect.width }
      if panelRect.minX < screenRect.minX { panelRect.origin.x = screenRect.minX }
      // Choose a side for the whole expanded viewport, not the current result count.
      let placementHeight = customStrip && expanded
        ? stripHeight * CGFloat(1 + gridVisibleRows) : panelRect.height
      if panelRect.maxY - placementHeight < screenRect.minY {
        if vertical { panelRect.origin.y = screenRect.minY } else { panelRect.origin.y = position.maxY + SquirrelTheme.offsetHeight }
      }
      if panelRect.maxY > screenRect.maxY { panelRect.origin.y = screenRect.maxY - panelRect.height }
      if panelRect.minY < screenRect.minY { panelRect.origin.y = screenRect.minY }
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
      frameAnimator.snap(to: panelRect.origin, width: panelRect.size.width)
      self.setFrame(panelRect, display: true)
    }

    // Keep the window frame at the scaled physical size while drawing in natural coordinates through bounds.
    // Pin the content view's top edge to the window's CURRENT top edge at once:
    // the resizeObserver maintains this per tick, and if the first frame were
    // bottom-anchored the whole content would sit mispositioned for one frame
    // and then snap — the visible jump at the start of every expand/collapse.
    // The window FORCES contentView size+bounds to fill the window on every
    // setFrame (verified empirically) — it only preserves the origin. So the
    // content view is kept window-filled with a (0,0) origin permanently, and
    // all pinning math lives one level down in the root/overlay frames, computed
    // against the real window size. Fighting the forced resize per tick was the
    // uncontrolled mutation that produced the visible slides/jitter.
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

    view.textView.boundsRotation = 0
    view.textView.setBoundsOrigin(.zero)

    // Subviews must read the post-rotation bounds; Cocoa adjusts the origin and swaps dimensions in vertical mode.
    let subviewFrame = contentView!.bounds
    view.frame = subviewFrame

    var textFrame = subviewFrame
    textFrame.size.width -= theme.pagingOffset
    textFrame.origin.x += theme.pagingOffset
    view.textView.frame = textFrame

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
      assembleCustomUI(theme: theme, transition: expandTransitioning, panelSize: naturalPanelSize)
      // view.frame was just set to the (window-sized) subviewFrame above; keep
      // bounds matching it — any bounds≠frame mismatch scales the drawing.
      view.bounds = NSRect(origin: .zero, size: view.frame.size)
      let targetSize = naturalPanelSize
      if requiresFullScreen {
        frameAnimator.resizeObserver = nil
      } else {
        frameAnimator.resizeObserver = { [weak self] size in
          guard let self, self.contentView != nil else { return }
          // No CATransaction of our own here: the animator wraps this closure AND
          // window.setFrame in ONE disabled-actions transaction (see apply(frame:to:)),
          // so the layer commit and the window's new geometry are flushed together.
          // Split across a display refresh, the compositor pairs the previous
          // frame's window origin with the new layer height — the top edge then
          // trails by the per-tick height delta (the ~14px dip/rebound).
          // The content view is window-filled with a (0,0) origin — the window
          // itself maintains that on every resize, so there is nothing to pin at
          // that level. All transition geometry is handled one level down.
          if let root = self.customRoot {
            // The container never shrinks below the window: on expand it keeps the
            // target size so rows are revealed as the window grows; on collapse it
            // keeps the window size so the grid rows stay unclipped while the
            // bottom edge rises to wipe them. Its TOP edge is pinned to the
            // window's top edge: in window-filled contentView coords that is
            // y = winH, so origin.y = winH - rootH.
            let rootW = max(size.width, targetSize.width)
            let rootH = max(size.height, targetSize.height)
            root.frame = NSRect(x: 0, y: size.height - rootH, width: rootW, height: rootH)
          }
          // The white panel follows the WINDOW: the SquirrelView draws the
          // background inside its own bounds, so it is resized to fill the window
          // every tick — the visible panel edge and the wipe edge coincide.
          // Bounds size == frame size keeps the drawing scale 1:1; the layout
          // never reads view.bounds (assembleCustomUI takes the target size
          // explicitly), so resizing it per tick is safe.
          let winW = size.width
          let winH = size.height
          self.view.frame = NSRect(x: 0, y: 0, width: winW, height: winH)
          self.view.bounds = NSRect(origin: .zero, size: NSSize(width: winW, height: winH))
          self.view.needsDisplay = true
        }
      }
    } else {
      view.textView.isHidden = false
      customRoot?.removeFromSuperview()
      customRoot = nil
      stripRowView = nil
      clearPill()
      gridRowViews = []
      gridClipView = nil
      chevronView = nil
      frameAnimator.resizeObserver = nil
    }

    // The transition state ends only when the spring settles — consuming it at the
    // end of show() let re-entrant updates mid-flight take the non-transition path
    // (instant height resize fighting the spring = the decaying oscillation).
    frameAnimator.onSettle = { [weak self] in
      self?.expandTransitioning = false
    }

    alphaValue = theme.alpha
    invalidateShadow()
    let wasVisible = isVisible
    orderFront(nil)
    if !wasVisible {
      popIn()
    }
    // voila!
  }

  func show(status message: String) {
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

  func replace(placeholder: String, in text: NSMutableAttributedString, with replacement: NSAttributedString) {
    let string = text.string
    for range in string.ranges(of: placeholder).reversed() {
      text.replaceCharacters(in: convert(range: range, in: string), with: replacement)
    }
  }

  func preventLineBreaks(in text: NSMutableAttributedString) {
    let string = text.string
    let range = convert(range: string.dropFirst().startIndex..<string.endIndex, in: string)
    text.addAttribute(.noBreak, value: true, range: range)
  }

  func convert(range: Range<String.Index>, in string: String) -> NSRange {
    let startPos = range.lowerBound.utf16Offset(in: string)
    let endPos = range.upperBound.utf16Offset(in: string)
    return NSRange(location: startPos, length: endPos - startPos)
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

// MARK: - Jelly spring animations

private extension SquirrelPanel {
  /// Pop-in with a spring wobble, anchored at the top-left corner (near the preedit).
  func popIn() {
    guard let layer = contentView?.layer else { return }
    let preservedFrame = layer.frame
    layer.anchorPoint = CGPoint(x: 0, y: 1)
    layer.frame = preservedFrame
    let pop = CASpringAnimation(keyPath: "transform.scale")
    pop.fromValue = 0.85
    pop.toValue = 1.0
    pop.mass = 1
    pop.stiffness = 400
    pop.damping = 20  // damping ratio 0.5 -> fast settle with a visible wobble
    pop.duration = min(pop.settlingDuration, 0.15)
    layer.add(pop, forKey: "jellyPop")
    layer.transform = CATransform3DIdentity
  }

  /// Slide candidate content in the paging direction with a spring settle.
  func slideContent(forward: Bool) {
    let offset: CGFloat = forward ? 26 : -26
    let keyPath = linear ? "transform.translation.x" : "transform.translation.y"
    for subview in [view, view.textView] {
      subview.wantsLayer = true
      guard let layer = subview.layer else { continue }
      let slide = CASpringAnimation(keyPath: keyPath)
      slide.fromValue = offset
      slide.toValue = 0
      slide.mass = 1
      slide.stiffness = 420
      slide.damping = 32
      slide.duration = min(slide.settlingDuration, 0.22)
      layer.add(slide, forKey: "jellySlide")
    }
  }
}

/// Spring-physics animator for window position, width and height (CADisplayLink-driven integration).
/// Track the edge nearest the caret independently of the height spring.
private final class SpringPositionAnimator: NSObject {
  private weak var window: NSWindow?
  private var displayLink: AnyObject?
  // Position channel (x + top edge y)
  private var targetX: CGFloat = 0
  private var currentX: CGFloat = 0
  private var velocityX: CGFloat = 0
  private var anchorBottom = false
  private var targetY: CGFloat = 0
  private var currentY: CGFloat = 0
  private var velocityY: CGFloat = 0
  private let stiffness: CGFloat = 500
  private let damping: CGFloat = 45  // ~critical damping: no overshoot wobble
  // Width channel (left edge pinned; right edge springs out)
  private var targetWidth: CGFloat = 0
  private var currentWidth: CGFloat = 0
  private var widthVelocity: CGFloat = 0
  private let widthStiffness: CGFloat = 400
  private let widthDamping: CGFloat = 40  // ~critical damping
  private var widthElapsed: CFTimeInterval = 0
  private let widthCap: CFTimeInterval = 0.4   // cap must exceed the natural settle time, otherwise the tail snaps dead
  // Height channel (top edge pinned; bottom edge springs down/up)
  private var targetHeight: CGFloat = 0
  private var currentHeight: CGFloat = 0
  private var heightVelocity: CGFloat = 0
  private let heightStiffness: CGFloat = 350
  private let heightDamping: CGFloat = 38  // ~critical damping
  private var heightElapsed: CFTimeInterval = 0
  private let heightCap: CFTimeInterval = 0.45
  private var heightAnimating = false
  private var lastTime: CFTimeInterval = 0
  /// Invoked after every frame mutation so the content/background can track the
  /// animated window size (otherwise the white panel resizes instantly while the
  /// window springs, which reads as a jump).
  var resizeObserver: ((NSSize) -> Void)?

  /// Fired when the display link stops (spring settled or snapped). The panel uses
  /// it to end the expand/collapse transition state — consuming it earlier corrupts
  /// re-entrant updates mid-flight (they instant-resize the window under the spring).
  var onSettle: (() -> Void)?

  func animate(window: NSWindow, to newTarget: CGPoint, width newWidth: CGFloat,
               height newHeight: CGFloat?, anchorBottom: Bool) {
    self.window = window
    targetX = newTarget.x
    if let h = newHeight {
      if !heightAnimating || h != targetHeight { heightElapsed = 0 }
      heightAnimating = true
      targetHeight = h
    } else {
      heightAnimating = false
      targetHeight = window.frame.size.height
      currentHeight = targetHeight
      heightVelocity = 0
    }
    if self.anchorBottom != anchorBottom {
      // Change coordinate systems without moving the in-flight window.
      currentY += anchorBottom ? -currentHeight : currentHeight
      velocityY += anchorBottom ? -heightVelocity : heightVelocity
      self.anchorBottom = anchorBottom
    }
    targetY = newTarget.y + (anchorBottom ? 0 : targetHeight)
    if newWidth != targetWidth { widthElapsed = 0 }
    targetWidth = newWidth
    if displayLink == nil {
      currentX = window.frame.origin.x
      velocityX = 0
      currentY = anchorBottom ? window.frame.minY : window.frame.maxY
      velocityY = 0
      currentWidth = window.frame.size.width
      widthVelocity = 0
      widthElapsed = 0
      currentHeight = window.frame.size.height
      heightVelocity = 0
      heightElapsed = 0
      lastTime = CACurrentMediaTime()
      if #available(macOS 14.0, *) {
        let link = (window.screen ?? NSScreen.main)?.displayLink(target: self, selector: #selector(step(_:)))
        link?.add(to: .main, forMode: .common)
        displayLink = link
      }
    }
    if displayLink == nil {
      // CADisplayLink unavailable: jump directly.
      var frame = window.frame
      frame.origin = newTarget
      frame.size.width = newWidth
      frame.size.height = targetHeight
      heightAnimating = false
      apply(frame: frame, to: window)
    }
  }

  /// Commit the inner-view layout and the window frame in ONE disabled-actions
  /// CATransaction. If the layer commit and the window's geometry update are
  /// flushed on opposite sides of a display refresh, the compositor presents
  /// the previous frame's window origin together with the new layer height —
  /// during the height spring the panel's top edge then trails by the per-tick
  /// height delta (the ~14px dip/rebound at the start of every expand/collapse).
  /// One transaction keeps both in the same presentation.
  private func apply(frame: NSRect, to window: NSWindow) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)   // no implicit 0.25s frame animations in a layer-backed hierarchy
    resizeObserver?(frame.size)
    window.setFrame(frame, display: true)
    CATransaction.commit()
  }

  func stop() {
    if #available(macOS 14.0, *) {
      (displayLink as? CADisplayLink)?.invalidate()
    }
    displayLink = nil
    heightAnimating = false
    onSettle?()
  }

  func snap(to point: CGPoint, width: CGFloat) {
    stop()
    currentX = point.x
    currentY = point.y + (anchorBottom ? 0 : (window?.frame.height ?? 0))
    currentWidth = width
  }

  @available(macOS 14.0, *)
  @objc private func step(_ sender: CADisplayLink) {
    guard let window else { stop(); return }
    let now = CACurrentMediaTime()
    var remaining = CGFloat(min(now - lastTime, 0.05))
    lastTime = now
    let dx = targetX - currentX
    let dy = targetY - currentY
    // Integrate in small substeps: the displacement of one semi-implicit Euler
    // step grows with dt², so a main-thread stall (e.g. grid assembly during
    // setExpanded, ~30ms) would otherwise turn a single callback gap into a
    // ~50pt one-frame leap — the expand/collapse "kick". Substapping makes a
    // delayed tick just run more small steps.
    while remaining > 0 {
      let dt = min(remaining, 0.004)
      velocityX += (stiffness * dx - damping * velocityX) * dt
      velocityY += (stiffness * dy - damping * velocityY) * dt
      currentX += velocityX * dt
      currentY += velocityY * dt
      widthElapsed += dt
      widthVelocity += (widthStiffness * (targetWidth - currentWidth) - widthDamping * widthVelocity) * dt
      currentWidth += widthVelocity * dt
      if heightAnimating {
        heightElapsed += dt
        heightVelocity += (heightStiffness * (targetHeight - currentHeight) - heightDamping * heightVelocity) * dt
        currentHeight += heightVelocity * dt
      }
      remaining -= dt
    }
    if widthElapsed >= widthCap {
      currentWidth = targetWidth
      widthVelocity = 0
    }
    if heightAnimating && heightElapsed >= heightCap {
      currentHeight = targetHeight
      heightVelocity = 0
    }
    var frame = window.frame
    // Snap the animated frame to the backing pixel grid: fractional point offsets
    // resample every edge each frame, which reads as fine pixel-level jitter.
    let scale = max(window.screen?.backingScaleFactor ?? 2, 1)
    let height = heightAnimating ? currentHeight : frame.size.height
    frame.origin.x = (currentX * scale).rounded() / scale
    let snappedY = (currentY * scale).rounded() / scale
    frame.size.width = (currentWidth * scale).rounded() / scale
    if heightAnimating {
      frame.size.height = (height * scale).rounded() / scale
    }
    frame.origin.y = anchorBottom ? snappedY : snappedY - frame.height
    // Layout the inner views and present the new frame in one transaction: a
    // separate layer commit before setFrame can be paired by the compositor with
    // the previous frame's window geometry (see apply(frame:to:)).
    apply(frame: frame, to: window)
    // The shadow bitmap lags behind a resizing window; only recompute while the
    // size is actually changing (a rigid move carries its shadow along for free).
    if heightAnimating || currentWidth != targetWidth {
      window.invalidateShadow()
    }
    let posSettled = abs(dx) < 0.5 && abs(dy) < 0.5 && abs(velocityX) < 5 && abs(velocityY) < 5
    let widthSettled = currentWidth == targetWidth || (abs(targetWidth - currentWidth) < 0.5 && abs(widthVelocity) < 4)
    let heightSettled = !heightAnimating || currentHeight == targetHeight || (abs(targetHeight - currentHeight) < 0.5 && abs(heightVelocity) < 4)
    if posSettled && widthSettled && heightSettled {
      frame.origin.x = targetX
      frame.size.width = targetWidth
      if heightAnimating { frame.size.height = targetHeight }
      frame.origin.y = anchorBottom ? targetY : targetY - frame.height
      apply(frame: frame, to: window)
      window.invalidateShadow()
      stop()
    }
  }
}

// MARK: - Unified custom strip + expanded grid (horizontal mode)
//
// In horizontal linear mode the candidate strip is ALWAYS rendered by this custom
// container (collapsed = compact spacing + chevron; expanded = space-between + grid).
// One container, one selection state: exactly one active pill at any moment.
// Expand/collapse transitions are true FLIP animations (per-cell slides), and the
// grid rows fade/cascade inside the same container — no cross-system jumps.

/// Flipped-coordinate container (y grows downward, matching SquirrelView).
private class FlippedView: NSView {
  override var isFlipped: Bool { true }
}

/// One candidate/preedit cell: draws its own highlight pill + centered text.
private final class CellView: NSView {
  var content = NSAttributedString()
  var plainText = ""   // grid cells: raw candidate text for highlight re-rendering
  var highlighted = false
  var selectableIndex: Int?   // nil = preedit / digit label / decoration
  var isDigitLabel = false
  var labelExtent: CGFloat = 0   // width(+gap) of the external digit-label zone to the left; the pill covers it
  var digitLabel: CellView?   // text cell -> its sibling label view (for coupled FLIP animation)

  func pillFrame(for size: NSSize) -> NSRect {
    let height = size.height + 4
    return NSRect(x: frame.minX - 7 - labelExtent,
                  y: (frame.height - height) / 2,
                  width: size.width + 14 + labelExtent, height: height)
  }

  func containsCandidate(x: CGFloat) -> Bool {
    return x >= frame.minX - 5 - labelExtent && x <= frame.maxX + 5
  }

  override var isFlipped: Bool { true }

  override func draw(_ dirtyRect: NSRect) {
    let size = content.size()
    content.draw(at: NSPoint(x: 0, y: (frame.height - size.height) / 2))
  }
}

/// The expand chevron at the trailing end of the strip (collapsed mode only).
private final class ChevronView: FlippedView {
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

private struct GridCell {
  let text: String
  let globalIndex: Int
  let width: CGFloat
}

extension SquirrelPanel {
  var gridKeysActive: Bool {
    linear && !vertical && isVisible && !candidates.isEmpty
  }

  /// Flow layout: the candidates are ONE ordered stream — page candidates that
  /// didn't fit the strip row, then the fetched continuation — packed greedily
  /// into rows of at most `pageSize` cells by natural width. A cell wider than a
  /// whole row truncates to the row and takes it alone.
  func buildGridModel(theme: SquirrelTheme, availWidth fullWidth: CGFloat) {
    gridRowHeight = stripHeight   // uniform row pitch: strip row and grid rows share one rhythm
    let pageSize = max(candidates.count, 1)
    let inset = stripContentInset
    let gap = gridGap
    let cellPad = labelReserve(theme: theme)
    let rowW = fullWidth - inset * 2
    // Flat stream, engine order: the strip row's overflow first, then fetched.
    var flat: [(text: String, index: Int)] = []
    for i in stripVisibleCount..<candidates.count {
      flat.append((candidates[i], page * pageSize + i))
    }
    for (i, t) in gridFetched.enumerated() {
      flat.append((t, globalGridIndex(i)))
    }
    var rows: [[GridCell]] = []
    var cur: [GridCell] = []
    var curW: CGFloat = 0
    for item in flat {
      var w = NSAttributedString(string: item.text, attributes: theme.attrs).size().width
      var text = item.text
      if w + cellPad > rowW {
        // Lone-wide cell: truncate to the row (keep the tail — raw input reads
        // right-to-left from the caret) and occupy the row alone.
        let display = truncatedTextTail(item.text, attrs: theme.attrs, maxWidth: rowW - cellPad)
        text = display.string
        w = display.size().width
        if !cur.isEmpty { rows.append(cur); cur = []; curW = 0 }
        rows.append([GridCell(text: text, globalIndex: item.index, width: w)])
        continue
      }
      if !cur.isEmpty && (cur.count == maxColumns || curW + gap + cellPad + w > rowW) {
        rows.append(cur); cur = []; curW = 0
      }
      curW += (cur.isEmpty ? 0 : gap) + cellPad + w
      cur.append(GridCell(text: text, globalIndex: item.index, width: w))
    }
    if !cur.isEmpty { rows.append(cur) }
    gridCells = rows
    if selRow > 0 {
      selRow = min(selRow, rows.count)
      selCol = selRow == 0 ? 0 : min(selCol, rows[selRow - 1].count - 1)
    }
  }

  /// Global engine index of the i-th fetched grid candidate (fetch starts after current page).
  func globalGridIndex(_ i: Int) -> Int {
    let pageSize = max(candidates.count, 1)
    return page * pageSize + candidates.count + i
  }

  // MARK: Layout math

  private func flowOffsets(width: CGFloat, widths: [CGFloat], reserve: CGFloat) -> [CGFloat] {
    guard widths.count > 1 else { return widths.map { _ in 0 } }
    let occupied = widths.reduce(0, +) + reserve * CGFloat(widths.count)
    let gap = max(gridGap, (width - occupied) / CGFloat(widths.count - 1))
    var offset: CGFloat = 0
    return widths.map { w in
      defer { offset += reserve + w + gap }
      return offset
    }
  }

  // Measure all aligned rows together, including offscreen rows so scrolling
  // doesn't move the columns. Long-word rows keep their own flow spacing.
  private func columnOffsets(width: CGFloat, rows: [[CGFloat]], reserve: CGFloat, limit: CGFloat) -> [[CGFloat]] {
    var aligned = Set<Int>()
    var widest: [CGFloat] = []
    for (index, row) in rows.enumerated() where !row.isEmpty {
      guard row.allSatisfy({ $0 <= limit }) else { continue }
      var proposed = widest
      for (col, w) in row.enumerated() {
        if col == proposed.count { proposed.append(w) }
        else { proposed[col] = max(proposed[col], w) }
      }
      let needed = proposed.reduce(0, +) + CGFloat(proposed.count) * (reserve + gridGap) - gridGap
      guard needed <= width else { continue }
      widest = proposed
      aligned.insert(index)
    }

    // Aim for equal center spacing. Bound each position by the previous word
    // and the space needed for all remaining words, labels and minimum gaps.
    var starts = Array(repeating: CGFloat.zero, count: widest.count)
    if widest.count > 1, let first = widest.first, let last = widest.last {
      // Keep the seven-column rhythm even when only a partial row qualifies.
      let pitch = (width - reserve - (first + last) / 2) / CGFloat(maxColumns - 1)
      var remaining = widest.reduce(0, +) + CGFloat(widest.count) * (reserve + gridGap) - gridGap
      var minimum: CGFloat = 0
      for (col, w) in widest.enumerated() {
        let ideal = CGFloat(col) * pitch + (first - w) / 2
        starts[col] = max(minimum, min(ideal, width - remaining))
        let advance = w + reserve + gridGap
        remaining -= advance
        minimum = starts[col] + advance
      }
    }
    return rows.enumerated().map { index, row in
      guard aligned.contains(index) else { return flowOffsets(width: width, widths: row, reserve: reserve) }
      return row.indices.map { starts[$0] + (widest[$0] - row[$0]) / 2 }
    }
  }

  private func digitAttributes(theme: SquirrelTheme, highlighted: Bool = false) -> [NSAttributedString.Key: Any] {
    var attrs = highlighted ? theme.labelHighlightedAttrs : theme.labelAttrs
    let size = max(theme.labelFont.pointSize, theme.font.pointSize * 0.875)
    attrs[.font] = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
    if let baseline = attrs[.baselineOffset] as? CGFloat {
      attrs[.baselineOffset] = baseline - (size - theme.labelFont.pointSize) / 2.5
    }
    return attrs
  }

  func digitLabelWidth(_ n: Int, theme: SquirrelTheme) -> CGFloat {
    NSAttributedString(string: "\(n)", attributes: digitAttributes(theme: theme)).size().width
  }

  func labelReserve(theme: SquirrelTheme) -> CGFloat {
    digitLabelWidth(1, theme: theme) + labelGap
  }

  /// Plain candidate text, ellipsized to maxWidth when finite. Never contains a label.
  func truncatedText(_ text: String, attrs: [NSAttributedString.Key: Any], maxWidth: CGFloat) -> NSAttributedString {
    guard maxWidth < .infinity,
          NSAttributedString(string: text, attributes: attrs).size().width > maxWidth else {
      return NSAttributedString(string: text, attributes: attrs)
    }
    var lo = 0, hi = text.count
    while lo < hi {
      let mid = (lo + hi + 1) / 2
      let trial = String(text.prefix(mid)) + "…"
      if NSAttributedString(string: trial, attributes: attrs).size().width <= maxWidth {
        lo = mid
      } else {
        hi = mid - 1
      }
    }
    return NSAttributedString(string: String(text.prefix(lo)) + "…", attributes: attrs)
  }

  /// Mirror of truncatedText: keeps the TAIL (caret end) with a leading ellipsis —
  /// for unbounded raw input where the user cares about the most recent keystrokes.
  func truncatedTextTail(_ text: String, attrs: [NSAttributedString.Key: Any], maxWidth: CGFloat) -> NSAttributedString {
    guard maxWidth < .infinity,
          NSAttributedString(string: text, attributes: attrs).size().width > maxWidth else {
      return NSAttributedString(string: text, attributes: attrs)
    }
    var lo = 0, hi = text.count
    while lo < hi {
      let mid = (lo + hi + 1) / 2
      let trial = "…" + String(text.suffix(mid))
      if NSAttributedString(string: trial, attributes: attrs).size().width <= maxWidth {
        lo = mid
      } else {
        hi = mid - 1
      }
    }
    return NSAttributedString(string: "…" + String(text.suffix(lo)), attributes: attrs)
  }

  /// Row-0 packing. The strip row keeps as many leading cells as fit the budget;
  /// cell 0 always shows (truncated to a fixed slot if it alone is too wide).
  /// Candidates that don't fit continue into the flow rows below — nothing is
  /// dropped from the stream, only from this row. Budget = the row's usable
  /// content width (collapsed: space right of the caret; expanded: panel width).
  private struct StripPack {
    var preeditCap: CGFloat? = nil
    var cellCaps: [Int: CGFloat] = [:]   // fixed slots for cells that must truncate (cell 0 case)
    var visibleCount = 0
  }

  private func expandedPanelWidth(theme: SquirrelTheme) -> CGFloat {
    let spaceRight = screenRect.maxX - (position.minX - theme.pagingOffset)
    return min(expandedWidth, max(200, spaceRight))
  }

  private func compactStripPack(theme: SquirrelTheme) -> StripPack {
    let spaceRight = screenRect.maxX - (position.minX - theme.pagingOffset)
    let budget = min(expandedWidth, screenRect.width * 0.95, spaceRight)
    return packStrip(theme: theme, budget: budget, includeChevron: true)
  }

  private func packStrip(theme: SquirrelTheme, budget: CGFloat, includeChevron: Bool) -> StripPack {
    var pack = StripPack()
    var used = includeChevron ? compactOverhead(theme: theme) : stripContentInset * 2
    if !preedit.isEmpty {
      let pw = preeditCellContent(theme: theme).size().width
      let cap = max(40, budget - used - 40)   // leave a minimal candidate slot
      pack.preeditCap = pw > cap ? cap : nil
      used += min(pw, pack.preeditCap ?? pw) + 10
    }
    let gap = includeChevron ? collapsedGap(theme: theme) : gridGap
    let reserve = includeChevron ? nil : labelReserve(theme: theme)
    for i in 0..<min(candidates.count, maxColumns) {
      let labelWidth = reserve ?? (digitLabelWidth(i + 1, theme: theme) + labelGap)
      let cw = labelWidth +
               NSAttributedString(string: candidates[i], attributes: theme.attrs).size().width
      let slot = budget - used
      if i == 0 {
        pack.visibleCount = 1
        if cw > slot { pack.cellCaps[i] = max(40, slot - labelWidth) }
      } else if cw > slot {
        break   // doesn't fit → this and all later cells continue in the flow below
      } else {
        pack.visibleCount += 1
      }
      used += cw + gap
    }
    return pack
  }

  private func storeStripPack(_ pack: StripPack) {
    collapsedPreeditCap = pack.preeditCap
    collapsedCaps = pack.cellCaps
    stripVisibleCount = pack.visibleCount
  }

  func preeditCellContent(theme: SquirrelTheme, cap: CGFloat? = nil) -> NSAttributedString {
    if let cap, NSAttributedString(string: preedit, attributes: theme.preeditAttrs).size().width > cap {
      var lo = 0, hi = preedit.count
      while lo < hi {
        let mid = (lo + hi + 1) / 2
        let trial = "…" + String(preedit.suffix(mid))
        if NSAttributedString(string: trial, attributes: theme.preeditAttrs).size().width <= cap {
          lo = mid
        } else {
          hi = mid - 1
        }
      }
      // selRange highlighting dropped: offsets after head truncation are out of
      // scope for a pathological case — plain attrs suffice.
      return NSAttributedString(string: "…" + String(preedit.suffix(lo)), attributes: theme.preeditAttrs)
    }
    let line = NSMutableAttributedString(string: preedit, attributes: theme.preeditAttrs)
    if selRange.length > 0 && selRange.upperBound <= preedit.utf16.count {
      line.addAttributes(theme.preeditHighlightedAttrs, range: selRange)
    }
    return line
  }

  /// Collapsed-mode inter-candidate gap: at least one full character wide.
  func collapsedGap(theme: SquirrelTheme) -> CGFloat {
    max(12, ceil(theme.font.pointSize))
  }

  /// Width of the compact strip content: preedit + candidates + fixed gaps (+ chevron when collapsed).
  func stripContentWidth(theme: SquirrelTheme) -> CGFloat {
    var w = compactOverhead(theme: theme)
    if !preedit.isEmpty {
      let pw = preeditCellContent(theme: theme).size().width
      w += min(collapsedPreeditCap ?? pw, pw) + 10
    }
    let gap = collapsedGap(theme: theme)
    let n = min(candidates.count, stripVisibleCount)   // only the cells row 0 actually shows
    for i in 0..<n {
      let tw = NSAttributedString(string: candidates[i], attributes: theme.attrs).size().width
      w += digitLabelWidth(i + 1, theme: theme) + labelGap
      w += min(collapsedCaps[i] ?? tw, tw)
      if i < n - 1 { w += gap }
    }
    return w
  }

  /// Measured height of a representative candidate line (font metrics alone overestimate
  /// because leading/descender reserves are never painted).
  func lineProbeHeight(theme: SquirrelTheme) -> CGFloat {
    NSAttributedString(string: "啊Ag1", attributes: theme.attrs).size().height
  }

  func stripLineHeight(theme: SquirrelTheme) -> CGFloat {
    // Compact strip: measured text height + 4pt breathing on each side. The pill adds
    // its own +2pt pad inside, leaving ~2pt clearance to the panel edge.
    ceil(lineProbeHeight(theme: theme)) + 8
  }

  // MARK: Assembly

  /// Rebuild the unified strip (+ grid when expanded). `transition` = expand/collapse
  /// boundary: strip cells FLIP-slide to their new spacing, grid rows cascade or fade.
  func assembleCustomUI(theme: SquirrelTheme, transition: Bool, panelSize: NSSize) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)   // see resizeObserver: no implicit frame animations
    defer { CATransaction.commit() }
    guard let contentView else { return }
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
    var oldLefts: [Int: CGFloat] = [:]
    for case let cell as CellView in stripRow.subviews {
      if let sel = cell.selectableIndex {
        oldLefts[sel] = cell.layer?.presentation()?.frame.minX ?? cell.frame.minX
      }
    }

    stripRow.subviews.forEach { $0.removeFromSuperview() }
    let inset = stripContentInset
    var x = inset
    if !preedit.isEmpty {
      let content = preeditCellContent(theme: theme, cap: collapsedPreeditCap)
      let cell = CellView()
      cell.content = content
      cell.selectableIndex = nil
      cell.frame = NSRect(x: x, y: 0, width: collapsedPreeditCap ?? content.size().width, height: stripHeight)
      stripRow.addSubview(cell)
      x += cell.frame.width + 10
    }
    let candCount = candidates.count
    let stripCount = min(candCount, stripVisibleCount)   // row 0 shows only the cells that fit
    let reserve = expanded ? labelReserve(theme: theme) : 0
    let contents = (0..<stripCount).map {
      truncatedTextTail(candidates[$0], attrs: theme.attrs, maxWidth: collapsedCaps[$0] ?? .infinity)
    }
    let widths = contents.indices.map { collapsedCaps[$0] ?? contents[$0].size().width }
    let minimumGap = collapsedGap(theme: theme)
    let startX = x
    var offsets: [[CGFloat]] = []
    if expanded {
      let gridWidths = gridCells.map { $0.map(\.width) }
      // A non-inline preedit leaves less space for the first row only.
      let rows = [preedit.isEmpty ? widths : []] + gridWidths
      offsets = columnOffsets(width: stripW - 2 * inset, rows: rows, reserve: reserve,
                              limit: theme.font.pointSize * 3 + 2)
      if !preedit.isEmpty {
        offsets[0] = flowOffsets(width: stripW - inset - startX, widths: widths, reserve: reserve)
      }
    }
    var cellLefts: [Int: CGFloat] = [:]
    for i in 0..<stripCount {
      let cell = CellView()
      cell.selectableIndex = i
      // Labels are external sibling views (added by refreshGridSelection); the pill
      // still covers their zone via labelExtent. Strip shows labels only while the
      // pill is on the strip row.
      cell.labelExtent = selRow == 0 ? digitLabelWidth(i + 1, theme: theme) + labelGap : 0
      cell.content = contents[i]
      // Capped cells keep the reserved slot width (not the truncated text width):
      // the panel stays pinned at the cap instead of collapsing below it.
      let cw = widths[i]
      let labelWidth = expanded ? reserve : cell.labelExtent
      let left = expanded ? startX + offsets[0][i] : x
      cell.frame = NSRect(x: left + labelWidth, y: 0,
                          width: cw, height: stripHeight)
      x = cell.frame.maxX + (i < stripCount - 1 ? minimumGap : 0)
      stripRow.addSubview(cell)
      cellLefts[i] = cell.frame.minX
    }

    // ---- chevron (collapsed only; fade in when it reappears) ----
    if expanded {
      chevronView?.removeFromSuperview()
      chevronView = nil
    } else {
      let chevron = chevronView ?? ChevronView()
      let chevronX = (x + bounds.width - chevronSize.width) / 2
      chevron.frame = NSRect(x: chevronX, y: (stripHeight - chevronSize.height) / 2, width: chevronSize.width, height: chevronSize.height)
      if chevron.superview == nil {
        stripRow.addSubview(chevron)
        if transition {
          chevron.alphaValue = 0
          NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            chevron.animator().alphaValue = 1
          }
        }
      }
      chevron.needsDisplay = true
      chevronView = chevron
    }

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
      let clipX = inset - pillPadX
      clip.frame = NSRect(x: clipX, y: 0, width: stripW - inset * 2 + pillPadX * 2, height: bounds.height)
      clip.alphaValue = 1   // reset in case a rapid collapse→expand interrupted the fade-out
      if clip.superview == nil { root.addSubview(clip) }
      gridClipView = clip

      clip.subviews.forEach { $0.removeFromSuperview() }
      gridRowViews = []
      let totalContentH = CGFloat(1 + gridCells.count) * stripHeight
      let maxScroll = max(0, totalContentH - bounds.height)
      scrollOffset = min(max(scrollOffset, 0), maxScroll)
      stripRow.frame = NSRect(x: 0, y: -scrollOffset, width: stripW, height: stripHeight)
      for (rowIdx, row) in gridCells.enumerated() {
        let rv = FlippedView()
        rv.frame = NSRect(x: 0, y: CGFloat(rowIdx + 1) * stripHeight - scrollOffset,
                          width: clip.frame.width, height: stripHeight)
        for (col, gc) in row.enumerated() {
          let cell = CellView()
          cell.plainText = gc.text
          cell.content = NSAttributedString(string: gc.text, attributes: theme.attrs)
          cell.selectableIndex = gc.globalIndex
          cell.frame = NSRect(x: pillPadX + offsets[rowIdx + 1][col] + reserve, y: 0, width: gc.width, height: stripHeight)
          rv.addSubview(cell)
        }
        clip.addSubview(rv)
        gridRowViews.append(rv)
        // eStyle = instant: rows appear with no entrance animation.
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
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
    // Typing updates slide quicker than expand/collapse transitions.
    let slideDuration: CFTimeInterval = transition ? 0.18 : 0.12

    refreshGridSelection(slideDuration: slideDuration)   // single source of truth for pills + external digit labels

    // FLIP: slide each strip cell (AND its digit label — they move as one unit) from
    // its previous position to the new one. Runs for every rebuild — typing updates
    // get a quicker slide than expand/collapse. Edge guard: a cell whose slide path
    // ends or starts beyond the final strip width would read as "sliding in from
    // outside the container" — it appears in place instead of sliding.
    for case let cell as CellView in stripRow.subviews where !cell.isDigitLabel {
      guard let sel = cell.selectableIndex, let old = oldLefts[sel], let new = cellLefts[sel] else { continue }
      let dx = old - new
      if abs(dx) < 1 { continue }
      guard max(old, new) <= stripW else { continue }
      for target in [cell] + (cell.digitLabel.map { [$0] } ?? []) {
        target.wantsLayer = true   // must precede accessing .layer, otherwise it is nil
        guard let layer = target.layer else { continue }
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = dx
        slide.toValue = 0
        slide.duration = slideDuration
        slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
        slide.isRemovedOnCompletion = true
        layer.add(slide, forKey: "flipSlide")
        layer.transform = CATransform3DIdentity
      }
    }
  }

  // MARK: Toggle

  private enum ExpansionTarget { case current, below, next }

  private func setExpanded(_ on: Bool, target: ExpansionTarget = .current) {
    guard linear && !vertical else { return }
    guard on != expanded else { return }
    guard !candidates.isEmpty else { return }
    // Nothing to expand into: no fetched rows AND every page cell fits the strip.
    if on && lastPage && stripVisibleCount >= candidates.count { return }
    expanded = on
    // Select before assembly so opening via Down never paints a first-row stop.
    // buildGridModel clamps this against the newly packed rows.
    selRow = target == .below ? 1 : 0
    selCol = selRow == 1 ? max(0, index) : 0
    scrollOffset = 0
    gridGeneration += 1
    expandTransitioning = true
    if target == .next {
      // Removing the chevron may bring the next candidate onto the first row.
      let next = stripVisibleCount
      currentScreen()
      let theme = view.currentTheme
      let pack = packStrip(theme: theme, budget: expandedPanelWidth(theme: theme), includeChevron: false)
      if next < pack.visibleCount {
        if inputController?.highlightCandidateOnPage(next) == true { return }
      } else {
        selRow = 1
        selCol = next - pack.visibleCount
      }
    } else if !on {
      currentScreen()
      let visible = compactStripPack(theme: view.currentTheme).visibleCount
      // Highlighting through Rime also refreshes the panel. Don't redraw with
      // the old index or let Space commit a candidate hidden by the chevron.
      if visible > 0, index >= visible,
         inputController?.highlightCandidateOnPage(visible - 1) == true {
        return
      }
    }
    update(preedit: preedit, selRange: selRange, caretPos: caretPos, candidates: candidates,
           comments: comments, labels: labels, highlighted: index, page: page, lastPage: lastPage, update: false)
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
    guard let next = horizontalDestination(row: selRow, col: column, step: horizontalStep, counts: counts) else { return }
    if next.row == 0 && next.col != index {
      _ = inputController?.highlightCandidateOnPage(next.col)
      return
    }
    selRow = next.row
    selCol = next.col
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    refreshGridSelection()
    ensureGridRowVisible(selRow)
    CATransaction.commit()
  }

  private func horizontalDestination(row: Int, col: Int, step: Int, counts: [Int]) -> (row: Int, col: Int)? {
    guard counts.indices.contains(row) else { return nil }
    let next = col + step
    if next >= 0 && next < counts[row] { return (row, next) }
    let adjacent = row + step
    guard counts.indices.contains(adjacent), counts[adjacent] > 0 else { return nil }
    return (adjacent, step > 0 ? 0 : counts[adjacent] - 1)
  }

  func gridKeyDown() {
    if !expanded {
      setExpanded(true, target: .below)
      return
    }
    guard !gridCells.isEmpty else { return }
    if selRow == 0 {
      selRow = 1
      selCol = min(index, gridCells[0].count - 1)   // straight down, same column
    } else if selRow < gridCells.count {
      selRow += 1
      selCol = min(selCol, gridCells[selRow - 1].count - 1)   // columns align; clamp only for a short final row
    }
    // One transaction: highlight migration + scroll must commit atomically —
    // split commits can straddle a vsync and present one frame where the pill
    // sits on a row still outside the clip (visible as the pill vanishing).
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    refreshGridSelection()
    ensureGridRowVisible(selRow)
    CATransaction.commit()
  }

  func gridKeyUp() {
    if selRow == 0 {
      setExpanded(false)   // selection back at the strip row: ↑ collapses
      return
    }
    if selRow == 1 {
      selRow = 0
      selCol = min(selCol, stripVisibleCount - 1)   // row 0 may show fewer cells than the page
      if selCol != index && selCol >= 0 {
        _ = inputController?.highlightCandidateOnPage(selCol)   // strip position i == candidate i
      }
    } else {
      selRow -= 1
      selCol = min(selCol, gridCells[selRow - 1].count - 1)
    }
    CATransaction.begin()   // same atomic commit as gridKeyDown — see note there
    CATransaction.setDisableActions(true)
    refreshGridSelection()
    ensureGridRowVisible(selRow)
    CATransaction.commit()
  }

  var gridSelectionActive: Bool { selRow > 0 }

  func commitGridSelection() {
    guard selRow > 0, selRow - 1 < gridCells.count, selCol < gridCells[selRow - 1].count else { return }
    _ = inputController?.selectGlobalCandidate(gridCells[selRow - 1][selCol].globalIndex)
  }

  /// Digit key while the pill is inside the grid: commit column `col` of the selected row.
  func selectGridColumn(_ col: Int) {
    guard selRow > 0, selRow - 1 < gridCells.count, col < gridCells[selRow - 1].count else { return }
    _ = inputController?.selectGlobalCandidate(gridCells[selRow - 1][col].globalIndex)
  }

  // MARK: Hit testing & geometry

  /// Attach/detach the external digit labels for one row of cells. Text frames never
  /// move — only label views appear/disappear, and the pill covers their zone via
  /// labelExtent. Number labels follow the selection: only the pill's row shows them.
  private func syncDigitLabels(_ cells: [(cell: CellView, number: Int)], in parent: NSView, show: Bool, theme: SquirrelTheme) {
    for case let label as CellView in parent.subviews where label.isDigitLabel {
      label.removeFromSuperview()
    }
    for (cell, number) in cells {
      cell.digitLabel = nil
      cell.labelExtent = show ? digitLabelWidth(number, theme: theme) + labelGap : 0
      if show {
        let lw = digitLabelWidth(number, theme: theme)
        let label = CellView()
        label.isDigitLabel = true
        label.selectableIndex = nil
        label.content = NSAttributedString(string: "\(number)",
                                           attributes: digitAttributes(theme: theme, highlighted: cell.highlighted))
        label.frame = NSRect(x: cell.frame.minX - labelGap - lw, y: 0, width: lw, height: stripHeight)
        parent.addSubview(label)
        cell.digitLabel = label
      }
      cell.needsDisplay = true
    }
  }

  private func clearPill() {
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
    let leadIn = min(16, max(0, clearance)) + 8
    // A long candidate should fade near its edge rather than sweep across the row.
    func slide(_ layer: CALayer, distance: CGFloat, entering: Bool) {
      let travel = min(64, max(-64, distance)) + (entering ? (forward ? -leadIn : leadIn) : 0)
      let shift = CABasicAnimation(keyPath: "transform.translation.x")
      shift.fromValue = entering ? travel : 0
      shift.toValue = entering ? 0 : travel
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = entering ? 0 : 1
      fade.toValue = entering ? 1 : 0
      let group = CAAnimationGroup()
      group.animations = [shift, fade]
      group.duration = navigationDuration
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
    let oldX = visible.position.x + ((previous?.row ?? 0) == 0 ? 0 : pillMargin) - (selRow == 0 ? 0 : pillMargin)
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
    let duration = moving ? navigationDuration : slideDuration
    for (key, from, to) in [("position.x", oldX, target.x), ("position.y", oldY, target.y),
                            ("bounds.size.width", oldWidth, pill.width)] {
      layer.removeAnimation(forKey: key)
      guard abs(from - to) > 0.5 else { continue }
      let animation = CABasicAnimation(keyPath: key)
      animation.fromValue = from
      animation.toValue = to
      animation.duration = duration
      animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
      layer.add(animation, forKey: key)
    }
  }

  func refreshGridSelection(slideDuration: CFTimeInterval = 0.12) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)   // label frames must not implicitly animate
    defer { CATransaction.commit() }
    var selected: CellView?
    let theme = view.currentTheme
    if let stripRowView {
      var cells: [(CellView, Int)] = []
      for case let cell as CellView in stripRowView.subviews where !cell.isDigitLabel {
        guard let sel = cell.selectableIndex else { continue }
        let active = selRow == 0 && sel == index
        if active { selected = cell }
        cell.highlighted = active
        cell.content = truncatedTextTail(candidates[sel], attrs: active ? theme.highlightedAttrs : theme.attrs,
                                         maxWidth: collapsedCaps[sel] ?? .infinity)
        cell.needsDisplay = true
        cells.append((cell, sel + 1))
      }
      syncDigitLabels(cells, in: stripRowView, show: selRow == 0, theme: theme)

    }
    for (rowIdx, rv) in gridRowViews.enumerated() {
      let isSelRow = selRow == rowIdx + 1
      var cells: [(CellView, Int)] = []
      for (colIdx, sub) in rv.subviews.enumerated() {
        guard let cell = sub as? CellView, !cell.isDigitLabel else { continue }
        let active = isSelRow && selCol == colIdx
        if active { selected = cell }
        cell.highlighted = active
        cell.content = NSAttributedString(string: cell.plainText,
                                          attributes: active ? theme.highlightedAttrs : theme.attrs)
        cell.needsDisplay = true
        cells.append((cell, colIdx + 1))
      }
      syncDigitLabels(cells, in: rv, show: isSelRow, theme: theme)
    }
    guard let selected else { clearPill(); return }
    let column = selRow == 0 ? index : selCol
    if let previous = pillSelection, previous.row != selRow || previous.col != column {
      // Keep the destination readable until the moving background reaches it.
      let text = selected.content
      let digit = selected.digitLabel?.content
      selected.content = NSAttributedString(string: text.string, attributes: theme.attrs)
      if let digit {
        selected.digitLabel?.content = NSAttributedString(string: digit.string, attributes: digitAttributes(theme: theme))
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + navigationDuration * 0.55) { [weak selected] in
        guard let selected, selected.highlighted else { return }
        selected.content = text
        selected.needsDisplay = true
        if let digit {
          selected.digitLabel?.content = digit
          selected.digitLabel?.needsDisplay = true
        }
      }
    }
    movePill(to: selected, column: column, theme: theme, slideDuration: slideDuration)
  }

  func ensureGridRowVisible(_ row: Int) {
    guard row >= 0, let clip = gridClipView else { return }
    let visibleH = clip.frame.height   // whole panel height (unified list)
    let rowTop = CGFloat(row) * stripHeight   // row 0 is the strip row
    if rowTop < scrollOffset {
      scrollOffset = rowTop
    } else if rowTop + stripHeight > scrollOffset + visibleH {
      scrollOffset = rowTop + stripHeight - visibleH
    }
    applyScroll()
  }

  func applyScroll() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    stripRowView?.frame = NSRect(x: stripRowView?.frame.origin.x ?? 0, y: -scrollOffset,
                                 width: stripRowView?.frame.width ?? 0, height: stripHeight)
    for (rowIdx, rv) in gridRowViews.enumerated() {
      rv.frame = NSRect(x: 0, y: CGFloat(rowIdx + 1) * stripHeight - scrollOffset,
                        width: rv.frame.width, height: stripHeight)
    }
    CATransaction.commit()
  }

  /// Hit-test the custom strip/grid in view coords (flipped). Unified scrolling list:
  /// content row r occupies [r*stripHeight - scrollOffset, ...); row 0 is the strip.
  /// Returns (row, col): row -1 = chevron, row 0 = strip (col = engine page index), row >0 = grid (col = column).
  func customHitTest(_ point: NSPoint) -> (row: Int, col: Int)? {
    guard point.y >= 0 else { return nil }
    let contentRow = Int((point.y + scrollOffset) / stripHeight)
    if contentRow == 0 {
      guard let stripRowView else { return nil }
      let localX = point.x - stripRowView.frame.minX
      let stripLocalY = point.y + scrollOffset
      if let chevron = chevronView, chevron.frame.contains(NSPoint(x: localX, y: stripLocalY)) {
        return (-1, -1)
      }
      for case let cell as CellView in stripRowView.subviews where !cell.isDigitLabel {
        guard let sel = cell.selectableIndex else { continue }
        if cell.containsCandidate(x: localX) {
          return (0, sel)
        }
      }
      return nil
    }
    guard expanded, let clip = gridClipView else { return nil }
    let rowIdx = contentRow - 1
    guard rowIdx < gridRowViews.count else { return nil }
    let localX = point.x - clip.frame.origin.x
    for (colIdx, sub) in gridRowViews[rowIdx].subviews.enumerated() {
      guard let cell = sub as? CellView, !cell.isDigitLabel, cell.selectableIndex != nil else { continue }
      if cell.containsCandidate(x: localX) {
        return (rowIdx + 1, colIdx)
      }
    }
    return nil
  }
}
