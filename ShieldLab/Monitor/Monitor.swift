import DeviceActivity
import FamilyControls
import Foundation
import ManagedSettings

/// 到点自动落盾就发生在这个进程里。
///
/// 这一枚存在的唯一理由：主 App 在到点那一刻**多半已经被系统划掉了**，
/// 只有 DeviceActivity 的回调还能进来。所以 demo 要答的第二个问题——
/// "定时到点能不能锁"——只能由它来验，写进 App Group 的日志也才能跨进程看见。
final class Monitor: DeviceActivityMonitor {

    private enum Names {
        static let activity = "lab.cycle"
        static let threshold = "lab.t5"
    }

    override func intervalDidStart(for activity: DeviceActivityName) {
        // 这行**必须**带上 Lab.buildTag：12-17 拖下设备上那枚 appex 逐字节数过，
        // `lab.t15`（7 字节）在主 App 和扩展里都是 0 命中，而「扩展到点落盾」（18 字节）命中 1——
        // 也就是 ≤15 字节的字面量会被小串内联掉、根本不进二进制，扩展里没有别的串能判版。
        // 只有 Monitor 自己引用这串长标记，CI 才有办法证明"到点干活的那枚是新版"。
        Lab.record("扩展 intervalDidStart " + activity.rawValue + " " + Lab.buildTag)
    }

    override func intervalDidEnd(for activity: DeviceActivityName) {
        Lab.record("扩展 intervalDidEnd " + activity.rawValue)
    }

    override func eventDidReachThreshold(_ event: DeviceActivityEvent.Name,
                                         activity: DeviceActivityName) {
        guard activity.rawValue == Names.activity, event.rawValue == Names.threshold else {
            Lab.record("扩展收到别的活动/事件 " + activity.rawValue + " " + event.rawValue)
            return
        }
        // 每次回调都按 id 去重一遍是生产代码要操心的事；demo 里刻意不去重——
        // 反复写同一个变体正好能看出"第二次写会不会被系统当成幂等丢掉"。
        guard let selection = Lab.load() else {
            Lab.record("扩展到点但读不到已选 App（共享格里没有）")
            return
        }
        let variant = Lab.autoVariant()
        let outcome = Lab.apply(variant, selection: selection)
        Lab.record("扩展到点落盾（写法 " + variant + "）" + outcome.line)

        // 到点后 60 秒自动解除：demo 不许把测试机长时间锁住。
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            Lab.clear()
        }
    }
}
