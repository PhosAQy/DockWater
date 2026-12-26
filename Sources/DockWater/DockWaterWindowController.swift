import AppKit

final class DockWaterWindowController {
    let window: NSWindow
    let waterView: DockWaterView

    private var isDockHidden = false
    private var lastWasInvisible = false

    init() {
        let initialFrame = NSRect(x: 300, y: 8, width: 600, height: 68)
        waterView = DockWaterView(frame: NSRect(origin: .zero, size: initialFrame.size))
        waterView.wantsLayer = true
        waterView.autoresizingMask = [.width, .height]

        window = NSWindow(
            contentRect: initialFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        // Sit directly behind the native Dock (dockWindow level is 20 -> we sit at 19).
        let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
        window.level = NSWindow.Level(rawValue: dockLevel - 1)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.collectionBehavior = [
            .canJoinAllSpaces,
            .stationary,
            .ignoresCycle,
            .fullScreenNone
        ]
        window.contentView = waterView
    }

    func show() {
        window.orderFrontRegardless()
    }

    func hide() {
        window.orderOut(nil)
    }

    func applyGeometry(_ geometry: DockGeometry) {
        isDockHidden = geometry.isHidden
        let frameChanged = window.frame != geometry.frame
        if frameChanged {
            window.setFrame(geometry.frame, display: true, animate: false)
        }
        if waterView.cornerRadius != geometry.cornerRadius {
            waterView.cornerRadius = geometry.cornerRadius
            waterView.needsDisplay = true
        }
        if isDockHidden {
            window.alphaValue = 0.0
        } else {
            window.alphaValue = 1.0
        }
    }

    func updateFrame(
        frontHeights: [Float],
        backHeights: [Float],
        foam: [Float],
        particles: [WaterParticle],
        sandGrains: [SandGrain],
        pianoKeys: [Float] = [],
        pour: PourSnapshot = PourSnapshot(),
        visualConfig: VisualConfig,
        style: VisualStyle,
        opacity: CGFloat,
        visibility: CGFloat,
        enabled: Bool
    ) {
        let effectiveVis = (enabled && !isDockHidden) ? visibility : 0.0
        let isInvisible = (effectiveVis * opacity) <= 0.005

        if isInvisible {
            if !lastWasInvisible {
                lastWasInvisible = true
                waterView.visibility = 0.0
                waterView.needsDisplay = true
            }
            return
        }

        lastWasInvisible = false
        waterView.frontHeights = frontHeights
        waterView.backHeights = backHeights
        waterView.foam = foam
        waterView.particles = particles
        waterView.sandGrains = sandGrains
        waterView.pianoKeys = pianoKeys
        waterView.pour = pour
        waterView.visualConfig = visualConfig
        waterView.style = style
        waterView.opacityScale = opacity
        waterView.visibility = effectiveVis
        waterView.needsDisplay = true
    }
}
