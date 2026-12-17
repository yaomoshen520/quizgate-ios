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
        static let threshold = "lab.t15"
    }

    override func intervalDidStart(for activity: DeviceActivityName) {
        Lab.record("扩展 intervalDidStart " + activity.rawValue)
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
