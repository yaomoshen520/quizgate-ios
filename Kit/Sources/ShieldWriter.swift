import Foundation
import Dispatch
import FamilyControls
import ManagedSettings

/// 唯一的盾牌写入点。主 App 和 Monitor extension 都走这里，避免两边各写一套写出分歧。
///
/// ManagedSettingsStore 没有进程亲和性：主 App 落的盾，extension 里 new 一个同名
/// 默认 store 就能解。所以不需要跨进程传屏蔽状态，只需要跨进程传「该不该屏蔽」的决策。
public enum ShieldWriter {

    /// 往哪一格 store 写。默认档是苹果给的那一格；具名档是自建的一格。
    ///
    /// 为什么要有这一档：12-16 唯一实测在巨魔侧载下真锁住的同类
    /// （`pjnssb/focus-trollstore` 的 `FocusStore`）用的就是
    /// `ManagedSettingsStore(named:)`，而我们这枚默认档在扩展和主 App 里写都回读 nil。
    /// 具名与默认在系统那边是不是同一个作用域，Apple 没写清 —— 所以不猜，做成可拨的档当场差分。
    public enum StoreKind: Equatable, Sendable {
        case standard, named

        /// 落日志用的一行标签。读数不归到这一格就分不清是哪一档收的。
        public var label: String { self == .named ? "具名" : "默认" }
    }

    /// 默认 store。
    private static let store = ManagedSettingsStore()
    /// 具名 store：进程无关，两边同名即同一格（ScreenBreak 实证过 store 无进程亲和性）。
    private static let namedStore = ManagedSettingsStore(named: .init("QuizGate"))

    private static func target(_ kind: StoreKind) -> ManagedSettingsStore {
        kind == .named ? namedStore : store
    }

    /// 这一次落盾的代号是哪来的。applyWhitelist 和状态记录必须走同一个判据，
    /// 各写一份就会漂成"日志说内存、盘上记归档"。
    public static func tokenSource(_ liveTokens: Set<FamilyActivitySelection.ApplicationToken>?) -> String {
        (liveTokens?.isEmpty == false) ? "内存" : "归档"
    }

    public enum ApplyResult: Equatable {
        /// 写了。带上「写入几个 / 系统回读几个 / 回读是否对得上」——
        /// 最后这一个布尔是这台机器上唯一能证明 daemon 认了这次写的读数。
        case applied(wroteApps: Int, readBackApps: Int, confirmed: Bool)
        /// 选择解不出来或是空的。**这种情况绝不写 store** ——
        /// 写一个空集合等于把盾清了，是 fail-open。
        case noTokens
    }

    @discardableResult
    public static func apply(selectionData: Data?, kind: StoreKind = .standard) -> ApplyResult {
        let store = target(kind)
        guard let selection = SelectionArchive.decode(selectionData),
              !SelectionArchive.isEmpty(selection) else {
            DiagLog.record("shield", "落盾跳过：选择解不出或为空", level: .warn)
            return .noTokens
        }
        let appCount = selection.applicationTokens.count
        let catCount = selection.categoryTokens.count
        let webCount = selection.webDomainTokens.count
        // 三格各自"没有令牌就写 nil"，不能写空集合：空集合是对系统说"这一类我要屏蔽 0 个"，
        // 而按苹果语义那就是不屏蔽。2026-12-16 家长全选"所有 App 与类别"时 applicationTokens
        // 是空的，我们照写空集，结果库里报已落盾、屏幕上图标一个都没暗。
        store.shield.applications = appCount == 0 ? nil : selection.applicationTokens
        store.shield.applicationCategories = catCount == 0
            ? nil
            : .specific(selection.categoryTokens)
        store.shield.webDomains = webCount == 0 ? nil : selection.webDomainTokens
        // 写后回读：store 的属性由系统 daemon  backing。设进去再读出来若对不上，
        // 就是 daemon 没认这次写（侧载/provisioning 那一层），不是我们没写。
        // 这是「写了但系统不执行」在本机唯一拿得到的读数。
        // 用纯 String 拼接而不是「插值字面量 + 插值字面量」：后者经 -O 折叠后，
        // 回读那一段的字面量在 Mach-O 里扫不到（实测 回读/cats=/web= 全 0 命中），
        // 无法离线证明回读真编进了包。前导标签刻意 >15 字节，落 __cstring 可被扫到。
        let readApps = store.shield.applications?.count ?? -1
        let readCats = store.shield.applicationCategories == nil ? "nil" : "set"
        let readWeb = store.shield.webDomains?.count ?? -1
        // 确认条件跟着写入的内容走：只写了分类/域名时，回读 apps 本来就该是 0，
        // 这时候能证明 daemon 认了的是分类那一格。
        let confirmed: Bool
        if appCount > 0 {
            confirmed = readApps == appCount
        } else if catCount > 0 || webCount > 0 {
            confirmed = (catCount == 0 || readCats == "set") && (webCount == 0 || readWeb == webCount)
        } else {
            confirmed = false
        }
        let wrote = "落盾写入选择 apps=" + String(appCount) + " cats=" + String(catCount) + " web=" + String(webCount) + " iec=" + String(selection.includeEntireCategory)
        let readback = "写后回读系统盾 apps=" + String(readApps) + " cats=" + readCats
        DiagLog.record("shield", wrote, level: .warn)
        DiagLog.record("shield", readback, level: .warn)
        return .applied(wroteApps: appCount, readBackApps: readApps, confirmed: confirmed)
    }

