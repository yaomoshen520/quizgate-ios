import Combine
import FamilyControls
import Foundation
import Network
import QuizGateKit
import SwiftUI
import UIKit
import UserNotifications

/// 主 App 的状态中枢。放行判定和账本**只在这里做**，extension 只负责落盾和吼一声。
/// 原因：extension 里发网络只能 fire-and-forget，等不了响应，做不了「答对没有」这种判定。
@MainActor
final class AppModel: ObservableObject {

    @Published var state = SharedState()
    @Published var busy = false
    @Published var banner: String?
    @Published var question: Quizgate_Question?
    @Published var explanation: String?
    @Published var answeredCorrect = false
    @Published var completedQuestions = 0
    @Published var roundTotal = 1
    /// 孩子这一题点的是哪一项。协议里**没有**"正确项下标"这个字段（防抄），
    /// 所以答完之后界面只能标"你点的这项是对/错"，标不出"正确答案是哪项"——
    /// 这一格存在的意义就是让那一项能被点亮，别把它当成答案提示。
    @Published var pickedIndex: Int?
    private var localAnswer: Int?
    private var quizTrace = ""
    private var loadingQuestion = false

    // 答题养成：答对回包带回的积分/连对/等级/徽章，成功层显示。离线本地判分没有这一份（achievement=nil）。
    @Published var pointsEarned: Int32 = 0
    @Published var achievement: Quizgate_AchievementState?
    @Published var newBadges: [String] = []
    // includeEntireCategory=true：iOS 选择器会把单选 App 悄悄合并成分类令牌（kingstinct #95）。
    // 开了它，选择器即使合并成分类也会把分类里的 App 令牌一并吐出来，
    // 而落盾只写 App 令牌那一格（分类令牌实测被系统拒收，回读 nil）。
    @Published var selection = FamilyActivitySelection(includeEntireCategory: true)
    @Published var showSelectionPicker = false
    @Published var monitoringNote: String?
    /// 通知权限的原始状态，不是 Bool：「还没问过」还能自己弹一次窗，
    /// 「被拒过」在 App 里永远点不出来，两格要走的两颗按钮完全不同。
    @Published var promptStatus: UNAuthorizationStatus?
    /// 到点提示排没排进系统、排在几分钟后。首页那一行用它。
    ///
    /// 这一格必须有：「提示不准时」和「压根没排上」在家长后台长得一模一样，
    /// 而这两件事的修法完全不同（前者是通道天花板，后者是权限没给）。
    @Published var promptNote = "到点提示还没排"
    /// 主 App 自己向系统核实到的授权读数。账本里那一格 `authorization` 是扩展每轮回调按
    /// 它自己的视角覆写的，所以页面那个勾分不清「家长没签成」还是「签成了但扩展看不到」，
    /// 而这两种的修法相反。这一行只由主 App 写，专门用来把两种情况分开。
    @Published var appAuthorizationNote = "还没向系统核实过授权"

    /// 上报通道的最新一句话，首页页脚那一行。Android 那边是 `ReportState.describe()`，
    /// 两端文案逐字相同（「连接正常，没有待发的事件」/「还没试过上报」）。
    ///
    /// iOS 这一格是从两个已知事实推出来的，不是照抄 Android 的落盘记号：
    /// 队列里还压着几条 + 心跳成功过没有。**推不出「上次尝试失败了」**——
    /// 那种情况 iOS 没有落盘的记号，所以宁可不说，也不编一个"没发出去"的理由。
    @Published var channelNote = "还没试过上报"
    /// 严格模式那一屏要显示的读数。写的是**系统回读**而不是家长拨了什么——
    /// 这四格最怕的就是界面显示"已开启"而 daemon 侧根本没收（盾牌已经栽过一次）。
    @Published var hardeningNote = "还没向系统写过严格模式"
    /// 向系统写过严格模式的次数。界面要显示它：没有这格，"写了没生效"和"根本没写"
    /// 在屏幕上长得一模一样。
    @Published var hardeningTicks = 0
    /// 页脚那一行该不该换成注意色。判据是"队列里还压着东西"，不是去读那句人话的开头。
    @Published var channelBacklogged = false

    /// 授权口径固定 `.individual`，界面上那枚「这是孩子的设备（需要家庭共享）」开关已删。
    ///
    /// 理由：`.child` 要求这台机器已经在一个家庭组里、并且家长得在同一家庭组里点确认——
    /// 那是把"装好能用"的前提从"你手上有这台手机"抬到"你先去搭一套家庭共享"。
    /// 我们的场景是家长拿着孩子这台机器做一次设置，`.individual` 管的就是**这台设备自己**的
    /// 屏幕使用时间，语义正好，不需要家庭组。
    ///
    /// 顺带一条要重测的账：此前每一次"侧载拿不到单颗 App 代号"的读数都是在 `.child` 下量的，
    /// 换了 member 就等于换了一个变量，那条结论要在新口径下重跑一次才算数。

    /// 点一下「验系统收不收」：跑一次 `.all(except:)` 探针并把结论上报。
    ///
    /// 为什么留这颗按钮：这是唯一能把"侧载签名"和"落盾形状"分开的读数，
    /// 而这两个结论对应完全不同的下一步（改代码 vs 买开发者账号）。3 秒自动解除。
    func probeShieldSystemAcceptance() {
        let accepted = ShieldWriter.probeShieldAll()
        let text = accepted
            ? "系统收下了「全部App上盾」这次写 ⇒ 卡的是落盾形状，不是签名"
            : "系统没收：写了之后回读仍是 nil ⇒ 无描述文件这一层就没让动 store"
        DiagLog.record("shield", "探针结论 " + text, level: .warn)
        reportGateEvent(kind: .gateInterrupted, detail: "盾牌探针（3秒自动解除）：" + text)
        banner = text
    }

    private let monitoring = MonitoringController()
    private var heartbeatTask: Task<Void, Never>?
    private var signal: DarwinSignal?
    private var activeToken: NSObjectProtocol?
    /// 常驻一枚，不是每次用完就扔：`NWPathMonitor` 的初值要等第一次回调才有，
    /// 建了就读会把"还没测到"当成"不通"。
    private var pathMonitor: NWPathMonitor?
    private var pathSatisfied = false

    /// 上一次已经写进诊断日志的那个决策形态。
    /// 只用来把「30 秒一次的心跳」压成「状态变了才记一行」，所以刻意不落盘。
    private var lastLoggedDecision: String?

    /// 上一次因为盾牌状态而给孩子发过提示没有。同上，只在翻转的那一次动手，
    /// 否则每 30 秒一次心跳就往通知中心塞一条。
    private var lastPromptedShield: Bool?

    /// 一轮监控区间的寿命上界：本轮 schedule 最长寿到当天 23:59，所以超过 20 小时
    /// 就一定已经过去了，该重配。ensureMonitoringArmed 用它判旧。
    private static let monitoringCycleHorizonMs: Int64 = 20 * 3_600_000

    private let suppliedAPI: QuizGateAPI?
    init(api: QuizGateAPI? = nil) { suppliedAPI = api }

