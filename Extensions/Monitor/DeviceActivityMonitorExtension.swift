import DeviceActivity
import FamilyControls
import Foundation
import QuizGateKit

/// 系统级看门狗。主 App 被孩子杀掉之后，只有这个进程还能落盾。
///
/// 设计前提（来自社区实测，不是文档承诺）：
/// - eventDidReachThreshold **可能不来**（高频未根治问题），所以它只是加速器，不是唯一依据；
///   真正的兜底是主 App 前台时定时拉后端重算。
/// - 它**也会重复来**，所以每个事件都要按 id 去重。
/// - 回调一返回进程随时结束，网络只能 fire-and-forget，重要上报进 Outbox 由主 App 补。
final class DeviceActivityMonitorExtension: DeviceActivityMonitor {

    /// 官方语义：`authorizationStatus` 只在**本进程**调用过 `requestAuthorization` 成功之后才被设置，
    /// 而且"your app exits"之后要重设。扩展从没调过 → 它读到的一直是 notDetermined，
    /// 而 2026-12-16 实测到：主 App 侧授权已是 approved，写盾的这个扩展进程却仍报 notDetermined，
    /// 盾牌就是不落 —— 写盾的进程没被点亮，是最直接的解释。已授权时这条不会再弹窗。
    override init() {
        super.init()
        Task {
            var lastError = ""
            for member in [FamilyControlsMember.individual, .child] {
                do {
                    try await AuthorizationCenter.shared.requestAuthorization(for: member)
                    let raw = String(describing: AuthorizationCenter.shared.authorizationStatus)
                    let stored = StateStore.mutate { $0.extensionAuthorizationRaw = raw }
                    // 写不进去只可能是盘上还没状态（主 App 没起过）。这一格不落的后果是主 App
                    // 一直报"扩展侧=没问过"，所以把写没写也记下来，别让人去查授权。
                    DiagLog.record("monitor", "扩展进程内申请授权成功 member=\(member) status=" + raw
                                   + " 落盘=" + (stored.isStored ? "已写" : "没状态可写"),
                                   level: .warn)
                    return
                } catch {
                    lastError = "\(member): \(error.localizedDescription)"
                }
            }
            StateStore.mutate { $0.extensionAuthorizationRaw = "requestFailed" }
            DiagLog.record("monitor", "扩展进程内申请授权失败 " + lastError, level: .error)
        }
    }

    override func intervalDidStart(for activity: DeviceActivityName) {
        recompute(reason: "intervalDidStart(\(activity.rawValue))")
    }

    override func intervalDidEnd(for activity: DeviceActivityName) {
        recompute(reason: "intervalDidEnd(\(activity.rawValue))")
    }

    override func eventDidReachThreshold(_ event: DeviceActivityEvent.Name,
                                         activity: DeviceActivityName) {
        if activity.rawValue == MonitoringNames.dayActivity {
            guard let level = MonitoringNames.dailyLevel(event: event.rawValue) else { return }
            var first = false
            let result = StateStore.mutate { state in
                let now = state.nowMs()
                first = DailyQuota.reached(level, state: &state, nowMs: now)
            }
            recompute(reason: "eventDidReachThreshold(dailyLimit)")
            if first, case let .ok(state) = result, state.deviceBound {
                report(kind: .dailyQuotaExceeded, detail: "今日娱乐额度已用完",
                       occurredAtMs: state.nowMs(), token: state.deviceToken)
            }
            return
        }

        // 事件按「活动名 + 事件名 + 天」去重。活动名带本轮起点毫秒，
        // 所以答对开新一轮之后是全新的一批 id，不会再被上一轮的记录吃掉。
        var counted = false
        let result = StateStore.mutate { state in
            let eventId = "\(activity.rawValue)|\(event.rawValue)|\(GatePolicy.dayIndex(state.nowMs()))"
            let step = state.rule?.thresholdMinutes ?? 0
            counted = GatePolicy.shouldProcess(eventId: eventId, state: state)
            state = GatePolicy.accumulate(state, thresholdMinutes: step, eventId: eventId)
        }
        // 这一行是「回调到底有没有来」唯一的读数：记 event 名和它有没有被计入。
        // 不记这一句，「阈值没触发」和「触发了但被去重吃掉」在日志里长得一样。
        DiagLog.record("monitor",
                       "阈值回调 event=\(event.rawValue) activity=\(activity.rawValue) counted=\(counted)")
        guard case .ok = result else { return }
        recompute(reason: "eventDidReachThreshold(\(event.rawValue))")
    }

