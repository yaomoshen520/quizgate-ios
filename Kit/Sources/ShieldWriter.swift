import Foundation
import Dispatch
import FamilyControls
import ManagedSettings

/// 唯一的盾牌写入点。主 App 和 Monitor extension 都走这里，避免两边各写一套写出分歧。
///
/// ManagedSettingsStore 没有进程亲和性：主 App 落的盾，extension 里 new 一个同名
/// 默认 store 就能解。所以不需要跨进程传屏蔽状态，只需要跨进程传「该不该屏蔽」的决策。
///
/// 语义到 12-18 改了一次：**到点全锁**（`applicationCategories = .all(except: [])`），
/// 选中的清单仍然顺手写进 `applications`，但它不再是生效判据。
/// 换口径的依据是这台机上的读数，不是推测：Redis 现存 123 条落盾回读**全部**是 nil，
/// 其中 59 条只写了 1 个令牌，另有 12-16 那一轮 `.all` 是唯一看见"图标真的暗了"的写法。
/// 也就是说"选谁锁谁"这条路我们从未跑通过，而它恰好又是家长勾"所有 App 与类别"时
/// 想要的那件事，所以先按能给结果的那一格落盾。答对之后清掉。
///
/// 全锁不会把孩子端自己锁死：苹果在 `applicationCategories` 那页明写
/// "Your app is exempt from .all."——这一条是文档原文，不是我们观察出来的。
public enum ShieldWriter {

    /// 每次动手都**新造一个 store 实例**，不复用单例。
    ///
    /// 理由不是审美：kingstinct 那份在生产的实现里就摆着 `refreshManagedSettingsStore()`
    /// ——`store = ManagedSettingsStore()`，每次写之前换一个。`ManagedSettingsStore` 背后连的是
    /// 系统那个 daemon，扩展进程的寿命又是系统说了算，一个建在 daemon 重连之前的旧实例
    /// 会不会从此写什么都石沉大海，苹果没写过、我们也没证过。既然能锁住的同类是"每写必换新的"，
    /// 我们就别在这一格上留一个只有我们自己有的变量。
    private static func freshStore() -> ManagedSettingsStore { ManagedSettingsStore() }

    /// 这一次落盾的代号是哪来的。写入和状态记录必须走同一个判据，
    /// 各写一份就会漂成"日志说内存、盘上记归档"。
    public static func tokenSource(_ live: FamilyActivitySelection?) -> String {
        (live?.applicationTokens.isEmpty == false) ? "内存" : "归档"
    }

    public enum ApplyResult: Equatable {
        /// 写了。带上「写入几个 / 系统回读几个 / 回读是否对得上」——
        /// 最后这一个布尔是这台机器上唯一能证明 daemon 认了这次写的读数。
        case applied(wroteApps: Int, readBackApps: Int, confirmed: Bool)
        /// 选择解不出来或是一个 App 令牌都没有。**这种情况绝不写 store** ——
        /// 写一个空集合等于把盾清了，是 fail-open。
        case noTokens
    }

