import AppKit
import BatteryCore
import CoreGraphics

/// Static CoreGraphics monochrome circular battery gauge (Stats aesthetic, 0% GPU).
public final class CircularGaugeView: NSView {
    private var level: Int?
    private var state: ConnectionState = .disconnected

    public override var intrinsicContentSize: NSSize {
        NSSize(width: 64, height: 64)
    }

    public init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 64, height: 64))
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func update(level: Int?, state: ConnectionState) {
        if self.level != level || self.state != state {
            self.level = level
            self.state = state
            needsDisplay = true
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let lineWidth: CGFloat = 4.5
        let radius = min(bounds.width, bounds.height) / 2.0 - lineWidth
        let groupAlpha: CGFloat = (state == .online) ? 1.0 : 0.42
        let displayLevel: Int? = (state == .disconnected) ? nil : level

        // Track ring
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.14).cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()

        // Progress arc (clockwise from 12 o'clock)
        if let displayLevel, displayLevel > 0 {
            let fraction = CGFloat(min(100, max(0, displayLevel))) / 100.0
            let startAngle = CGFloat.pi / 2.0
            let endAngle = startAngle - (.pi * 2.0 * fraction)
            ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(groupAlpha).cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
            ctx.strokePath()
        }
        ctx.restoreGState()

        // Centered tabular percentage text
        let label = displayLevel.map { "\($0)%" } ?? "--"
        let font = NSFont.monospacedDigitSystemFont(ofSize: 14.5, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.labelColor.withAlphaComponent(groupAlpha),
        ]
        let nsStr = label as NSString
        let size = nsStr.size(withAttributes: attrs)
        nsStr.draw(
            at: CGPoint(x: center.x - size.width / 2.0, y: center.y - size.height / 2.0),
            withAttributes: attrs
        )
    }
}
