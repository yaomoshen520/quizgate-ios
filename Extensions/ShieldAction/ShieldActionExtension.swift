import Foundation
import ManagedSettings
import ManagedSettingsUI
import QuizGateKit

/// 孩子点了盾牌上的按钮之后走到这里。
///
/// 这里**不做解盾**。解盾的唯一条件是「在主 App 里答对题」，
/// 如果点一下按钮就放行，整个闸门等于没有。
final class ShieldActionExtension: ShieldActionDelegate {

    override func handle(action: ShieldAction,
                         for application: ApplicationToken,
                         completionHandler: @escaping (ShieldActionResponse) -> Void) {
        complete(action: action, completionHandler: completionHandler)
    }

    override func handle(action: ShieldAction,
                         for category: ActivityCategoryToken,
                         completionHandler: @escaping (ShieldActionResponse) -> Void) {
        complete(action: action, completionHandler: completionHandler)
    }

    override func handle(action: ShieldAction,
                         for webDomain: WebDomainToken,
                         completionHandler: @escaping (ShieldActionResponse) -> Void) {
        complete(action: action, completionHandler: completionHandler)
    }

    /// 每条路径都必须且只能回调一次：不回调盾牌卡住，回调两次系统侧行为未定义。
    private func complete(action: ShieldAction,
                          completionHandler: (ShieldActionResponse) -> Void) {
        let detail = describe(action)
        StateStore.mutate { state in
            state.recordFault(detail)
            DiagLog.record("shield", "盾牌按钮 \(String(describing: action))，进程 \(Bundle.main.bundleIdentifier ?? "?")",
                           level: .warn, nowMs: state.nowMs())
            OutboxStore.enqueue(
                PendingReport(
                    path: "gate-event",
                    payload: (try? shieldTappedRequest(state: state, detail: detail).serializedData()) ?? Data(),
                    createdAtMs: state.nowMs()
                ),
                to: AppGroup.defaults ?? UserDefaults.standard
            )
        }
        DarwinSignal.post()

        // SDK 里确实有 ShieldActionResponse.openParentalControlsApp（26.5 起），
        // 用它把孩子直接送到答题界面本来更顺。但这里刻意不用，两个原因：
        // 1) 它是 26.5 SDK 才有的符号，CI 那台 macos-15 的 SDK 更旧，
        //    即使写 if #available(iOS 26.5) 也编不过 —— 缺的是声明不是运行时；
        // 2) 「跳到家长管控 App」会不会顺手把盾牌放行，我没有实测过；
        //    在没验证之前，闸门不能依赖一个行为未知的响应。
        // 26.5 以下社区流传 URL scheme 的写法，实测报告说不通（issue #81/#60），
        // 所以也不搬那个 hack：关盾牌，靠文案让孩子自己去开 QuizGate。
        completionHandler(.close)
    }

    private func describe(_ action: ShieldAction) -> String {
        switch action {
        case .primaryButtonPressed: return "孩子点击了盾牌上的「关闭并去答题」"
        case .secondaryButtonPressed: return "孩子点击了盾牌上的「关闭 App」"
        case .firstSecondarySubmenuItemPressed: return "孩子点击了盾牌次按钮的第一项"
        case .secondSecondarySubmenuItemPressed: return "孩子点击了盾牌次按钮的第二项"
        case .thirdSecondarySubmenuItemPressed: return "孩子点击了盾牌次按钮的第三项"
        @unknown default: return "孩子点击了盾牌上的未知按钮"
        }
    }

    private func shieldTappedRequest(state: SharedState, detail: String) -> Quizgate_GateEventReportRequest {
        var event = Quizgate_GateEvent()
        event.eventID = UUID().uuidString
        event.kind = .gateInterrupted
        event.occurredAtMs = state.nowMs()
        event.detail = detail
        var request = Quizgate_GateEventReportRequest()
        request.events = [event]
        return request
    }
}
