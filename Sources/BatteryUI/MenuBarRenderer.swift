import AppKit
import BatteryCore
import CoreGraphics

public struct MenuBarItemRenderKey: Equatable, Sendable {
    public let id: String
    public let kind: PeripheralKind
    public let level: Int?
    public let state: ConnectionState
    public let isCharging: Bool
    public let isWired: Bool

    public init(
        id: String,
        kind: PeripheralKind,
        level: Int?,
        state: ConnectionState,
        isCharging: Bool = false,
        isWired: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.level = level
        self.state = state
        self.isCharging = isCharging
        self.isWired = isWired
    }
}

public struct MenuBarRenderKey: Equatable, Sendable {
    public let items: [MenuBarItemRenderKey]
    public let layout: MenuBarLayout

    public init(items: [MenuBarItemRenderKey], layout: MenuBarLayout) {
        self.items = items
        self.layout = layout
    }
}

/// Renders a single transparent monochrome `NSImage(isTemplate: true)` for macOS `NSStatusItem`.
/// Never paints any background fill — macOS menu bar owns background and automatic dark/light tinting.
public enum MenuBarRenderer {
    public static let barHeight: CGFloat = 22.0

    /// Shared monochrome Quick Drop paperplane template symbol used both when no peripherals
    /// are displayed in the menu bar (static idle state) and during Quick Drop morphing.
    public static let quickDropPaperplaneSymbol: NSImage = {
        let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        let image = NSImage(systemSymbolName: "paperplane.fill", accessibilityDescription: "隔空快传")?
            .withSymbolConfiguration(config)
            ?? NSImage(size: NSSize(width: 14, height: 14))
        image.isTemplate = true
        return image
    }()

    public static func renderKey(devices: [DeviceSnapshot], layout: MenuBarLayout) -> MenuBarRenderKey {
        MenuBarRenderKey(
            items: devices.map { snap in
                MenuBarItemRenderKey(
                    id: snap.descriptor.id,
                    kind: snap.descriptor.kind,
                    level: snap.state == .disconnected ? nil : snap.level,
                    state: snap.state,
                    isCharging: snap.state == .online && snap.isCharging,
                    isWired: snap.state == .online && snap.isWired
                )
            },
            layout: layout
        )
    }

    public static func renderImage(
        devices: [DeviceSnapshot],
        layout: MenuBarLayout,
        overrideLevels: [String: Int] = [:]
    ) -> NSImage {
        guard !devices.isEmpty else {
            return renderEmptyPlaceholder()
        }

        switch layout {
        case .ringWithIconAndPercent:
            return renderRingWithIconAndPercent(devices: devices, overrideLevels: overrideLevels)
        case .compactStacked:
            return renderCompactStacked(devices: devices, overrideLevels: overrideLevels)
        case .letterAndRingDigits:
            return renderLetterAndRingDigits(devices: devices, overrideLevels: overrideLevels)
        }
    }

    // MARK: - Empty placeholder (0 visible devices -> static Quick Drop paperplane)

    private static func renderEmptyPlaceholder() -> NSImage {
        let size = NSSize(width: 24, height: barHeight)
        let symbol = quickDropPaperplaneSymbol
        let image = NSImage(size: size, flipped: false) { _ in
            let symSize = symbol.size
            let dest = NSRect(
                x: round((size.width - symSize.width) / 2.0),
                y: round((size.height - symSize.height) / 2.0),
                width: symSize.width,
                height: symSize.height
            )
            symbol.draw(in: dest, from: .zero, operation: .sourceOver, fraction: 1.0)
            return true
        }
        image.isTemplate = true
        return image
    }

    // MARK: - Layout 1: Ring with centered mini glyph + percentage side-by-side

