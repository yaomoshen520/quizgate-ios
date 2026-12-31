import Foundation

/// 从后端 RuleSnapshot 映射过来的纯值。
///
/// 刻意**不含** watched_packages / game_packages：那两项装的是 Android 包名，
/// iOS 侧管的是 FamilyActivitySelection 里的不透明 token，两者不可互转。
/// 把包名带进来只会让人误以为 iOS 也能按包名拦，所以这一层直接不收。
public struct RuleState: Codable, Equatable, Sendable {
    public var thresholdMinutes: Int
    public var dailyLimitMinutes: Int
    public var graceMinutes: Int
    public var enabled: Bool
    public var version: Int64
    /// 「快到了」的门槛秒数，来自 GameModeRule.warning_seconds。
    /// 用服务端这个数而不是本地另编一个：家长在后台调了这一格，两端要一起变，
    /// 否则同一份规则在两台机上提醒的时机不同。nil/0 = 这一档不提醒。
    /// 可选是为了让老 payload 缺键也能解出来（见 SharedState 那条 schemaVersion 注释）。
    public var warningSeconds: Int?
    public var hideSettings: Bool?
    public var quizQuestionCount: Int?
    // 旧快照没有这两项，首次心跳应重新获取完整策略。
    public var dailyPolicy: Int?
    public var dailyExchangeTimes: Int?

    public init(thresholdMinutes: Int, dailyLimitMinutes: Int, graceMinutes: Int,
                enabled: Bool, version: Int64, warningSeconds: Int? = nil, quizQuestionCount: Int? = nil,
                hideSettings: Bool? = nil, dailyPolicy: Int? = nil, dailyExchangeTimes: Int? = nil) {
        self.thresholdMinutes = thresholdMinutes
        self.dailyLimitMinutes = dailyLimitMinutes
        self.graceMinutes = graceMinutes
        self.enabled = enabled
        self.version = version
        self.warningSeconds = warningSeconds
        self.hideSettings = hideSettings
        self.quizQuestionCount = quizQuestionCount
        self.dailyPolicy = dailyPolicy
        self.dailyExchangeTimes = dailyExchangeTimes
    }
}

/// 本地账本。注意 playedMs 的来源和 Android 完全不同：
/// Android 是无障碍看着前台 App 一秒一秒累出来的；iOS 拿不到前台包名，
/// 这个数只能由 DeviceActivity 的聚合阈值事件推算，**精度上限就是阈值粒度**。
public struct Ledger: Codable, Equatable, Sendable {
    public var playedMs: Int64
    public var correctCount: Int
    public var wrongCount: Int
    /// 答对之后放行的截止时刻（已换算到服务器时间基准）。nil 表示没有通行权。
    public var unlockUntilMs: Int64?
    public var lastQuestionId: String?
    public var lastKnowledgePoint: String?

    public init(playedMs: Int64 = 0, correctCount: Int = 0, wrongCount: Int = 0,
                unlockUntilMs: Int64? = nil, lastQuestionId: String? = nil,
                lastKnowledgePoint: String? = nil) {
        self.playedMs = playedMs
        self.correctCount = correctCount
        self.wrongCount = wrongCount
        self.unlockUntilMs = unlockUntilMs
        self.lastQuestionId = lastQuestionId
        self.lastKnowledgePoint = lastKnowledgePoint
    }
}

/// 授权状态。存字符串而不是枚举原始值，是为了让「系统给了个我们不认识的新状态」
/// 这件事能原样落盘并上报，而不是解码失败把整份状态搞坏。
public struct AuthorizationState: Codable, Equatable, Sendable {
    public var raw: String
    public var checkedAtMs: Int64

    public init(raw: String, checkedAtMs: Int64) {
        self.raw = raw
        self.checkedAtMs = checkedAtMs
    }

    /// 大小写不敏感：扩展那边落盘的是 `String(describing:)` 的产物，iOS 16 实测给的是「Approved」，
    /// 按字面比就等于扩展从来没被点亮过。
    public var isApproved: Bool { raw.lowercased() == "approved" }
}

