import Foundation
import ManagedSettings

/// 「严格模式」四格的唯一写入点。
///
/// 为什么单独一枚而不塞进 ShieldWriter：盾牌管的是"哪些 App 打不开"，这四格管的是
/// "这台机的设置动不动得动"，生效条件和生命周期完全不同——盾牌答对题就要清，
/// 而防卸载恰恰要在孩子最不想被管的时候一直挂着。混在一个 clear() 里迟早互相误伤。
///
/// 四格的形状全是 `Bool?`、**零令牌**（苹果原文见各属性页）：
///   store.application.denyAppRemoval              防卸载
///   store.application.denyAppInstallation         防装新 App
///   store.dateAndTime.requireAutomaticDateAndTime 防改系统时间（改时间是本机最常见的绕道）
///   store.account.lockAccounts                    防改账户（退出 Apple 账号解屏幕使用时间）
/// 这一类"不带代号的写"恰好是这台侧载机上唯一被证实收得下的那一格
/// （带 ApplicationToken 的写 123/123 回读 nil），所以它比盾牌那条腿更可能当场见效。
public enum HardeningWriter {

    /// 四格开关。全默认关：**防卸载会把我们自己这枚 App 也一起锁住**，
    /// 侧载测试机上那意味着连卸载重装的退路都没了，所以绝不默认打开。
    public struct Options: Codable, Equatable, Sendable {
        public var denyAppRemoval: Bool
        public var denyAppInstallation: Bool
        public var requireAutomaticDateAndTime: Bool
        public var lockAccounts: Bool
        public init(denyAppRemoval: Bool = false, denyAppInstallation: Bool = false,
                    requireAutomaticDateAndTime: Bool = false, lockAccounts: Bool = false) {
            self.denyAppRemoval = denyAppRemoval
            self.denyAppInstallation = denyAppInstallation
            self.requireAutomaticDateAndTime = requireAutomaticDateAndTime
            self.lockAccounts = lockAccounts
        }

        public static let empty = Options()

        /// 四格全关 == 对系统什么都不说（写 nil），这时连 store 都不必建。
        public var isOff: Bool {
            !denyAppRemoval && !denyAppInstallation
                && !requireAutomaticDateAndTime && !lockAccounts
        }

        /// 上报与日志用的定长串，顺序写死，别按字典序——两处的判据必须是同一份。
        public var signature: String {
            "删=" + (denyAppRemoval ? "1" : "0")
                + " 装=" + (denyAppInstallation ? "1" : "0")
                + " 时=" + (requireAutomaticDateAndTime ? "1" : "0")
                + " 账=" + (lockAccounts ? "1" : "0")
        }
    }

    /// 关掉的那几格写 **nil 而不是 false**：false 是替系统回答"这项明确允许"，
    /// 会把别的管控方（同一枚 App 的 MDM 描述文件、家长另一台设备上的设置）压过去；
    /// nil 才是"我不管这一格"。
    @discardableResult
    public static func apply(_ options: Options) -> Bool {
        let store = ManagedSettingsStore()
        store.application.denyAppRemoval = options.denyAppRemoval ? true : nil
        store.application.denyAppInstallation = options.denyAppInstallation ? true : nil
        store.dateAndTime.requireAutomaticDateAndTime =
            options.requireAutomaticDateAndTime ? true : nil
        store.account.lockAccounts = options.lockAccounts ? true : nil
        // 写后回读：这四格是 Bool?，读回来的是 daemon 侧的值还是本地镜像，苹果没写过。
        // 但同 ShieldWriter 那条推理：带令牌的写在这里读回 nil 有 123 次实证，
        // 说明 getter 反映的是系统侧而不是我们刚塞进去的东西，所以这一读有分量。
        let read = "删=" + flag(store.application.denyAppRemoval)
            + " 装=" + flag(store.application.denyAppInstallation)
            + " 时=" + flag(store.dateAndTime.requireAutomaticDateAndTime)
            + " 账=" + flag(store.account.lockAccounts)
        let wanted = options.signature
        let confirmed = read == wanted
        DiagLog.record("shield", "严格模式写入 " + wanted + " 回读 " + read
                                   + (confirmed ? " 一致" : " 不一致"),
                       level: confirmed ? .info : .warn)
        return confirmed
    }

    /// 四格一起放开。清一格没写过的 store 没有副作用。
    /// 刻意不调 `clearAllSettings()`：那会连盾牌一起抹掉，解盾必须只走 ShieldWriter.clear()。
    public static func release() {
        let store = ManagedSettingsStore()
        store.application.denyAppRemoval = nil
        store.application.denyAppInstallation = nil
        store.dateAndTime.requireAutomaticDateAndTime = nil
        store.account.lockAccounts = nil
        DiagLog.record("shield", "严格模式已放开 四格全部写nil", level: .info)
    }

    private static func flag(_ value: Bool?) -> String {
        guard let value else { return "nil" }
        return value ? "1" : "0"
    }
}