    /// 白名单形状落盾：放行选中的 App，**其余全部上盾**。
    ///
    /// 为什么要有第二条形状：12-16 同机对照实测到了决定性的一条——
    /// `pjnssb/focus-trollstore` 走 `.all(except:)`（不逐个选 App、默认拦全部）
    /// 在**巨魔侧载**下真的把孩子拦住了，而我们的 `applications = 68 个令牌`
    /// 写进去回读是 nil。也就是侧载不收"按令牌"那一档，收"分类策略"那一档。
    /// 挡住我们的先是形状，不是签名 —— 这条推翻了之前"无描述文件所以写不进"的判断。
    ///
    /// 读回来只能判"有没有值"，拿不到个数：`.all(except:)` 不是一个集合。
    /// 白名单为空时**拒绝写**：那等于连我们自己和孩子打电话的 App 一起锁死，
    /// 闸门坏成砖比不拦更糟。
    @discardableResult
    public static func applyWhitelist(
        selectionData: Data?, kind: StoreKind = .standard,
        liveTokens: Set<FamilyActivitySelection.ApplicationToken>? = nil
    ) -> ApplyResult {
        let store = target(kind)
        // 代号有两个来源：内存里那份刚选出来的（没过盘），和共享格里存过再取回来的。
        // 这两个必须能在读数里分开——12-16 实测"不填代号系统收、填我们存的代号系统不收"，
        // 到底是"我们往返弄坏了"还是"代号本身不算数"，就差这一格。
        let source = tokenSource(liveTokens)
        let tokens: Set<FamilyActivitySelection.ApplicationToken>
        if source == "内存", let live = liveTokens {
            tokens = live
        } else {
            guard let selection = SelectionArchive.decode(selectionData) else {
                DiagLog.record("shield", "白名单落盾跳过：选择解不出", level: .warn)
                return .noTokens
            }
            tokens = selection.applicationTokens
        }
        let allowed = tokens.count
        guard allowed > 0 else {
            DiagLog.record("shield", "白名单一个 App 都没选，拒绝全屏蔽（会把闸门自己也锁在门外）", level: .error)
            return .noTokens
        }
        store.shield.applications = nil
        store.shield.applicationCategories = .all(except: tokens)
        let accepted = store.shield.applicationCategories != nil
        let head = "白名单落盾 store=" + kind.label + " 代号=" + source
            + " 放行=" + String(allowed) + " 其余全拦 回读=" + (accepted ? "非空" : "nil")
        DiagLog.record("shield", head, level: .warn)
        return .applied(wroteApps: allowed, readBackApps: accepted ? allowed : -1, confirmed: accepted)
    }

    /// 解盾。**两格都清**，不看当前档：家长把默认↔具名来回拨的时候，如果只清当前那一格，
    /// 另一格里残留的盾会继续拦着孩子，而账面写着"已解盾"—— 那是比拦不住更糟的读数。
    /// 清一格没写过的 store 没有任何副作用，所以这里宁可多清。
    public static func clear() {
        for store in [store, namedStore] {
            store.shield.applications = nil
            store.shield.applicationCategories = nil
            store.shield.webDomains = nil
        }
    }

    /// 一次性形状探针：写「所有 App 都上盾、白名单留空」，读一次，`clearAfterMs` 后自动清。
    ///
    /// 为什么单独有这一档：现状落盾写的是 `applications = 56 个令牌`，回读 nil。
    /// 同一个 nil 里混着两种完全不同的病：①无描述文件的侧载包根本不被允许动 store；
    /// ②形状/令牌这一档选错了。`.all(except:)` 不需要任何令牌
    /// （形状抄自生产库 kingstinct/react-native-device-activity 的 updateBlockInternal，
    /// 那边是编译并跑着的代码），所以它收不收只回答第 ① 问，一次点清。
    ///
    /// 探针期间这台机上**所有 App 都会被拦**，所以必须自带倒计时清除，
    /// 不能指望下一次心跳或用户回 App —— 那段时间孩子面前是全屏灰。
    /// 返回值只说明"这次写有没有被 store 收下"，不等于孩子面前真出现了盾牌。
    @discardableResult
    public static func probeShieldAll(clearAfterMs: Int = 3_000, kind: StoreKind = .standard) -> Bool {
        let store = target(kind)
        store.shield.applications = nil
        // 空集合让 Swift 自己推：上一版写死 Set<FamilyActivitySelection.ApplicationToken>()
        // 在 CI 上编红（exit 65）——`.all(except:)` 收的是随实体变的令牌别名，拼死类型就挂。
        store.shield.applicationCategories = .all(except: [])
        let accepted = store.shield.applicationCategories != nil
        DiagLog.record("shield", "探针写全部App上盾 store=" + kind.label
                                   + " 回读=" + (accepted ? "非空" : "nil"), level: .warn)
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
        liveTokens: Set<FamilyActivitySelection.ApplicationToken>? = nil
    ) -> Bool {
        guard GatePolicy.needsShieldWrite(decision: decision, currentlyApplied: state.shieldApplied) else {
            return false
        }
        let kind: StoreKind = state.shieldNamedStore == true ? .named : .standard
        state.shieldStoreKind = kind.label
        state.shieldTokenSource = tokenSource(liveTokens)
        if decision.wantsShield {
            // 两条形状二选一：白名单档在侧载下被系统收（实测），令牌档不收。
            // 走哪条由家长在设置页拨，不在这里猜设备类型。
            let outcome = state.shieldWhitelist == true
                ? applyWhitelist(selectionData: state.selectionData, kind: kind, liveTokens: liveTokens)
                : apply(selectionData: state.selectionData, kind: kind)
            switch outcome {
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