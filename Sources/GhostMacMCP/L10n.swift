import Foundation

enum L10n {
    // 无界面的 MCP 客户端也可显式指定语言，不必为了一个工具切换系统语言。
    static let chinese = prefersChinese(override: ProcessInfo.processInfo.environment["GHOSTMAC_LANG"],
                                        languages: Locale.preferredLanguages)

    static func prefersChinese(override: String?, languages: [String]) -> Bool {
        func code(_ raw: String) -> String {
            let tag = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return String(tag.prefix { !"-_.@".contains($0) })
        }
        if let override {
            switch code(override) {
            case "zh": return true
            case "en": return false
            default: break
            }
        }
        return languages.first.map(code) == "zh"
    }

    static func text(_ english: String, _ chinese: String) -> String {
        Self.chinese ? chinese : english
    }

    static let actionNames = [
        "check_permissions": "检查权限", "list_windows": "列出窗口", "screenshot_window": "截取窗口",
        "computer_actions": "连续操作", "click_window": "点击窗口", "scroll_window": "滚动窗口",
        "type_text": "输入文字", "press_key": "发送按键", "get_ui_elements": "查看控件",
        "ax_press": "点击控件", "ax_set_value": "填写文本框", "click_menu": "选择菜单项",
        "virtual_display_create": "创建虚拟副屏", "virtual_display_destroy": "关闭虚拟副屏", "move_window": "移动窗口",
        "chrome_name_session": "命名浏览任务", "chrome_list_tabs": "列出标签页", "chrome_open_tab": "打开标签页", "chrome_close_tab": "关闭标签页",
        "chrome_read_page": "读取网页", "chrome_click": "点击网页控件", "chrome_fill": "填写网页表单",
        "chrome_upload": "上传文件", "chrome_eval": "执行网页脚本"
    ]
}