    /// - Parameter live: 主 App 内存里那份刚选出来的选择（没过盘）。扩展没有它，传 nil。
    ///   优先用活的那一份：12-16 的读数就是"不填代号系统收、填我们存的代号不收"，
    ///   能不过一次盘就不多一次变形机会。
    /// - Parameter from: **谁按的这一下**。两枚调用点（主 App / Monitor 扩展）写的东西一模一样，
    ///   可系统收不收很可能不一样——扩展用的是从盘上解回来的代号，主 App 用的是选择器刚给的活对象。
    ///   12-18 那轮日志里 `apps=69` 证明代号是拿得到的，所以断点只剩"哪一侧写才生效"这一问，
    ///   不把这格标进日志就永远分不开。
    @discardableResult
    public static func apply(selectionData: Data?, live: FamilyActivitySelection? = nil,
                             from: String) -> ApplyResult {
        let source = tokenSource(live)
        let selection = source == "内存" ? live : SelectionArchive.decode(selectionData)
        guard let selection, !SelectionArchive.isEmpty(selection) else {
            DiagLog.record("shield", "落盾跳过：选择解不出或为空（代号=" + source + "）", level: .warn)
            return .noTokens
        }
        let appCount = selection.applicationTokens.count
        let catCount = selection.categoryTokens.count
        let webCount = selection.webDomainTokens.count
        // 只有分类令牌时也**必须落盾**。上一版在这里 return .noTokens，理由是
        // "`.specific(分类令牌)` 实测被拒收，别写"。可 12-16 那轮家长勾的就是"所有 App 与类别"，
        // 选择器吐出来的正是 appCount=0 / catCount>0 这一格——于是家长把整机勾满，
        // 屏幕上一个 App 都没拦，而库里报的是"跳过"。那是 fail-open，比拦错更坏。
        // 这一版的生效判据已经挪到下面的策略格（.all 不需要任何令牌），所以这里没有理由不动手。
        // 苹果对这两格各写了一句硬上限（ManagedSettings > ShieldSettings）：
        //   applications → "Your app can shield up to 50 application tokens at once."
        //   webDomains   → 同样 50 个。
        // 超限以后系统怎么处置这次写，苹果没说，所以先把写法收进它承诺的范围内。
        // **但这条不是本轮根因**：Redis 里 123 次落盾回读全是 nil，其中 59 次只写了 1 个令牌，
        // 远低于上限也照样读不回来。截断只是把"超不超上限"这一格从变量里摘掉。
        let appTokens = Set(selection.applicationTokens.prefix(50))
        let webTokens = Set(selection.webDomainTokens.prefix(50))
        // 次序回到唯一那份在产线锁得住的实现上：kingstinct 的 `updateBlockInternal`
        // 是先 `applications = 令牌`、**最后**才动策略格。上一版把它倒过来（先清策略格），
        // 理由是我猜"daemon 可能把每次 set 当成整段 shield 的替换"——那份实现把 nil 放在最后
        // 却照样锁得住，正好把这条猜测否证了，所以这里不再留只有我们自己有的变量。
        let store = freshStore()
        store.shield.applications = appTokens.isEmpty ? nil : appTokens
        store.shield.webDomains = webTokens.isEmpty ? nil : webTokens
        // 这一格才是这一版真正指望它拦住的形状。三条凭据摞在一起：
        //   1) `.all(except: [])` 是这台机上**唯一被看见"图标真的暗了"**的写法（12-16 探针）；
        //   2) 带令牌的写 123/123 回读 nil，一次都没成过，跟令牌个数无关；
        //   3) 苹果在 applicationCategories 那页明写 **"Your app is exempt from .all."**
        //      ⇒ 全锁不会把孩子端自己一起锁死，答完题能回来，闭环不断。
        // 产品语义因此从"选谁锁谁"变成"到点全锁"：这正是家长勾"所有 App 与类别"时
        // 想要的那件事，也是这台机器目前唯一给得出结果的那件事。
        store.shield.applicationCategories = .all(except: [])
        // 写后回读：读的是**同一个实例**（换实例读会读到另一段会话，那不是验法那是新变量）。
        // 但要注意这把尺子的分量：两个能真拦住 App 的同类**全都没有回读这一步**，
        // 它们判生效用的是"屏幕上有没有出现盾牌"。所以回读对不上只证明"读不回来"，
        // 不等同于"系统没写进去"——真正的一手凭据是 ShieldConfigurationExtension
        // 被系统调用（`shieldDrawCount`），这一版已经把它接上上报了。
        // 用纯 String 拼接而不是「插值字面量 + 插值字面量」：后者经 -O 折叠后，
        // 回读那一段的字面量在 Mach-O 里扫不到（实测 回读/cats=/web= 全 0 命中），
        // 无法离线证明回读真编进了包。前导标签刻意 >15 字节，落 __cstring 可被扫到。
        let readApps = store.shield.applications?.count ?? -1
        let readWeb = store.shield.webDomains?.count ?? -1
        let keptPolicy = store.shield.applicationCategories != nil
        // 第二把尺子：**换一个全新实例**再读一次。这一步纯读、零副作用，
        // 但它能把两种完全不同的病分开：
        //   同实例 nil + 新实例 nil   → 系统真没收下这次写；
        //   同实例 nil + 新实例 有值  → 是**我们这把尺子瞎**（读法错了），
        //                            那 `confirmed` 一直是假阴性，`shieldApplied` 也就一直记错。
        // 12-18 那轮 `apps=69 / 回读 -1 / shieldDraw=0` 正好卡在这两种解释分不开的位置上。
        let again = freshStore()
        let crossApps = again.shield.applications?.count ?? -1
        let crossPolicy = again.shield.applicationCategories != nil
        // 判生效的主尺子换到策略格：令牌那一格在这台机上从没被认过一次（123/123 nil），
        // 继续拿它当唯一判据就等于永远记"没拦"。策略格还在 = 系统认了这次写；
        // 令牌格万一哪天对上了，也算数（那正是我们想看见的新信息）。
        let confirmed = keptPolicy || (!appTokens.isEmpty && readApps == appTokens.count)
        let wrote = "落盾写入选择 apps=" + String(appTokens.count) + "/" + String(appCount)
            + " cats=" + String(catCount) + " web=" + String(webTokens.count)
            + " 策略=全部上盾 iec=" + String(selection.includeEntireCategory)
            + " 由=" + from + " 代号来自=" + source
        let readback = "写后回读系统盾 apps=" + String(readApps) + " web=" + String(readWeb)
            + " 策略格=" + (keptPolicy ? "还在" : "nil")
            + " 换实例再读=" + String(crossApps) + " 换实例策略格=" + (crossPolicy ? "还在" : "nil")
        DiagLog.record("shield", wrote, level: .warn)
        DiagLog.record("shield", readback, level: confirmed ? .info : .warn)
        if appCount > appTokens.count || webCount > webTokens.count {
            DiagLog.record("shield", "令牌超出苹果上限已截到50个 原选App=" + String(appCount)
                                   + " 原选域名=" + String(webCount), level: .warn)
        }
        return .applied(wroteApps: appTokens.count, readBackApps: readApps, confirmed: confirmed)
    }

