import Foundation

/// 监控扩展只推进已用额度，主 App 只在完成答题轮次时增加兑换次数。
/// 级别 0 表示原上限，1 / 2 表示已用完第 1 / 2 个 15 分钟。
public enum DailyQuota {
    public enum Status: Equatable {
        case belowLimit, legacyLimit, remind, mayExchange, stopped
    }

    // 8 已报告，1 严格停止，2 答题兑换，4 仅提醒。与 HeartbeatRequest 一致。
    public static let capabilityMask: Int32 = 8 | 1 | 2 | 4

    public static func exchangeLimit(_ rule: RuleState) -> Int {
        guard rule.dailyPolicy == 2 else { return 0 }
        return min(2, max(1, rule.dailyExchangeTimes ?? 1))
    }

    public static func status(_ state: SharedState, nowMs: Int64) -> Status {
        guard let rule = state.rule, rule.enabled, rule.thresholdMinutes > 0, rule.dailyLimitMinutes > 0,
              state.dailyLimitReachedOnDay == GatePolicy.dayIndex(nowMs) else { return .belowLimit }
        switch rule.dailyPolicy ?? 0 {
        case 0: return .legacyLimit
        case 2:
            let grants = min(exchangeLimit(rule), state.dailyExchangesUsed ?? 0)
            if grants > (state.dailyReachedLevel ?? 0) { return .belowLimit }
            return grants < exchangeLimit(rule) ? .mayExchange : .stopped
        case 3: return .remind
        default: return .stopped
        }
    }

    /// 回调可能重复或乱序。只有当日首次达到限额时才需要再发一条上报。
    @discardableResult
    public static func reached(_ level: Int, state: inout SharedState, nowMs: Int64) -> Bool {
        guard (0...2).contains(level) else { return false }
        let day = GatePolicy.dayIndex(nowMs)
        let first = state.dailyLimitReachedOnDay != day
        if first {
            state.dailyLimitReachedOnDay = day
            if state.dailyExchangeDay != day { state.dailyExchangesUsed = 0 }
            state.dailyExchangeDay = day
            state.dailyReachedLevel = 0
        }
        state.dailyReachedLevel = max(level, state.dailyReachedLevel ?? 0)
        return first
    }

    @discardableResult
    public static func exchange(state: inout SharedState, nowMs: Int64) -> Bool {
        guard status(state, nowMs: nowMs) == .mayExchange else { return false }
        state.dailyExchangeDay = GatePolicy.dayIndex(nowMs)
        state.dailyExchangesUsed = (state.dailyExchangesUsed ?? 0) + 1
        return true
    }

    /// 同步 App 取题期间扩展刚写入的用量，以及扩展回调期间 App 已消费的兑换次数。
    /// 不在不同绑定、不同规则或不同日期之间合并。
    public static func merge(_ stored: SharedState, into state: inout SharedState, nowMs: Int64) {
        let day = GatePolicy.dayIndex(nowMs)
        guard state.installId == stored.installId, state.deviceToken == stored.deviceToken,
              state.rule == stored.rule, stored.dailyLimitReachedOnDay == day else { return }
        reached(stored.dailyReachedLevel ?? 0, state: &state, nowMs: nowMs)
        if stored.dailyExchangeDay == day {
            state.dailyExchangesUsed = max(state.dailyExchangesUsed ?? 0, stored.dailyExchangesUsed ?? 0)
        }
    }

    public static func appliedVersion(_ state: SharedState, nowMs: Int64) -> Int64 {
        guard state.deviceBound, let rule = state.rule, rule.version == state.monitoringRuleVersion,
              let policy = rule.dailyPolicy, (0...3).contains(policy) else { return 0 }
        if !rule.enabled { return state.shieldApplied ? 0 : rule.version }
        let decision = GatePolicy.decide(state, nowMs: nowMs)
        if case .cannotEnforce = decision { return 0 }
        guard state.monitoringActivity != nil, decision.wantsShield == state.shieldApplied else { return 0 }
        return rule.version
    }
}
