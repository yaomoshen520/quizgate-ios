import FamilyControls
import Foundation
import ManagedSettings

/// demo 的全部真实动作都在这一个文件里。
///
/// 刻意**只用我们已经从自家产物符号表里证实存在的 API**
/// （`ManagedSettingsStore()`、`shield.applications` 读写、`shield.applicationCategories` 写、
/// `ActivityCategoryPolicy.all(except:)`）。任何没证实的成员名一律不写进这一版——
/// 今晚已经为"猜 SDK 名字"烧掉三轮真机构建，这里再猜一次就是拿排队时间赌。
enum Lab {

    static let suiteName = "group.com.quizgate.lab"

    /// 包身份标记。**故意用 ASCII 长串**：12-17 14:19 那一轮，三腿都报"V7 编译过了"，
    /// 却同时报"中文字面量不在包里"——同一个 job 里两条读数互相打脸。
    /// 中文串在 -O 下走不走 `__cstring` 我没有凭据（21 字节的整句在主工程命过中），
    /// 但 ASCII 长串在主工程一直是稳定的命中路径，所以判"哪一版编进了包"只认这一串。
    /// 它同时显示在屏幕上：他手里那枚到底是哪版，不用连我也猜。
    static let buildTag = "SHIELDLAB-V9-ZEROTOKEN-GATE-V8"

    static var defaults: UserDefaults? { UserDefaults(suiteName: suiteName) }

    /// V8 用的具名 store。凭据：177 上不做手机控(com.c2.applock.cloak) 的记录里
    /// `storeDirectory` 长出的那格叫 `focus`，且它机内三枚可执行文件都调
    /// `ManagedSettingsStore.init(named:)`；而我们从头到尾写的都是默认 store，
    /// 系统自己那条记录的活动 store 正好叫 `Default` ⇒ 同名挤一格是新的头号嫌疑。
    static let storeName = "qgtest"