    override func eventWillReachThresholdWarning(_ event: DeviceActivityEvent.Name,
                                                 activity: DeviceActivityName) {
        // 预警只记一笔，不改盾牌。iOS 没有抢屏能力，预警的唯一去向是让家长看见。
        DiagLog.record("monitor", "阈值预警 event=\(event.rawValue) activity=\(activity.rawValue)",
                       level: .warn)
        StateStore.mutate { $0.recordFault("阈值预警：\(event.rawValue)") }
    }

    /// 每个回调都从快照**重算全量**再幂等写盾，不做增量改字段。
    /// App Group 没有跨进程锁，增量写丢一次就永久歪了；全量重算丢一次下次能纠正。
    private func recompute(reason: String) {
        var decision: GateDecision = .cannotEnforce(.stateCorrupt)
        var didWriteShield = false
        // 扩展不信任主 App 跨进程写来的授权布尔：那个布尔靠 App Group 落盘，
        // 新注册后「授权→重配→系统毫秒级回调 intervalDidStart」这条路上，主 App 的写
        // 可能还没被 cfprefsd 刷到扩展能看见的盘上，扩展就会读到空授权判 notAuthorized，
        // 于是该落盾的进程根本没落盾。授权是设备/账号级、任何带 family-controls 权限的
        // 进程都能直接问系统 —— 这里就问系统，不再依赖跨进程布尔。
        let liveStatus = AuthorizationCenter.shared.authorizationStatus
        DiagLog.record("monitor",
                       "扩展侧向系统核实授权 status=" + String(describing: liveStatus),
                       level: liveStatus == .approved ? .info : .error,
                       nowMs: Int64(Date().timeIntervalSince1970 * 1000))
        let result = StateStore.mutate { state in
            // 只写扩展自己那一格。以前这里覆写 `authorization`，等于把主 App 批下来的
            // 授权按扩展的视角抹掉——ad-hoc 签名下扩展问系统永远问不到。
            state.extensionAuthorizationRaw = liveStatus == .approved ? "approved" : String(describing: liveStatus)
            decision = GatePolicy.decide(state, nowMs: state.nowMs())
            didWriteShield = ShieldWriter.reconcile(decision: decision, state: &state,
                                                    from: "Monitor扩展")
        }
        guard case .ok(let state) = result else {
            var why = "非 .ok 分支"
            if case .corrupt(let detail) = result { why = detail }
            if case .absent = result {
                why = "App Group 里还没有状态（主 App 没写过或没刷到盘），这次不写盘也不重算"
            }
            DiagLog.record("monitor",
                           "重算中止，状态读不出来：" + why + "（触发方 " + reason + "）",
                           level: .error, nowMs: Int64(Date().timeIntervalSince1970 * 1000))
            return
        }

        DarwinSignal.post()

        // 这一行是整本日志里最常被翻的一行：回调来了、决策是什么、盘上的盾牌是什么、
        // 这一次有没有真的动过 ManagedSettingsStore。四个字段缺一个，
        // 「时间到了没拦住」就有一个查不下去的角度。
        DiagLog.record("monitor",
                       reason + " → " + decision.diagToken
                           + " playedMs=" + String(state.ledger.playedMs)
                           + " ruleVersion=" + String(state.rule?.version ?? -1)
                           + " shieldApplied=" + String(state.shieldApplied)
                           + " wrote=" + String(didWriteShield)
                           // 系统画盾牌的累计次数。回读说"没收到"而这一格在涨，
                           // 病根就在我们的验法上，不在签名上——这两件事的修法完全相反。
                           + " shieldDraw=" + String(state.shieldDrawCount ?? 0)
                           + " bound=" + String(state.deviceBound)
                           + " token=" + (state.deviceToken == nil ? "none" : "have"),
                       level: didWriteShield ? .warn : .info,
                       nowMs: state.nowMs())

        // 「盾牌真的盖上了」这一句只有这个进程说得出。主 App 看不到前台，
        // ManagedSettingsStore 又不在它进程里跑，库里如果没有这一档，
        // 「时间到了孩子还能玩」就永远查不下去。
        // 但这一句必须以写后回读为凭：回读对不上就是 daemon 没认这次写，
        // 报 shieldApplied 等于替孩子把门开着还跟家长说锁了。
        // 带上画盾次数是必需的：回读 nil 而这一格在涨，说明拦其实生效了、
        // 错的是我们那把"写后回读"的尺子（同类从不回读），两者修法相反。
        let readbackNote = "写入\(state.shieldWroteApps.map(String.init) ?? "?")/回读\(state.shieldReadbackApps.map(String.init) ?? "?")/画盾\(state.shieldDrawCount ?? 0)次"
        if didWriteShield {
            if !decision.wantsShield {
                report(kind: .shieldCleared,
                       detail: "\(decision.shieldEvidence)（\(reason)）",
                       occurredAtMs: state.nowMs(),
                       token: state.deviceToken)
            } else if state.shieldApplied {
                report(kind: .shieldApplied,
                       detail: "\(decision.shieldEvidence)（\(reason)）\(readbackNote)",
                       occurredAtMs: state.nowMs(),
                       token: state.deviceToken)
            } else {
                report(kind: .gateInterrupted,
                       detail: "盾牌写了但系统没确认（\(reason)）\(readbackNote)",
                       occurredAtMs: state.nowMs(),
                       token: state.deviceToken)
            }
        }

        // 落不了盾这件事必须让家长知道，等价于 Android 的「无障碍掉了」告警。
        if case .cannotEnforce(let why) = decision {
            report(kind: .gateInterrupted,
                   detail: "iOS 闸门无法执行：\(why.rawValue)（\(reason)）",
                   occurredAtMs: state.nowMs(),
                   token: state.deviceToken)
        }
    }

