import XCTest
@testable import QuizGateKit

/// 拦截页那句「今天已答对 N 题」的账本。跨天不归零 = 给孩子看假成就，
/// 所以这里钉的是**归零**那一跳，不是加一。
final class DailyCorrectTests: XCTestCase {
    func testSameDayAccumulates() {
        var state = SharedState()
        let now: Int64 = 1_700_000_000_000
        state.addCorrectToday(nowMs: now)
        state.addCorrectToday(nowMs: now + 60_000)
        state.addCorrectToday(nowMs: now + 120_000)
        XCTAssertEqual(state.correctToday, 3)
    }

    /// 反例：把日期键那一步删掉，这一条必须红。
    func testNextDayResetsInsteadOfAccumulating() {
        var state = SharedState()
        let day1: Int64 = 1_700_000_000_000
        state.addCorrectToday(nowMs: day1)
        state.addCorrectToday(nowMs: day1)
        XCTAssertEqual(state.correctToday, 2)
        state.addCorrectToday(nowMs: day1 + 86_400_000)
        XCTAssertEqual(state.correctToday, 1, "跨天必须从 0 重新数，不能接昨天的账")
        XCTAssertEqual(state.correctTodayDay, SharedState.dayKey(nowMs: day1 + 86_400_000))
    }

    /// 空态不许写「已答对 0 题」：那是一句数落，不是鼓励。
    func testDayKeyIsStableAndAsciiOnly() {
        let key = SharedState.dayKey(nowMs: 1_700_000_000_000)
        XCTAssertTrue(key.allSatisfy { $0.isNumber || $0 == "-" }, "日期键必须纯 ASCII：\(key)")
        XCTAssertEqual(key, SharedState.dayKey(nowMs: 1_700_000_000_000 + 1000))
        XCTAssertNotEqual(key, SharedState.dayKey(nowMs: 1_700_000_000_000 + 86_400_000))
    }
}
