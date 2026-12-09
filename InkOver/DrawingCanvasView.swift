import AppKit
import Combine
import QuartzCore

final class DrawingCanvasView: NSView, NSTextFieldDelegate {
    private let session: AnnotationSession
    private let preferences: AppPreferences
    private var boardPreferencesObserver: AnyCancellable?
    private var redrawObserver: AnyCancellable?
    private var toolObserver: AnyCancellable?
    private var textDraft: TextDraft?
    private var fadeLink: CADisplayLink?
    private var animatedRect: CGRect = .null

    private struct TextDraft {
        let field: NSTextField
        let point: CGPoint
        let color: InkColor
        let size: InkTextSize
    }

    var isEditingText: Bool { textDraft != nil }

    init(session: AnnotationSession, preferences: AppPreferences) {
        self.session = session
        self.preferences = preferences
        super.init(frame: .zero)
        redrawObserver = session.redraw.sink { [weak self] in
            self?.needsDisplay = true
            self?.updateFadeAnimation()
        }
        toolObserver = session.$tool.removeDuplicates().dropFirst().sink { [weak self] _ in
            guard let self else { return }
            cancelText()
            window?.invalidateCursorRects(for: self)
        }
        boardPreferencesObserver = preferences.$boardBackground.removeDuplicates().dropFirst().sink { [weak self] _ in
            self?.needsDisplay = true
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Annotation canvas")
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateFadeAnimation()
    }

    /// The area covered by temporary ink, including its halo.
    private var temporaryInkRect: CGRect {
        var marks = session.marks.filter { $0.lifetime != nil }
        if let pending = session.pending, pending.lifetime != nil { marks.append(pending) }
        return marks.reduce(CGRect.null) { rect, mark in
            rect.union(mark.visualBounds(in: bounds).insetBy(dx: -InkFade.margin, dy: -InkFade.margin))
        }
    }

    /// Runs a display-synced redraw only while temporary ink is on screen.
    private func updateFadeAnimation() {
        let animating = window != nil && !temporaryInkRect.isNull
        if animating, fadeLink == nil {
            let link = displayLink(target: self, selector: #selector(stepFade))
            link.add(to: .main, forMode: .common)
            fadeLink = link
        } else if !animating, let link = fadeLink {
            link.invalidate()
            fadeLink = nil
            animatedRect = .null
        }
    }

    @objc private func stepFade(_ link: CADisplayLink) {
        let rect = temporaryInkRect
        // Include the previous frame so the area a moved or removed mark left behind gets erased.
        let dirty = rect.union(animatedRect)
        if !dirty.isNull { setNeedsDisplay(dirty.intersection(bounds)) }
        animatedRect = rect
        if rect.isNull { updateFadeAnimation() }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        let cursor: NSCursor
        switch session.tool {
        case .pointer: return
        case .move: cursor = .openHand
        case .text: cursor = .iBeam
        default: cursor = .crosshair
        }
        addCursorRect(bounds, cursor: cursor)
    }

    override func mouseDown(with event: NSEvent) {
        let location = point(for: event)
        guard bounds.contains(location) else { return }
        if session.tool == .text {
            beginText(at: location)
        } else {
            session.begin(at: location, color: preferences.inkColor, width: preferences.inkWidth, bounds: bounds)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isEditingText else { return }
        session.drag(to: point(for: event), bounds: bounds)
    }

    override func mouseUp(with event: NSEvent) {
        guard !isEditingText else { return }
        session.end(at: point(for: event), bounds: bounds)
    }

    private func point(for event: NSEvent) -> CGPoint {
        let location = convert(event.locationInWindow, from: nil)
        guard session.isBoard else { return location }
        return CGPoint(x: min(max(location.x, bounds.minX), bounds.maxX),
                       y: min(max(location.y, bounds.minY), bounds.maxY))
    }

    private func beginText(at point: CGPoint) {
        cancelText()
        let area = bounds
        let field = NSTextField()
        let width = min(310, max(1, area.width - 16))
        let font = NSFont.systemFont(ofSize: CGFloat(preferences.inkTextSize.rawValue), weight: .semibold)
        field.font = font
        field.placeholderString = "Type a label…"
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.isEditable = true
        field.isSelectable = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.setAccessibilityLabel("Annotation text")
        field.delegate = self
        field.target = self
        field.action = #selector(commitText)
        let height = field.intrinsicContentSize.height
        field.frame = CGRect(x: min(max(point.x, area.minX + 8), max(area.minX, area.maxX - width - 8)),
                             y: min(max(point.y - height, area.minY + 8), max(area.minY, area.maxY - height - 8)),
                             width: width, height: height)
        textDraft = TextDraft(field: field, point: point, color: preferences.inkColor, size: preferences.inkTextSize)
        addSubview(field)
        if window?.makeFirstResponder(field) != true { cancelText() }
    }

    @objc private func commitText() {
        guard let draft = textDraft else { return }
        let text = draft.field.stringValue
        cancelText()
        session.addText(text, at: draft.point, color: draft.color, size: draft.size)
    }

    @discardableResult
    func cancelText() -> Bool {
        guard let draft = textDraft else { return false }
        removeTextField(draft)
        window?.makeFirstResponder(self)
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let draft = textDraft, let field = notification.object as? NSTextField, field === draft.field else { return }
        removeTextField(draft)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText(),
              let draft = textDraft else { return false }
        let text = textView.string
        cancelText()
        session.addText(text, at: draft.point, color: draft.color, size: draft.size)
        return true
    }

    private func removeTextField(_ draft: TextDraft) {
        textDraft = nil
        draft.field.delegate = nil
        draft.field.removeFromSuperview()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        if session.isBoard {
            context.setFillColor(preferences.boardBackground.color.cgColor)
        } else {
            // Keep the screen overlay hit-testable even where there is no ink.
            context.setFillColor(gray: 0, alpha: 0.012)
        }
        context.fill(dirtyRect)

        let now = ContinuousClock.now
        let time = CACurrentMediaTime()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        func render(_ mark: DrawingMark, progress: (elapsed: Double, lifetime: Double)?) {
            if let progress {
                let fade = InkFade(elapsed: progress.elapsed, lifetime: progress.lifetime,
                                   time: time, reduceMotion: reduceMotion)
                mark.drawFading(fade, in: context, bounds: bounds)
            } else {
                mark.draw(in: context, bounds: bounds)
            }
        }
        for mark in session.marks {
            render(mark, progress: session.fadeProgress(for: mark, at: now))
        }
        if let pending = session.pending {
            render(pending, progress: pending.lifetime.map { (0, $0.seconds) })
        }
        if let point = session.eraserPoint {
            let radius = AnnotationSession.eraserRadius
            let circle = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
            context.setStrokeColor(NSColor.black.withAlphaComponent(0.7).cgColor)
            context.setLineWidth(4)
            context.strokeEllipse(in: circle)
            context.setStrokeColor(NSColor.white.cgColor)
            context.setLineWidth(1.5)
            context.strokeEllipse(in: circle)
        }
    }
}
