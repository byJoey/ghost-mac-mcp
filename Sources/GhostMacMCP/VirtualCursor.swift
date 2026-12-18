import Foundation
import AppKit
import QuartzCore

private final class VirtualCursorView: NSView {
    private let rippleLayer = CAShapeLayer()
    private let pointerLayer = CAShapeLayer()
    private let badgeLayer = CATextLayer()
    private let badgeBgLayer = CALayer()

    // Hotspot is at (24, bounds.height - 24) in view coordinates (AppKit bottom-left origin)
    static let canvasWidth: CGFloat = 150
    static let canvasHeight: CGFloat = 64
    static let hotspotX: CGFloat = 24
    static let hotspotOffsetFromTop: CGFloat = 24

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        setupLayers()
        applyAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func setupLayers() {
        guard let root = layer else { return }

        let tipY = bounds.height - Self.hotspotOffsetFromTop
        let tip = CGPoint(x: Self.hotspotX, y: tipY)

        // Ripple ring centered at cursor tip
        rippleLayer.fillColor = NSColor.clear.cgColor
        rippleLayer.lineWidth = 2.0
        rippleLayer.opacity = 0
        let baseCircle = CGPath(ellipseIn: CGRect(x: tip.x - 4, y: tip.y - 4, width: 8, height: 8), transform: nil)
        rippleLayer.path = baseCircle
        root.addSublayer(rippleLayer)

        // Crisp macOS-style vector pointer with subtle shadow
        let path = CGMutablePath()
        path.move(to: tip)
        path.addLine(to: CGPoint(x: tip.x, y: tip.y - 18))
        path.addLine(to: CGPoint(x: tip.x + 4.5, y: tip.y - 14))
        path.addLine(to: CGPoint(x: tip.x + 8.0, y: tip.y - 21))
        path.addLine(to: CGPoint(x: tip.x + 10.6, y: tip.y - 19.6))
        path.addLine(to: CGPoint(x: tip.x + 7.2, y: tip.y - 12.8))
        path.addLine(to: CGPoint(x: tip.x + 12.8, y: tip.y - 12.8))
        path.closeSubpath()

        pointerLayer.path = path
        pointerLayer.fillColor = NSColor(white: 0.12, alpha: 0.96).cgColor
        pointerLayer.strokeColor = NSColor.white.cgColor
        pointerLayer.lineWidth = 1.4
        pointerLayer.lineJoin = .round
        pointerLayer.shadowColor = NSColor.black.cgColor
        pointerLayer.shadowOpacity = 0.35
        pointerLayer.shadowOffset = CGSize(width: 0, height: -1)
        pointerLayer.shadowRadius = 2.5
        root.addSublayer(pointerLayer)

        // Adaptive pill label next to cursor
        badgeBgLayer.cornerRadius = 6
        badgeBgLayer.borderWidth = 0.5
        badgeBgLayer.shadowColor = NSColor.black.cgColor
        badgeBgLayer.shadowOpacity = 0.18
        badgeBgLayer.shadowOffset = CGSize(width: 0, height: -1)
        badgeBgLayer.shadowRadius = 2.0
        badgeBgLayer.frame = CGRect(x: tip.x + 16, y: tip.y - 24, width: 68, height: 18)
        root.addSublayer(badgeBgLayer)

        badgeLayer.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        badgeLayer.fontSize = 10
        badgeLayer.alignmentMode = .center
        badgeLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        badgeLayer.frame = CGRect(x: 4, y: 2, width: 60, height: 14)
        badgeBgLayer.addSublayer(badgeLayer)
    }

