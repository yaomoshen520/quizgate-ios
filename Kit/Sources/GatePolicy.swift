import Foundation

public enum CannotEnforceReason: String, Equatable, Sendable, CaseIterable {
    case notAuthorized
    case noSelection
    case noRule
    case stateCorrupt
}

public enum ShieldReason: String, Equatable, Sendable, CaseIterable {
    case dailyLimitReached
    case thresholdReached
}

public enum AllowReason: String, Equatable, Sendable, CaseIterable {
    case disabledByParent
    case quizPassed
    case underThreshold
}

/// 三态而不是「拦/放」两态。
///
/// Android 侧失效时可以 fail-closed（抢屏抢不到就卡住不放行）。iOS 侧不行：
/// 授权被拒或没选 App 时，我们**物理上没有能力落盾**，这时说「allow」是在撒谎，
/// 说「shield」又做不到。所以单列一档 cannotEnforce，它的唯一正确去向是
/// 上报成闸门事件让家长看见 —— 和 Android 的「无障碍掉了」告警是同一档东西。
public enum GateDecision: Equatable, Sendable {
    case shield(ShieldReason)
    case allow(AllowReason)
    case cannotEnforce(CannotEnforceReason)

    public var wantsShield: Bool {
        if case .shield = self { return true }
        return false
    }

    /// 落盾/解盾那两档 gate-event 的一句话正文。
    /// 主 App 和 Monitor 扩展共用这一份措辞：家长后台要按字符串判「现在是拦着还是放着」，
    /// 两处各写一套就成了同一个状态两种说法。
    public var shieldEvidence: String {
        switch self {
        case .shield(.dailyLimitReached): return "今日时长已用完，盾牌已落下"
        case .shield(.thresholdReached): return "连续使用已到阈值，盾牌已落下"
        case .allow(.quizPassed): return "答对了题，盾牌已解除"
        case .allow(.disabledByParent): return "家长关掉闸门，盾牌已解除"
        case .allow(.underThreshold): return "还没到阈值，盾牌已解除"
        case .cannotEnforce(let why): return "闸门无法执行：\(why.rawValue)"
        }
    }

    /// 日志里用的紧凑形态（`shield.thresholdReached` / `cannotEnforce.noRule`）。
    /// 和 shieldEvidence 刻意分成两份：那一份是给人读的句子，这一份要能被 grep 归类，
    /// 混用同一句中文的话，「远程翻日志」就变成了按措辞匹配。
    public var diagToken: String {
        switch self {
        case .shield(let reason): return "shield.\(reason.rawValue)"
        case .allow(let reason): return "allow.\(reason.rawValue)"
        case .cannotEnforce(let reason): return "cannotEnforce.\(reason.rawValue)"
        }
    }
}

/// 纯函数策略引擎。不 import FamilyControls / ManagedSettings / DeviceActivity，
/// 不读盘、不发网络、不碰单例 —— 所以能在模拟器和 CI 上真跑单测。
///
/// 语义逐条对齐 Android SessionTracker，两处刻意不同并已注明原因。
public enum GatePolicy {

    /// - Parameter nowMs: 已换算到服务器时间基准的当前时刻（SharedState.nowMs()）。
    ///   显式传入而不是内部取 Date()，否则「孩子改系统时钟」这条没法测。
    public static func decide(_ state: SharedState, nowMs: Int64) -> GateDecision {
        // 授权按「两个进程任一批准」判：ad-hoc 签名的包里主 App 与扩展的签名标识不同，
        // 扩展问系统会得到 notDetermined，而排监控时系统认的是主 App 那份批准
        // （startMonitoring 没抛错、回调一路来，就是批准过的凭据）。
        // 只信扩展那格会把闸门永久锁死；只信主 App 那格又会在家长真的撤销后不落盾——
        // 所以取并集，并且落盾之后由 ShieldWriter 的回读决定"到底落没落"，不靠这里的布尔。
        let appApproved = state.authorization?.isApproved == true
        // 大小写不敏感：扩展落的是 `String(describing:)`，iOS 16 实测给「Approved」，
        // 按字面比就是扩展自报的授权永远读不出，判定整条停在 notAuthorized。
        let extensionApproved = state.extensionAuthorizationRaw?.lowercased() == "approved"
        guard appApproved || extensionApproved else {
            return .cannotEnforce(.notAuthorized)
        }
        guard let selection = state.selectionData, !selection.isEmpty else {
            return .cannotEnforce(.noSelection)
        }
        guard let rule = state.rule else {
            return .cannotEnforce(.noRule)
        }
        // 对齐 Android SpikeSettings.cycleRule()：thresholdMinutes <= 0 视为不跟随服务端规则。
        guard rule.enabled, rule.thresholdMinutes > 0 else {
            return .allow(.disabledByParent)
        }
        // 日额度先于普通答题的防抖窗口。老服务端没有策略字段，保留已有行为。
        let daily = DailyQuota.status(state, nowMs: nowMs)
        if daily == .stopped || daily == .mayExchange { return .shield(.dailyLimitReached) }
        if let until = state.ledger.unlockUntilMs, nowMs < until {
            return .allow(.quizPassed)
        }
        if daily == .legacyLimit { return .shield(.dailyLimitReached) }
        let played = state.ledger.playedMs
        if played >= Int64(rule.thresholdMinutes) * 60_000 {
            return .shield(.thresholdReached)
        }
        return .allow(.underThreshold)
    }

