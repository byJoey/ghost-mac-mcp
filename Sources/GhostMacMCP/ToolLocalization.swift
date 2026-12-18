// computer_actions 的动作及参数由 ComputerActions 定义。沿现有结构补说明，保持执行校验和工具清单一致。
enum ToolLocalization {
    private typealias Object = [String: Any]

    static func computerActions(chinese: Bool) -> [String: Any] {
        func text(_ english: String, _ chineseText: String) -> String { chinese ? chineseText : english }
        let fields: [String: String] = [
            "capture_id": text("Latest single-use capture_id from screenshot_window or computer_actions. Expires after 120 seconds.",
                               "使用 screenshot_window 或 computer_actions 最近返回的 capture_id。只能使用一次，120 秒后过期。"),
            "actions": text("Run 1 to 12 actions in order.", "按顺序执行 1 到 12 个动作。"),
            "x": text("Pixels from the left edge of the screenshot.", "距截图左边缘的像素数。"),
            "y": text("Pixels from the top edge of the screenshot.", "距截图上边缘的像素数。"),
            "button": text("Mouse button, left by default.", "鼠标按键，默认左键。"),
            "path": text("Drag through 2 to 64 points within one native window.", "按顺序拖过 2 到 64 个坐标点，所有点都必须在同一个原生窗口内。"),
            "scroll_x": text("Horizontal scroll distance in pixels. Positive moves right.", "水平滚动的像素数，正数向右。"),
            "scroll_y": text("Vertical scroll distance in pixels. Positive moves down.", "垂直滚动的像素数，正数向下。"),
            "keys": text(#"One key or a shortcut. List modifiers first, e.g. ["cmd", "a"]."#, #"按键或快捷键。修饰键放在前面，例如 ["cmd", "a"]。"#),
            "text": text("Text to type, up to 2048 UTF-16 code units across the batch.", "要输入的文本。整批动作合计最多 2048 个 UTF-16 代码单元。"),
            "ms": text("Wait in milliseconds. Defaults to 500. The batch can wait up to 5000 ms in total.", "等待时间，默认 500 毫秒。整批动作合计最多等待 5000 毫秒。")
        ]
        let actions = [
            "click": text("Click once.", "单击。"),
            "double_click": text("Double-click in a native window.", "在原生窗口中双击。"),
            "move": text("Move to a point in the window.", "移动到窗口内的指定位置。"),
            "drag": text("Drag along a path.", "沿指定路径拖动。"),
            "scroll": text("Scroll at the specified point.", "在指定位置滚动。"),
            "keypress": text("Send a key or shortcut.", "发送按键或快捷键。"),
            "type": text("Type text.", "输入文本。"),
            "wait": text("Wait for the interface to update.", "等待界面更新。"),
            "screenshot": text("Capture the window. Must be the last action if included.", "截取窗口。这个动作可以省略；如需指定，只能放在最后。")
        ]
        func annotate(_ schema: Object) -> Object {
            var result = schema
            if let properties = schema["properties"] as? [String: Object] {
                var annotated: [String: Object] = [:]
                for (key, field) in properties {
                    var item = annotate(field)
                    if let action = field["const"] as? String, let description = actions[action] {
                        item["description"] = description
                    } else if let description = fields[key] {
                        item["description"] = description
                    }
                    annotated[key] = item
                }
                result["properties"] = annotated
            }
            if let items = schema["items"] as? Object { result["items"] = annotate(items) }
            if let variants = schema["oneOf"] as? [Object] { result["oneOf"] = variants.map(annotate) }
            return result
        }
        var tool = ComputerActions.definition
        if chinese {
            tool["description"] = "按最新截图的像素坐标依次操作窗口，完成后返回新截图。scroll_x 和 scroll_y 的正数分别表示向右、向下滚动。拖动仅限同一原生窗口。可用 wait 等待界面更新。screenshot 可以省略或放在最后。遇到错误先检查窗口现状，不要重复执行已经完成的动作。"
        }
        if let schema = tool["inputSchema"] as? Object { tool["inputSchema"] = annotate(schema) }
        return tool
    }
}