    /// 解盾。清一格没写过的 store 没有任何副作用，所以四格一起清干净。
    /// 这里刻意**不**调 `clearAllSettings()`：那会连别人（同一枚 App 的其它管控）写的设置一起抹掉。
    public static func clear() {
        let store = freshStore()
        store.shield.applications = nil
        store.shield.applicationCategories = nil
        store.shield.webDomains = nil
        store.shield.webDomainCategories = nil
    }

    /// 一次性形状探针：写「所有 App 都上盾、白名单留空」，读一次，`clearAfterMs` 后自动清。
    ///
    /// 为什么还留着它：它是唯一能把"侧载签名"和"落盾内容"分开的读数。这一档不需要任何令牌
    /// （形状抄自生产库 kingstinct/react-native-device-activity 的 updateBlockInternal），
    /// 12-16 实测这台机**收下了它、图标真的暗了**，而带令牌的写全部回读 nil。
    /// 所以它答的是第 ① 问"系统肯不肯让我们动 store"，一次点清。
    ///
    /// 探针期间这台机上**所有 App 都会被拦**，所以必须自带倒计时清除，
    /// 不能指望下一次心跳或用户回 App —— 那段时间孩子面前是全屏灰。
    /// 返回值只说明"这次写有没有被 store 收下"，不等于孩子面前真出现了盾牌。
    @discardableResult
    public static func probeShieldAll(clearAfterMs: Int = 3_000) -> Bool {
        let store = freshStore()
        store.shield.applications = nil
        // 空集合让 Swift 自己推：上一版写死 Set<ApplicationToken>()
        // 在 CI 上编红（exit 65）——`.all(except:)` 收的是随实体变的令牌别名，拼死类型就挂。
        store.shield.applicationCategories = .all(except: [])
        let accepted = store.shield.applicationCategories != nil
        DiagLog.record("shield", "探针写全部App上盾 回读=" + (accepted ? "非空" : "nil"), level: .warn)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(clearAfterMs)) {
            store.shield.applicationCategories = nil
            store.shield.applications = nil
            let leftover = store.shield.applicationCategories != nil
            DiagLog.record("shield", "探针自动解除后回读=" + (leftover ? "还在" : "nil"), level: .warn)
        }
        return accepted
    }

    /// 幂等写入：只有决策和现状不一致才动 store。
    /// 每个回调都重算全量再走这里，所以丢一次更新也能被下一次纠正。
    /// - Returns: 是否真的写了。调用方据此决定要不要更新 state.shieldApplied。
    @discardableResult
    public static func reconcile(
        decision: GateDecision, state: inout SharedState,
        live: FamilyActivitySelection? = nil, from: String
    ) -> Bool {
        guard GatePolicy.needsShieldWrite(decision: decision, currentlyApplied: state.shieldApplied) else {
            return false
        }
        // 冷却闸：见 GatePolicy.shieldWriteAllowedNow 的注释。没被确认的写如果每跳重撞，
        // 那些同步 XPC 往返会把主线程压住（表现为启动很卡、系统授权弹窗出不来）。
        // 解盾不走这一闸——答对题必须立刻放行。
        let now = state.nowMs()
        guard GatePolicy.shieldWriteAllowedNow(nowMs: now, lastAttemptMs: state.lastShieldAttemptMs,
                                               wantsShield: decision.wantsShield) else {
            DiagLog.record("shield", "落盾冷却中，这一跳不动 store 距上次尝试="
                                   + String(now - (state.lastShieldAttemptMs ?? 0)) + "ms",
                           level: .warn, nowMs: now)
            return false
        }
        state.shieldTokenSource = tokenSource(live)
        if decision.wantsShield {
            state.lastShieldAttemptMs = now
            switch apply(selectionData: state.selectionData, live: live, from: from) {
            case .applied(let wrote, let read, let confirmed):
                state.shieldWroteApps = wrote
                state.shieldReadbackApps = read
                // 回读对不上＝daemon 没认这次写。这时绝不把账面记成"已拦"：
                // 库里写着已落盾、屏幕上没拦，比干脆没拦更难查（fail-open）。
                state.shieldApplied = confirmed
                if !confirmed {
                    state.recordFault("落盾未被系统确认：写入 \(wrote) 个，回读 \(read) 个")
                }
            case .noTokens:
                state.recordFault("要落盾但选不出 App，盾牌保持原样")
                return false
            }
        } else {
            clear()
            state.shieldApplied = false
            state.shieldWroteApps = nil
            state.shieldReadbackApps = nil
        }
        return true
    }
}