    private static func renderRingWithIconAndPercent(
        devices: [DeviceSnapshot],
        overrideLevels: [String: Int]
    ) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11.0, weight: .medium)
        let sidePad: CGFloat = 3.0
        let ringDiameter: CGFloat = 15.0
        let ringToTextGap: CGFloat = 3.5
        let itemGap: CGFloat = 8.0

        let labels = devices.map { percentageLabel(for: $0, overrideLevels: overrideLevels) }
        let labelWidths = labels.map { measureTextWidth($0, font: font) }

        var totalWidth = sidePad * 2
        for (idx, w) in labelWidths.enumerated() {
            totalWidth += ringDiameter + ringToTextGap + w
            if idx < labelWidths.count - 1 {
                totalWidth += itemGap
            }
        }

        let size = NSSize(width: ceil(totalWidth), height: barHeight)
        let image = NSImage(size: size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }

            var x = sidePad
            let cy = barHeight / 2

            for (idx, snap) in devices.enumerated() {
                let alpha = groupAlpha(for: snap)
                let center = CGPoint(x: x + ringDiameter / 2, y: cy)
                let displayLevel = ringLevel(for: snap, overrideLevels: overrideLevels)

                drawRing(
                    in: ctx,
                    center: center,
                    radius: 6.75,
                    lineWidth: 1.65,
                    level: displayLevel,
                    groupAlpha: alpha
                )
                if snap.state == .online && snap.isCharging {
                    drawChargingBolt(in: ctx, center: center, height: 7.4, alpha: alpha)
                } else {
                    drawMiniGlyph(snap.descriptor.kind, in: ctx, center: center, alpha: alpha)
                }

                let textX = x + ringDiameter + ringToTextGap
                drawText(labels[idx], font: font, alpha: alpha, atLeft: textX, centerY: cy)

                x = textX + labelWidths[idx] + itemGap
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    // MARK: - Layout 2: Compact stacked two-row layout

    private static func renderCompactStacked(
        devices: [DeviceSnapshot],
        overrideLevels: [String: Int]
    ) -> NSImage {
        let codeFont = NSFont.systemFont(ofSize: 7.2, weight: .bold)
        let valFont = NSFont.monospacedDigitSystemFont(ofSize: 8.8, weight: .semibold)
        let sidePad: CGFloat = 3.0
        let codeWidth: CGFloat = 8.5
        let ringDiameter: CGFloat = 7.4
        let ringGap: CGFloat = 2.5
        let columnGap: CGFloat = 7.0

        // Group into vertical pairs (2 rows per column).
        var columns: [[DeviceSnapshot]] = []
        var i = 0
        while i < devices.count {
            if i + 1 < devices.count {
                columns.append([devices[i], devices[i + 1]])
                i += 2
            } else {
                columns.append([devices[i]])
                i += 1
            }
        }

        let colWidths: [CGFloat] = columns.map { pair in
            let maxValWidth = pair
                .map { measureTextWidth(percentageLabel(for: $0, overrideLevels: overrideLevels), font: valFont) }
                .max() ?? 20
            return codeWidth + ringDiameter + ringGap + maxValWidth
        }

        let totalWidth = sidePad * 2
            + colWidths.reduce(0, +)
            + CGFloat(max(0, columns.count - 1)) * columnGap

        let size = NSSize(width: ceil(totalWidth), height: barHeight)
        let image = NSImage(size: size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }

            var colX = sidePad
            for (colIdx, pair) in columns.enumerated() {
                let rowYs: [CGFloat] = (pair.count == 2) ? [16.2, 5.8] : [barHeight / 2]

                for (rowIdx, snap) in pair.enumerated() {
                    let cy = rowYs[rowIdx]
                    let alpha = groupAlpha(for: snap)
                    let displayLevel = ringLevel(for: snap, overrideLevels: overrideLevels)

                    if snap.state == .online && snap.isCharging {
                        drawChargingBolt(in: ctx, center: CGPoint(x: colX + 3.4, y: cy), height: 7.0, alpha: alpha)
                    } else {
                        drawText(
                            snap.descriptor.kind.shortCode,
                            font: codeFont,
                            alpha: alpha * 0.72,
                            atLeft: colX,
                            centerY: cy
                        )
                    }

                    let ringCenter = CGPoint(x: colX + codeWidth + ringDiameter / 2, y: cy)
                    drawRing(
                        in: ctx,
                        center: ringCenter,
                        radius: 3.1,
                        lineWidth: 1.25,
                        level: displayLevel,
                        groupAlpha: alpha
                    )

                    drawText(
                        percentageLabel(for: snap, overrideLevels: overrideLevels),
                        font: valFont,
                        alpha: alpha,
                        atLeft: colX + codeWidth + ringDiameter + ringGap,
                        centerY: cy
                    )
                }

                colX += colWidths[colIdx] + columnGap
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    // MARK: - Layout 3: Minimal K/M letter + ring with centered digits inside

    private static func renderLetterAndRingDigits(
        devices: [DeviceSnapshot],
        overrideLevels: [String: Int]
    ) -> NSImage {
        let codeFont = NSFont.systemFont(ofSize: 8.0, weight: .bold)
        let sidePad: CGFloat = 3.0
        let codeWidth: CGFloat = 8.5
        let ringDiameter: CGFloat = 16.6
        let itemGap: CGFloat = 6.5

        let itemWidth = codeWidth + ringDiameter
        let totalWidth = sidePad * 2
            + CGFloat(devices.count) * itemWidth
            + CGFloat(max(0, devices.count - 1)) * itemGap

        let size = NSSize(width: ceil(totalWidth), height: barHeight)
        let image = NSImage(size: size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }

            var x = sidePad
            let cy = barHeight / 2

            for snap in devices {
                let alpha = groupAlpha(for: snap)
                let rawLevel = effectiveLevel(for: snap, overrideLevels: overrideLevels)
                let showBoltInRing = (snap.state == .online && snap.isCharging && rawLevel == nil)
                let displayLevel = ringLevel(for: snap, overrideLevels: overrideLevels)

                if snap.state == .online && snap.isCharging && !showBoltInRing {
                    drawChargingBolt(in: ctx, center: CGPoint(x: x + 3.6, y: cy), height: 8.4, alpha: alpha)
                } else {
                    drawText(
                        snap.descriptor.kind.shortCode,
                        font: codeFont,
                        alpha: alpha * 0.72,
                        atLeft: x,
                        centerY: cy
                    )
                }

                let center = CGPoint(x: x + codeWidth + ringDiameter / 2, y: cy)
                drawRing(
                    in: ctx,
                    center: center,
                    radius: 7.4,
                    lineWidth: 1.65,
                    level: displayLevel,
                    groupAlpha: alpha
                )

                if showBoltInRing {
                    drawChargingBolt(in: ctx, center: center, height: 8.6, alpha: alpha)
                } else {
                    let digitString: String
                    let digitFontSize: CGFloat
                    if let level = rawLevel {
                        digitString = "\(level)"
                        digitFontSize = (level >= 100) ? 6.1 : 7.5
                    } else {
                        digitString = "--"
                        digitFontSize = 7.2
                    }
                    drawTextCentered(
                        digitString,
                        font: .monospacedDigitSystemFont(ofSize: digitFontSize, weight: .semibold),
                        alpha: alpha,
                        center: center
                    )
                }

                x += itemWidth + itemGap
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    // MARK: - Drawing Primitives

    private static func effectiveLevel(for snapshot: DeviceSnapshot, overrideLevels: [String: Int]) -> Int? {
        guard snapshot.state != .disconnected else { return nil }
        return overrideLevels[snapshot.descriptor.id] ?? snapshot.level
    }

    private static func ringLevel(for snapshot: DeviceSnapshot, overrideLevels: [String: Int]) -> Int? {
        if let level = effectiveLevel(for: snapshot, overrideLevels: overrideLevels) {
            return level
        }
        if snapshot.state == .online && snapshot.isCharging {
            return 100
        }
        return nil
    }

    private static func groupAlpha(for snapshot: DeviceSnapshot) -> CGFloat {
        switch snapshot.state {
        case .online:
            return 1.0
        case .asleep, .disconnected:
            return 0.45
        }
    }

    private static func percentageLabel(for snapshot: DeviceSnapshot, overrideLevels: [String: Int]) -> String {
        if let level = effectiveLevel(for: snapshot, overrideLevels: overrideLevels) {
            return "\(level)%"
        }
        if snapshot.state == .online && snapshot.isCharging {
            return snapshot.isWired ? "USB" : "⚡"
        }
        return "--"
    }

    private static func drawChargingBolt(in ctx: CGContext, center: CGPoint, height: CGFloat, alpha: CGFloat) {
        ctx.saveGState()
        let h = height
        let w = height * 0.56
        let path = CGMutablePath()
        // Crisp monochrome lightning bolt in AppKit non-flipped coordinates (y grows upward)
        path.move(to: CGPoint(x: center.x + w * 0.14, y: center.y + h * 0.50))
        path.addLine(to: CGPoint(x: center.x - w * 0.48, y: center.y - h * 0.04))
        path.addLine(to: CGPoint(x: center.x - w * 0.02, y: center.y - h * 0.04))
        path.addLine(to: CGPoint(x: center.x - w * 0.16, y: center.y - h * 0.50))
        path.addLine(to: CGPoint(x: center.x + w * 0.48, y: center.y + h * 0.06))
        path.addLine(to: CGPoint(x: center.x + w * 0.02, y: center.y + h * 0.06))
        path.closeSubpath()

        ctx.setFillColor(NSColor.black.withAlphaComponent(alpha).cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
    }

    private static func drawRing(
        in ctx: CGContext,
        center: CGPoint,
        radius: CGFloat,
        lineWidth: CGFloat,
        level: Int?,
        groupAlpha: CGFloat
    ) {
        ctx.saveGState()

        // Background track ring
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.26 * groupAlpha).cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()

        // Foreground progress arc (starts at 12 o'clock = +pi/2, sweeps clockwise in AppKit non-flipped coords)
        if let level, level > 0 {
            let clamped = CGFloat(min(100, max(0, level))) / 100.0
            let startAngle = CGFloat.pi / 2.0
            let endAngle = startAngle - (.pi * 2.0 * clamped)

            ctx.setStrokeColor(NSColor.black.withAlphaComponent(groupAlpha).cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
            ctx.strokePath()
        }

        ctx.restoreGState()
    }

    private static func drawMiniGlyph(
        _ kind: PeripheralKind,
        in ctx: CGContext,
        center: CGPoint,
        alpha: CGFloat
    ) {
        ctx.saveGState()
        let strokeColor = NSColor.black.withAlphaComponent(alpha).cgColor
        ctx.setStrokeColor(strokeColor)
        ctx.setFillColor(strokeColor)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch kind {
        case .keyboard:
            // Compact rounded keyboard silhouette (6.6 x 4.4 pt)
            let rect = CGRect(x: center.x - 3.3, y: center.y - 2.2, width: 6.6, height: 4.4)
            let path = CGPath(roundedRect: rect, cornerWidth: 1.0, cornerHeight: 1.0, transform: nil)
            ctx.setLineWidth(0.95)
            ctx.addPath(path)
            ctx.strokePath()

            // Top key dots & bottom spacebar
            ctx.setLineWidth(0.85)
            for dx in [-1.6, 0.0, 1.6] as [CGFloat] {
                ctx.fill(CGRect(x: center.x + dx - 0.4, y: center.y + 0.35, width: 0.8, height: 0.8))
            }
            ctx.move(to: CGPoint(x: center.x - 1.7, y: center.y - 0.95))
            ctx.addLine(to: CGPoint(x: center.x + 1.7, y: center.y - 0.95))
            ctx.strokePath()

        case .mouse:
            // Minimalist rounded mouse silhouette (4.4 x 6.4 pt) with scroll tick
            let rect = CGRect(x: center.x - 2.2, y: center.y - 3.2, width: 4.4, height: 6.4)
            let path = CGPath(roundedRect: rect, cornerWidth: 2.2, cornerHeight: 2.2, transform: nil)
            ctx.setLineWidth(0.95)
            ctx.addPath(path)
            ctx.strokePath()

            ctx.setLineWidth(0.95)
            ctx.move(to: CGPoint(x: center.x, y: center.y + 1.75))
            ctx.addLine(to: CGPoint(x: center.x, y: center.y + 0.25))
            ctx.strokePath()

        case .headset:
            ctx.setLineWidth(1.0)
            ctx.addArc(center: CGPoint(x: center.x, y: center.y - 0.3), radius: 2.7, startAngle: 0, endAngle: .pi, clockwise: false)
            ctx.strokePath()
            ctx.fill(CGRect(x: center.x - 3.2, y: center.y - 2.2, width: 1.2, height: 2.2))
            ctx.fill(CGRect(x: center.x + 2.0, y: center.y - 2.2, width: 1.2, height: 2.2))

        case .gamepad:
            let rect = CGRect(x: center.x - 3.2, y: center.y - 2.0, width: 6.4, height: 4.0)
            let path = CGPath(roundedRect: rect, cornerWidth: 1.8, cornerHeight: 1.8, transform: nil)
            ctx.setLineWidth(0.95)
            ctx.addPath(path)
            ctx.strokePath()
            ctx.fill(CGRect(x: center.x - 1.8, y: center.y - 0.4, width: 0.9, height: 0.9))
            ctx.fill(CGRect(x: center.x + 0.9, y: center.y - 0.4, width: 0.9, height: 0.9))
        }

        ctx.restoreGState()
    }

    private static func measureTextWidth(_ text: String, font: NSFont) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        return ceil((text as NSString).size(withAttributes: attrs).width)
    }

    private static func drawText(
        _ text: String,
        font: NSFont,
        alpha: CGFloat,
        atLeft x: CGFloat,
        centerY: CGFloat
    ) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.black.withAlphaComponent(alpha),
        ]
        let nsStr = text as NSString
        let size = nsStr.size(withAttributes: attrs)
        let origin = CGPoint(x: x, y: centerY - size.height / 2.0)
        nsStr.draw(at: origin, withAttributes: attrs)
    }

    private static func drawTextCentered(
        _ text: String,
        font: NSFont,
        alpha: CGFloat,
        center: CGPoint
    ) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.black.withAlphaComponent(alpha),
        ]
        let nsStr = text as NSString
        let size = nsStr.size(withAttributes: attrs)
        let origin = CGPoint(x: center.x - size.width / 2.0, y: center.y - size.height / 2.0)
        nsStr.draw(at: origin, withAttributes: attrs)
    }
}
