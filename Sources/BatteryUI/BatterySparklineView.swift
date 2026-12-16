import AppKit
import BatteryCore
import CoreGraphics

/// Lightweight Stats-style monochrome battery trend chart drawn on-demand via CoreGraphics.
public final class BatterySparklineView: NSView {
    private var series: [(name: String, samples: [BatterySample])] = []
    public var drawsOwnBackground: Bool = true

    public override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 44)
    }

    public init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 256, height: 44))
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func update(devices: [DeviceSnapshot]) {
        let next = devices.map { ($0.descriptor.name, $0.history) }
        self.series = next
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let chartRect = drawsOwnBackground ? bounds.insetBy(dx: 2, dy: 4) : bounds.insetBy(dx: 0, dy: 2)
        guard chartRect.width > 10, chartRect.height > 10 else { return }

        if drawsOwnBackground {
            let bgPath = CGPath(roundedRect: chartRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
            ctx.setFillColor(NSColor.labelColor.withAlphaComponent(0.045).cgColor)
            ctx.addPath(bgPath)
            ctx.fillPath()
        }

        let plotRect = drawsOwnBackground ? chartRect.insetBy(dx: 8, dy: 8) : chartRect.insetBy(dx: 4, dy: 6)

        // Subtle 50% dashed reference line
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(0.5)
        ctx.setLineDash(phase: 0, lengths: [2, 3])
        ctx.move(to: CGPoint(x: plotRect.minX, y: plotRect.midY))
        ctx.addLine(to: CGPoint(x: plotRect.maxX, y: plotRect.midY))
        ctx.strokePath()
        ctx.restoreGState()

        let plottable = series.enumerated().filter { $0.element.samples.count >= 2 }
        guard !plottable.isEmpty else {
            let hint = "电量变化曲线" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10, weight: .regular),
                .foregroundColor: NSColor.tertiaryLabelColor,
            ]
            let size = hint.size(withAttributes: attrs)
            hint.draw(
                at: CGPoint(x: plotRect.midX - size.width / 2, y: plotRect.midY - size.height / 2),
                withAttributes: attrs
            )
            return
        }

        let dashPatterns: [[CGFloat]] = [[], [4, 2.5], [1.5, 2.5], [6, 2, 1.5, 2]]
        let alphas: [CGFloat] = [0.88, 0.58, 0.42, 0.35]

        for (seriesIdx, entry) in plottable {
            let samples = entry.samples
            let count = samples.count
            guard count >= 2 else { continue }

            ctx.saveGState()
            let alpha = alphas[seriesIdx % alphas.count]
            let dash = dashPatterns[seriesIdx % dashPatterns.count]
            ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(alpha).cgColor)
            ctx.setLineWidth(1.4)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            if !dash.isEmpty {
                ctx.setLineDash(phase: 0, lengths: dash)
            }

            for (i, sample) in samples.enumerated() {
                let x = plotRect.minX + plotRect.width * (CGFloat(i) / CGFloat(count - 1))
                let normalized = CGFloat(min(100, max(0, sample.level))) / 100.0
                let y = plotRect.minY + plotRect.height * normalized
                if i == 0 {
                    ctx.move(to: CGPoint(x: x, y: y))
                } else {
                    ctx.addLine(to: CGPoint(x: x, y: y))
                }
            }
            ctx.strokePath()
            ctx.restoreGState()
        }
    }
}