    /// 采用 DeviceActivity 的本地日界。时区偏移按事件发生时刻计算，兼容夏令时。
    public static func dayIndex(_ ms: Int64, timeZone: TimeZone = .current) -> Int64 {
        let seconds = Double(ms) / 1000
        let offset = timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: seconds))
        return Int64(floor((seconds + Double(offset)) / 86_400))
    }

    /// 答对之后开新一轮。对齐 Android：答对是**本轮计时清零**，不是「告诉你答案」。
    ///
    /// 这里同时做两件事：账本清零 + 给一个放行窗口。窗口不是新的产品语义，
    /// 而是防竞态 —— 清零之后要 stop→重配→start 监控，系统重新计数有延迟，
    /// 没有这个窗口就会在重启监控的一瞬间按旧计数再落一次盾。
    ///
    /// 刻意**不实现 graceMinutes**：Android 的宽限是「离开监管 App 超过 N 分钟就清零」，
    /// 前提是知道前台是哪个 App。iOS 没有这个能力，所以这一项在 iOS 上无对应物，
    /// 不是漏做。家长后台那一项对 iOS 设备应当置灰。
    public static func startNewCycle(afterCorrectAt nowMs: Int64, rule: RuleState) -> Ledger {
        var ledger = Ledger()
        ledger.unlockUntilMs = nowMs + Int64(max(rule.thresholdMinutes, 0)) * 60_000
        return ledger
    }

    /// 阈值回调会重复来（同一个事件 id 可能触发多次），也会漏来。
    /// 重复靠这个去重；漏来靠主 App 前台时定时拉后端重算兜底，不指望补发。
    public static func shouldProcess(eventId: String, state: SharedState) -> Bool {
        !eventId.isEmpty && !state.hasProcessed(eventId)
    }

    /// 把聚合阈值事件换算成账本时长。
    ///
    /// DeviceActivity 只告诉我们「这组 App 在这个区间里用满了 N 分钟」，
    /// 不告诉我们当前累计了多少。所以只能按事件阶梯累加，**精度上限就是阈值粒度**。
    /// 这也是为什么 iOS 首页的倒计时必须标成「约」，不能像 Android 那样显示到秒。
    public static func accumulate(_ state: SharedState, thresholdMinutes: Int, eventId: String) -> SharedState {
        var next = state
        guard shouldProcess(eventId: eventId, state: state), thresholdMinutes > 0 else { return next }
        next.markEventProcessed(eventId)
        next.ledger.playedMs += Int64(thresholdMinutes) * 60_000
        return next
    }

    /// 幂等落盾判定：只有「想要的」和「已落的」不一致时才需要写 ManagedSettingsStore。
    /// 每个回调都重算全量再走这里，所以丢一次更新也能被下一次纠正。
    public static func needsShieldWrite(decision: GateDecision, currentlyApplied: Bool) -> Bool {
        decision.wantsShield != currentlyApplied
    }

    /// 冷却：上一笔「要拦但没被系统确认」的写，多久之内不再重撞 daemon。
    ///
    /// 为什么必须有：`needsShieldWrite` 只看"想要的 ≠ 已落的"。写下去没被确认时
    /// `shieldApplied` 还是 false，于是**每一跳都判成"还得再写一次"**——而落盾那一串
    /// （建 store、写四格、回读三格）全是同步等 Screen Time daemon 的 XPC 往返。
    /// 主 App 是 @MainActor，这些往返就压在主线程上，心跳 30 秒（没绑上时 10 秒）一轮，
    /// 屏幕上表现成"启动很卡、系统授权弹窗出不来"。
    ///
    /// 只管这一格，别扩大：
    /// - **解盾（wantsShield=false）永不冷却**——答对题要立刻放行，晚一秒都是拦住孩子。
    /// - 已经确认拦上了也不走这里（`needsShieldWrite` 当场就是 false）。
    /// - 冷却不改变判定，只推迟动手；下一跳超过窗口仍会重试，所以系统哪天收了照样落得上。
    public static func shieldWriteAllowedNow(nowMs: Int64, lastAttemptMs: Int64?,
                                             wantsShield: Bool, cooldownMs: Int64 = 60_000) -> Bool {
        guard wantsShield else { return true }
        guard let last = lastAttemptMs else { return true }
        return nowMs - last >= cooldownMs
    }
}