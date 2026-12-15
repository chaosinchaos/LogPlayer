import SwiftUI
import AppKit

/// Native AppKit video timeline scrubber designed for smooth macOS playback:
/// - Immediately pauses playback on mouse-down (even press-and-hold without dragging)
/// - Prevents `isMovableByWindowBackground` panels from stealing drags
/// - Supports click-anywhere direct seek and reliable mouse-up completion outside bounds
/// - Renders a subtle hover expansion and floating timestamp tooltip
public struct VideoScrubberView: NSViewRepresentable {
    public var currentTime: Double
    public var duration: Double
    public var accentColor: NSColor
    public var onScrubBegin: () -> Void
    public var onScrubChange: (Double) -> Void
    public var onScrubEnd: (Double) -> Void

    public init(
        currentTime: Double,
        duration: Double,
        accentColor: NSColor = NSColor(calibratedRed: 1.0, green: 0.84, blue: 0.04, alpha: 1.0),
        onScrubBegin: @escaping () -> Void,
        onScrubChange: @escaping (Double) -> Void,
        onScrubEnd: @escaping (Double) -> Void
    ) {
        self.currentTime = currentTime
        self.duration = duration
        self.accentColor = accentColor
        self.onScrubBegin = onScrubBegin
        self.onScrubChange = onScrubChange
        self.onScrubEnd = onScrubEnd
    }

    public func makeNSView(context: Context) -> ScrubberNSView {
        let view = ScrubberNSView()
        view.accentColor = accentColor
        view.onScrubBegin = onScrubBegin
        view.onScrubChange = onScrubChange
        view.onScrubEnd = onScrubEnd
        return view
    }

    public func updateNSView(_ nsView: ScrubberNSView, context: Context) {
        nsView.accentColor = accentColor
        nsView.onScrubBegin = onScrubBegin
        nsView.onScrubChange = onScrubChange
        nsView.onScrubEnd = onScrubEnd
        nsView.update(currentTime: currentTime, duration: duration)
    }
}

public final class ScrubberNSView: NSView {
    public var accentColor: NSColor = NSColor(calibratedRed: 1.0, green: 0.84, blue: 0.04, alpha: 1.0)
    public var onScrubBegin: (() -> Void)?
    public var onScrubChange: ((Double) -> Void)?
    public var onScrubEnd: ((Double) -> Void)?

    private var currentTime: Double = 0
    private var duration: Double = 0
    private var isDragging: Bool = false
    private var isHovering: Bool = false
    private var hoverFraction: CGFloat = 0
    private var dragFraction: CGFloat = 0
    private var trackingArea: NSTrackingArea?

    private let horizontalInset: CGFloat = 7.0

    public override var mouseDownCanMoveWindow: Bool { false }
    public override var acceptsFirstResponder: Bool { false }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 22)
    }

    public func update(currentTime: Double, duration: Double) {
        self.duration = max(duration, 0)
        if !isDragging {
            self.currentTime = max(0, min(currentTime, self.duration))
        }
        needsDisplay = true
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    public override func mouseEntered(with event: NSEvent) {
        isHovering = true
        hoverFraction = fraction(for: event)
        needsDisplay = true
    }

    public override func mouseMoved(with event: NSEvent) {
        isHovering = true
        hoverFraction = fraction(for: event)
        needsDisplay = true
    }

    public override func mouseExited(with event: NSEvent) {
        isHovering = false
        needsDisplay = true
    }

    public override func mouseDown(with event: NSEvent) {
        guard duration > 0 else { return }

        isDragging = true
        let frac = fraction(for: event)
        dragFraction = frac
        hoverFraction = frac
        let target = Double(frac) * duration
        currentTime = target
        needsDisplay = true

        // Immediately pause playback and seek on mouse-down (even press-and-hold without moving)
        onScrubBegin?()
        onScrubChange?(target)
    }

    public override func mouseDragged(with event: NSEvent) {
        guard isDragging, duration > 0 else { return }
        let frac = fraction(for: event)
        dragFraction = frac
        hoverFraction = frac
        let target = Double(frac) * duration
        currentTime = target
        needsDisplay = true
        onScrubChange?(target)
    }

    public override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        let frac = fraction(for: event)
        dragFraction = frac
        let target = Double(frac) * duration
        currentTime = target
        isDragging = false
        needsDisplay = true
        onScrubEnd?(target)
    }

    private func fraction(for event: NSEvent) -> CGFloat {
        let pt = convert(event.locationInWindow, from: nil)
        let trackWidth = max(bounds.width - horizontalInset * 2, 1)
        let raw = (pt.x - horizontalInset) / trackWidth
        return max(0, min(1, raw))
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let trackWidth = max(bounds.width - horizontalInset * 2, 1)
        let midY = bounds.midY
        let active = isHovering || isDragging
        let trackHeight: CGFloat = active ? 5.5 : 3.8
        let trackRect = CGRect(
            x: horizontalInset,
            y: midY - trackHeight / 2,
            width: trackWidth,
            height: trackHeight
        )

        let progress: CGFloat
        if isDragging {
            progress = dragFraction
        } else if duration > 0 {
            progress = CGFloat(max(0, min(1, currentTime / duration)))
        } else {
            progress = 0
        }

        // Background track
        let bgPath = CGPath(roundedRect: trackRect, cornerWidth: trackHeight / 2, cornerHeight: trackHeight / 2, transform: nil)
        ctx.addPath(bgPath)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.22).cgColor)
        ctx.fillPath()

        // Hover preview ghost fill
        if isHovering && !isDragging && hoverFraction > progress {
            let hoverRect = CGRect(
                x: trackRect.minX,
                y: trackRect.minY,
                width: trackWidth * hoverFraction,
                height: trackHeight
            )
            let hoverPath = CGPath(roundedRect: hoverRect, cornerWidth: trackHeight / 2, cornerHeight: trackHeight / 2, transform: nil)
            ctx.addPath(hoverPath)
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.18).cgColor)
            ctx.fillPath()
        }

        // Played progress fill
        let fillW = max(trackHeight, trackWidth * progress)
        if progress > 0.001 {
            let fillRect = CGRect(
                x: trackRect.minX,
                y: trackRect.minY,
                width: min(fillW, trackWidth),
                height: trackHeight
            )
            let fillPath = CGPath(roundedRect: fillRect, cornerWidth: trackHeight / 2, cornerHeight: trackHeight / 2, transform: nil)
            ctx.addPath(fillPath)
            ctx.setFillColor(accentColor.cgColor)
            ctx.fillPath()
        }

        // Playhead thumb knob
        let knobDiameter: CGFloat = isDragging ? 14.0 : (isHovering ? 12.5 : 10.0)
        let knobX = horizontalInset + trackWidth * progress
        let knobRect = CGRect(
            x: knobX - knobDiameter / 2,
            y: midY - knobDiameter / 2,
            width: knobDiameter,
            height: knobDiameter
        )

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 3, color: NSColor.black.withAlphaComponent(0.55).cgColor)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillEllipse(in: knobRect)
        ctx.restoreGState()

        if active {
            let inner = knobRect.insetBy(dx: 2.5, dy: 2.5)
            ctx.setFillColor(accentColor.cgColor)
            ctx.fillEllipse(in: inner)
        }
    }
}
