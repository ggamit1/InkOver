import AppKit
import Carbon.HIToolbox
import Combine
import QuartzCore
import ScreenCaptureKit
import SwiftUI

@MainActor
final class OverlayWindowController: NSObject, NSWindowDelegate, ObservableObject {
    // Full-screen board, toolbar, and cursor ring stack above the system menu bar.
    static let boardLevel = NSWindow.Level.statusBar.rawValue + 1

    @Published private(set) var screenshotStatus: ScreenshotStatus = .ready

    private let session: AnnotationSession
    private let preferences: AppPreferences
    private var panel: AnnotationPanel?
    private var toolbarPanel: FloatingPanel?
    private var showToolbarPanel: FloatingPanel?
    private var clearBannerPanel: FloatingPanel?
    private weak var canvas: DrawingCanvasView?
    private var toolObserver: AnyCancellable?
    private var boardObserver: AnyCancellable?
    private var dockObserver: AnyCancellable?
    private var clearObserver: AnyCancellable?
    private var toolbarArea = CGRect.zero
    private var dragStart: (pointer: CGPoint, origin: CGPoint)?
    private var screenshotTask: Task<Void, Never>?
    private var clearBannerTask: Task<Void, Never>?

    init(session: AnnotationSession, preferences: AppPreferences) {
        self.session = session
        self.preferences = preferences
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensDidChange),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(stop), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil
        )
        dockObserver = Publishers.Merge(
            preferences.$toolbarDock.removeDuplicates().dropFirst().map { (false, $0) },
            preferences.$boardToolbarDock.removeDuplicates().dropFirst().map { (true, $0) }
        ).sink { [weak self] isBoard, dock in self?.updateToolbarDock(dock, isBoard: isBoard) }
        boardObserver = session.$isBoard.removeDuplicates().dropFirst().sink { [weak self] isBoard in
            self?.updateBoardMode(isBoard)
        }
        clearObserver = session.inkCleared.sink { [weak self] reason in
            self?.showClearBanner(reason)
        }
    }

    private static func annotationLevel(isBoard: Bool) -> Int {
        isBoard ? boardLevel : NSWindow.Level.mainMenu.rawValue - 2
    }

    func toggle() {
        if session.isAnnotating {
            stop()
        } else {
            start()
        }
    }

    func start() {
        guard panel == nil else { return }
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main,
              let displayID = screen.displayID else { return }

        let window = AnnotationPanel(frame: screen.frame, title: "ScreenInklet Annotation",
                                     level: Self.annotationLevel(isBoard: session.isBoard))
        let canvas = DrawingCanvasView(session: session, preferences: preferences)
        window.contentView = canvas
        window.delegate = self
        window.initialFirstResponder = canvas
        window.onExit = { [weak self, weak canvas] in
            if canvas?.cancelText() != true { self?.stop() }
        }
        window.onHistory = { [weak canvas, weak session] redo in
            guard canvas?.isEditingText == false else { return false }
            if redo { session?.redo() } else { session?.undo() }
            return true
        }
        window.onShowToolbar = { [weak self, weak canvas] in
            guard let self, session.isBoard, toolbarPanel == nil, canvas?.isEditingText == false else { return false }
            showToolbar()
            return true
        }
        panel = window
        self.canvas = canvas

        session.activate(displayID: displayID)
        window.makeFirstResponder(canvas)
        window.orderFrontRegardless()
        window.makeKey()

        toolObserver = session.$tool.removeDuplicates().dropFirst().sink { [weak self] tool in
            self?.updateInput(for: tool)
        }

        showToolbar()
    }

    func toggleToolbar() {
        if panel == nil {
            start()
        } else if toolbarPanel == nil {
            showToolbar()
        } else {
            hideToolbar()
        }
    }

    private func showToolbar() {
        let isBoard = session.isBoard
        showToolbar(dock: preferences.preferredToolbarDock(isBoard: isBoard), isBoard: isBoard)
    }

    private func showToolbar(dock: ToolbarDock, isBoard: Bool, animated: Bool = true) {
        guard toolbarPanel == nil, let canvas, let annotationScreen = panel?.screen else { return }
        dismissShowToolbarButton()
        let placement = preferences.toolbarPlacement(isBoard: isBoard)
        let floatingScreen = placement.flatMap { placement in
            NSScreen.screens.first { $0.displayID == placement.displayID }
        }
        toolbarArea = toolbarBounds(on: floatingScreen ?? annotationScreen, isBoard: isBoard)
        let toolbar = ToolbarHostingView(rootView: DrawingToolbar(
            session: session, preferences: preferences, overlay: self, dock: dock, availableSize: toolbarArea.size,
            onBoard: { [weak canvas, weak session] in
                canvas?.cancelText()
                session?.toggleBoard()
            }
        ))
        toolbar.sizingOptions = .intrinsicContentSize
        let size = toolbar.fittingSize
        let origin = Self.toolbarOrigin(for: size, dock: dock, position: floatingScreen == nil ? nil : placement?.position,
                                        in: toolbarArea)
        let frame = CGRect(origin: origin, size: size)
        let toolbarPanel = FloatingPanel(frame: frame, title: "ScreenInklet Toolbar",
                                         level: Self.annotationLevel(isBoard: isBoard) + 1)
        toolbarPanel.contentView = toolbar
        self.toolbarPanel = toolbarPanel
        session.isToolbarVisible = true
        if animated { revealPanel(toolbarPanel) } else { toolbarPanel.orderFrontRegardless() }
    }

    private func updateBoardMode(_ isBoard: Bool) {
        guard let panel else { return }
        dismissClearBanner()
        panel.level = NSWindow.Level(rawValue: Self.annotationLevel(isBoard: isBoard))
        if toolbarPanel != nil {
            rebuildToolbar(dock: preferences.preferredToolbarDock(isBoard: isBoard), isBoard: isBoard)
        } else if isBoard {
            showBoardToolbarButton()
        } else {
            dismissShowToolbarButton()
        }
    }

    func resetToolbarPosition() {
        let isBoard = session.isAnnotating && session.isBoard
        updateToolbarDock(preferences.preferredToolbarDock(isBoard: isBoard), isBoard: isBoard)
    }

    private func updateToolbarDock(_ dock: ToolbarDock, isBoard: Bool) {
        preferences.setToolbarPlacement(nil, isBoard: isBoard)
        guard session.isBoard == isBoard else { return }
        rebuildToolbar(dock: dock, isBoard: isBoard)
    }

    private func rebuildToolbar(dock: ToolbarDock, isBoard: Bool) {
        dragStart = nil
        guard let toolbarPanel else { return }
        self.toolbarPanel = nil
        toolbarPanel.close()
        showToolbar(dock: dock, isBoard: isBoard, animated: false)
    }

    private func toolbarBounds(on screen: NSScreen, isBoard: Bool) -> CGRect {
        guard isBoard, screen.displayID == panel?.screen?.displayID else { return screen.visibleFrame }
        let frame = screen.frame
        let insets = screen.safeAreaInsets
        return CGRect(x: frame.minX + insets.left, y: frame.minY + insets.bottom,
                      width: frame.width - insets.left - insets.right,
                      height: frame.height - insets.bottom - insets.top)
    }

    private static func toolbarOrigin(for size: CGSize, dock: ToolbarDock, position: CGPoint?, in area: CGRect) -> CGPoint {
        if let position {
            return CGPoint(x: area.minX + position.x * max(0, area.width - size.width),
                           y: area.minY + position.y * max(0, area.height - size.height))
        }
        let centerX = area.midX - size.width / 2
        let inset: CGFloat = 10
        let origin: CGPoint
        switch dock {
        case .top:
            origin = CGPoint(x: centerX, y: area.maxY - size.height - inset)
        case .bottom:
            origin = CGPoint(x: centerX, y: area.minY + inset)
        case .left:
            origin = CGPoint(x: area.minX + inset, y: area.midY - size.height / 2)
        case .right:
            origin = CGPoint(x: area.maxX - size.width - inset, y: area.midY - size.height / 2)
        }
        return clampedToolbarOrigin(origin, size: size, in: area)
    }

    @objc func stop() {
        guard let panel else { return }
        self.panel = nil
        screenshotTask?.cancel()
        screenshotTask = nil
        screenshotStatus = .ready
        dismissClearBanner()
        dismissShowToolbarButton()
        toolObserver = nil
        canvas?.cancelText()
        panel.delegate = nil
        panel.ignoresMouseEvents = true
        panel.orderOut(nil)
        panel.close()
        session.deactivate()

        hideToolbar()
    }

    private func updateInput(for tool: DrawingTool) {
        guard let panel, let canvas else { return }
        let isPointer = tool == .pointer
        guard panel.ignoresMouseEvents != isPointer else { return }
        panel.ignoresMouseEvents = isPointer
        if isPointer {
            canvas.cancelText()
            panel.disableCursorRects()
            // Ordering out relinquishes the nonactivating panel's key focus.
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        } else {
            panel.enableCursorRects()
            panel.makeFirstResponder(canvas)
            panel.makeKey()
        }
    }

    private func revealPanel(_ window: NSWindow) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            window.orderFrontRegardless()
            return
        }

        window.alphaValue = 0
        window.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.20
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 1
        }
    }

    private func showClearBanner(_ reason: InkClearReason) {
        // Faded marks dissolve on screen, so only VoiceOver users need to hear about them.
        guard reason == .manual else {
            AccessibilityNotification.Announcement("Ink faded").post()
            return
        }
        guard let panel, let screen = panel.screen else { return }
        let message = "Ink cleared"
        guard clearBannerPanel?.title != message else { return }
        dismissClearBanner()

        let content = NSHostingView(rootView: Label(message, systemImage: "checkmark")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.black.opacity(0.88), in: Capsule())
            .overlay { Capsule().strokeBorder(.white.opacity(0.22)) }
            .fixedSize()
            .accessibilityHidden(true))
        let size = content.fittingSize
        let area = screen.visibleFrame
        let inset: CGFloat = 14
        var frame = CGRect(x: area.midX - size.width / 2, y: area.maxY - size.height - inset,
                           width: size.width, height: size.height)
        if let toolbar = toolbarPanel?.frame.insetBy(dx: -8, dy: -8), frame.intersects(toolbar) {
            frame.origin.y = max(area.minY + inset, toolbar.minY - size.height)
        }

        let banner = FloatingPanel(frame: frame, title: message, level: panel.level.rawValue + 1)
        banner.contentView = content
        banner.ignoresMouseEvents = true
        clearBannerPanel = banner
        revealPanel(banner)
        AccessibilityNotification.Announcement(message).post()

        clearBannerTask = Task { [weak self, weak banner] in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled, let self, let banner else { return }
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                await NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.20
                    context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                    banner.animator().alphaValue = 0
                }
                guard !Task.isCancelled else { return }
            }
            dismissClearBanner()
        }
    }

    private func dismissClearBanner() {
        clearBannerTask?.cancel()
        clearBannerTask = nil
        clearBannerPanel?.close()
        clearBannerPanel = nil
    }

    func hideToolbar() {
        guard let toolbar = toolbarPanel else { return }
        toolbarPanel = nil
        dragStart = nil
        session.isToolbarVisible = false
        toolbar.ignoresMouseEvents = true
        if session.isBoard { showBoardToolbarButton() }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            toolbar.close()
            return
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.13
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            toolbar.animator().alphaValue = 0
        } completionHandler: {
            Task { @MainActor in toolbar.close() }
        }
    }

    private func showBoardToolbarButton() {
        guard showToolbarPanel == nil, let screen = panel?.screen else { return }
        let content = ToolbarHostingView(rootView: BoardToolbarButton { [weak self] in self?.showToolbar() })
        let size = content.fittingSize
        let area = toolbarBounds(on: screen, isBoard: true)
        let origin = Self.toolbarOrigin(for: size, dock: .bottom, position: nil, in: area)
        let buttonPanel = FloatingPanel(frame: CGRect(origin: origin, size: size), title: "Show Toolbar",
                                        level: Self.boardLevel + 1)
        buttonPanel.contentView = content
        showToolbarPanel = buttonPanel
        revealPanel(buttonPanel)
    }

    private func dismissShowToolbarButton() {
        showToolbarPanel?.close()
        showToolbarPanel = nil
    }

    func moveToolbar(with event: NSEvent) {
        guard let toolbarPanel else { return }
        if event.type == .leftMouseDown {
            let pointer = toolbarPanel.convertPoint(toScreen: event.locationInWindow)
            dragStart = (pointer, toolbarPanel.frame.origin)
            return
        }
        guard let start = dragStart else { return }
        let pointer = NSEvent.mouseLocation
        let proposed = CGPoint(x: start.origin.x + pointer.x - start.pointer.x,
                               y: start.origin.y + pointer.y - start.pointer.y)
        if event.type == .leftMouseDragged {
            toolbarPanel.setFrameOrigin(proposed)
            return
        }
        dragStart = nil
        guard pointer != start.pointer || toolbarPanel.frame.origin != start.origin,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? toolbarPanel.screen,
              let displayID = screen.displayID else { return }

        let previousSize = toolbarArea.size
        let isBoard = session.isBoard
        toolbarArea = toolbarBounds(on: screen, isBoard: isBoard)
        let origin = Self.clampedToolbarOrigin(proposed, size: toolbarPanel.frame.size, in: toolbarArea)
        let travelX = max(0, toolbarArea.width - toolbarPanel.frame.width)
        let travelY = max(0, toolbarArea.height - toolbarPanel.frame.height)
        let position = CGPoint(x: travelX > 0 ? (origin.x - toolbarArea.minX) / travelX : 0.5,
                               y: travelY > 0 ? (origin.y - toolbarArea.minY) / travelY : 0.5)
        preferences.setToolbarPlacement(ToolbarPlacement(displayID: displayID, position: position), isBoard: isBoard)
        if previousSize == toolbarArea.size {
            toolbarPanel.setFrameOrigin(origin)
        } else {
            rebuildToolbar(dock: preferences.preferredToolbarDock(isBoard: isBoard), isBoard: isBoard)
        }
    }

    private static func clampedToolbarOrigin(_ origin: CGPoint, size: CGSize, in area: CGRect) -> CGPoint {
        let x = min(max(origin.x, area.minX), max(area.minX, area.maxX - size.width))
        let y = min(max(origin.y, area.minY), max(area.minY, area.maxY - size.height))
        return CGPoint(x: x, y: y)
    }

    func takeScreenshot() {
        guard screenshotStatus != .capturing else { return }
        screenshotTask?.cancel()
        screenshotStatus = .capturing
        screenshotTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await copyScreenshot()
                guard !Task.isCancelled else { return }
                screenshotStatus = .copied
            } catch {
                guard !Task.isCancelled else { return }
                screenshotStatus = .failed(error.localizedDescription)
            }
            AccessibilityNotification.Announcement(screenshotStatus.help).post()
            if screenshotStatus == .copied {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                screenshotStatus = .ready
            }
            screenshotTask = nil
        }
    }

    private func copyScreenshot() async throws {
        try Task.checkCancellation()
        guard let panel, let displayID = panel.screen?.displayID else { throw ScreenshotError.unavailable }
        canvas?.displayIfNeeded()
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            if !CGPreflightScreenCaptureAccess() { throw ScreenshotError.permission }
            throw error
        }
        guard panel === self.panel, let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw ScreenshotError.unavailable
        }
        let overlayIDs = [toolbarPanel, showToolbarPanel, clearBannerPanel].compactMap { window in
            window.flatMap { CGWindowID(exactly: $0.windowNumber) }
        }
        let excluded = content.windows.filter { overlayIDs.contains($0.windowID) }
        let filter = SCContentFilter(display: display, excludingWindows: excluded)
        let configuration = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        configuration.width = Int((filter.contentRect.width * scale).rounded())
        configuration.height = Int((filter.contentRect.height * scale).rounded())
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        try Task.checkCancellation()
        guard panel === self.panel else { throw ScreenshotError.unavailable }
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw ScreenshotError.clipboard
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setData(png, forType: .png) else { throw ScreenshotError.clipboard }
    }

    @objc private func screensDidChange() {
        stop()
        session.retainDisplays(Set(NSScreen.screens.compactMap(\.displayID)))
    }

    func windowDidResignKey(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === panel, !window.ignoresMouseEvents {
            stop()
        }
    }
}