    var api: QuizGateAPI? {
        if let suppliedAPI { return suppliedAPI }
        guard let base = AppGroup.apiBase else { return nil }
        return QuizGateAPI(base: base)
    }

    var dailyStatus: DailyQuota.Status { DailyQuota.status(state, nowMs: state.nowMs()) }

    var decision: GateDecision {
        GatePolicy.decide(state, nowMs: state.nowMs())
    }

    // MARK: - 启动

    func onAppear() {
        reload()
        promptForShield()
        startObserving()
        ensureMonitoringArmed()
        Task { await enrollIfNeeded() }
        startHeartbeat()
        startRemoteStream()
        ShieldPrompt.onOpenQuiz = { [weak self] in
            // 通知被点开 = 孩子终于走到了答题入口。这里只取题，不解盾：
            // 解盾必须答对，答对了才有那一份证据。
            Task { @MainActor in await self?.loadQuestion() }
        }
        Task { await refreshPromptStatus() }
    }

    /// 前台补一次体检：本轮大概还活着就不动，只有确认过期/没记录才重配。
    ///
    /// 为什么不能无条件重配：每轮一个新活动名 = 系统计数器从头开始，
    /// 「打开 App 就重新计时」如果成立，孩子反复点开我们的 App 就能让阈值永远攒不满。
    /// 重配只该由三件事触发：家长改了规则、选完要管的 App、答对开新一轮。
    ///
    /// 判据用**轮次年龄**而不是系统的活动列表（center.activities）：它在侧载环境
    /// 读得准不准我们没证过，一旦它误报「没挂上」而重配又照它走，误报就成了绕过口子。
    /// 本轮区间最长寿到当天 23:59，所以 20 小时是「它必然已经过去了」的上界。
    ///
    /// 不是 private：后台重挂那条通道（`BackgroundRefresh`）跑的是同一套判据。
    /// 两处各写一套「什么叫过期」，后台就会在前台明明正确的情况下把还活着的区间重配掉，
    /// 而「重新计时」恰恰是孩子最想要的那件事。
    func ensureMonitoringArmed() {
        // 还没拿到规则就先什么都不做：enroll/心跳拿到规则之后自己会重配。
        // 这里不重配是为了别在首次安装就把首页写成「家长关掉了闸门」那种误导话。
        guard state.rule != nil else { return }
        if let started = state.monitoringStartedAtMs, state.monitoringActivity != nil {
            let ageMs = state.nowMs() - started
            if ageMs >= 0 && ageMs < Self.monitoringCycleHorizonMs { return }
        }
        reconfigureMonitoring()
    }

