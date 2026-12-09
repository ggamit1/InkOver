import AppKit

enum DrawingTool: String, CaseIterable, Identifiable {
    case pointer, move, pen, highlighter, line, arrow, rectangle, oval, text, eraser

    var id: Self { self }
    var title: String { rawValue.capitalized }
    var samplesFreehand: Bool { self == .pen || self == .highlighter }

    var symbol: String {
        switch self {
        case .pointer: "cursorarrow"
        case .move: "arrow.up.and.down.and.arrow.left.and.right"
        case .pen: "pencil.tip"
        case .highlighter: "highlighter"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .oval: "oval"
        case .text: "textformat"
        case .eraser: "eraser"
        }
    }
}

struct DrawingMark {
    let id = UUID()
    let tool: DrawingTool
    let color: InkColor
    let width: InkWidth
    /// How long the mark stays before it fades away, or nil when it stays until removed.
    let lifetime: Duration?
    private(set) var start: CGPoint
    private(set) var end: CGPoint
    private var points: [CGPoint]
    private let text: String
    private let textSize: InkTextSize

    init(
        tool: DrawingTool, color: InkColor, width: InkWidth, start: CGPoint,
        text: String = "", textSize: InkTextSize = .medium, lifetime: Duration? = nil
    ) {
        self.tool = tool
        self.color = color
        self.width = width
        self.lifetime = lifetime
        self.start = start
        self.text = text
        self.textSize = textSize
        end = start
        points = tool.samplesFreehand ? [start] : []
    }

    mutating func update(to point: CGPoint) {
        guard point != end else { return }
        end = point
        if tool.samplesFreehand {
            points.append(point)
        }
    }

