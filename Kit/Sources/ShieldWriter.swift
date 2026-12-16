import Foundation
import Dispatch
import FamilyControls
import ManagedSettings

/// 唯一的盾牌写入点。主 App 和 Monitor extension 都走这里，避免两边各写一套写出分歧。
///
/// ManagedSettingsStore 没有进程亲和性：主 App 落的盾，extension 里 new 一个同名
/// 默认 store 就能解。所以不需要跨进程传屏蔽状态，只需要跨进程传「该不该屏蔽」的决策。
///
/// 语义只有一条：**选中的 App 就是要锁的 App**。到点把这份清单原样写进盾牌，
/// 答对之后清掉。12-17 之前的"白名单档（放行选中的、其余全拦）"和"具名 store 档"
/// 两枚拨杆都已删除 —— 那两档在真机上回读同样是 nil，从没被系统收过一次，
/// 留着只会让家长在同一屏上面对三个改变含义的开关。
public enum ShieldWriter {

    private static let store = ManagedSettingsStore()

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
    @discardableResult
    public static func apply(selectionData: Data?, live: FamilyActivitySelection? = nil) -> ApplyResult {
        let source = tokenSource(live)
        let selection = source == "内存" ? live : SelectionArchive.decode(selectionData)
        guard let selection, !SelectionArchive.isEmpty(selection) else {
            DiagLog.record("shield", "落盾跳过：选择解不出或为空（代号=" + source + "）", level: .warn)
            return .noTokens
        }
        let appCount = selection.applicationTokens.count
        let catCount = selection.categoryTokens.count
        let webCount = selection.webDomainTokens.count
        // 只有分类令牌时这一版落不下盾：`.specific(分类令牌)` 在这台机上实测被系统拒收
        // （回读 nil），而它和 App 令牌是同一次写下去的——留着它就永远分不清
        // "App 令牌不被收"还是"被同一笔里的分类令牌带崩了"。选择器是
        // includeEntireCategory: true，家长即使整类勾选，类里那些 App 令牌也会一并吐出来，
        // 所以正常路径不会走到这一格；真走到了要报出来，不能悄悄写个 nil 当成功。
        guard appCount + webCount > 0 else {
            DiagLog.record("shield", "落盾跳过：选出来的只有分类令牌 cats=" + String(catCount)
                                   + "，这一版不按分类落盾", level: .error)
            return .noTokens
        }
        // 没有令牌的那一格写 nil，不写空集合：空集合是对系统说"这一类我要屏蔽 0 个"，
        // 而按苹果语义那就是不屏蔽。2026-12-16 家长全选"所有 App 与类别"时 applicationTokens
        // 是空的，我们照写空集，结果库里报已落盾、屏幕上图标一个都没暗。
        store.shield.applications = appCount == 0 ? nil : selection.applicationTokens
        store.shield.webDomains = webCount == 0 ? nil : selection.webDomainTokens
        store.shield.applicationCategories = nil
        // 写后回读：store 的属性由系统 daemon backing。设进去再读出来若对不上，
        // 就是 daemon 没认这次写（侧载/provisioning 那一层），不是我们没写。
        // 这是「写了但系统不执行」在本机唯一拿得到的读数。
        // 用纯 String 拼接而不是「插值字面量 + 插值字面量」：后者经 -O 折叠后，
        // 回读那一段的字面量在 Mach-O 里扫不到（实测 回读/cats=/web= 全 0 命中），
        // 无法离线证明回读真编进了包。前导标签刻意 >15 字节，落 __cstring 可被扫到。
        let readApps = store.shield.applications?.count ?? -1
        let readWeb = store.shield.webDomains?.count ?? -1
        // 确认条件跟着写进去的内容走：只写了域名时回读 apps 本来就该是 0，
        // 那时候能证明 daemon 认了的是域名那一格。
        let confirmed = appCount > 0 ? readApps == appCount : readWeb == webCount
        let wrote = "落盾写入选择 apps=" + String(appCount) + " cats=" + String(catCount)
            + "（分类不写） web=" + String(webCount) + " iec=" + String(selection.includeEntireCategory)
        let readback = "写后回读系统盾 apps=" + String(readApps) + " web=" + String(readWeb)
        DiagLog.record("shield", wrote, level: .warn)
        DiagLog.record("shield", readback, level: .warn)
        return .applied(wroteApps: appCount, readBackApps: readApps, confirmed: confirmed)
    }

    /// 解盾。清一格没写过的 store 没有任何副作用，所以三格一起清干净。
    public static func clear() {
        store.shield.applications = nil
        store.shield.applicationCategories = nil
        store.shield.webDomains = nil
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
        live: FamilyActivitySelection? = nil
    ) -> Bool {
        guard GatePolicy.needsShieldWrite(decision: decision, currentlyApplied: state.shieldApplied) else {
            return false
        }
        state.shieldTokenSource = tokenSource(live)
        if decision.wantsShield {
            switch apply(selectionData: state.selectionData, live: live) {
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
