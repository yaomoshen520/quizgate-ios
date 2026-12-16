import Foundation
import ManagedSettings
import ManagedSettingsUI
import UIKit
import QuizGateKit

/// 盾牌长什么样。这是系统固定模板，能配置图标、标题、说明和两颗按钮，
/// **不能把答题表单塞进来** —— 孩子仍要回到主 App 才能取题和判分。
final class ShieldConfigurationExtension: ShieldConfigurationDataSource {

    override func configuration(shielding application: Application) -> ShieldConfiguration {
        makeConfiguration(application: "app:" + (application.bundleIdentifier ?? "?"))
    }

    override func configuration(shielding application: Application,
                                in category: ActivityCategory) -> ShieldConfiguration {
        makeConfiguration(application: "appInCat:" + (application.bundleIdentifier ?? "?"))
    }

    // 域名这两枚的重载标签仍是 shielding（不是 shieldingWebDomain）—— 系统按参数类型区分，
    // 写错标签不会少一个盾牌，只会让整个 extension target 编不过。
    override func configuration(shielding webDomain: WebDomain) -> ShieldConfiguration {
        makeConfiguration(application: "domain:" + webDomain.domain)
    }

    override func configuration(shielding webDomain: WebDomain,
                                in category: ActivityCategory) -> ShieldConfiguration {
        makeConfiguration(application: "domainInCat:" + webDomain.domain)
    }

    private func makeConfiguration(application: String) -> ShieldConfiguration {
        // 这一句是"系统真在画盾牌"的唯一一手凭据：这个回调只会被系统在被拦 App 的启动判定上调用。
        // 以前这里全程静默，于是「回读 nil」就成了拦截没生效的孤证——而那把尺子是两个能锁住的
        // 同类都没用过的验法。计数落进 App Group，由心跳带到后台，不需要孩子点任何按钮。
        // 长日志走 DiagLog + 状态里的计数两轨：日志是环形会被截（#115），计数是落盘的。
        let drawn = StateStore.mutate { state in
            state.shieldDrawCount = (state.shieldDrawCount ?? 0) + 1
            state.shieldDrawnAtMs = Int64(Date().timeIntervalSince1970 * 1000)
            DiagLog.record("shield",
                           "系统调用盾牌模板 累计第" + String(state.shieldDrawCount ?? 1)
                               + "次 被拦对象=" + application,
                           level: .warn, nowMs: state.nowMs())
        }
        // 写盘失败（状态还是 absent，比如刚卸载重装那一段时间）不能让盾牌画不出来：
        // 文案照给，只是这一格的计数没落上盘，得单独说一声，别让它以后被读成"从没画过"。
        if case .absent = drawn {
            DiagLog.record("shield", "盾牌已画但状态格是空的，这一格计数没落盘", level: .error)
        }

        var state: SharedState?
        switch StateStore.load() {
        case .ok(let loaded): state = loaded
        case .absent, .corrupt: state = nil
        }
        let total = state?.quizRoundTotal ?? state?.rule?.quizQuestionCount ?? 1
        let completed = state?.quizCompletedCount ?? 0
        let remaining = max(1, total - completed)
        let icon = UIImage(systemName: "hourglass")?
            .withConfiguration(UIImage.SymbolConfiguration(pointSize: 92, weight: .regular))
            .withTintColor(.white, renderingMode: .alwaysOriginal)
        return ShieldConfiguration(
            backgroundBlurStyle: nil,
            backgroundColor: UIColor(red: 0x2B / 255.0, green: 0x48 / 255.0, blue: 0xA8 / 255.0, alpha: 1),
            icon: icon,
            title: ShieldConfiguration.Label(text: "这一轮到时间了", color: .white),
            subtitle: ShieldConfiguration.Label(
                text: "关闭当前 App，打开 QuizGate 答对 \(remaining) 道题，就能继续玩。",
                color: UIColor(white: 1, alpha: 0.85)
            ),
            primaryButtonLabel: ShieldConfiguration.Label(text: "关闭并去答题", color: .white),
            primaryButtonBackgroundColor: UIColor(
                red: 0x4C / 255.0, green: 0x6E / 255.0, blue: 0xF5 / 255.0, alpha: 1
            ),
            secondaryButtonLabel: ShieldConfiguration.Label(
                text: "关闭 App",
                color: UIColor(white: 1, alpha: 0.82)
            )
        )
    }
}