    func moved(by offset: CGVector, in bounds: CGRect) -> Self {
        guard offset != .zero else { return self }
        var mark = self
        if tool == .text {
            let frame = textLayout(in: bounds).frame
            let anchor = CGPoint(x: frame.minX + offset.dx, y: frame.maxY + offset.dy)
            let movedFrame = textFrame(size: frame.size, at: anchor, in: bounds)
            guard movedFrame.origin != frame.origin else { return self }
            mark.start = CGPoint(x: movedFrame.minX, y: movedFrame.maxY)
            mark.end = mark.start
        } else {
            let pathBounds = points.count == 1 ? CGRect(origin: start, size: .zero) : outline.boundingBoxOfPath
            let frame = pathBounds.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2)
            let dx = constrainedOffset(offset.dx, leading: bounds.minX - frame.minX, trailing: bounds.maxX - frame.maxX)
            let dy = constrainedOffset(offset.dy, leading: bounds.minY - frame.minY, trailing: bounds.maxY - frame.maxY)
            let translate = CGAffineTransform(translationX: dx, y: dy)
            mark.start = start.applying(translate)
            mark.end = end.applying(translate)
            mark.points = points.map { $0.applying(translate) }
        }
        return mark
    }

    private func constrainedOffset(_ offset: CGFloat, leading: CGFloat, trailing: CGFloat) -> CGFloat {
        // Keep normally sized marks on the canvas and allow clipped marks to move toward either edge.
        min(max(offset, min(0, leading, trailing)), max(0, leading, trailing))
    }

    var canCommit: Bool {
        switch tool {
        case .pen, .highlighter: true
        case .line, .arrow: distance >= 4
        case .rectangle, .oval: rectangle.width >= 4 && rectangle.height >= 4
        case .text: !text.isEmpty
        case .pointer, .move, .eraser: false
        }
    }

    private var lineWidth: CGFloat {
        CGFloat(width.rawValue) * (tool == .highlighter ? 3 : 1)
    }

    private var distance: CGFloat {
        hypot(end.x - start.x, end.y - start.y)
    }

    private var rectangle: CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
               width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    private var outline: CGPath {
        let path = CGMutablePath()
        switch tool {
        case .pen, .highlighter:
            path.addLines(between: points)
        case .line, .arrow:
            path.addLines(between: [start, end])
            if tool == .arrow, distance > 0 {
                let angle = atan2(end.y - start.y, end.x - start.x)
                let length = min(max(12, lineWidth * 3), distance * 0.52)
                let spread = CGFloat.pi / 6
                let left = CGPoint(x: end.x - length * cos(angle + spread), y: end.y - length * sin(angle + spread))
                let right = CGPoint(x: end.x - length * cos(angle - spread), y: end.y - length * sin(angle - spread))
                path.addLines(between: [left, end, right])
            }
        case .rectangle: path.addRect(rectangle)
        case .oval: path.addEllipse(in: rectangle)
        case .pointer, .move, .text, .eraser: break
        }
        return path
    }

    func draw(in context: CGContext, bounds: CGRect) {
        context.saveGState()
        defer { context.restoreGState() }

        if tool == .text {
            let layout = textLayout(in: bounds)
            let background = CGPath(roundedRect: layout.frame, cornerWidth: 7, cornerHeight: 7, transform: nil)
            context.setFillColor(gray: color == .black ? 0.96 : 0.07, alpha: 0.92)
            context.addPath(background)
            context.fillPath()
            layout.content.draw(with: layout.frame.insetBy(dx: 8, dy: 4),
                                options: [.usesLineFragmentOrigin, .usesFontLeading])
            return
        }

        let ink = color.nsColor.withAlphaComponent(tool == .highlighter ? 0.38 : 1).cgColor
        if points.count == 1 {
            context.setFillColor(ink)
            context.fillEllipse(in: CGRect(x: start.x - lineWidth / 2, y: start.y - lineWidth / 2,
                                           width: lineWidth, height: lineWidth))
        } else {
            context.setStrokeColor(ink)
            context.setLineWidth(lineWidth)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.addPath(outline)
            context.strokePath()
        }
    }

    /// The area the ink covers, used to limit animated redraws.
    func visualBounds(in bounds: CGRect) -> CGRect {
        if tool == .text { return textLayout(in: bounds).frame }
        if points.count == 1 {
            return CGRect(x: start.x - lineWidth / 2, y: start.y - lineWidth / 2, width: lineWidth, height: lineWidth)
        }
        return outline.boundingBoxOfPath.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2)
    }

    /// Points along the visible ink, in drawing order, for guiding the sheen.
    func trace(in bounds: CGRect) -> [CGPoint] {
        switch tool {
        case .pen, .highlighter:
            return points
        case .line, .arrow:
            return [start, end]
        case .rectangle:
            let r = rectangle
            return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                    CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.minY)]
        case .oval:
            let r = rectangle
            return (0...32).map { index in
                let angle = CGFloat(index) / 32 * 2 * .pi
                return CGPoint(x: r.midX + r.width / 2 * cos(angle), y: r.midY + r.height / 2 * sin(angle))
            }
        case .text:
            let r = textLayout(in: bounds).frame
            return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                    CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.minY)]
        case .pointer, .move, .eraser:
            return [start]
        }
    }

    /// The filled area of the ink, used to keep the sheen on the mark.
    func inkShape(in bounds: CGRect) -> CGPath {
        if tool == .text {
            return CGPath(roundedRect: textLayout(in: bounds).frame, cornerWidth: 7, cornerHeight: 7, transform: nil)
        }
        if points.count == 1 { return CGPath(ellipseIn: visualBounds(in: bounds), transform: nil) }
        return outline.copy(strokingWithWidth: lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 2)
    }

    func hitTest(from origin: CGPoint, to point: CGPoint, radius: CGFloat, bounds: CGRect) -> Bool {
        let steps = max(1, Int(ceil(hypot(point.x - origin.x, point.y - origin.y) / radius)))
        let locations = (0...steps).lazy.map { index in
            let fraction = CGFloat(index) / CGFloat(steps)
            return CGPoint(x: origin.x + (point.x - origin.x) * fraction,
                           y: origin.y + (point.y - origin.y) * fraction)
        }
        if tool == .text {
            let frame = textLayout(in: bounds).frame.insetBy(dx: -radius, dy: -radius)
            return locations.contains { frame.contains($0) }
        }
        if points.count == 1 {
            return locations.contains { hypot($0.x - start.x, $0.y - start.y) <= radius + lineWidth / 2 }
        }
        let path = outline
        let sweep = CGRect(x: min(origin.x, point.x), y: min(origin.y, point.y),
                           width: abs(point.x - origin.x), height: abs(point.y - origin.y))
            .insetBy(dx: -(radius + lineWidth), dy: -(radius + lineWidth))
        guard sweep.intersects(path.boundingBoxOfPath.insetBy(dx: -1, dy: -1)) else { return false }
        let stroke = path.copy(strokingWithWidth: lineWidth + 2 * radius, lineCap: .round,
                               lineJoin: .round, miterLimit: 2)
        return locations.contains { stroke.contains($0) }
    }

    func containsInterior(_ point: CGPoint) -> Bool {
        switch tool {
        case .rectangle: rectangle.contains(point)
        case .oval: outline.contains(point)
        default: false
        }
    }

    private func textLayout(in bounds: CGRect) -> (content: NSAttributedString, frame: CGRect) {
        let (content, size) = measuredText(maxWidth: max(1, min(400, bounds.width - 28)))
        return (content, textFrame(size: size, at: start, in: bounds))
    }

    private func textFrame(size: CGSize, at anchor: CGPoint, in bounds: CGRect) -> CGRect {
        let height = min(max(1, bounds.height - 12), size.height)
        let x = min(max(anchor.x, bounds.minX + 6), max(bounds.minX, bounds.maxX - size.width - 6))
        let y = min(max(anchor.y - height, bounds.minY + 6), max(bounds.minY, bounds.maxY - height - 6))
        return CGRect(x: x, y: y, width: size.width, height: height)
    }

    private func measuredText(maxWidth: CGFloat) -> (content: NSAttributedString, size: CGSize) {
        let content = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: CGFloat(textSize.rawValue), weight: .semibold),
            .foregroundColor: color.nsColor,
        ])
        let measured = content.boundingRect(with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
                                            options: [.usesLineFragmentOrigin, .usesFontLeading])
        return (content, CGSize(width: min(maxWidth, ceil(measured.width)) + 16, height: ceil(measured.height) + 8))
    }
}
