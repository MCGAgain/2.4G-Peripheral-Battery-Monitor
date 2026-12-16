import AppKit

/// Unified backdrop surface supporting both Apple's native macOS 26+ Liquid Glass (`NSGlassEffectView`)
/// and classic frosted vibrancy (`NSVisualEffectView`), driven continuously by a `0.0 ... 1.0` slider.
///
/// Key invariants:
/// - **Portable compilation**: accesses macOS 26+ public AppKit `NSGlassEffectView` via runtime class
///   lookup + public ObjC properties so builds succeed on both macOS 15 CI runners and macOS 26/27 SDKs.
/// - **Never stacks two translucent panes**: only ONE backdrop (`nativeGlassView` OR `classicVibrancyView`)
///   is active at a time, hosting a single shared `contentContainer`.
/// - **Accessibility aware**: automatically falls back to high-legibility frosted/solid backing when
///   macOS "Reduce Transparency" is enabled, and cleans up its workspace observer in `deinit`.
internal final class LiquidGlassSurfaceView: NSView {
    static let cornerRadius: CGFloat = 16

    /// Returns true on macOS 26+ where Apple's native `NSGlassEffectView` class exists in AppKit.
    public static var supportsNativeLiquidGlass: Bool {
        if #available(macOS 26.0, *) {
            return NSClassFromString("NSGlassEffectView") != nil
        }
        return false
    }

    let contentContainer = NSView()

    private let classicVibrancyView: BorderedVibrancyView
    private let nativeGlassView: NSView?
    private let interactiveGlass: Bool
    private var accessibilityObserver: NSObjectProtocol?

    private var _intensity: Double
    var intensity: Double {
        get { _intensity }
        set {
            let clamped = min(1.0, max(0.0, newValue))
            guard abs(_intensity - clamped) > 0.0005 else { return }
            _intensity = clamped
            applySurfaceStyle()
        }
    }

    internal var isUsingNativeLiquidGlassForTesting: Bool {
        nativeGlassView != nil && nativeGlassView?.isHidden == false
    }

    internal var classicMaskImageForTesting: NSImage? {
        classicVibrancyView.maskImage
    }

    init(frame frameRect: NSRect, initialIntensity: Double = 0.65, interactiveGlass: Bool = false) {
        self._intensity = min(1.0, max(0.0, initialIntensity))
        self.interactiveGlass = interactiveGlass
        self.classicVibrancyView = BorderedVibrancyView(frame: NSRect(origin: .zero, size: frameRect.size))
        self.nativeGlassView = Self.makeNativeGlassView(
            frame: NSRect(origin: .zero, size: frameRect.size),
            interactive: interactiveGlass
        )

        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        classicVibrancyView.autoresizingMask = [.width, .height]
        addSubview(classicVibrancyView)

        if let nativeGlassView {
            nativeGlassView.autoresizingMask = [.width, .height]
            nativeGlassView.isHidden = true
            addSubview(nativeGlassView)
        }

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.wantsLayer = true
        contentContainer.layer?.backgroundColor = NSColor.clear.cgColor

        applySurfaceStyle()

        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.applySurfaceStyle()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let observer = accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            accessibilityObserver = nil
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applySurfaceStyle()
    }

    private func applySurfaceStyle() {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let useNativeGlass = (!reduceTransparency && _intensity > 0.005 && nativeGlassView != nil)

        if useNativeGlass, let glass = nativeGlassView {
            classicVibrancyView.isHidden = true
            glass.isHidden = false
            attachContentContainer(toGlassView: glass)
            configureNativeGlass(glass, intensity: _intensity)
        } else {
            if let glass = nativeGlassView {
                glass.isHidden = true
                if glass.responds(to: NSSelectorFromString("setContentView:")) {
                    glass.setValue(nil, forKey: "contentView")
                }
            }
            classicVibrancyView.isHidden = false
            attachContentContainer(toClassicView: classicVibrancyView)
            configureClassicVibrancy(classicVibrancyView, intensity: _intensity, reduceTransparency: reduceTransparency)
        }
    }

    private func attachContentContainer(toGlassView glass: NSView) {
        let currentContent = glass.value(forKey: "contentView") as? NSView
        if currentContent !== contentContainer {
            contentContainer.removeFromSuperview()
            contentContainer.translatesAutoresizingMaskIntoConstraints = true
            contentContainer.autoresizingMask = [.width, .height]
            contentContainer.frame = glass.bounds
            glass.setValue(contentContainer, forKey: "contentView")
        }
    }

    private func attachContentContainer(toClassicView classic: NSView) {
        if contentContainer.superview !== classic {
            contentContainer.removeFromSuperview()
            contentContainer.translatesAutoresizingMaskIntoConstraints = false
            classic.addSubview(contentContainer)
            NSLayoutConstraint.activate([
                contentContainer.topAnchor.constraint(equalTo: classic.topAnchor),
                contentContainer.bottomAnchor.constraint(equalTo: classic.bottomAnchor),
                contentContainer.leadingAnchor.constraint(equalTo: classic.leadingAnchor),
                contentContainer.trailingAnchor.constraint(equalTo: classic.trailingAnchor),
            ])
        }
    }

    private func configureNativeGlass(_ glass: NSView, intensity: Double) {
        glass.setValue(NSNumber(value: Double(Self.cornerRadius)), forKey: "cornerRadius")

        // 0.005 .. 0.45 -> Regular Liquid Glass (high legibility frosted glass, smoothly lightening)
        // 0.45  .. 1.00 -> Clear Liquid Glass (crystal refraction with subtle readability veil)
        let isClearStyle = intensity >= 0.45
        let styleValue: Int = isClearStyle ? 1 : 0
        glass.setValue(NSNumber(value: styleValue), forKey: "style")

        effectiveAppearance.performAsCurrentDrawingAppearance {
            let tint: NSColor?
            if !isClearStyle {
                let progress = min(1.0, max(0.0, intensity / 0.45))
                let veilAlpha = CGFloat((1.0 - progress) * 0.42)
                tint = veilAlpha > 0.01 ? NSColor.windowBackgroundColor.withAlphaComponent(veilAlpha) : nil
            } else {
                let progress = min(1.0, max(0.0, (intensity - 0.45) / 0.55))
                let veilAlpha = CGFloat((1.0 - progress) * 0.28)
                tint = veilAlpha > 0.01 ? NSColor.windowBackgroundColor.withAlphaComponent(veilAlpha) : nil
            }
            glass.setValue(tint, forKey: "tintColor")
        }
    }

    private func configureClassicVibrancy(
        _ view: BorderedVibrancyView,
        intensity: Double,
        reduceTransparency: Bool
    ) {
        if reduceTransparency {
            view.material = .windowBackground
            view.state = .inactive
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
                view.layer?.borderColor = NSColor.separatorColor.cgColor
                view.layer?.borderWidth = 0.75
            }
            return
        }

        view.state = .active
        if intensity <= 0.005 {
            view.material = .popover
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.layer?.backgroundColor = NSColor.clear.cgColor
                view.layer?.borderColor = NSColor.separatorColor.cgColor
                view.layer?.borderWidth = 0.5
            }
        } else {
            // Graceful fallback slider on macOS 13-15: transitions toward deeper translucent HUD glass
            view.material = intensity > 0.5 ? .hudWindow : .popover
            let rimAlpha = CGFloat(0.14 + intensity * 0.22)
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.layer?.backgroundColor = NSColor.clear.cgColor
                let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let rimColor = isDark
                    ? NSColor.white.withAlphaComponent(rimAlpha)
                    : NSColor.white.withAlphaComponent(rimAlpha + 0.16)
                view.layer?.borderColor = rimColor.cgColor
                view.layer?.borderWidth = 0.75
            }
        }
    }

    private static func makeNativeGlassView(frame: NSRect, interactive: Bool) -> NSView? {
        guard #available(macOS 26.0, *),
              let cls = NSClassFromString("NSGlassEffectView") as? NSView.Type else {
            return nil
        }
        let view = cls.init(frame: frame)
        view.setValue(NSNumber(value: Double(Self.cornerRadius)), forKey: "cornerRadius")
        if #available(macOS 27.0, *),
           interactive,
           view.responds(to: NSSelectorFromString("setEffectIsInteractive:")) {
            view.setValue(NSNumber(value: true), forKey: "effectIsInteractive")
        }
        return view
    }
}
