import AppKit
import Combine

enum InkClearReason {
    case automatic, manual
}

@MainActor
final class AnnotationSession: ObservableObject {
    @Published private(set) var tool: DrawingTool = .pen
    @Published private(set) var isAnnotating = false
    @Published var isToolbarVisible = false
    @Published private(set) var isBoard = false
    @Published private(set) var markCount = 0
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published var shortcutError: OSStatus?

    let redraw = PassthroughSubject<Void, Never>()
    let inkCleared = PassthroughSubject<InkClearReason, Never>()
    private(set) var pending: DrawingMark?
    private(set) var eraserPoint: CGPoint?
    private var erasedMarkIDs: Set<UUID> = []
    private var markDrag: MarkDrag?
    private var previousDrawingTool: DrawingTool = .pen
    private var displayID: CGDirectDisplayID?
    private var canvases: [Surface: Canvas] = [:]
    /// The lifetime given to new marks; existing marks keep the lifetime they were drawn with.
    private var autoClearDelay: AutoClearDelay?
    private var autoClearObserver: AnyCancellable?
    private var autoClearTimers: [UUID: AutoClearTimer] = [:]

    static let eraserRadius: CGFloat = 12

    init(preferences: AppPreferences) {
        autoClearObserver = preferences.$autoClearEnabled.combineLatest(preferences.$autoClearDelay)
            .map { enabled, delay in enabled ? delay : nil }
            .removeDuplicates()
            .sink { [weak self] delay in self?.updateAutoClear(delay) }
    }

    private struct Surface: Hashable {
        let displayID: CGDirectDisplayID
        let isBoard: Bool
    }

    private struct MarkDrag {
        let surface: Surface
        let original: DrawingMark
        let origin: CGPoint
        var preview: DrawingMark

        func mark(at point: CGPoint, in bounds: CGRect) -> DrawingMark {
            original.moved(by: CGVector(dx: point.x - origin.x, dy: point.y - origin.y), in: bounds)
        }
    }

    private struct AutoClearTimer {
        let startedAt: ContinuousClock.Instant
        let task: Task<Void, Never>
    }

    private var surface: Surface? {
        displayID.map { Surface(displayID: $0, isBoard: isBoard) }
    }

    var marks: [DrawingMark] {
        guard let surface, let canvas = canvases[surface] else { return [] }
        if let markDrag, markDrag.surface == surface {
            return canvas.marks.map { $0.id == markDrag.original.id ? markDrag.preview : $0 }
        }
        guard !erasedMarkIDs.isEmpty else { return canvas.marks }
        return canvas.marks.filter { !erasedMarkIDs.contains($0.id) }
    }

    func activate(displayID: CGDirectDisplayID) {
        self.displayID = displayID
        if tool == .pointer { tool = previousDrawingTool }
        isAnnotating = true
        refresh()
    }

    func deactivate() {
        displayID = nil
        isAnnotating = false
        refresh()
    }

    func selectTool(_ tool: DrawingTool) {
        guard self.tool != tool else { return }
        if tool == .pointer {
            isBoard = false
        } else {
            previousDrawingTool = tool
        }
        self.tool = tool
        refresh()
    }

    func toggleBoard() {
        guard isAnnotating else { return }
        if tool == .pointer { tool = previousDrawingTool }
        isBoard.toggle()
        refresh()
    }

    func retainDisplays(_ displayIDs: Set<CGDirectDisplayID>) {
        for (surface, canvas) in canvases where !displayIDs.contains(surface.displayID) {
            for mark in canvas.marks {
                autoClearTimers.removeValue(forKey: mark.id)?.task.cancel()
            }
        }
        canvases = canvases.filter { displayIDs.contains($0.key.displayID) }
    }

    func begin(at point: CGPoint, color: InkColor, width: InkWidth, bounds: CGRect) {
        guard let surface else { return }
        switch tool {
        case .move:
            let marks = (canvases[surface]?.marks ?? []).reversed()
            let hit = marks.first { $0.hitTest(from: point, to: point, radius: 6, bounds: bounds) }
                ?? marks.first { $0.containsInterior(point) }
            if let mark = hit {
                markDrag = MarkDrag(surface: surface, original: mark, origin: point, preview: mark)
                autoClearTimers[mark.id]?.task.cancel()
            }
        case .eraser:
            eraserPoint = point
            erase(to: point, bounds: bounds)
        case .pointer, .text:
            return
        default:
            pending = DrawingMark(tool: tool, color: color, width: width, start: point, lifetime: newMarkLifetime)
        }
        redraw.send()
    }

