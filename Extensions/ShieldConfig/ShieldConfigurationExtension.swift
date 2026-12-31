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
            // 今天被挡几次要单独一格：`shieldDrawCount` 是装机以来累计的，
            // 直接拿去显示"今天已挡住 N 次"会把上个月的账算进今天。
            state.addBlockedToday(nowMs: state.nowMs())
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
        // 每次画盾换一句鼓励 + 换一个表情，种子是刚加过的 shieldDrawCount：
        // 它每画一次加一，所以取模之后天然不会连续重样，也不用另存"上一条是哪条"。
        let voice = ShieldCopy.voice(drawCount: state?.shieldDrawCount ?? 1)
        // 系统模板只吃 UIImage，表情符号得先画成图。画不出来（字体被裁、上下文拿不到）
        // 就退回原来那枚沙漏——**不许因为装饰失败而让盾牌没图标**。
        let icon = Self.emojiIcon(voice.emoji) ?? UIImage(systemName: "hourglass")?
            .withConfiguration(UIImage.SymbolConfiguration(pointSize: 92, weight: .regular))
            .withTintColor(.white, renderingMode: .alwaysOriginal)
        // 副标题在系统模板里只给一两行，超了会被截掉尾巴，所以按
        // 「状态词 → 今天挣到的账 → 出口」排，且一题都没答对时不写"已答对 0 题"——
        // 那句是数落，不是鼓励。
        let blocked = state?.blockedToday ?? 0
        let done = state?.correctToday ?? 0
        var parts = ["锁定中"]
        if blocked > 0 { parts.append("今天已挡住 \(blocked) 次 👍") }
        if done > 0 { parts.append("已答对 \(done) 题") }
        let daily = state.map { DailyQuota.status($0, nowMs: $0.nowMs()) }
        if daily == .stopped {
            parts = ["今日娱乐时间已用完，明天再来吧。"]
        } else if daily == .mayExchange {
            parts = ["完成答题可兑换 15 分钟娱乐时间"]
        } else {
            parts.append("再答对 \(remaining) 道就能接着玩")
        }
        return ShieldConfiguration(
            // 背景改成「模糊 + 半透明黑纱」两层：苹果对这两个参数的定义是叠加而不是二选一——
            // backgroundBlurStyle 是"给盾牌背景加的模糊档"，而 backgroundColor 原文是
            // "A color for a shield to use in **the background blur effect**"，即糊在模糊之上的一层染色。
            // 所以想要竞品那种"背后被拦的 App 糊成一片、内容浮在上面"，就得两样都给：
            // blur 档负责糊，黑纱负责把亮度压下去，白色文案才有对比度。
            // blur 档只能用 .dark：`.extraDark` 是 Mac Catalyst 独有的档，iOS 上没有，
            // 写它整个 ShieldConfig target 编不过（CI 实测 error: 'extraDark' is unavailable in iOS）。
            // 亮度不够的部分交给下面那层黑纱压，不靠换档。
            backgroundBlurStyle: .dark,
            // 0.72 的黑纱：.dark 这档本身偏浅，被拦那面屏若是白色页面会把文案顶穿，
            // 所以纱比原计划再厚一点。再高就把模糊糊没了（等于回到纯色）。
            backgroundColor: UIColor(white: 0.05, alpha: 0.72),
            icon: icon,
            // 状态词族见契约 §8：限制中 / 锁定中 / 答题中 / 冷却中。这一屏是"已经被挡住了"，
            // 所以是 锁定中；标题那一格让给轮换的鼓励语，情绪先到位，出口留在副标题里。
            title: ShieldConfiguration.Label(text: voice.emoji + " " + voice.line, color: .white),
            subtitle: ShieldConfiguration.Label(
                text: parts.joined(separator: " · "),
                color: UIColor(white: 1, alpha: 0.85)
            ),
            // 这颗按钮做不到"跳回学习闸门"：iOS 给盾牌的响应在 26.5 之前只有 close/defer/none，
            // 而两枚竞品的包里也都没有 shield-action-service 扩展（它们能一步回到 App 的那条腿
            // 是灵动岛/锁屏的 Live Activity，不是这颗按钮）。
            // 文案按他的决定保持短促的祈使句，不用「关闭并去学习闸门」那种长句。
            primaryButtonLabel: ShieldConfiguration.Label(text: daily == .stopped ? "知道了" : "去答题", color: .white),
            primaryButtonBackgroundColor: UIColor(
                red: 0x4C / 255.0, green: 0x6E / 255.0, blue: 0xF5 / 255.0, alpha: 1
            ),
            secondaryButtonLabel: ShieldConfiguration.Label(
                text: "关闭 App",
                color: UIColor(white: 1, alpha: 0.82)
            )
        )
    }

    /// 把表情符号画成盾牌图标。系统模板只接受 UIImage，字符串塞不进去。
    /// 画不出来就返回 nil，由调用方退回 SF Symbol——装饰失败不许连累主屏。
    private static func emojiIcon(_ emoji: String) -> UIImage? {
        let side: CGFloat = 150
        let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 120)]
        let text = NSString(string: emoji)
        let measured = text.size(withAttributes: attributes)
        UIGraphicsBeginImageContextWithOptions(CGSize(width: side, height: side), false, 1.0)
        defer { UIGraphicsEndImageContext() }
        guard UIGraphicsGetCurrentContext() != nil else { return nil }
        text.draw(at: CGPoint(x: (side - measured.width) / 2, y: (side - measured.height) / 2),
                  withAttributes: attributes)
        return UIGraphicsGetImageFromCurrentImageContext()
    }
}