    /// 远程命令通道：把命令写进共享容器里的 `labcmd.txt`，界面上一颗按钮都不用点。
    /// 开这一格是因为这台机的操作侧只剩 ssh——越狱基座里没有注入手势的工具
    /// （`/var/jb/usr/bin` 只有 uiopen/uialert/uicache/touch），而「排定时」原本只有屏幕按钮一个入口。
    static func commandText() -> String? {
        guard let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suiteName) else {
            return nil
        }
        return try? String(contentsOf: dir.appendingPathComponent("labcmd.txt"), encoding: .utf8)
    }

    /// App Group 的偏好必须按 suite 名同步，用 `kCFPreferencesCurrentApplication` 等于什么都没做，
    /// 表现就是"扩展说没配过 App"。这条是主 App 那边踩过的同一个坑。
    static func sync() {
        CFPreferencesAppSynchronize(suiteName as CFString)
        defaults?.synchronize()
    }

    static func save(_ selection: FamilyActivitySelection) {
        guard let d = defaults, let data = try? JSONEncoder().encode(selection) else { return }
        d.set(data, forKey: "selection")
        sync()
    }

    static func load() -> FamilyActivitySelection? {
        sync()
        guard let data = defaults?.data(forKey: "selection") else { return nil }
        return try? JSONDecoder().decode(FamilyActivitySelection.self, from: data)
    }

    struct Outcome {
        let variant: String
        let wroteApps: Int
        let readBackApps: Int
        let policyKept: Bool
        var line: String {
            // 纯 String 拼接：插值链在 -O 下会被折叠，事后没法离线确认这行真编进了包。
            "[" + variant + "] 写入 " + String(wroteApps)
                + " / 回读 " + String(readBackApps)
                + " / 策略格 " + (policyKept ? "在" : "nil")
        }
    }

    /// 12-17 20:2x 编译器当场给的边界：`stores` / `isActive` / `refresh(_:)` 三格在我们
    /// 这套 SDK（部署目标 16.0）里**不存在**，全部报错；而 `ManagedSettingsStore(named:)`
    /// 与 `Name("…")` 一次通过 ⇒ 具名 store 这条路在 177 的 iOS 16.1 上是合法 API。
    /// 所以唯一的读数只认系统账本（ssh 读那条记录目录下有没有长出 tokenized/detokenized），
    /// 内存回读仍然留着，但它不再是判据——那正是 #129 的病根。
    static func probe(_ label: String, wrote: Int) {
        record("[" + label + "] 递出代号 " + String(wrote) + " 颗")
    }

    /// 每个变体：写 → 立刻回读 → 追加到共享日志（扩展写的也进同一份日志，
    /// 这样主 App 被杀掉再打开还看得见"到点那一刻到底写了什么"）。
    /// 哪些实验格非有 App 代号不可。**判据只写这一处**：屏幕上的按钮禁用态与 `apply` 里的
    /// 拒发都从这里取。按格子名字猜需求会漏（V8 的名字里没有 "App" 两个字，正好漏过一次），
    /// 和把版本串抄成两份再手工同步是同一类错。
    static func needsAppTokens(_ variant: String) -> Bool {
        for p in ["V1", "V2", "V4", "V5", "V8"] where variant.hasPrefix(p) { return true }
        return false
    }

    static func apply(_ variant: String, selection: FamilyActivitySelection) -> Outcome {
        let store = ManagedSettingsStore()
        let all = selection.applicationTokens
        // 用 Set(…) 从切片推元素类型，绝不手写 `ApplicationToken`——
        // FamilyControls 与 ManagedSettings 两边都有同名符号，写死名字要么歧义报错，
        // 要么挑错那一个（今晚这类"手写不透明类型名"已经红过两轮）。

        // 代号过期是文档明写的失效原因（`TokenExpiryMessage`），而我们的 selection
        // 是冷启动从 App Group 反序列化回来的（ContentView 的 restore 路径）。
        // 过期那格在 16.1 上没有可调的 API（`refresh(_:)` 编译不进来），只能靠他重选一次
        // 拿到全新代号来间接判：重选后若带代号的写落得住，嫌疑就落在过期而不是 store 名。
        let revived = all

        let one = Set(revived.prefix(1))
        probe(variant, wrote: all.count)

        // 零代号时下面这些格子写出去的是 nil，也就是"清空这一格"，而不是"锁这几颗"没锁住。
        // 12-17 那四轮"带代号的写被系统丢弃"里就有三轮是这么空跑的（§39 撤回收口那条）。
        // 这一道闸原先只存在于屏幕上的 `disabled`，而它按"名字里含 App"判——
        // V8 那颗叫"具名store写一颗"，名字里没有 App，正好绕过去，于是本轮唯一还没打的
        // 那一格会自己退化成"清空"。所以拒发要写在**干活的那一层**，判据只留一处。
        if needsAppTokens(variant) && all.isEmpty {
            record("[" + variant + "] 拒发：App 代号 0 颗，递出去等于清空那一格，判不了任何事")
            return Outcome(variant: variant, wroteApps: -1, readBackApps: -1, policyKept: false)
        }

        store.shield.applications = nil
        store.shield.applicationCategories = nil
        store.shield.webDomains = nil

        switch variant {
        case "V1 一颗App":
            store.shield.applications = one.isEmpty ? nil : one
        case "V2 全部选中App":
            store.shield.applications = revived.isEmpty ? nil : revived
        case "V3 全拦不留名单":
            store.shield.applicationCategories = .all(except: [])
        case "V4 全拦但留一颗":
            store.shield.applicationCategories = .all(except: one)
        case "V5 两格一起写":
            store.shield.applications = revived.isEmpty ? nil : revived
            store.shield.applicationCategories = .all(except: [])
        // V6 是这一轮唯一还没试过的差分野：**空集合 vs nil**。
        // 12-17 从 196 上晷的落盘文件读到的是 shield.applications = []（空、但存在），
        // 而我们所有路径写的都是 nil（= 清除这一格）。这两种在系统那边是不同状态，
        // 我从没试过写空集合。它只用已证实的属性类型，零猜测量，所以不关开关。
        case "V6 写空集合不写nil":
            store.shield.applications = []

        // 12-17 从 196 上晷的落盘文件里读到的形状：
        //   shield.applications = []（空）+ applicationCategories.categories = [DH1001…AllAppsAndCategories]
        // 我先前把这条读成「人家锁的是类别、一个 App 代号都没引用」——**这句已被编译器当场否证**：
        //   Lab.swift:84 error: type 'Set<ActivityCategoryToken>.ArrayLiteralElement'
        //                     (aka 'Token<ActivityCategory>') has no member 'games'
        // 也就是 `specific(_:)` 收的就是 Set<ActivityCategoryToken>，类别这一格照样要引用代号，
        // 根本不存在「写死枚举、不引用代号」的形状；那本 plist 是系统 detokenize 之后的结果，不是人家的入参。
        // V7 才是产品要的那一格：类别由用户在选 App 页勾的类别决定。
        // 开关 12-17 14:19 撤掉了——那一轮三腿都报同一格编译通过，
        // `selection.categoryTokens` 与 `specific(_:)` 确实是同一种 Token，这条现在有凭据了。
        case "V7 按已选类别锁":
            let cats = selection.categoryTokens
            store.shield.applicationCategories = cats.isEmpty ? nil : .specific(cats)

        // V8 是这一轮唯一的一变量差分：**同样一颗刚刷新过的 App 代号，只把 store 换成具名的**。
        // 凭据链：177 上不做手机控（侧载）记录里活动 store 名 = `focus`，它机内三枚二进制都调
        // `init(named:)`，而它的 `shield.applications` 已成功脱敏成 com.apple.weather /
        // com.apple.mobileslideshow ⇒ 代号能不能落，与"哪个 store"绑在一起还没被拆开过。
        // 判据不看这里的内存回读，只看 ssh 读 6F5ACC70 目录下有没有长出 tokenized/detokenized。
        case "V8 具名store写一颗":
            let nstore = ManagedSettingsStore(named: ManagedSettingsStore.Name(storeName))
            nstore.shield.applications = one.isEmpty ? nil : one
            record("[V8 具名store写一颗] 写入 " + String(one.count)
                + " / 内存回读 " + String(nstore.shield.applications?.count ?? -1))
        default:
            break
        }

        let outcome = Outcome(variant: variant,
                              wroteApps: variant.contains("App") ? (variant == "V5 两格一起写" || variant == "V2 全部选中App" ? revived.count : one.count) : 0,
                              readBackApps: store.shield.applications?.count ?? -1,
                              policyKept: store.shield.applicationCategories != nil)
        if variant.hasPrefix("V8") { return outcome }   // V8 自己已经写过一行明细
        record(outcome.line)
        return outcome
    }

    /// 到点自动落盾用哪一格写法，由屏幕上的选择决定、存在共享格里：
    /// 扩展进程只能读到已选 App，读不到主 App 的 @State，没有这一格就永远只能测 V2（引用代号那一格），
    /// 而我们要比的恰恰是"代号格写不进"和"类别格写得进"在**同一条自动路径**上各是什么结果。
    static func setAutoVariant(_ variant: String) {
        defaults?.set(variant, forKey: "autoVariant")
        sync()
    }

    static func autoVariant() -> String {
        sync()
        return defaults?.string(forKey: "autoVariant") ?? "V2 全部选中App"
    }

    static func clear() {
        let store = ManagedSettingsStore()
        store.shield.applications = nil
        store.shield.applicationCategories = nil
        store.shield.webDomains = nil
        let nstore = ManagedSettingsStore(named: ManagedSettingsStore.Name(storeName))
        nstore.shield.applications = nil
        nstore.shield.applicationCategories = nil
        nstore.shield.webDomains = nil
        record("已清除全部盾牌（默认 + 具名 " + storeName + "）")
    }

    // 日志走 App Group，不走进程内数组：主 App 到点常常已经被系统划掉了。
    static func record(_ line: String) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let entry = stamp + "  " + line
        var lines = (defaults?.stringArray(forKey: "log") ?? [])
        lines.append(entry)
        if lines.count > 60 { lines.removeFirst(lines.count - 60) }
        defaults?.set(lines, forKey: "log")
        sync()
    }

    static func log() -> [String] {
        sync()
        return defaults?.stringArray(forKey: "log") ?? []
    }
}