    private func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            rippleLayer.strokeColor = NSColor.systemBlue.withAlphaComponent(0.85).cgColor
            if isDark {
                badgeBgLayer.backgroundColor = NSColor(white: 0.12, alpha: 0.86).cgColor
                badgeBgLayer.borderColor = NSColor(white: 1.0, alpha: 0.20).cgColor
                badgeLayer.foregroundColor = NSColor(white: 0.96, alpha: 0.96).cgColor
            } else {
                badgeBgLayer.backgroundColor = NSColor(white: 0.98, alpha: 0.92).cgColor
                badgeBgLayer.borderColor = NSColor(white: 0.0, alpha: 0.14).cgColor
                badgeLayer.foregroundColor = NSColor(white: 0.12, alpha: 0.95).cgColor
            }
        }
    }

    func updateLabel(_ text: String) {
        let trimmed = String(text.prefix(14))
        badgeLayer.string = trimmed
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .medium)]
        let measured = (trimmed as NSString).size(withAttributes: attrs)
        let w = min(105, max(36, ceil(measured.width) + 14))
        let tipY = bounds.height - Self.hotspotOffsetFromTop
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        badgeBgLayer.frame = CGRect(x: Self.hotspotX + 16, y: tipY - 24, width: w, height: 18)
        badgeLayer.frame = CGRect(x: 4, y: 2, width: w - 8, height: 14)
        CATransaction.commit()
    }

    func playClickRipple() {
        let tipY = bounds.height - Self.hotspotOffsetFromTop
        let tip = CGPoint(x: Self.hotspotX, y: tipY)

        let startPath = CGPath(ellipseIn: CGRect(x: tip.x - 3, y: tip.y - 3, width: 6, height: 6), transform: nil)
        let endPath = CGPath(ellipseIn: CGRect(x: tip.x - 20, y: tip.y - 20, width: 40, height: 40), transform: nil)

        let pathAnim = CABasicAnimation(keyPath: "path")
        pathAnim.fromValue = startPath
        pathAnim.toValue = endPath

        let fadeAnim = CABasicAnimation(keyPath: "opacity")
        fadeAnim.fromValue = 0.9
        fadeAnim.toValue = 0.0

        let group = CAAnimationGroup()
        group.animations = [pathAnim, fadeAnim]
        group.duration = 0.34
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.isRemovedOnCompletion = true

        rippleLayer.removeAllAnimations()
        rippleLayer.add(group, forKey: "clickRipple")
    }
}

final class VirtualCursorController {
    static let shared = VirtualCursorController()

    private var panel: NSPanel?
    private var cursorView: VirtualCursorView?
    private var hideWorkItem: DispatchWorkItem?

    private func ensurePanel() {
        if panel != nil { return }
        let frame = NSRect(x: 0, y: 0, width: VirtualCursorView.canvasWidth, height: VirtualCursorView.canvasHeight)
        let p = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .screenSaver
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        p.alphaValue = 0

        let view = VirtualCursorView(frame: frame)
        p.contentView = view

        panel = p
        cursorView = view
    }

    private func panelOrigin(forCGPoint pt: CGPoint) -> NSPoint {
        // CoreGraphics uses top-left origin on the primary screen (screens.first)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 1080
        let nsTipY = primaryHeight - pt.y
        let originX = pt.x - VirtualCursorView.hotspotX
        let originY = nsTipY - (VirtualCursorView.canvasHeight - VirtualCursorView.hotspotOffsetFromTop)
        return NSPoint(x: originX, y: originY)
    }

    private func isAppFrontmost(_ pid: pid_t) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    func animateMove(to cgPoint: CGPoint, label: String, pid: pid_t) {
        guard StatusBarController.shared.showVirtualCursor else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isAppFrontmost(pid), StatusBarController.shared.showVirtualCursor, !ControlGate.isBlocked else { return }
            self.movePanel(to: cgPoint, label: label, withRipple: false)
        }
    }

    func animateClick(at cgPoint: CGPoint, label: String, pid: pid_t) {
        guard StatusBarController.shared.showVirtualCursor else { return }
        let sem = DispatchSemaphore(value: 0)
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isAppFrontmost(pid), StatusBarController.shared.showVirtualCursor, !ControlGate.isBlocked else {
                sem.signal()
                return
            }
            self.movePanel(to: cgPoint, label: label, withRipple: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                sem.signal()
            }
        }
        _ = sem.wait(timeout: .now() + 0.35)
    }

    func hideImmediately() {
        DispatchQueue.main.async { [weak self] in
            self?.hideWorkItem?.cancel()
            self?.panel?.alphaValue = 0
            self?.panel?.orderOut(nil)
        }
    }

    private func movePanel(to cgPoint: CGPoint, label: String, withRipple: Bool) {
        ensurePanel()
        guard let panel = panel, let view = cursorView else { return }

        hideWorkItem?.cancel()
        view.updateLabel(label)
        let targetOrigin = panelOrigin(forCGPoint: cgPoint)
        let targetFrame = NSRect(origin: targetOrigin, size: panel.frame.size)

        if panel.alphaValue < 0.05 || !panel.isVisible {
            panel.setFrame(targetFrame, display: true)
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                panel.animator().alphaValue = 1.0
            }
            if withRipple {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    view.playClickRipple()
                }
            }
        } else {
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(targetFrame, display: true)
                panel.animator().alphaValue = 1.0
            }, completionHandler: {
                if withRipple {
                    view.playClickRipple()
                }
            })
        }

        let work = DispatchWorkItem { [weak self] in
            guard let panel = self?.panel else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                panel.animator().alphaValue = 0.0
            }, completionHandler: {
                if panel.alphaValue < 0.05 {
                    panel.orderOut(nil)
                }
            })
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }
}
