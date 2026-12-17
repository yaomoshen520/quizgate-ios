import Foundation
import ManagedSettings
import ManagedSettingsUI
import UIKit
import QuizGateKit

/// 盾牌长什么样。这是系统固定模板，能配置图标、标题、说明和两颗按钮，
/// **不能把答题表单塞进来** —— 孩子仍要回到主 App 才能取题和判分。
final class ShieldConfigurationExtension: ShieldConfigurationDataSource {

    override func configuration(shielding application: Application) -> ShieldConfiguration {
        makeConfiguration(tag: "按App拦")
    }

    override func configuration(shielding application: Application,
                                in category: ActivityCategory) -> ShieldConfiguration {
        makeConfiguration(tag: "按App且带分类拦")
    }

    // 域名这两枚的重载标签仍是 shielding（不是 shieldingWebDomain）—— 系统按参数类型区分，
    // 写错标签不会少一个盾牌，只会让整个 extension target 编不过。
    override func configuration(shielding webDomain: WebDomain) -> ShieldConfiguration {
        makeConfiguration(tag: "按域名拦")
    }

    override func configuration(shielding webDomain: WebDomain,
                                in category: ActivityCategory) -> ShieldConfiguration {
        makeConfiguration(tag: "按域名且带分类拦")
    }

    /// - Parameter tag: 哪个重载被调到了。**刻意不去读 `application.bundleIdentifier`**——
    ///   那个属性在不装 Xcode 的机器上我既证不了存在、也证不了可空性，而猜错一次
    ///   SDK 成员名已经白烧过两轮 CI 排队（见 SharedState/ShieldWriter 里那两条同类教训）。
    ///   "被拦的是哪一颗 App" 这一格留给 ShieldAction 那边拿（它拿的是真 token），
    ///   这一版只要答"系统有没有画盾牌、画了几次、走的是哪个重载"。
    private func makeConfiguration(tag: String) -> ShieldConfiguration {
        // 这一句是"系统真在画盾牌"的唯一一手凭据：这个回调只会被系统在被拦 App 的启动判定上调用。
        // 以前这里全程静默，于是「回读 nil」就成了拦截没生效的孤证——而那把尺子是两个能锁住的
        // 同类都没用过的验法。计数落进 App Group，由心跳带到后台，不需要孩子点任何按钮。
        // 长日志走 DiagLog + 状态里的计数两轨：日志是环形会被截（#115），计数是落盘的。
        let drawn = StateStore.mutate { state in
            state.shieldDrawCount = (state.shieldDrawCount ?? 0) + 1
            state.shieldDrawnAtMs = Int64(Date().timeIntervalSince1970 * 1000)
            DiagLog.record("shield",
                           "系统调用盾牌模板 累计第" + String(state.shieldDrawCount ?? 1)
                               + "次 走的是" + tag + "这一格",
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
        // 副标题在系统模板里只给一两行，超了会被截掉尾巴，所以整句按"先鼓励、再说为什么被挡、
        // 最后给出口"排，并且两种长度都控制在能一眼读完的范围。
        // 今天一题都没答对时不硬编"已答对 0 题"——那句只会让孩子觉得被数落。
        let doneToday = state?.correctToday ?? 0
        let subtitleText = doneToday > 0
            ? "今天已答对 \(doneToday) 题，继续加油！这个 App 时长用完了，再答对 \(remaining) 道就能接着玩。"
            : "这个 App 今天的时长用完了。关闭它，打开学习闸门答对 \(remaining) 道题，就能继续玩。"
        return ShieldConfiguration(
            backgroundBlurStyle: nil,
            backgroundColor: UIColor(red: 0x2B / 255.0, green: 0x48 / 255.0, blue: 0xA8 / 255.0, alpha: 1),
            icon: icon,
            // 措辞按契约 §8 那一族：状态词只有 限制中 / 锁定中 / 答题中 / 冷却中 四个，
            // 这一屏是"已经被挡住了"，所以是 锁定中。副标题必须同时回答
            // "为什么被挡"和"怎么解开"，孩子才不会把它当成一次普通的打不开。
            title: ShieldConfiguration.Label(text: "锁定中", color: .white),
            subtitle: ShieldConfiguration.Label(
                text: subtitleText,
                color: UIColor(white: 1, alpha: 0.85)
            ),
            primaryButtonLabel: ShieldConfiguration.Label(text: "去答题", color: .white),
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