private enum ScreenshotError: LocalizedError {
    case permission, unavailable, clipboard

    var errorDescription: String? {
        switch self {
        case .permission: "Allow ScreenInklet to record the screen in System Settings, then try again."
        case .unavailable: "The annotation display is unavailable."
        case .clipboard: "The screenshot could not be copied to the clipboard."
        }
    }
}

private class FloatingPanel: NSPanel {
    init(frame: CGRect, title: String, level: Int) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        setFrame(frame, display: false)
        self.title = title
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isMovable = false
        isExcludedFromWindowsMenu = true
        self.level = NSWindow.Level(rawValue: level)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    required init?(coder: NSCoder) { nil }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class ToolbarHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class AnnotationPanel: FloatingPanel {
    var onExit: (() -> Void)?
    var onHistory: ((Bool) -> Bool)?
    var onShowToolbar: (() -> Bool)?

    override var canBecomeKey: Bool { !ignoresMouseEvents }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if event.keyCode == UInt16(kVK_Escape), modifiers.isEmpty {
                onExit?()
                return
            }
            if event.keyCode == UInt16(kVK_Tab), modifiers.isEmpty, !event.isARepeat, onShowToolbar?() == true {
                return
            }
            let historyShortcut = modifiers == .command || modifiers == [.command, .shift]
            if historyShortcut, event.charactersIgnoringModifiers?.lowercased() == "z",
               !event.isARepeat, onHistory?(modifiers.contains(.shift)) == true {
                return
            }
        }
        super.sendEvent(event)
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}
