import Foundation

/// 一个 stdio 连接一个任务上下文，不把名称写进共享的 Chrome 全局状态。
struct ChromeTask {
    private(set) var id = UUID().uuidString
    private(set) var name: String?

    static func title(_ raw: String) -> String? {
        let title = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !title.isEmpty, title.lowercased() != "ai", title.count <= 48,
              !title.unicodeScalars.contains(where: { $0.properties.isBidiControl || $0.properties.generalCategory == .control }) else { return nil }
        return title
    }

    // 即使两个任务的标题相同，也不能据此把它们合成一个标签组。
    mutating func start(_ title: String?) {
        id = UUID().uuidString
        name = title
    }

    func opening(_ args: [String: Any]) -> [String: Any] {
        var params = args
        guard args["grouped"] as? Bool != false else {
            params.removeValue(forKey: "group_name")
            return params
        }
        params["session_id"] = id
        // 旧客户端可能显式传入原先的占位符，不能让它覆盖实际任务名。
        params["group_name"] = (args["group_name"] as? String).flatMap(Self.title) ?? name
        return params
    }
}