    /// 事件先落 Outbox，再顺手 fire-and-forget 一发。
    ///
    /// 两条都发不是浪费：进程可能在回调返回后立刻结束，只靠 fire-and-forget 会静默丢；
    /// 只落盘则家长最晚要等到主 App 下次前台才看得见。服务端按 event_id 去重，
    /// 所以重复送达只会算成 duplicated。
    private func report(kind: Quizgate_GateEventKind, detail: String,
                        occurredAtMs: Int64, token: String?) {
        var event = Quizgate_GateEvent()
        event.eventID = UUID().uuidString
        event.kind = kind
        event.occurredAtMs = occurredAtMs
        if kind == .dailyQuotaExceeded {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            let date = Date(timeIntervalSince1970: Double(occurredAtMs) / 1000)
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            if let year = parts.year, let month = parts.month, let day = parts.day {
                event.quotaDay = String(format: "%04d-%02d-%02d", year, month, day)
            }
        }
        event.detail = detail
        var request = Quizgate_GateEventReportRequest()
        request.events = [event]
        guard let payload = try? request.serializedData() else { return }
        if let defaults = AppGroup.defaults {
            OutboxStore.enqueue(
                PendingReport(path: "gate-event", payload: payload,
                              createdAtMs: occurredAtMs),
                to: defaults
            )
        }
        guard let token, let base = AppGroup.apiBase else { return }
        QuizGateAPI(base: base).fireAndForget("gate-event", token: token, request: request)
    }
}