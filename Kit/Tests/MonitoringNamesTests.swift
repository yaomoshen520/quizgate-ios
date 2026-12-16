import XCTest
@testable import QuizGateKit

/// 阈值形状。这条格上写错不报错、不崩溃，只会让档位悄悄变成"立刻到点"，
/// 所以每条都带反例断言：故意把分钟位留在 60 以上时必须报红。
final class MonitoringNamesTests: XCTestCase {

    func test下不到六十分钟只填分钟位() {
        let t = MonitoringNames.threshold(minutes: 45)
        XCTAssertEqual(t.hour, 0)
        XCTAssertEqual(t.minute, 45)
    }

    /// 120 分钟必须是 2 小时 0 分，不能是 "hour=nil, minute=120"。
    /// 后者就是 12-16 在 177 上看到的形状：日限额活动在 playedMs=0 时就回调了。
    func test满六十分钟进位到小时位() {
        let t = MonitoringNames.threshold(minutes: 120)
        XCTAssertEqual(t.hour, 2)
        XCTAssertEqual(t.minute, 0)
        XCTAssertNil(t.second, "没填的位要保持 nil，填 0 和没填在系统那边不等价")
    }

    func test非整点分钟两位都填() {
        let t = MonitoringNames.threshold(minutes: 90)
        XCTAssertEqual(t.hour, 1)
        XCTAssertEqual(t.minute, 30)
    }

    /// 反例：负数与 0 都不能写成"没有阈值"。nil 的 DateComponents 会被当成 0，
    /// 而阈值 0 的语义是"立刻到点"，这正是这条格最坏的一种坏法。
    func test零和负数不产生空组件() {
        for minutes in [0, -5] {
            let t = MonitoringNames.threshold(minutes: minutes)
            let empty = t.hour == nil && t.minute == nil && t.second == nil
            XCTAssertFalse(empty, "minutes=\(minutes) 退化成空阈值，等于要求系统立刻到点")
            XCTAssertEqual((t.hour ?? 0) * 60 + (t.minute ?? 0), max(minutes, 0))
        }
    }
}
