import Foundation
import AppKit
import QuartzCore

private final class WindowBadgeView: NSView {
    static let badgeWidth: CGFloat = 60
    static let badgeHeight: CGFloat = 24

    private let bgView = NSVisualEffectView()
    private let dotLayer = CALayer()
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "AI")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        setupUI()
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

    private func setupUI() {
        bgView.frame = bounds
        bgView.autoresizingMask = [.width, .height]
        bgView.material = .hudWindow
        bgView.blendingMode = .behindWindow
        bgView.state = .active
        bgView.wantsLayer = true
        bgView.layer?.cornerRadius = 12
        bgView.layer?.masksToBounds = true
        bgView.layer?.borderWidth = 0.75
        addSubview(bgView)

        // Subtle breathing indicator dot
        dotLayer.frame = CGRect(x: 9, y: 9, width: 6, height: 6)
        dotLayer.cornerRadius = 3
        bgView.layer?.addSublayer(dotLayer)

        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1.0
        pulse.toValue = 0.35
        pulse.duration = 0.85
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        dotLayer.add(pulse, forKey: "pulse")

        // Crisp SF Symbol icon
        iconView.frame = NSRect(x: 19, y: 5, width: 14, height: 14)
        if let img = NSImage(systemSymbolName: "cursorarrow.rays", accessibilityDescription: L10n.text("AI Active", "AI 正在操作")) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            let configured = img.withSymbolConfiguration(cfg) ?? img
            configured.isTemplate = true
            iconView.image = configured
        }
        bgView.addSubview(iconView)

        // Minimal "AI" tag
        label.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        label.frame = NSRect(x: 36, y: 5, width: 18, height: 14)
        bgView.addSubview(label)
    }

    private func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            bgView.layer?.borderColor = isDark
                ? NSColor(white: 1.0, alpha: 0.22).cgColor
                : NSColor(white: 0.0, alpha: 0.14).cgColor
            dotLayer.backgroundColor = NSColor.systemBlue.cgColor
            iconView.contentTintColor = .labelColor
            label.textColor = .labelColor
        }
    }
}

final class WindowBadgeController {
    static let shared = WindowBadgeController()

    private struct BadgeEntry {
        let token: UUID
        let panel: NSPanel
        var hideWork: DispatchWorkItem?
    }

    private var entries: [CGWindowID: BadgeEntry] = [:]
    private var trackTimer: Timer?

    func showBadge(for window: WindowInfo) {
        guard StatusBarController.shared.showWindowBadge else { return }
        DispatchQueue.main.async { [weak self] in
            guard StatusBarController.shared.showWindowBadge else { return }
            self?.presentBadge(windowId: window.windowId, bounds: window.bounds)
        }
    }

    func showBadge(forApp appName: String) {
        guard StatusBarController.shared.showWindowBadge else { return }
        if let win = WindowCapture.resolveWindow(windowId: nil, app: appName) {
            showBadge(for: win)
        }
    }

    func hideAllImmediately() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.trackTimer?.invalidate()
            self.trackTimer = nil
            for (_, entry) in self.entries {
                entry.hideWork?.cancel()
                entry.panel.orderOut(nil)
            }
            self.entries.removeAll()
        }
    }

    private func badgeFrame(forWindowBounds bounds: CGRect) -> NSRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 1080
        let w = WindowBadgeView.badgeWidth
        let h = WindowBadgeView.badgeHeight
        // Place neatly at top-right inside the target window's titlebar area
        let cgX = bounds.maxX - w - 12
        let cgY = bounds.minY + 8
        let nsY = primaryHeight - (cgY + h)
        return NSRect(x: cgX, y: nsY, width: w, height: h)
    }

    private func presentBadge(windowId: CGWindowID, bounds: CGRect) {
        let frame = badgeFrame(forWindowBounds: bounds)
        let panel: NSPanel
        if let existing = entries[windowId] {
            existing.hideWork?.cancel()
            panel = existing.panel
            panel.setFrame(frame, display: true)
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.12
                panel.animator().alphaValue = 1.0
            }
        } else {
            let p = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            p.alphaValue = 0
            p.contentView = WindowBadgeView(frame: NSRect(x: 0, y: 0, width: frame.width, height: frame.height))
            p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                p.animator().alphaValue = 1.0
            }
            panel = p
        }

        let token = UUID()
        let hideWork = DispatchWorkItem { [weak self] in
            guard let self = self, let entry = self.entries[windowId], entry.token == token else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                entry.panel.animator().alphaValue = 0.0
            }, completionHandler: {
                guard self.entries[windowId]?.token == token else { return }
                entry.panel.orderOut(nil)
                self.entries.removeValue(forKey: windowId)
                if self.entries.isEmpty {
                    self.trackTimer?.invalidate()
                    self.trackTimer = nil
                }
            })
        }
        entries[windowId] = BadgeEntry(token: token, panel: panel, hideWork: hideWork)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: hideWork)

        ensureTrackTimer()
    }

    private func ensureTrackTimer() {
        if trackTimer != nil { return }
        trackTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            self?.syncPositions()
        }
    }

    private func syncPositions() {
        guard !entries.isEmpty else {
            trackTimer?.invalidate()
            trackTimer = nil
            return
        }
        let allWindows = WindowCapture.listWindows()
        let byId = Dictionary(uniqueKeysWithValues: allWindows.map { ($0.windowId, $0) })

        for (wid, entry) in entries {
            if let win = byId[wid] {
                let targetFrame = badgeFrame(forWindowBounds: win.bounds)
                if abs(entry.panel.frame.origin.x - targetFrame.origin.x) > 1 ||
                   abs(entry.panel.frame.origin.y - targetFrame.origin.y) > 1 {
                    entry.panel.setFrame(targetFrame, display: false)
                }
            } else {
                entry.hideWork?.cancel()
                entry.panel.orderOut(nil)
                entries.removeValue(forKey: wid)
            }
        }
    }
}
