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
        guard changed else { return }
        needsDisplay = true
        pulseLayer.removeAnimation(forKey: "swapSweep")
        syncChargingPulse()
    }

    public var isChargingPulseActiveForTesting: Bool {
        !pulseLayer.isHidden && pulseLayer.animation(forKey: "chargingBreath") != nil
    }

    public func setAnimationsActive(_ active: Bool) {
        guard active != animationsEnabled else { return }
        animationsEnabled = active
        if !active {
            stopAllAnimations()
        } else {
            syncChargingPulse()
        }
    }

    /// Sweep a highlight over just the gained arc. The static gauge already
    /// shows the actual reading; no timer or per-frame text rasterization.
    public func playBatterySwapSweep(from oldLevel: Int, to newLevel: Int) {
        guard animationsEnabled, window != nil, !AppleSpringMotion.reduceMotion,
              !isCharging, state == .online, newLevel > oldLevel, level == newLevel else { return }
        let radius = min(bounds.width, bounds.height) / 2 - 4.5
        guard radius > 4 else { return }
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: bounds.midX, y: bounds.midY), radius: radius,
                    startAngle: .pi / 2 - CGFloat(oldLevel) * .pi / 50,
                    endAngle: .pi / 2 - CGFloat(newLevel) * .pi / 50, clockwise: true)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pulseLayer.path = path
        pulseLayer.lineWidth = 6
        pulseLayer.strokeColor = NSColor.controlAccentColor.cgColor
        pulseLayer.opacity = 0
        pulseLayer.isHidden = false
        CATransaction.commit()
        let sweep = CABasicAnimation(keyPath: "strokeEnd")
        sweep.fromValue = 0
        sweep.toValue = 1
        sweep.duration = 0.38
        sweep.fillMode = .forwards
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0.85, 0.85, 0]
        fade.keyTimes = [0, 0.65, 1]
        fade.duration = 0.55
        let group = CAAnimationGroup()
        group.animations = [sweep, fade]
        group.duration = fade.duration
        pulseLayer.add(group, forKey: "swapSweep")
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
        pulseLayer.removeAllAnimations()
        pulseLayer.isHidden = true
    }

    private func syncChargingPulse() {
        guard pulseLayer.animation(forKey: "swapSweep") == nil else { return }
        let shouldPulse = animationsEnabled && window != nil && state == .online && isCharging && !AppleSpringMotion.reduceMotion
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

        let displayLevel = max(1, min(100, level ?? 100))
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
        pulseLayer.opacity = 0
        pulseLayer.isHidden = false

        if pulseLayer.animation(forKey: "chargingBreath") == nil {
            let breath = CABasicAnimation(keyPath: "opacity")
            breath.fromValue = 0.15
            breath.toValue = 0.85
            breath.duration = 1.6
            breath.autoreverses = true
            breath.repeatCount = 1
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
        let displayLevel: Int? = (state == .disconnected) ? nil : level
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