/// 进程间共享的全部状态。这是 App 与 extension 之间唯一的契约，
/// 改字段必须同时想到四个读取方。
public struct SharedState: Codable, Equatable, Sendable {
    /// 删字段不用抬版本号：JSONDecoder 只按结构体里声明的键取值，
    /// 旧包落盘的 payload 里多出来的键（例如已经拆掉的 VPN 那一腿）会被直接忽略，
    /// 不会解成 .corrupt。反过来才要小心——新增字段必须是可选的，见 monitoringActivity 那段。
    public static let currentSchemaVersion = 1
    static let storageKey = "quizgate.sharedState.v1"

    public var schemaVersion: Int
    public var installId: String
    /// 设备令牌。放 App Group 是因为 extension 也要用它发上报；
    /// App Group 只对我们这四个 target 可见，不落 UserDefaults.standard。
    public var deviceToken: String?
    public var bindCode: String?
    public var deviceBound: Bool
    public var childGrade: Int
    public var rule: RuleState?
    public var authorization: AuthorizationState?
    /// 扩展进程自己向系统核实到的授权原文，只有扩展写这一格。
    /// 刻意与 `authorization` 分开：ad-hoc 签名的包里主 App 与扩展被记在不同签名标识下，
    /// 扩展问系统会问到 notDetermined，而主 App 那边其实批着（2026-12-15 巨魔机实测）。
    /// 以前扩展每轮回调直接覆写 `authorization`，于是"授权过一会儿自己掉了"+"该落的盾不落"。
    public var extensionAuthorizationRaw: String?
    /// FamilyActivitySelection 的归档数据。不透明，只能原样存、原样还原。
    public var selectionData: Data?
    public var ledger: Ledger
    /// 当前盾牌是否已落下。由写入方维护，读取方拿它做幂等判断。
    public var shieldApplied: Bool
    /// 最近一次落盾：写进去几个 App 令牌、系统回读到几个。
    /// 这两个数只有写的那个进程拿得到，带它们上报才能远程分清"没写"和"写了但系统不认"。
    public var shieldWroteApps: Int?
    public var shieldReadbackApps: Int?
    /// 最近一次落盾用的代号是哪来的："内存"（picker 刚给的）还是"归档"（共享格存过再取回）。
    /// 12-16 真机把墙缩小到这一格：不填代号系统收、填我们存的代号不收。
    /// 不把来源落进状态，后台那条「写入1/回读-1」就说不清是哪一种被拒了。
    public var shieldTokenSource: String?
    /// 上一次**真的去动 store** 是什么时候（毫秒）。
    ///
    /// 为什么必须有它：落盾那一下是同步等 Screen Time daemon 的 XPC 往返，而心跳那一跳
    /// 会把它整个重算一遍。写下去没被确认时 `shieldApplied` 还是 false，
    /// 判据 `wantsShield != shieldApplied` 于是**永远成立**，每跳都重撞一次 daemon——
    /// 12-18 实测 dev 492 在 20 秒内连写 4 轮。主 App 是 @MainActor，这些往返全落在主线程上，
    /// 症状就是"启动很卡 + 系统授权弹窗出不来"。这一格只用来掐掉重复尝试，
    /// 不参与任何拦截判定。
    public var lastShieldAttemptMs: Int64?
    /// 严格模式四格的**家长意图**（不是系统回读）。
    ///
    /// 为什么要落盘而不只留在界面：这四格得在每次冷启、每次心跳重挂一次——
    /// 苹果没承诺 `ManagedSettingsStore` 的写能活过设备重启，而"到点没锁"这类账
    /// 最怕的就是只记了一次意图、系统侧其实早就空了。落在这里，扩展侧也读得到同一份。
    public var hardening: HardeningWriter.Options?
    /// 上一次**被系统回读确认过**的四格组合串。只在意图串 ≠ 这串时才动 store——
    /// 落盾那一轮的教训就是别把"每跳重撞 daemon"写进心跳（@MainActor 上表现为启动很卡）。
    public var hardeningAppliedSignature: String?
    /// 系统调用我们盾牌模板的次数（自装机起累计，跨轮不清）。
    ///
    /// 为什么必须有它：`shieldReadbackApps` 那把尺子是**我们自己挑的验法**，
    /// 而两个真能拦住 App 的同类（kingstinct `updateBlockInternal`、
    /// focus-trollstore `applyShield`）**全都没有回读**——它们唯一的判决就是屏幕上有没有盾牌。
    /// 所以"回读 nil"最多证明"读不回来"，不能证明"系统没写进去"。
    /// `ShieldConfigurationDataSource.configuration(shielding:)` 是系统在**真要画盾牌时**
    /// 才回调的入口，它被调过一次，就是"这台机器上拦截确实在发生"的一手凭据，
    /// 且不需要孩子点任何按钮。这一格以前全程静默，于是"到点没锁"永远分不开
    /// "写没生效"和"生效了但只在启动时判定、他没重开 App"。
    public var shieldDrawCount: Int?
    /// 最近一次系统画盾牌的时刻（设备墙钟毫秒），和 `shieldDrawCount` 成对写。
    public var shieldDrawnAtMs: Int64?
    /// 服务器时间 − 本地时间。所有判定都走换算后的时间，避免孩子改系统时钟绕过。
    public var clockOffsetMs: Int64
    public var lastSyncAtMs: Int64?
    /// 已处理过的阈值事件 id。回调会重复来，去重靠它。
    public var processedEventIds: [String]
    /// 人话故障记录，给首页和家长告警看。有上限，不会无限长。
    public var faults: [String]
    /// 当前挂在系统上的那一轮监控活动名（MonitoringNames.cycleActivity）。
    /// nil = 还没配过。重配时必须先把它 stop 掉，否则每答对一次就永久占掉
    /// 「同时最多 20 个活动」额度里的一格，二十轮之后系统开始拒新活动。
    ///
    /// 这三个新字段刻意全是**可选**的：JSONDecoder 对可选键走 decodeIfPresent，
    /// 老版本落盘的 payload 缺键也能解出来，于是不用升 schemaVersion。
    /// 一旦写成非可选，升级后第一次 load 就是 .corrupt，而 corrupt 分支
    /// 永远不会重写状态——那台设备会卡在旧状态上直到重装，等于把闸门自己砖了。
    public var monitoringActivity: String?
    /// 只有本轮和每日活动都回读成功，才记录已安装的规则版本。
    public var monitoringRuleVersion: Int64?
    /// 当日总时长用完的那一天，和系统监控使用同一个本地日界。
    /// 由 quizgate.day 的阈值事件写入，**答对不清它**——否则日限额就变成
    /// 「每答一题送一轮」而不是「今天到此为止」。
    public var dailyLimitReachedOnDay: Int64?
    public var dailyReachedLevel: Int?
    public var dailyExchangesUsed: Int?
    public var dailyExchangeDay: Int64?
    /// 本轮监控的开始时刻（服务器基准）。和 monitoringActivity 成对写。
    /// 它的存在只为一件事：前台时判断「这一轮大概还在不在区间里」，
    /// 而且判断依据是时间而不是系统的活动列表——列表读不准时，
    /// 拿它当重配依据会把「重开 App」变成「重新计时」，那是给孩子开的门。
    public var monitoringStartedAtMs: Int64?
    /// 家长给孩子挑的形象（proto AvatarId 的编号）。**nil 和 0 都不画狐狸**：
    /// 0 是 AVATAR_UNSPECIFIED，proto 那段注释写的是「0 不是"没有形象"而是"没选过"」，
    /// 各端在这种情况下必须退回昵称首字头像，不能默认弹一只。
    /// 走心跳而不是 RuleSnapshot：规则那一份带 version，换条围巾就抬版本号的话，
    /// 「改形象不影响规则」这条在代码里就不成立了。
    public var avatarId: Int?
    /// 孩子当前选用的萌宠配色。只缓存颜色，不缓存装扮槽位；可选键缺省为 nil，
    /// 保证旧 payload 无需升 schemaVersion 也能继续解码。
    ///
    /// 2026-12-17 拆掉形象后这两格**没人读也没人写**，暂时留着（成本是两个可选字段）。
    /// 更正一条我先前写下的说法：这个结构用的是**合成 Codable**，没有手写 `CodingKeys`，
    /// 可选属性缺键会走 `decodeIfPresent` 解成 nil——所以删字段不会让旧归档整份解不出来。
    /// 真要清就单独走一版，顺手补一条"旧 payload 缺新键也能解"的用例钉住它。
    public var outfitMainColor: String?
    public var outfitBellyColor: String?
    /// 本轮答题进度。Shield 扩展只能读 App Group，不能等主 App 活着才更新，
    /// 所以这两个字段是拦截页显示剩余题数的唯一事实来源。
    public var quizRoundTotal: Int?
    public var quizCompletedCount: Int?
    /// 今天答对几题，给拦截页那句鼓励用的。`correctTodayDay` 是它的日期键（本地 yyyy-M-d），
    /// 两者必须成对读写：只存数字不存日期，跨天就会把昨天的账加到今天头上。
    public var correctToday: Int?
    public var correctTodayDay: String?
    /// 今天被盾牌挡下过几次，和 `correctToday` 同一套按日归零的规则。
    /// 竞品那行「bilibili 今天已阻止：7 次」就是这个数——它比"不许玩"更管用，
    /// 因为它把孩子每一次抵抗都记成了成绩。
    public var blockedToday: Int?
    public var blockedTodayDay: String?