    func onDisappear() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        signal?.stop()
        signal = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        if let activeToken { NotificationCenter.default.removeObserver(activeToken) }
        activeToken = nil
    }

    /// 从 App Group 重新读一份现场。不是 private：后台重挂那条通道也要走同一份读法。
    func reload() {
        switch StateStore.load() {
        case .ok(let loaded):
            state = loaded
        case .absent:
            state = SharedState()
            // 同一格里还躺着没发出去的上报 = 这台机以前跑过，那"读不到状态"就不是首次安装，
            // 是被写丢了。这一格区别是「闸门为什么不上锁」能不能被远程看见的唯一分界，别省。
            if !OutboxStore.load().isEmpty {
                let text = "App Group 里的状态读不出来（同格还有上报队列）：规则和要管的 App 需要重配一次"
                state.recordFault(text)
                DiagLog.record("state", text, level: .error)
                reportGateEvent(kind: .gateInterrupted, detail: text)
            }
            StateStore.save(state)
        case .corrupt(let reason):
            // 存坏了不重置：重置会抹掉 shieldApplied，等于替孩子开门。
            banner = "本地状态读不出来（\(reason)），盾牌保持原样，请连一次服务器修复"
            DiagLog.record("state", "本地状态读不出来：" + reason + "，盾牌保持原样", level: .error)
        }
        if let restored = SelectionArchive.decode(state.selectionData) {
            // includeEntireCategory 是 let，只能在 init 时定；旧存档是 false（红果被合并成
            // 了分类令牌）。重建一份 true 的并搬回令牌，下次「重新选择」时选择器才会把
            // 分类里的 App 令牌吐出来。令牌本身不会被这一步展开，必须家长再选一次。
            var expanded = FamilyActivitySelection(includeEntireCategory: true)
            expanded.applicationTokens = restored.applicationTokens
            expanded.categoryTokens = restored.categoryTokens
            expanded.webDomainTokens = restored.webDomainTokens
            selection = expanded
        }
        completedQuestions = state.quizCompletedCount ?? 0
        roundTotal = state.quizRoundTotal ?? min(3, max(1, state.rule?.quizQuestionCount ?? 1))
        refreshChannelNote()
    }

    /// 重算页脚那一行。三处调用：读盘之后、往队列里塞一条之后、心跳补发之后。
    /// 读的是 Outbox 那份 plist，所以刻意只在"队列可能变了"的时候读，不放进 body 里逐帧算。
    private func refreshChannelNote() {
        let pending = OutboxStore.load().count
        channelBacklogged = pending > 0
        if pending > 0 {
            channelNote = "还有 \(pending) 条记录没发出去，联网后自动补"
        } else if state.lastSyncAtMs != nil {
            channelNote = "连接正常，没有待发的事件"
        } else {
            channelNote = "还没试过上报"
        }
    }

    private func startObserving() {
        let s = DarwinSignal()
        s.onSignal = { [weak self] in
            Task { @MainActor in
                self?.reload()
                self?.promptForShield()
            }
        }
        s.start()
        signal = s
        // 回到前台就重连 + 补一发心跳。这一条治的是"刚在设置里点了允许"那一刻：
        // 不杀进程的话，只有重新发起请求才拿得到新策略，而前台回归正是唯一的现成时机。
        activeToken = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.resumeFromForeground() }
        }
        // 第二枚闸：弹窗点"允许"的那一瞬间**不会有任何通知发给本进程**。
        // 同类项目真机解法（yamibo-app #87→PR #90、SipSdk #8）都是监听路径翻转，
        // 在"从不通变成通"那一跳补发一次——只靠固定间隔重试会全部落在弹窗还挂着的窗口里，
        // 那正是我们上一版"改了还是没网"的原因。
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in self?.networkPathChanged(path) }
        }
        monitor.start(queue: DispatchQueue(label: "com.qiyuan.quizstar.path"))
        pathMonitor = monitor
    }

    /// 只在**翻转**那一跳补发。`NWPathMonitor` 在任何属性变化时都会回调，
    /// 无条件补发等于把 30 秒心跳变成风暴。
    private func networkPathChanged(_ path: NWPath) {
        let satisfied = path.status == .satisfied
        let flipped = satisfied && !pathSatisfied
        pathSatisfied = satisfied
        if !satisfied {
            // 系统把这条路径挡住的原因里，denied 三枚正是"网络权限还没给/只给了 WLAN"。
            // 不说清这一句，家长看到的就只是"网络失败"，而那是我们界面上最没用的一句话。
            switch path.unsatisfiedReason {
            case .cellularDenied, .wifiDenied:
                banner = "系统在等「允许使用无线数据」，请在弹窗里选 WLAN 与蜂窝网络"
            default: break
            }
            return
        }
        guard flipped else { return }
        Task {
            if state.deviceToken == nil { await enrollIfNeeded() }
            await heartbeat()
        }
    }

    /// 前台回归：长连接立刻重连（不等那 30 秒退避），登记没成过就立刻补一次，心跳也补一发。
    /// 这一条治的就是「家长刚在设置里点了允许，切回来该自己通」——不该要他划掉重开。
    func resumeFromForeground() {
        remoteStream?.restart()
        Task {
            if state.deviceToken == nil { await enrollIfNeeded() }
            await heartbeat()
        }
    }

    // MARK: - 答题提醒

    /// 盾牌一落就给孩子发一声，一解就把还没点的那条撤掉。
    ///
    /// 三个调用点（前台首屏、Monitor 扩展吼回来的信号、心跳）看着重复，各自都少不了：
    /// 落盾多数由扩展写盘，主 App 只被 Darwin 信号叫醒；信号在 App 被划掉时收不到，
    /// 就只剩心跳那一次；而首屏这次管的是「孩子自己打开 App，盾早就落着了」。
    /// 真正的去重靠 `lastPromptedShield`，所以多调几次只会少走一步，不会多发一条。
    func promptForShield() {
        let now = state.shieldApplied && dailyStatus != .stopped
        if dailyStatus == .stopped { ShieldPrompt.cancelDue() }
        guard now != lastPromptedShield else { return }
        lastPromptedShield = now
        if now {
            ShieldPrompt.fire(nowMs: state.nowMs())
        } else {
            ShieldPrompt.cancel()
        }
    }

    func refreshPromptStatus() async {
        promptStatus = await ShieldPrompt.status()
        if promptStatus?.promptGranted == true {
            scheduleCurrentCyclePrompt()
        }
    }

    private func scheduleCurrentCyclePrompt() {
        guard dailyStatus != .stopped, let started = state.monitoringStartedAtMs,
              let rule = state.rule,
              rule.enabled,
              rule.thresholdMinutes > 0 else {
            ShieldPrompt.cancelDue()
            promptNote = "到点提示没排：本轮监控还没配好"
            return
        }
        let dueMs = started + Int64(rule.thresholdMinutes) * 60_000
        let total = state.quizRoundTotal ?? rule.quizQuestionCount ?? 1
        let completed = state.quizCompletedCount ?? 0
        let remaining = max(1, total - completed)
        ShieldPrompt.scheduleDue(dueMs: dueMs, nowMs: state.nowMs(), remaining: remaining) { [weak self] _, text in
            self?.promptNote = text
        }
    }

    /// setup 那一屏的按钮。权限只在「从没问过」时弹一次窗，之后要么去系统设置，要么已经是开的。
    func enablePrompt() async {
        await ShieldPrompt.requestPermission()
        await refreshPromptStatus()
    }

    /// 权限被拒过一次之后，App 里没有任何办法再把它要回来，只有系统设置能改。
    /// 这一颗按钮就是那条唯一的出口。
    func openPromptSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - 登记与绑定

    func enrollIfNeeded() async {
        guard state.deviceToken == nil else { return }
        guard let api else {
            // 这是整条上报链最上游的那个 nil：build setting 没灌进 Info.plist 时，
            // 设备会一声不响地停在「没登记」这一步，后台里连一台设备都不会出现。
            DiagLog.record("api", "登记跳过：读不到后端地址，检查 QUIZGATE_API_BASE", level: .error)
            return
        }
        busy = true
        defer { busy = false }
        var request = Quizgate_EnrollRequest()
        request.installID = state.installId
        request.deviceModel = "\(UIDevice.current.model) / iOS \(UIDevice.current.systemVersion)"
        // 服务端只在 enroll 写设备画像，心跳不补——少报这一格，这台 iPhone 就永久落在
        // platform 空值里，跟"没升级的老安卓"混在同一组，家长后台按平台筛不出 iOS。
        request.platform = "ios"
        // androidApiLevel 刻意留 0：往这个字段里塞 iOS 版本号是在协议里撒谎。
        do {
            let reply: Quizgate_EnrollReply = try await api.post(
                "enroll", token: nil, request: request, reply: Quizgate_EnrollReply.self
            )
            if state.deviceToken != reply.deviceToken {
                state.rule = nil
                state.monitoringRuleVersion = nil
                state.dailyLimitReachedOnDay = nil
                state.dailyReachedLevel = nil
                state.dailyExchangesUsed = nil
                state.dailyExchangeDay = nil
            }
            state.deviceToken = reply.deviceToken
            state.bindCode = reply.bindCode
            applyServerTime(reply.serverTimeMs)
            persist()
            // 登记通了就把那句"连不上"擦掉。少了这一行，重试成功后横幅还挂在那儿，
            // 家长看到的仍是"没网络"，而绑定码其实已经出来了。
            banner = nil
            // 令牌和绑定码的值一律不落进日志：这一本是要出门的，
            // 而绑定码在家长认领完成之前就是这台机器的凭据。
            DiagLog.record("api", "登记成功，已拿到设备令牌", nowMs: state.nowMs())
        } catch let error as ReportUnavailable {
            banner = error.message
            DiagLog.record("api", "登记没送到：" + error.message, level: .error)
        } catch {
            banner = "登记失败：\(error.localizedDescription)"
            DiagLog.record("api", "登记异常：" + error.localizedDescription, level: .error)
        }
    }

    // MARK: - 授权与选 App（一次性本机 setup）

    func requestAuthorization() async {
        busy = true
        defer { busy = false }
        do {
            try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
            // 不在这里先写一格 "approved"：函数末尾那次 probeAuthorization 才是唯一的写入者。
            // 先写会让紧跟着的核实看到"值没变"直接返回，把"主 App 批了 / 扩展侧没问过"那格分歧吞掉。
            banner = nil
            DiagLog.record("auth", "授权通过 member=individual", nowMs: state.nowMs())
            // 顺带把答题提醒要了：这一刻家长正拿着孩子手机、正等着系统弹窗，
            // 是全程唯一一处不用额外解释「为什么还要再点一下」的时机。
            await enablePrompt()
        } catch {
            state.authorization = AuthorizationState(raw: "denied", checkedAtMs: state.nowMs())
            state.recordFault("授权被拒：\(error.localizedDescription)")
            persist()
            // 这一行是「FamilyControlsError error 2」这类问题唯一的远程读数：
            // domain + code + localizedDescription 三段分开写，才能在后端按 code 归类，
            // 也才分得开「家长点了不同意」和「侧载包的 entitlement 系统根本没认」。
            let asNSError = error as NSError
            DiagLog.record("auth",
                           "授权失败 member=individual"
                               + " domain=" + asNSError.domain
                               + " code=" + String(asNSError.code)
                               + " desc=" + error.localizedDescription,
                           level: .error, nowMs: state.nowMs())
            // 系统那句原因必须上屏，不能只活在故障历史里：侧载（巨魔）装的包如果
            // entitlement 没被系统认下来，唯一能区分「用户拒了」和「压根没这个权限」的
            // 就是这句话，看不到就得重来一轮。
            banner = "没有拿到屏幕使用时间授权，闸门现在拦不住任何 App（\(error.localizedDescription)）"
        }
        // 两条分支都要再核实一次：requestAuthorization 没抛错不等于系统真把授权记在了
        // 这个包名下——侧载那格观测到的形状正是「调用全绿、状态查不到」。
        probeAuthorization()
    }

    /// 主 App 侧的授权核实。这一格（`authorization`）从此只有主 App 写，
    /// 扩展写它自己的 `extensionAuthorizationRaw`，两边各记各的才看得出分歧。
    func probeAuthorization() {
        let status = AuthorizationCenter.shared.authorizationStatus
        let raw: String
        switch status {
        case .approved: raw = "approved"
        case .denied: raw = "denied"
        case .notDetermined: raw = "notDetermined"
        @unknown default: raw = "unknown"
        }
        // 同一个值也要拦：`@Published` 的 setter 不看新旧是否相等，一律发 objectWillChange，
        // 于是每一轮核实都重排一次这一屏——而那正是把系统授权弹窗顶掉的动作。
        let note = "主 App 侧核实：" + raw
        if note != appAuthorizationNote { appAuthorizationNote = note }
        // 这一格是**自喂环**的源头，必须先掐掉：probeAuthorization 会写 state 再 persist，
        // 状态一变这一屏就重建，挂在卡片上的 `.task` 又跑一次 probe……
        // 12-18 量到的形状是每 1.3 秒一轮（任务 #120），每轮一次 daemon 往返 + 一次落盘。
        // 主 App 是 @MainActor，这些往返压在主线程上就是"启动很卡"；
        // 而系统那张授权弹窗还挂在屏幕上时反复重建这一屏，正好把弹窗顶掉 ⇒ "点了没反应、授不上"。
        // 判定和读数都不变 ⇒ 什么都没发生，不该动状态、不该落盘、也不该再记一行日志。
        guard raw != state.authorization?.raw else { return }
        state.authorization = AuthorizationState(raw: raw, checkedAtMs: state.nowMs())
        persist()
        let extensionSays = state.extensionAuthorizationRaw ?? "没问过"
        let extApproved = extensionSays.lowercased() == "approved"
        DiagLog.record("auth", "主App侧核实 status=" + raw + " 扩展侧=" + extensionSays,
                       level: raw == "approved" && !extApproved ? .error : .info)
        guard raw == "approved", !extApproved else { return }
        // 只有分歧才上报：这条本身就是"闸门拦不住"的一个真原因，进告警不算噪音。
        reportGateEvent(kind: .gateInterrupted,
                        detail: "主App侧已批准，扩展侧记的是「\(extensionSays)」——落盾改用两侧并集，不再被这一格单独否决")
    }

    /// 家长在「严格模式」面板上拨完就调这里。**先记账再动手**：意图落盘了才写 store，
    /// 万一这一跳没写进去，下次冷启/心跳看到"意图串 ≠ 已确认串"还会补上。
    func applyHardening(_ options: HardeningWriter.Options) {
        state.hardening = options
        guard options.signature != state.hardeningAppliedSignature || options.isOff else {
            hardeningNote = "四格没变，这一跳不动 store"
            return
        }
        if options.isOff {
            HardeningWriter.release()
            state.hardeningAppliedSignature = options.signature
            persist()
            hardeningNote = "已放开：四格全部写 nil，卸载与时间设置恢复可改"
            return
        }
        let confirmed = HardeningWriter.apply(options)
        hardeningTicks += 1
        if confirmed {
            state.hardeningAppliedSignature = options.signature
        } else {
            state.recordFault("严格模式未被系统确认：" + options.signature)
        }
        persist()
        hardeningNote = confirmed
            ? "系统已收下这四格（" + options.signature + "）"
            : "写了但系统没回读回来（" + options.signature + "）——侧载通道那一格，见盾牌同款症状"
    }

    /// 心跳/冷启重挂：只在"意图 ≠ 已确认"时动手，绝不每跳撞 daemon。
    func reapplyHardeningIfNeeded() {
        guard let options = state.hardening, !options.isOff,
              options.signature != state.hardeningAppliedSignature else { return }
        let confirmed = HardeningWriter.apply(options)
        hardeningTicks += 1
        if confirmed {
            state.hardeningAppliedSignature = options.signature
            persist()
        }
    }

    /// 家长在孩子这台机器上选完 App 之后调。
    /// 选完必须立刻重配监控，否则系统不知道要盯哪些 App。
    func saveSelection() {
        state.selectionData = SelectionArchive.encode(selection)
        DiagLog.record("selection",
                       "选择落盘令牌 apps=" + String(selection.applicationTokens.count)
                           + " cats=" + String(selection.categoryTokens.count)
                           + " web=" + String(selection.webDomainTokens.count)
                           + " iec=" + String(selection.includeEntireCategory),
                       level: .warn)
        persist()
        reconfigureMonitoring()
    }

    func reconfigureMonitoring(preserveDay: Bool = false) {
        state.monitoringRuleVersion = nil
        // 先记下这一轮的起始时刻：活动名是拿它生成的，两者必须成对落盘，
        // 否则重配失败时状态里会留下一条再也 stop 不掉的孤儿活动名。
        let startedAtMs = state.nowMs()
        do {
            let result = try monitoring.reconfigure(
                rule: state.rule, selectionData: state.selectionData,
                previousActivity: state.monitoringActivity, nowMs: startedAtMs, preserveDay: preserveDay)
            switch result {
            case .started(let step, let count, let activity, let armed):
                if armed { state.monitoringRuleVersion = state.rule?.version }
                state.monitoringActivity = activity
                state.monitoringStartedAtMs = startedAtMs
                monitoringNote = "已按 \(step) 分钟阶梯监控（\(count) 档，本轮 \(activity)）"
                if !armed {
                    // 调用没报错、系统没登记 —— 这一句是本环境最难查的那类故障唯一的读数点。
                    monitoringNote = "本轮或每日监控未成功登记，闸门可能不会触发"
                    state.recordFault(monitoringNote ?? "系统没登记这轮监控")
                    reportGateEvent(kind: .gateInterrupted, detail: monitoringNote ?? "")
                }
                // armed=false 在本地已经能看到，但家长不在孩子身边；这一行让它变成远程可读。
                DiagLog.record("monitor",
                               "重配完成 step=" + String(step) + " events=" + String(count)
                                   + " activity=" + activity + " armed=" + String(armed),
                               level: armed ? .info : .error, nowMs: startedAtMs)
                persist()
                // 到点那一声明白地排给系统，不等时刻到了再发：那一刻孩子正玩在别家 App 里，
                // 我们的进程多半已经被划掉，`promptForShield()` 那条根本跑不到。
                // 第 1 档阈值就是盾牌该落的那一刻，所以排期和落盾用的是同一个数。
                scheduleCurrentCyclePrompt()
            case .noSelection:
                state.monitoringActivity = nil
                state.monitoringStartedAtMs = nil
                persist()
                monitoringNote = "还没选要管的 App"
                ShieldPrompt.cancelDue()
                promptNote = "到点提示没排：还没选要管的 App"
                DiagLog.record("monitor", "重配跳过：还没有可管的 App 选择", level: .warn, nowMs: startedAtMs)
            case .ruleDisabled:
                state.monitoringRuleVersion = state.rule?.version
                state.monitoringActivity = nil
                state.monitoringStartedAtMs = nil
                persist()
                monitoringNote = "家长关掉了闸门，或阈值是 0"
                // 闸门一关就必须把排好的那一条撤掉：留着就是「明明不拦了，孩子还被催着答题」。
                ShieldPrompt.cancelDue()
                promptNote = "到点提示没排：闸门是关的"
                DiagLog.record("monitor", "重配跳过：规则关闭或阈值为 0", nowMs: startedAtMs)
            }
        } catch {
            monitoringNote = "监控配置失败：\(error.localizedDescription)"
            state.recordFault(monitoringNote ?? "监控配置失败")
            persist()
            reportGateEvent(kind: .gateInterrupted, detail: monitoringNote ?? "监控配置失败")
            ShieldPrompt.cancelDue()
            promptNote = "到点提示没排：系统监控没配上"
            DiagLog.record("monitor",
                           "重配抛错 desc=" + error.localizedDescription
                               + " activity=" + (state.monitoringActivity ?? "nil"),
                           level: .error, nowMs: startedAtMs)
        }
    }

    /// 往 Outbox 存一条 gate-event，由心跳里的 flushOutbox 补发。
    /// 走 Outbox 而不是 fire-and-forget：这条是给家长看的证据，丢一条就少一次机会。
    private func reportGateEvent(kind: Quizgate_GateEventKind, detail: String) {
        guard let defaults = AppGroup.defaults else { return }
        var event = Quizgate_GateEvent()
        event.eventID = UUID().uuidString
        event.kind = kind
        event.occurredAtMs = state.nowMs()
        event.detail = detail
        var request = Quizgate_GateEventReportRequest()
        request.events = [event]
        guard let payload = try? request.serializedData() else { return }
        OutboxStore.enqueue(
            PendingReport(path: "gate-event", payload: payload, createdAtMs: state.nowMs()),
            to: defaults
        )
        refreshChannelNote()
    }

    // MARK: - 心跳（兜底：不赌系统回调）

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                // 没令牌就先补一次登记。这是"给了网络权限还是没绑定码，必须杀掉重开"的真根因：
                // enroll 原来只在 onAppear 试一次，而第一次启动那一下它多半正被网络权限挡掉
                // （-1009），于是 deviceToken 永远是 nil；而 heartbeat() 开头就 guard 掉了
                // deviceToken，所以这条循环每 30 秒醒一次、然后什么都不做。
                let missingToken = self?.state.deviceToken == nil
                if missingToken { await self?.enrollIfNeeded() }
                await self?.heartbeat()
                // 还没登记上就 10 秒后再试，别让家长对着一个空绑定码等半分钟。
                try? await Task.sleep(nanoseconds: missingToken && self?.state.deviceToken == nil
                                            ? 10_000_000_000 : 30_000_000_000)
            }
        }
    }

    /// 远程即时控制：共享 SSE 通道收到 quiz-now 就取题弹答题页。主 App 活着时即时收（iOS 后台天花板见 RemoteCommandStream）。
    private var remoteStream: RemoteCommandStream?
    private func startRemoteStream() {
        remoteStream?.stop()
        remoteStream = RemoteCommandStream(onQuizNow: { [weak self] trace in
            guard let self else { return }
            while self.busy && !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard !Task.isCancelled, self.state.deviceBound else { return }
            await self.loadQuestion(commandTrace: trace)
        }, onRuleChange: { [weak self] in await self?.heartbeat() })
        remoteStream?.start()
    }

    func heartbeat() async {
        guard let token = state.deviceToken, let api else { return }
        var request = Quizgate_HeartbeatRequest()
        // 这个字段在 Android 上叫「无障碍是否连着」。iOS 没有无障碍，
        // 这里映射成「闸门有没有能力执行」——语义等价（闸门在不在岗），
        // 但服务端告警文案对 iOS 设备需要另写，不能照搬「无障碍已关闭」。
        request.accessibilityConnected = decision.wantsShield || decision == .allow(.underThreshold) || decision == .allow(.quizPassed)
        request.accumulatedMs = state.ledger.playedMs
        // 升级时老快照还没有策略字段，即使服务端版本未变也要补拉一次。
        request.knownRuleVersion = state.rule?.dailyPolicy == nil ? 0 : (state.rule?.version ?? 0)
        request.platform = "ios"
        request.dailyPolicyMask = DailyQuota.capabilityMask
        request.appliedRuleVersion = DailyQuota.appliedVersion(state, nowMs: state.nowMs())
        // 家长后台那只狐狸认的是编号，不是中文文案：不报 play_state 的设备在后台永远静止。
        // 文案照旧一起报，为的是后台那张表的老列不至于因为 iOS 上线而空掉。
        let playState = currentPlayState()
        request.playState = playState.proto
        request.gameState = playState.gameStateText
        do {
            let reply: Quizgate_HeartbeatReply = try await api.post(
                "heartbeat", token: token, request: request, reply: Quizgate_HeartbeatReply.self
            )
            guard state.deviceToken == token else { return }
            applyServerTime(reply.serverTimeMs)
            state.deviceBound = reply.deviceBound
            // 萌宠与装扮槽位 12-17 起 iOS 不再消费（`activePet` / `wornOutfit` 随形象一起删）。
            // 服务端回包里还带着它们，是给 Android 用的，这里不接就是零成本。
            AppGroup.defaults?.set(reply.logUploadMode.rawValue, forKey: "quizgate.logUploadMode")
            applyAvatar(reply.avatarID.rawValue)
            // 成就快照随心跳缓存：形象持久佩戴皇冠勋章，不必等答对那一跳（与安卓一致）。
            if reply.hasAchievement { achievement = reply.achievement }
            if reply.ruleChanged { installRule(reply.rule) }
            state.lastSyncAtMs = state.nowMs()
            reconcileShield()
            // 严格模式跟着心跳补挂，但只在"意图 ≠ 已确认"时才真动 store：
            // 苹果没承诺这四格活得过重启，而每跳都撞一次 daemon 就是我们刚修掉的那个病。
            reapplyHardeningIfNeeded()
            persist()
            promptForShield()
            logHeartbeat(reply.ruleChanged)
            await flushOutbox()
            await flushLogs()
            // 放在两次 flush 之后、而不是 flushOutbox 里面：那条函数有四个提前 return
            // （没令牌 / 没 api / 没绑定 / 队列空），把刷新写在里面就等于"只有真发过才更新页脚"，
            // 而未绑定那一段时间恰好是家长最盯着页脚看的时候。
            refreshChannelNote()
        } catch let error as ReportUnavailable {
            if error.needsReenroll {
                guard state.deviceToken == token else { return }
                state.deviceToken = nil
                state.deviceBound = false
                state.monitoringRuleVersion = nil
                achievement = nil
                state.bindCode = nil
                persist()
                await enrollIfNeeded()
            }
            // 连不上不改盾牌：保持现状比瞎猜安全。
            DiagLog.record("api", "心跳没送到：" + error.message, level: .warn)
        } catch {
            state.recordFault("心跳失败：\(error.localizedDescription)")
            DiagLog.record("api", "心跳异常：" + error.localizedDescription, level: .error)
        }
    }

    // MARK: - 后台唤醒

    /// 后台被系统叫醒时跑的那一次体检：读盘 → 心跳 → 本轮过期就重配。
    ///
    /// 三步全是前台已经在用的那几个方法，刻意不写「后台版」。心跳本身就把
    /// 拉规则、重配、重算盾牌、补 Outbox、搬日志这五件事全做完了，
    /// 后台需要多的只有最后那一道判据：孩子一整天没打开 App 时，区间已经跨过 23:59 了。
    func backgroundCheck() async {
        reload()
        await heartbeat()
        ensureMonitoringArmed()
    }

    // MARK: - 答题闭环

    private func makeLocalQuestion() {
        let a = Int.random(in: 3...24), b = Int.random(in: 2...18)
        let values = [a+b, a+b+1, a+b-1, a+b+2].shuffled()
        var practice = Quizgate_Question()
        practice.questionID = "local-" + UUID().uuidString
        practice.knowledgePoint = "本机加法练习"
        practice.stem = "\(a) + \(b) = ?"
        practice.options = values.map { String($0) }
        localAnswer = values.firstIndex(of: a+b)
        question = practice
        explanation = nil
        answeredCorrect = false
        banner = "当前使用本机练习，联网后补报记录。"
    }

    func loadQuestion(commandTrace: String? = nil) async {
        guard !loadingQuestion else { return }
        guard dailyStatus != .stopped else {
            banner = "今天的娱乐时间已用完，明天再来吧。"
            return
        }
        loadingQuestion = true
        defer { loadingQuestion = false }
        if let commandTrace { quizTrace = commandTrace }
        else if question == nil || answeredCorrect { quizTrace = UUID().uuidString.lowercased() }
        let hasPartialRound = (state.quizCompletedCount ?? 0) > 0
            && (state.quizCompletedCount ?? 0) < (state.quizRoundTotal ?? 1)
        if (question == nil || answeredCorrect) && !hasPartialRound {
            completedQuestions = 0
            roundTotal = min(3, max(1, state.rule?.quizQuestionCount ?? 1))
            state.quizRoundTotal = roundTotal
            state.quizCompletedCount = 0
            persist()
        }
        guard let token = state.deviceToken, let api else {
            banner = "还没登记到服务器，先连一次网络"
            return
        }
        DiagLog.record("gate", "开始取题", trace: quizTrace)
        busy = true
        defer { busy = false }
        let exclude = state.ledger.lastQuestionId ?? ""
        var knowledgePoint = state.ledger.lastKnowledgePoint ?? ""
        var reply: Quizgate_NextQuestionReply?
        var failure = ""
        // 最多两轮：第一轮照旧要「同知识点变式题」，撞车就清空知识点再要一次。
        // 撞车 = 服务端把刚答错那道又发了一遍。这枚包要装的旧服务端确实有那条回退分支
        // （同知识点只剩一道题时宁可原题重发），孩子看到的就还是这道题，第二次靠记选项就能过。
        // 客户端先把它抹平，服务端那一版改了之后这一轮自然走不到。
        for attempt in 0..<2 {
            do {
                let got = try await fetchQuestion(api: api, token: token,
                                                  knowledgePoint: knowledgePoint, exclude: exclude)
                let sameAsMissed = got.hasQuestion && !exclude.isEmpty && got.question.questionID == exclude
                if sameAsMissed && attempt == 0 {
                    DiagLog.record("quiz", "服务端重发了刚答错那道 id=" + exclude
                                       + "，改成不限知识点再要一次", level: .warn, nowMs: state.nowMs())
                    knowledgePoint = ""
                    continue
                }
                reply = got
                break
            } catch let error as ReportUnavailable {
                if error.needsReenroll { banner = "设备凭据失效，请重新绑定"; return }
                failure = error.message
                break
            } catch {
                failure = "取题失败：" + error.localizedDescription
                break
            }
        }
        guard let reply else {
            // 两轮都没走到「拿到回包」这一步，说明网络那一跳就断了，banner 里已经是原因。
            if state.deviceBound { makeLocalQuestion() }
            else if !failure.isEmpty { banner = failure }
            return
        }
        guard state.deviceToken == token else { return }
        applyServerTime(reply.serverTimeMs)
        if reply.hasRule {
            installRule(reply.rule)
            if completedQuestions == 0 {
                roundTotal = min(3, max(1, state.rule?.quizQuestionCount ?? 1))
                state.quizRoundTotal = roundTotal
            }
        }
        persist()
        // 「服务端没题可给」和「给了一道题」是两个世界：没有这道判断时，空应答会被当成
        // 一道题渲染——空白题干、四个空选项，孩子点哪都算错。
        guard reply.hasQuestion else {
            if state.deviceBound { makeLocalQuestion(); return }
            banner = "这孩子的题库里没有核对过的题，请家长先录题"
            DiagLog.record("quiz", "取题空手而回：服务端没给题（请求 kp=" + knowledgePoint + "）",
                           level: .warn, nowMs: state.nowMs())
            return
        }
        DiagLog.record("quiz", "取到题 id=" + reply.question.questionID
                           + " kp=" + reply.question.knowledgePoint,
                       nowMs: state.nowMs())
        localAnswer = nil
        pickedIndex = nil
        banner = nil
        question = reply.question
        explanation = nil
        answeredCorrect = false
    }

    /// 取题这一跳单独抽出来：换知识点重试和首发的唯一区别就是那两个入参。
    ///
    /// 年级一律留 0，让服务端按 child_profile 决定（它那边 grade<=0 就回退到孩子真实年级）。
    /// 设备里那个 childGrade 从来没有任何地方给它赋过值，永远是默认 3——带着 3 去抽题，
    /// 5 年级的题库一条也命中不了，服务端只会回一个没有题的应答。设备猜不到，就别猜。
    private func fetchQuestion(api: QuizGateAPI, token: String,
                               knowledgePoint: String, exclude: String) async throws -> Quizgate_NextQuestionReply {
        var request = Quizgate_NextQuestionRequest()
        request.knowledgePoint = knowledgePoint
        request.excludeQuestionID = exclude
        return try await api.post("next-question", token: token, request: request,
                                  reply: Quizgate_NextQuestionReply.self)
    }

    func submitAnswer(index: Int) async {
        guard let question, question.type != .subjective, question.options.indices.contains(index) else { return }
        pickedIndex = index
        var request = Quizgate_AnswerRequest()
        request.questionID = question.questionID
        request.askID = question.askID
        request.selectedIndex = Int32(index)
        await submit(request: request, picked: String(index))
    }

    /// 主观题文本作答：服务端 AI 批改，参考答案不下发。判分闭环与客观题共用 submit。
    func submitAnswer(text: String) async {
        guard let question,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var request = Quizgate_AnswerRequest()
        request.questionID = question.questionID
        request.askID = question.askID
        request.answerText = text
        await submit(request: request, picked: "text")
    }

    private func submit(request: Quizgate_AnswerRequest, picked: String) async {
        guard !busy, !answeredCorrect, explanation == nil, let question, let token = state.deviceToken, let api else { return }
        busy = true
        defer { busy = false }
        do {
            var reply = Quizgate_AnswerReply()
            if let localAnswer {
                reply.correct = Int(request.selectedIndex) == localAnswer
                reply.explanation = "请把题目里的两个数相加。"
                var event = Quizgate_UsageEvent()
                event.eventID = UUID().uuidString
                event.occurredAtMs = state.nowMs()
                event.appPackage = "com.qiyuan.quizstar"
                event.correctCount = reply.correct ? 1 : 0
                event.wrongCount = reply.correct ? 0 : 1
                var usage = Quizgate_UsageReportRequest()
                usage.events = [event]
                guard let defaults = AppGroup.defaults,
                      OutboxStore.enqueue(PendingReport(id: event.eventID, path: "usage",
                          payload: try usage.serializedData(), createdAtMs: event.occurredAtMs), to: defaults)
                else { banner = "本机记录保存失败，请重试"; return }
            } else {
                reply = try await api.post("answer", token: token, request: request, reply: Quizgate_AnswerReply.self)
            }
            guard state.deviceToken == token else { return }
            if reply.correct {
                if case .ok(let stored) = StateStore.load() {
                    let now = state.nowMs()
                    DailyQuota.merge(stored, into: &state, nowMs: now)
                }
                state.ledger.correctCount += 1
                if completedQuestions + 1 < roundTotal {
                    completedQuestions += 1
                    state.quizCompletedCount = completedQuestions
                    state.ledger.lastQuestionId = question.questionID
                    state.ledger.lastKnowledgePoint = nil
                    if reply.hasAchievement { achievement = reply.achievement }
                    explanation = "答对了，继续下一题。"
                    persist()
                    scheduleCurrentCyclePrompt()
                    await loadQuestion()
                    return
                }
                // 答对 = 本轮清零开新一轮，和 Android 一致。不是「告诉你答案」。
                if let rule = state.rule {
                    let now = state.nowMs()
                    if DailyQuota.exchange(state: &state, nowMs: now) {
                        reportGateEvent(kind: .dailyQuotaExchanged, detail: "已通过答题兑换 15 分钟娱乐时间")
                    }
                    var fresh = GatePolicy.startNewCycle(afterCorrectAt: now, rule: rule)
                    fresh.correctCount = state.ledger.correctCount
                    state.ledger = fresh
                }
                state.ledger.lastQuestionId = nil
                state.ledger.lastKnowledgePoint = nil
                state.quizRoundTotal = nil
                state.quizCompletedCount = nil
                answeredCorrect = true
                // 今天答对几题要落到共享状态：拦截页是扩展进程画的，它读不到主 App 的
                // @Published，只认 App Group 里这份。
                state.addCorrectToday(nowMs: state.nowMs())
                explanation = nil
                pointsEarned = reply.pointsEarned
                if reply.hasAchievement { achievement = reply.achievement }
                newBadges = reply.newBadges
                reconcileShield()
                reconfigureMonitoring(preserveDay: true)
            } else {
                state.ledger.wrongCount += 1
                state.ledger.lastQuestionId = question.questionID
                state.ledger.lastKnowledgePoint = question.knowledgePoint
                explanation = reply.explanation
            }
            persist()
            // 记「第几个选项/文本、对不对、答完之后盾牌还在不在」：
            // 「答对了但屏幕还是拦着」这类问题只有对上这三段时间线才查得下去。
            DiagLog.record("quiz",
                           "判分 id=" + question.questionID + " picked=" + picked
                               + " correct=" + String(reply.correct)
                               + " shieldApplied=" + String(state.shieldApplied)
                               + " unlockUntil=" + String(state.ledger.unlockUntilMs ?? -1),
                           level: reply.correct ? .info : .warn, nowMs: state.nowMs(), trace: quizTrace)
        } catch let error as ReportUnavailable {
            if !error.needsReenroll && state.deviceBound && localAnswer == nil {
                makeLocalQuestion()
            } else {
                banner = error.message
            }
        } catch {
            banner = "判分失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 上报兜底

    private func flushOutbox() async {
        guard let token = state.deviceToken, let api, let defaults = AppGroup.defaults else { return }
        // 没有归属就先不发。服务端按设备令牌记账，未绑定这台设备时事件会落成
        // 「没有孩子档案」的行，家长认领之后追不回来；留在队列里等绑定完成，
        // 服务端按 event_id 去重，晚发不会重复。
        guard state.deviceBound else { return }
        let items = OutboxStore.load(from: defaults)
        guard !items.isEmpty else { return }
        var sent: Set<String> = []
        for item in items.prefix(20) {
            // 入队时一条请求只装一个事件，所以这里按 1 核对回包计数。
            guard let reply = try? await api.postRaw(item.path, token: token, body: item.payload),
                  OutboxStore.acknowledged(events: 1, replyData: reply)
            else { continue }
            sent.insert(item.id)
        }
        if !sent.isEmpty { OutboxStore.remove(ids: sent, from: defaults) }
    }

    // MARK: - 诊断日志搬运

    /// 把四个进程写的诊断日志搬给服务端。
    ///
    /// 只在心跳里搬，不是偷懒：扩展进程发网络只能 fire-and-forget，而这一条通道
    /// 必须拿到回包里的 `accepted` 才知道从盘上删几行。删多了是丢现场，删少了是重传，
    /// 只有拿到计数才能选前者之外的路 —— 所以它只能活在一个等得到响应的进程里。
    private func flushLogs() async {
        guard state.deviceBound, AppGroup.defaults?.integer(forKey: "quizgate.logUploadMode") != 3 else { return }
        guard let token = state.deviceToken, let api else { return }
        for batch in DiagLog.pendingBatches(totalLimit: DiagLog.batchLines) {
            var request = Quizgate_DeviceLogReportRequest()
            request.platform = "ios"
            request.appVersionCode = Int64(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
            request.romDisplay = "iOS " + UIDevice.current.systemVersion
            request.lines = batch.lines.map { line in
                var out = Quizgate_DeviceLogLine()
                out.occurredAtMs = line.occurredAtMs
                out.level = line.level.proto
                out.tag = line.tag
                out.message = line.message
                out.correlationID = line.trace
                out.crashFingerprint = line.fingerprint
                return out
            }
            guard !request.lines.isEmpty else { continue }
            guard let reply: Quizgate_DeviceLogReportReply = try? await api.post(
                "log", token: token, request: request, reply: Quizgate_DeviceLogReportReply.self
            ) else {
                // 连不上就停手：后面每个文件都会撞同一面墙，白跑一轮。
                return
            }
            DiagLog.acknowledge(batch, count: Int(reply.accepted))
        }
    }

    /// 心跳每 30 秒一次。无条件记一行会把 1200 行的本地上限和上传流量
    /// 全花在「一切正常」上，而真正要留的是「这一刻闸门在拦还是在放、为什么」。
    /// 所以只在决策变了、或家长改了规则时记。
    private func logHeartbeat(_ ruleChanged: Bool) {
        let token = decision.diagToken
        guard ruleChanged || token != lastLoggedDecision else { return }
        lastLoggedDecision = token
        // 字段一段段独立写，而不是一条 `+` 链拼到底：CI 上那条 8 节的链报的是
        // "the compiler is unable to type-check this expression in reasonable time"，
        // 拆开后每一格都是单独一次类型检查。顺序就是原来那条链的顺序。
        let fields: [(String, String)] = [
            ("decision", token),
            ("ruleChanged", String(ruleChanged)),
            ("playedMs", String(state.ledger.playedMs)),
            ("unlockUntil", String(state.ledger.unlockUntilMs ?? -1)),
            ("shieldApplied", String(state.shieldApplied)),
            // 系统真画过几次盾牌。这是比 `shieldApplied` 更硬的一格：
            // 前者来自我们的写后回读（同类从不用的验法），后者来自系统在画盾牌时的回调。
            ("shieldDraw", String(state.shieldDrawCount ?? 0)),
            ("activity", state.monitoringActivity ?? "nil"),
            ("dailyDone", String(state.dailyLimitReachedOnDay ?? -1)),
            ("outbox", String(OutboxStore.load().count)),
            // 这两格是"家长后台那只狐狸为什么不动"的第一现场：编号 0/nil 就不该画，
            // 而 playState 恒为 idle 说明判定那一侧没给出动作档，不是形象的问题。
            ("avatar", String(state.avatarId ?? -1)),
            ("playState", currentPlayState().rawValue),
        ]
        DiagLog.record("app", "心跳 " + fields.map { "\($0.0)=\($0.1)" }.joined(separator: " "),
                       nowMs: state.nowMs())
    }

    // MARK: - 内部

    private func reconcileShield() {
        let current = decision
        var mutated = state
        // 返回值才是事实：reconcile 内部会先问 needsShieldWrite，一致时一个字节都不动。
        // 拿 wantsShield 去报事件会把「本来就已经拦着」也报成一次新的落盾。
        // 主 App 这一路优先用内存里那份活的 selection：picker 刚产出的令牌最接近系统给的原物。
        // 扩展没有这份对象，只能走归档，两边读数在日志里分开，才知道差在哪一步。
        if ShieldWriter.reconcile(decision: current, state: &mutated,
                                  live: selection, from: "主App") {
            state = mutated
            let readback = "写入\(state.shieldWroteApps.map(String.init) ?? "?")/回读\(state.shieldReadbackApps.map(String.init) ?? "?")/代号\(state.shieldTokenSource ?? "?")/画盾\(state.shieldDrawCount ?? 0)次"
            if !current.wantsShield {
                reportGateEvent(kind: .shieldCleared, detail: "\(current.shieldEvidence)（主 App 重算）")
            } else if state.shieldApplied {
                reportGateEvent(kind: .shieldApplied, detail: "\(current.shieldEvidence)（主 App 重算）\(readback)")
            } else {
                reportGateEvent(kind: .gateInterrupted, detail: "盾牌写了但系统没确认（主 App 重算）\(readback)")
            }
            if case .cannotEnforce(let why) = current {
                banner = "闸门现在拦不住 App：\(label(why))"
            }
        }
    }

    private func label(_ reason: CannotEnforceReason) -> String {
        switch reason {
        case .notAuthorized: return "还没拿到屏幕使用时间授权"
        case .noSelection: return "还没选要管的 App"
        case .noRule: return "还没从服务器拿到规则"
        case .stateCorrupt: return "本地状态读不出来"
        }
    }

    private func installRule(_ snapshot: Quizgate_RuleSnapshot) {
        let rule = mapRule(snapshot)
        guard state.rule != rule else { return }
        // 较早发起的取题或心跳有可能晚到，不回退到旧版本。
        if let previous = state.rule, rule.version > 0 && rule.version < previous.version { return }
        // 本轮累计用量与每日活动使用不同的计数器。调高日限额后等系统按新阈值重报。
        if let previous = state.rule, previous.dailyLimitMinutes != rule.dailyLimitMinutes {
            state.dailyLimitReachedOnDay = nil
            state.dailyReachedLevel = nil
        }
        state.rule = rule
        state.monitoringRuleVersion = nil
        persist()
        reconfigureMonitoring()
    }

    private func mapRule(_ snapshot: Quizgate_RuleSnapshot) -> RuleState {
        // watchedPackages / gameMode 的其余字段刻意不收：那是 Android 包名与延期审批，
        // iOS 消费不了。warningSeconds 是例外——它是"还剩多久到阈值"的判据，
        // 只依赖规则本身，不依赖前台是哪个 App，所以 iOS 也用得上。
        RuleState(
            thresholdMinutes: Int(snapshot.thresholdMinutes),
            dailyLimitMinutes: Int(snapshot.dailyLimitMinutes),
            graceMinutes: Int(snapshot.graceMinutes),
            enabled: snapshot.enabled,
            version: snapshot.version,
            warningSeconds: Int(snapshot.gameMode.warningSeconds),
            quizQuestionCount: Int(snapshot.quizQuestionCount), hideSettings: snapshot.hideSettings,
            dailyPolicy: snapshot.dailyPolicy.rawValue, dailyExchangeTimes: Int(snapshot.dailyExchangeTimes)
        )
    }

    /// 家长后台那只狐狸和本机这只狐狸共用的那一档「孩子此刻在干嘛」。
    ///
    /// 判据只有三样：屏幕上有题、闸门想不想落盾、这一轮监控起了没有。
    /// Android 那套「哪个 App 在前台」在这里没有对应物——iOS 拿不到前台包名，
    /// 所以映射顺序与 Android 差一格，理由写在 AvatarPlayPolicy 里。
    func currentPlayState() -> AvatarPlayState {
        AvatarPlayPolicy.decide(state, decision: decision,
                                questionOnScreen: question != nil, nowMs: state.nowMs())
    }

    /// 心跳每次都带形象，所以这里先比一次再写：无脑写一遍 state 就是一轮落盘，
    /// 而这个值一年也变不了几次。
    ///
    /// 传进来的是 rawValue 而不是枚举本身：万一以后服务端加了第 8 档而这份生成物还不认，
    /// swift-protobuf 给出的是 UNRECOGNIZED，问它要 rawValue 拿到的仍是那个编号，不会崩。
    private func applyAvatar(_ number: Int) {
        guard number != state.avatarId else { return }
        state.avatarId = number
        persist()
        // 0 是 AVATAR_UNSPECIFIED，含义是「家长还没选过」而不是「没有形象」：
        // 这时首页必须退回昵称首字头像，不能默认弹一只狐狸。这一条要连 0 一起记，
        // 否则以后查「为什么这台设备没有狐狸」时没有源头可看。
        DiagLog.record("app", number == 0 ? "家长没选形象，首页退回昵称头像" : "家长换了形象，编号 \(number)",
                       nowMs: state.nowMs())
    }

    private func applyServerTime(_ serverMs: Int64) {        guard serverMs > 0 else { return }
        state.clockOffsetMs = serverMs - Int64(Date().timeIntervalSince1970 * 1000)
    }

    private func persist() {
        if !StateStore.save(state) {
            banner = "本地状态写入失败，闸门可能记不住这一轮"
        }
        DarwinSignal.post()
    }
}