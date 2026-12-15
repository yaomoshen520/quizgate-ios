import Foundation
import ManagedSettings
import ManagedSettingsUI
import UIKit
import QuizGateKit

/// 盾牌长什么样。这是系统固定模板，能配置图标、标题、说明和两颗按钮，
/// **不能把答题表单塞进来** —— 孩子仍要回到主 App 才能取题和判分。
final class ShieldConfigurationExtension: ShieldConfigurationDataSource {

    override func configuration(shielding application: Application) -> ShieldConfiguration {
        makeConfiguration()
    }

    override func configuration(shielding application: Application,
                                in category: ActivityCategory) -> ShieldConfiguration {
        makeConfiguration()
    }

    // 域名这两枚的重载标签仍是 shielding（不是 shieldingWebDomain）—— 系统按参数类型区分，
    // 写错标签不会少一个盾牌，只会让整个 extension target 编不过。
    override func configuration(shielding webDomain: WebDomain) -> ShieldConfiguration {
        makeConfiguration()
    }

    override func configuration(shielding webDomain: WebDomain,
                                in category: ActivityCategory) -> ShieldConfiguration {
        makeConfiguration()
    }

    private func makeConfiguration() -> ShieldConfiguration {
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