    public init(installId: String = UUID().uuidString) {
        self.schemaVersion = Self.currentSchemaVersion
        self.installId = installId
        self.deviceToken = nil
        self.bindCode = nil
        self.deviceBound = false
        self.childGrade = 3
        self.rule = nil
        self.authorization = nil
        self.selectionData = nil
        self.ledger = Ledger()
        self.shieldApplied = false
        self.shieldWroteApps = nil
        self.shieldReadbackApps = nil
        self.shieldTokenSource = nil
        self.shieldDrawCount = nil
        self.shieldDrawnAtMs = nil
        self.lastShieldAttemptMs = nil
        self.clockOffsetMs = 0
        self.lastSyncAtMs = nil
        self.processedEventIds = []
        self.faults = []
        self.monitoringActivity = nil
        self.dailyLimitReachedOnDay = nil
        self.monitoringStartedAtMs = nil
        self.avatarId = nil
        self.extensionAuthorizationRaw = nil
        self.outfitMainColor = nil
        self.outfitBellyColor = nil
        self.quizRoundTotal = nil
        self.quizCompletedCount = nil
        self.correctToday = nil
        self.correctTodayDay = nil
        self.blockedToday = nil
        self.blockedTodayDay = nil
    }

    public func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000) + clockOffsetMs
    }

    /// 记一笔「今天答对一题」。跨天先归零再计——只存数字不存日期键的话，
    /// 第二天拦截页那句「今天已答对 12 题」其实是昨天的账，孩子看到的是假成就。
    /// 日界取**设备本地零点**：屏幕使用时间也按本地日重置，两套口径不一致家长会对不上账。
    public mutating func addCorrectToday(nowMs: Int64) {
        Self.bumpToday(&correctToday, &correctTodayDay, nowMs: nowMs)
    }

    /// 记一笔「今天又被挡了一次」。和答对数同一套归零规则，共用一处实现，
    /// 免得两格各写一遍日界、将来只改对一边。
    public mutating func addBlockedToday(nowMs: Int64) {
        Self.bumpToday(&blockedToday, &blockedTodayDay, nowMs: nowMs)
    }

    private static func bumpToday(_ count: inout Int?, _ day: inout String?, nowMs: Int64) {
        let key = dayKey(nowMs: nowMs)
        if day != key {
            day = key
            count = 0
        }
        count = (count ?? 0) + 1
    }

    /// 手拼日期键，不用 `DateFormatter`：它吃 locale，某些环境下会吐出非 ASCII 数字，
    /// 于是同一天生成两个不同的键、计数天天从 0 开始——这种错只在设备上、且只在那种语言下复现。
    public static func dayKey(nowMs: Int64) -> String {
        let parts = Calendar.current.dateComponents(
            [.year, .month, .day], from: Date(timeIntervalSince1970: Double(nowMs) / 1000))
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }

    public mutating func recordFault(_ message: String) {
        faults.append(message)
        if faults.count > 20 { faults.removeFirst(faults.count - 20) }
    }

    public mutating func markEventProcessed(_ id: String) {
        processedEventIds.append(id)
        if processedEventIds.count > 200 {
            processedEventIds.removeFirst(processedEventIds.count - 200)
        }
    }

    public func hasProcessed(_ id: String) -> Bool {
        processedEventIds.contains(id)
    }
}

