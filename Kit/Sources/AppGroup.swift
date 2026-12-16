import Foundation

/// 主 App 与三个 extension 跑在不同进程里，彼此唯一的共享地面就是这个 App Group。
/// suite 名从各 target 自己的 Info.plist 取（project.yml 里统一定义一次）。
public enum AppGroup {

    public static var identifier: String? {
        Bundle.main.object(forInfoDictionaryKey: "QUIZGATE_APP_GROUP") as? String
    }

    /// 拿不到 suite 名说明 build setting 没灌进 Info.plist，是工程配置错误。
    /// 这里刻意不 fatalError：extension 里崩一次，系统会在每次触发时再崩一次，
    /// 表现成「盾牌永远不来」而且没有任何现场。返回 nil 让调用方记 fault。
    public static var defaults: UserDefaults? {
        guard let identifier else { return nil }
        return UserDefaults(suiteName: identifier)
    }

    public static var containerURL: URL? {
        guard let identifier else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    /// 把 App Group 这一格偏好强制过一遍盘（读前写后都要）。
    /// 参数必须是 suite 名本身：`kCFPreferencesCurrentApplication` 是本进程自己的偏好域，
    /// 拿它去同步 group 的写入等于什么都没做 —— 于是四个进程各自读到的是自己那份缓存，
    /// 表现成"扩展说没配过 App"，而家长明明选完了。
    public static func synchronize() {
        guard let identifier else { return }
        CFPreferencesAppSynchronize(identifier as CFString)
    }

    /// 后端地址。和 App Group 一样只在 project.yml 里定义一次。
    public static var apiBase: String? {
        Bundle.main.object(forInfoDictionaryKey: "QUIZGATE_API_BASE") as? String
    }
}