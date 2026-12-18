import Foundation
import AppKit
import QuartzCore

enum WindowBadge {
    static let height: CGFloat = 24

    private static let english = [
        "check_permissions": "Permissions", "list_windows": "List windows", "screenshot_window": "Capture",
        "computer_actions": "Run actions", "click_window": "Click", "scroll_window": "Scroll",
        "type_text": "Type", "press_key": "Press key", "get_ui_elements": "Inspect",
        "ax_press": "Press control", "ax_set_value": "Fill field", "click_menu": "Select menu",
        "virtual_display_create": "Add display", "virtual_display_destroy": "Remove display", "move_window": "Move window",
        "chrome_name_session": "Name task", "chrome_list_tabs": "List tabs", "chrome_open_tab": "Open tab", "chrome_close_tab": "Close tab",
        "chrome_read_page": "Read page", "chrome_click": "Click", "chrome_fill": "Fill form", "chrome_upload": "Upload files", "chrome_eval": "Run script"
    ]

    // 只展示动作，不把输入内容、网址或控件标题带到屏幕上。
    static func title(for action: String, chinese: Bool = L10n.chinese) -> String {
        guard chinese else { return english[action] ?? "Working" }
        switch action {
        case "chrome_click": return "点击控件"
        case "chrome_fill": return "填写表单"
        case "chrome_eval": return "执行脚本"
        default: return L10n.actionNames[action] ?? "操作中"
        }
    }

    static func frame(in bounds: CGRect, preferredWidth: CGFloat, primaryHeight: CGFloat) -> CGRect {
        // 窗口坐标从左上角开始，AppKit 的原点则在主屏左下角。
        let width = min(max(60, ceil(preferredWidth)), max(0, bounds.width - 16))
        return CGRect(x: bounds.maxX - width - 12, y: primaryHeight - bounds.minY - 8 - height,
                      width: width, height: height)
    }
}

private final class WindowBadgeView: NSView {
    private static let labelX: CGFloat = 36
    private static let trailingInset: CGFloat = 8

    private let bgView = NSVisualEffectView()
    private let dotLayer = CALayer()
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")

    func setTitle(_ title: String) -> CGFloat {
        label.stringValue = title
        return Self.labelX + ceil(label.intrinsicContentSize.width) + Self.trailingInset + 4
    }

    // NSVisualEffectView 首次挂到面板后会重新布局，不能沿用 60 点初始宽度算出的文本框。
    override func layout() {
        super.layout()
        bgView.frame = bounds
        label.frame = NSRect(x: Self.labelX, y: 5, width: max(0, bounds.width - Self.labelX - Self.trailingInset), height: 14)
    }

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

        iconView.frame = NSRect(x: 19, y: 5, width: 14, height: 14)
        if let img = NSImage(systemSymbolName: "cursorarrow.rays", accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            let configured = img.withSymbolConfiguration(cfg) ?? img
            configured.isTemplate = true
            iconView.image = configured
        }
        bgView.addSubview(iconView)

        label.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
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
        let pid: pid_t
        let panel: NSPanel
        let view: WindowBadgeView
        let preferredWidth: CGFloat
        var hideWork: DispatchWorkItem?
    }

    private var entries: [CGWindowID: BadgeEntry] = [:]
    private var trackTimer: Timer?

    func showBadge(for window: WindowInfo, action: String) {
        guard StatusBarController.shared.showWindowBadge else { return }
        DispatchQueue.main.async { [weak self] in
            guard StatusBarController.shared.showWindowBadge else { return }
            self?.presentBadge(for: window, title: WindowBadge.title(for: action))
        }
    }

    func showBadge(forApp appName: String, action: String) {
        guard StatusBarController.shared.showWindowBadge else { return }
        if let win = WindowCapture.resolveWindow(windowId: nil, app: appName) {
            showBadge(for: win, action: action)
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

    private func badgeFrame(forWindowBounds bounds: CGRect, preferredWidth: CGFloat) -> NSRect {
        WindowBadge.frame(in: bounds, preferredWidth: preferredWidth, primaryHeight: NSScreen.screens.first?.frame.height ?? 1080)
    }

    private func presentBadge(for window: WindowInfo, title: String) {
        let windowId = window.windowId
        let existing = entries[windowId]
        let view = existing?.view ?? WindowBadgeView(frame: NSRect(x: 0, y: 0, width: 60, height: WindowBadge.height))
        let width = view.setTitle(title)
        let frame = badgeFrame(forWindowBounds: window.bounds, preferredWidth: width)
        let panel: NSPanel
        if let existing {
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
            view.setFrameSize(frame.size)
            p.contentView = view
            p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                p.animator().alphaValue = 1.0
            }
            panel = p
        }

        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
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
        entries[windowId] = BadgeEntry(token: token, pid: window.pid, panel: panel, view: view,
                                      preferredWidth: width, hideWork: hideWork)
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
            if let win = byId[wid], win.pid == entry.pid {
                let targetFrame = badgeFrame(forWindowBounds: win.bounds, preferredWidth: entry.preferredWidth)
                if entry.panel.frame != targetFrame {
                    entry.panel.setFrame(targetFrame, display: entry.panel.frame.size != targetFrame.size)
                }
            } else {
                entry.hideWork?.cancel()
                entry.panel.orderOut(nil)
                entries.removeValue(forKey: wid)
            }
        }
    }
}