/// 读盘结果。三态而不是「可选值」，因为「没存过」和「存坏了」要区别对待：
/// 没存过 = 首次安装，正常走 setup；存坏了 = 有东西被写坏，必须记 fault 且**不动盾牌**。
public enum StateLoad: Equatable, Sendable {
    case ok(SharedState)
    case absent
    case corrupt(String)

    /// 这一次到底有没有落到盘上。调用方只关心"写没写成"，不关心写成了什么。
    public var isStored: Bool {
        if case .ok = self { return true }
        return false
    }
}

public enum StateStore {

    /// 绝不强解包、绝不 try!。一次半截写入或备份还原如果能让这里崩，
    /// 主 App 和三个 extension 会在每次启动/每次触发时一起崩，现场没有任何线索。
    public static func load(from defaults: UserDefaults) -> StateLoad {
        guard let data = defaults.data(forKey: SharedState.storageKey) else { return .absent }
        do {
            let state = try JSONDecoder().decode(SharedState.self, from: data)
            guard state.schemaVersion == SharedState.currentSchemaVersion else {
                return .corrupt("状态版本 \(state.schemaVersion) 与本版本 \(SharedState.currentSchemaVersion) 不符")
            }
            return .ok(state)
        } catch {
            return .corrupt("状态解码失败：\(error.localizedDescription)")
        }
    }

