import AppKit
import BatteryCore
import CoreGraphics
import QuartzCore

/// Static CoreGraphics monochrome circular battery gauge (Stats aesthetic).
/// Optional subtle charging breath animation and one-shot battery-swap sweep run ONLY while
/// the popover is visibly open; all animations tear down immediately on close (0% idle GPU/CPU).
public final class CircularGaugeView: NSView {
    private var level: Int?
    private var state: ConnectionState = .disconnected
    private var isCharging: Bool = false
    private var isWired: Bool = false
    private var animationsEnabled: Bool = false

    private let pulseLayer = CAShapeLayer()
    private var swapTimer: Timer?
    private var displayedLevelOverride: Int?

    public override var intrinsicContentSize: NSSize {
        NSSize(width: 64, height: 64)
    }

    public init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 64, height: 64))
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true

        pulseLayer.fillColor = nil
        pulseLayer.lineCap = .round
        pulseLayer.isHidden = true
        layer?.addSublayer(pulseLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        stopAllAnimations()
    }

    public func update(level: Int?, state: ConnectionState, isCharging: Bool = false, isWired: Bool = false) {
        let changed = (self.level != level || self.state != state || self.isCharging != isCharging || self.isWired != isWired)
        self.level = level
        self.state = state
        self.isCharging = isCharging
        self.isWired = isWired
        if changed {
            needsDisplay = true
        }
        syncChargingPulse()
    }

    public var isChargingPulseActiveForTesting: Bool {
        !pulseLayer.isHidden && pulseLayer.animation(forKey: "chargingBreath") != nil
    }

    public func setAnimationsActive(_ active: Bool) {
        animationsEnabled = active
        if !active {
            stopAllAnimations()
        } else {
            syncChargingPulse()
        }
    }

    /// Plays a one-shot 0.6s arc sweep from old battery level to new battery level when
    /// a dry-cell mouse receives a fresh battery while the popover is open.
    public func playBatterySwapSweep(from oldLevel: Int, to newLevel: Int) {
        swapTimer?.invalidate()
        swapTimer = nil
        guard animationsEnabled else {
            displayedLevelOverride = nil
            needsDisplay = true
            return
        }

        let totalSteps = 12
        var step = 0
        displayedLevelOverride = oldLevel
        needsDisplay = true

        swapTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            step += 1
            if step >= totalSteps {
                self.displayedLevelOverride = nil
                self.needsDisplay = true
                timer.invalidate()
                self.swapTimer = nil
                return
            }
            let t = Double(step) / Double(totalSteps)
            let eased = 1.0 - pow(1.0 - t, 3.0) // smooth ease-out
            let value = Int(round(Double(oldLevel) + Double(newLevel - oldLevel) * eased))
            self.displayedLevelOverride = value
            self.needsDisplay = true
        }
    }

    public override func layout() {
        super.layout()
        pulseLayer.frame = bounds
        syncChargingPulse()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopAllAnimations()
        } else {
            syncChargingPulse()
        }
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        syncChargingPulse()
    }

    private func stopAllAnimations() {
        swapTimer?.invalidate()
        swapTimer = nil
        displayedLevelOverride = nil
        pulseLayer.removeAllAnimations()
        pulseLayer.isHidden = true
    }

    private func syncChargingPulse() {
        let shouldPulse = animationsEnabled && window != nil && state == .online && isCharging
        guard shouldPulse else {
            pulseLayer.removeAllAnimations()
            pulseLayer.isHidden = true
            return
        }

        if pulseLayer.superlayer == nil {
            wantsLayer = true
            layer?.addSublayer(pulseLayer)
            pulseLayer.frame = bounds
        }

        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let lineWidth: CGFloat = 4.5
        let radius = min(bounds.width, bounds.height) / 2.0 - lineWidth
        guard radius > 4 else { return }

        let rawLevel = displayedLevelOverride ?? level
        let displayLevel = max(1, min(100, rawLevel ?? 100))
        let fraction = CGFloat(displayLevel) / 100.0
        let startAngle = CGFloat.pi / 2.0
        let endAngle = startAngle - (.pi * 2.0 * fraction)

        let arc = CGMutablePath()
        arc.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
        pulseLayer.path = arc
        pulseLayer.lineWidth = lineWidth + 1.5
        effectiveAppearance.performAsCurrentDrawingAppearance {
            pulseLayer.strokeColor = NSColor.labelColor.withAlphaComponent(0.32).cgColor
        }
        pulseLayer.isHidden = false

        if pulseLayer.animation(forKey: "chargingBreath") == nil {
            let breath = CABasicAnimation(keyPath: "opacity")
            breath.fromValue = 0.15
            breath.toValue = 0.85
            breath.duration = 1.6
            breath.autoreverses = true
            breath.repeatCount = .infinity
            breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            pulseLayer.add(breath, forKey: "chargingBreath")
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        if pulseLayer.superlayer == nil {
            wantsLayer = true
            layer?.addSublayer(pulseLayer)
            pulseLayer.frame = bounds
        }

        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let lineWidth: CGFloat = 4.5
        let radius = min(bounds.width, bounds.height) / 2.0 - lineWidth
        let groupAlpha: CGFloat = (state == .online) ? 1.0 : 0.42
        let showCharging = (state == .online && isCharging)
        let displayLevel: Int? = (state == .disconnected) ? nil : (displayedLevelOverride ?? level)
        let arcLevel: Int? = displayLevel ?? (showCharging ? 100 : nil)

        // Track ring (lifted to 0.18 in Dark Mode for crisp contrast over live blurred glass)
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let trackAlpha: CGFloat = isDark ? 0.18 : 0.14
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(trackAlpha).cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()

        // Progress arc (clockwise from 12 o'clock)
        if let arcLevel, arcLevel > 0 {
            let fraction = CGFloat(min(100, max(0, arcLevel))) / 100.0
            let startAngle = CGFloat.pi / 2.0
            let endAngle = startAngle - (.pi * 2.0 * fraction)
            ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(groupAlpha).cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
            ctx.strokePath()
        }
        ctx.restoreGState()

        // Centered tabular percentage or "USB" label (+ subtle monochrome bolt above when charging)
        let label: String
        if let displayLevel {
            label = "\(displayLevel)%"
        } else if showCharging {
            label = isWired ? "USB" : "充电"
        } else {
            label = "--"
        }
        let font = NSFont.monospacedDigitSystemFont(ofSize: showCharging ? 12.5 : 14.5, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.labelColor.withAlphaComponent(groupAlpha),
        ]
        let nsStr = label as NSString
        let size = nsStr.size(withAttributes: attrs)
        let textYOffset: CGFloat = showCharging ? -5.0 : 0.0
        nsStr.draw(
            at: CGPoint(x: center.x - size.width / 2.0, y: center.y - size.height / 2.0 + textYOffset),
            withAttributes: attrs
        )

        if showCharging {
            drawBolt(in: ctx, center: CGPoint(x: center.x, y: center.y + 10.5), height: 9.0, alpha: groupAlpha)
        }
    }

    private func drawBolt(in ctx: CGContext, center: CGPoint, height: CGFloat, alpha: CGFloat) {
        ctx.saveGState()
        let h = height
        let w = height * 0.56
        let path = CGMutablePath()
        path.move(to: CGPoint(x: center.x + w * 0.14, y: center.y + h * 0.50))
        path.addLine(to: CGPoint(x: center.x - w * 0.48, y: center.y - h * 0.04))
        path.addLine(to: CGPoint(x: center.x - w * 0.02, y: center.y - h * 0.04))
        path.addLine(to: CGPoint(x: center.x - w * 0.16, y: center.y - h * 0.50))
        path.addLine(to: CGPoint(x: center.x + w * 0.48, y: center.y + h * 0.06))
        path.addLine(to: CGPoint(x: center.x + w * 0.02, y: center.y + h * 0.06))
        path.closeSubpath()

        ctx.setFillColor(NSColor.labelColor.withAlphaComponent(alpha * 0.85).cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
    }
}