    func drag(to point: CGPoint, bounds: CGRect) {
        if var drag = markDrag {
            drag.preview = drag.mark(at: point, in: bounds)
            markDrag = drag
        } else if eraserPoint != nil {
            erase(to: point, bounds: bounds)
        } else {
            pending?.update(to: point)
        }
        redraw.send()
    }

    func end(at point: CGPoint, bounds: CGRect) {
        guard let surface else { return }
        if let drag = markDrag {
            let moved = drag.mark(at: point, in: bounds)
            if moved.start != drag.original.start {
                autoClearTimers.removeValue(forKey: moved.id)
                record(.move(from: drag.original, to: moved), on: surface)
            }
        } else if eraserPoint != nil {
            erase(to: point, bounds: bounds)
            if let canvas = canvases[surface], !erasedMarkIDs.isEmpty {
                let removed = canvas.marks.enumerated().compactMap { index, mark in
                    erasedMarkIDs.contains(mark.id) ? IndexedMark(index: index, mark: mark) : nil
                }
                record(.remove(removed), on: surface)
            }
        } else if var mark = pending {
            mark.update(to: point)
            if mark.canCommit { append(mark, to: surface) }
        }
        refresh()
    }

    func addText(_ text: String, at point: CGPoint, color: InkColor, size: InkTextSize) {
        guard let surface else { return }
        let cleaned = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard !cleaned.isEmpty else { return }
        append(DrawingMark(tool: .text, color: color, width: .regular,
                           start: point, text: cleaned, textSize: size, lifetime: newMarkLifetime), to: surface)
        refresh()
    }

    func undo() {
        guard let surface else { return }
        if let edit = canvases[surface]?.undo() { updateTimers(for: edit, on: surface) }
        refresh()
    }

    func redo() {
        guard let surface else { return }
        if let edit = canvases[surface]?.redo() { updateTimers(for: edit, on: surface) }
        refresh()
    }

    func clear() {
        guard let surface, let canvas = canvases[surface], !canvas.marks.isEmpty else { return }
        let removed = canvas.marks.enumerated().map { IndexedMark(index: $0.offset, mark: $0.element) }
        record(.remove(removed), on: surface)
        refresh()
        inkCleared.send(.manual)
    }

    private func expireMark(_ id: UUID, on surface: Surface) {
        guard let canvas = canvases[surface], let index = canvas.marks.firstIndex(where: { $0.id == id }) else { return }
        record(.remove([IndexedMark(index: index, mark: canvas.marks[index])]), on: surface)
        if surface == self.surface {
            erasedMarkIDs.remove(id)
            refreshCanvasState()
            inkCleared.send(.automatic)
        }
    }

    private var newMarkLifetime: Duration? {
        autoClearDelay.map { .seconds($0.rawValue) }
    }

    /// Toggling the mode or changing the delay only affects marks drawn afterward.
    private func updateAutoClear(_ delay: AutoClearDelay?) {
        autoClearDelay = delay
    }

    /// How far a temporary mark is through its lifetime, or nil for a mark that stays.
    func fadeProgress(for mark: DrawingMark, at now: ContinuousClock.Instant) -> (elapsed: Double, lifetime: Double)? {
        guard let lifetime = mark.lifetime?.seconds else { return nil }
        guard mark.id != markDrag?.original.id, let timer = autoClearTimers[mark.id] else { return (0, lifetime) }
        return (min(max((now - timer.startedAt).seconds, 0), lifetime), lifetime)
    }