    public static func load() -> StateLoad {
        guard let defaults = AppGroup.defaults else {
            return .corrupt("读不到 App Group，检查 QUIZGATE_APP_GROUP 是否灌进了 Info.plist")
        }
        // extension 与主 App 不同进程，UserDefaults 的内存缓存可能是旧的。
        // 不先 synchronize 就会拿上一轮的规则做判定。
        AppGroup.synchronize()
        return load(from: defaults)
    }

    @discardableResult
    public static func save(_ state: SharedState, to defaults: UserDefaults) -> Bool {
        do {
            var snapshot = state
            if case .ok(let stored) = load(from: defaults) {
                DailyQuota.merge(stored, into: &snapshot, nowMs: state.nowMs())
            }
            let data = try JSONEncoder().encode(snapshot)
            defaults.set(data, forKey: SharedState.storageKey)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    public static func save(_ state: SharedState) -> Bool {
        guard let defaults = AppGroup.defaults else { return false }
        let ok = save(state, to: defaults)
        if ok { AppGroup.synchronize() }
        return ok
    }

    /// 读—改—写。extension 侧的回调都要走这个，避免各自拿旧快照覆盖别人刚写的字段。
    /// 注意这不是原子操作：App Group 没有跨进程锁，两个 extension 同时写仍可能丢更新。
    /// 缓解办法是「每个回调都从快照重算全量策略」而不是增量改字段，丢一次也能被下一次纠正。
    public static func mutate(_ body: (inout SharedState) -> Void) -> StateLoad {
        guard let defaults = AppGroup.defaults else {
            return .corrupt("读不到 App Group，检查 QUIZGATE_APP_GROUP 是否灌进了 Info.plist")
        }
        // 和 load() 一样先过一遍盘：四个进程各自的 UserDefaults 缓存不同步，
        // 不刷就可能拿自己那份旧快照（甚至空快照）去改，改完写回去就是覆盖别人的配置。
        AppGroup.synchronize()
        return mutate(in: defaults, body)
    }

    /// 可注入版本，单测走这条。生产代码不要用。
    public static func mutate(in defaults: UserDefaults, _ body: (inout SharedState) -> Void) -> StateLoad {
        var state: SharedState
        switch load(from: defaults) {
        case .ok(let loaded):
            state = loaded
        case .absent:
            // 读到空不等于「这台机没配过」。扩展与主 App 是两个进程，主 App 刚写的规则
            // 可能还没落到这个进程读得到的地方；以前这里直接新建一份空状态写回去，
            // 等于用一次扩展回调抹掉家长的规则、选题、设备令牌和 installId ——
            // 抹完判定就只剩 noSelection，闸门自己变成"看着落锁其实什么都没拦"。
            // 所以 absent 只回给调用方记 fault，一个字都不写盘。
            // 首次安装建状态走的是主 App 的 reload()，那条路径本来就是显式的。
            return .absent
        case .corrupt(let reason):
            // 存坏了就保持现状，绝不在这里重置：重置会把盾牌状态抹掉，等于替孩子开了门。
            return .corrupt(reason)
        }
        body(&state)
        if !save(state, to: defaults) {
            return .corrupt("状态写入失败")
        }
        return .ok(state)
    }
}