import AppKit

// MARK: - Panel entrance and paging

enum PanelAnimation {
  /// Grow horizontally from the left edge without changing the panel height.
  static func popIn(_ contentView: NSView?) {
    guard let layer = contentView?.layer else { return }
    let preservedFrame = layer.frame
    layer.anchorPoint = CGPoint(x: 0, y: 0.5)
    layer.frame = preservedFrame
    let pop = CABasicAnimation(keyPath: "transform.scale.x")
    pop.fromValue = PanelMotion.initialScale
    pop.toValue = 1.0
    pop.duration = PanelMotion.popDuration
    pop.timingFunction = PanelMotion.popCurve
    layer.add(pop, forKey: "jellyPop")
    layer.transform = CATransform3DIdentity
  }

  /// Slide candidate content in the paging direction with a spring settle.
  static func slideContent(_ view: SquirrelView, linear: Bool, forward: Bool) {
    let offset: CGFloat = forward ? PanelMotion.pagingOffset : -PanelMotion.pagingOffset
    let keyPath = linear ? "transform.translation.x" : "transform.translation.y"
    for subview in [view, view.textView] {
      subview.wantsLayer = true
      guard let layer = subview.layer else { continue }
      let slide = CASpringAnimation(keyPath: keyPath)
      slide.fromValue = offset
      slide.toValue = 0
      slide.mass = 1
      slide.stiffness = PanelMotion.pagingStiffness
      slide.damping = PanelMotion.pagingDamping
      slide.duration = min(slide.settlingDuration, PanelMotion.pagingCap)
      layer.add(slide, forKey: "jellySlide")
    }
  }
}

/// Spring-physics animator for window position, width and height (CADisplayLink-driven integration).
/// Track the edge nearest the caret independently of the height spring.
final class SpringPositionAnimator: NSObject {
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
  // Width channel (left edge pinned; right edge springs out)
  private var targetWidth: CGFloat = 0
  private var currentWidth: CGFloat = 0
  private var widthVelocity: CGFloat = 0
  private var widthElapsed: CFTimeInterval = 0
  // Height changes independently of the edge anchored to the caret.
  private var targetHeight: CGFloat = 0
  private var currentHeight: CGFloat = 0
  private var heightVelocity: CGFloat = 0
  private var heightElapsed: CFTimeInterval = 0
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
    if let requestedHeight = newHeight {
      if !heightAnimating || requestedHeight != targetHeight { heightElapsed = 0 }
      heightAnimating = true
      targetHeight = requestedHeight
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

  @available(macOS 14.0, *)
  @objc private func step(_ sender: CADisplayLink) {
    guard let window else { stop(); return }
    let now = CACurrentMediaTime()
    var remaining = CGFloat(min(now - lastTime, 0.05))
    lastTime = now
    let deltaX = targetX - currentX
    let deltaY = targetY - currentY
    // Integrate in small substeps: the displacement of one semi-implicit Euler
    // step grows with dt², so a main-thread stall (e.g. grid assembly during
    // setExpanded, ~30ms) would otherwise turn a single callback gap into a
    // ~50pt one-frame leap — the expand/collapse "kick". Substepping makes a
    // delayed tick just run more small steps.
    while remaining > 0 {
      let stepTime = min(remaining, 0.004)
      velocityX += (PanelMotion.positionStiffness * deltaX - PanelMotion.positionDamping * velocityX) * stepTime
      velocityY += (PanelMotion.positionStiffness * deltaY - PanelMotion.positionDamping * velocityY) * stepTime
      currentX += velocityX * stepTime
      currentY += velocityY * stepTime
      widthElapsed += stepTime
      widthVelocity += (PanelMotion.widthStiffness * (targetWidth - currentWidth) - PanelMotion.widthDamping * widthVelocity) * stepTime
      currentWidth += widthVelocity * stepTime
      if heightAnimating {
        heightElapsed += stepTime
        heightVelocity += (PanelMotion.heightStiffness * (targetHeight - currentHeight) - PanelMotion.heightDamping * heightVelocity) * stepTime
        currentHeight += heightVelocity * stepTime
      }
      remaining -= stepTime
    }
    if widthElapsed >= PanelMotion.widthCap {
      currentWidth = targetWidth
      widthVelocity = 0
    }
    if heightAnimating && heightElapsed >= PanelMotion.heightCap {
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
    let posSettled = abs(deltaX) < 0.5 && abs(deltaY) < 0.5 && abs(velocityX) < 5 && abs(velocityY) < 5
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