    private func scheduleAutoClear(for mark: DrawingMark, on surface: Surface) {
        let id = mark.id
        guard let lifetime = mark.lifetime, id != markDrag?.original.id else { return }
        let previousTimer = autoClearTimers.removeValue(forKey: id)
        previousTimer?.task.cancel()
        let now = ContinuousClock.now
        // A resumed mark always keeps enough time to play its fade-out.
        let fade = Duration.seconds(InkFade.fadeDuration(for: lifetime.seconds))
        let startedAt = max(previousTimer?.startedAt ?? now, now - (lifetime - fade))
        let deadline = startedAt.advanced(by: lifetime)
        let task = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            autoClearTimers.removeValue(forKey: id)
            expireMark(id, on: surface)
        }
        autoClearTimers[id] = AutoClearTimer(startedAt: startedAt, task: task)
    }

    private func erase(to point: CGPoint, bounds: CGRect) {
        guard let eraserPoint, let surface else { return }
        let marks = canvases[surface]?.marks ?? []
        for mark in marks where !erasedMarkIDs.contains(mark.id) {
            if mark.hitTest(from: eraserPoint, to: point, radius: Self.eraserRadius, bounds: bounds) {
                erasedMarkIDs.insert(mark.id)
            }
        }
        self.eraserPoint = point
    }

    private func append(_ mark: DrawingMark, to surface: Surface) {
        let index = canvases[surface]?.marks.count ?? 0
        record(.insert([IndexedMark(index: index, mark: mark)]), on: surface)
    }

    private func record(_ edit: CanvasEdit, on surface: Surface) {
        canvases[surface, default: Canvas()].record(edit)
        updateTimers(for: edit, on: surface)
    }

    private func updateTimers(for edit: CanvasEdit, on surface: Surface) {
        switch edit {
        case .insert(let entries):
            for entry in entries { scheduleAutoClear(for: entry.mark, on: surface) }
        case .remove(let entries):
            for entry in entries { autoClearTimers.removeValue(forKey: entry.mark.id)?.task.cancel() }
        case .move:
            break
        }
    }

    private func refresh() {
        pending = nil
        eraserPoint = nil
        erasedMarkIDs.removeAll()
        if let drag = markDrag {
            markDrag = nil
            if canvases[drag.surface]?.marks.contains(where: { $0.id == drag.original.id }) == true {
                scheduleAutoClear(for: drag.original, on: drag.surface)
            }
        }
        refreshCanvasState()
    }

    private func refreshCanvasState() {
        let canvas = surface.flatMap { canvases[$0] }
        markCount = canvas?.marks.count ?? 0
        canUndo = !(canvas?.undoHistory.isEmpty ?? true)
        canRedo = !(canvas?.redoHistory.isEmpty ?? true)
        redraw.send()
    }
}

private struct IndexedMark {
    let index: Int
    let mark: DrawingMark
}

private enum CanvasEdit {
    case insert([IndexedMark])
    case remove([IndexedMark])
    case move(from: DrawingMark, to: DrawingMark)

    var inverse: Self {
        switch self {
        case .insert(let marks): .remove(marks)
        case .remove(let marks): .insert(marks)
        case .move(let original, let moved): .move(from: moved, to: original)
        }
    }
}

private struct Canvas {
    var marks: [DrawingMark] = []
    var undoHistory: [CanvasEdit] = []
    var redoHistory: [CanvasEdit] = []

    mutating func record(_ edit: CanvasEdit) {
        apply(edit)
        undoHistory.append(edit)
        redoHistory.removeAll()
    }

    mutating func undo() -> CanvasEdit? {
        guard let edit = undoHistory.popLast() else { return nil }
        let inverse = edit.inverse
        apply(inverse)
        redoHistory.append(edit)
        return inverse
    }

    mutating func redo() -> CanvasEdit? {
        guard let edit = redoHistory.popLast() else { return nil }
        apply(edit)
        undoHistory.append(edit)
        return edit
    }

    private mutating func apply(_ edit: CanvasEdit) {
        switch edit {
        case .insert(let entries):
            for entry in entries { marks.insert(entry.mark, at: entry.index) }
        case .remove(let entries):
            for entry in entries.reversed() { marks.remove(at: entry.index) }
        case .move(_, let mark):
            if let index = marks.firstIndex(where: { $0.id == mark.id }) {
                marks[index] = mark
            }
        }
    }
}
