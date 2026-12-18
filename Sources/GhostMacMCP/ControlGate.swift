import Foundation

/// 任务排队时记下代数。即使点了暂停又立刻恢复，旧的输入也不能接着执行。
enum ControlGate {
    struct Stamp {
        let generation: UInt64
        let paused: Bool
        var cancelled: () -> Bool = { false }
    }

    private static let lock = NSLock()
    private static var state = Stamp(generation: 0, paused: false)
    private static let taskKey = "com.ghostmac.control-stamp"

    static func snapshot() -> Stamp { lock.withLock { state } }

    @discardableResult
    static func toggle() -> Bool {
        lock.withLock {
            state = Stamp(generation: state.generation &+ 1, paused: !state.paused)
            return state.paused
        }
    }

    // 只在同步的工具执行栈内使用，异步界面回调不继承授权。
    static func run<T>(_ stamp: Stamp, _ body: () throws -> T) rethrows -> T {
        let thread = Thread.current.threadDictionary
        let previous = thread[taskKey]
        thread[taskKey] = stamp
        defer {
            if let previous { thread[taskKey] = previous }
            else { thread.removeObject(forKey: taskKey) }
        }
        return try body()
    }

    static var isBlocked: Bool {
        let current = snapshot()
        guard !current.paused else { return true }
        guard let stamp = Thread.current.threadDictionary[taskKey] as? Stamp else { return false }
        return stamp.paused || current.generation != stamp.generation || stamp.cancelled()
    }
}
