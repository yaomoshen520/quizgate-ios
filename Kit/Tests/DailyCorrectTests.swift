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

    /// 日期键必须纯 ASCII：`DateFormatter` 在某些 locale 会吐非 ASCII 数字，
    /// 于是同一天生成两个键、计数天天归零——这种错只在真机那种语言下才复现。
    func testDayKeyIsStableAndAsciiOnly() {
        let key = SharedState.dayKey(nowMs: 1_700_000_000_000)
        XCTAssertTrue(key.allSatisfy { $0.isNumber || $0 == "-" }, "日期键必须纯 ASCII：\(key)")
        XCTAssertEqual(key, SharedState.dayKey(nowMs: 1_700_000_000_000 + 1000))
        XCTAssertNotEqual(key, SharedState.dayKey(nowMs: 1_700_000_000_000 + 86_400_000))
    }

    /// 被挡次数和答对数同一套归零规则，各钉一条：只钉一边等于另一道门没测过。
    func testBlockedTodayResetsAcrossDay() {
        var state = SharedState()
        let day1: Int64 = 1_700_000_000_000
        state.addBlockedToday(nowMs: day1)
        state.addBlockedToday(nowMs: day1 + 1000)
        XCTAssertEqual(state.blockedToday, 2)
        state.addBlockedToday(nowMs: day1 + 86_400_000)
        XCTAssertEqual(state.blockedToday, 1, "跨天必须归零：累计值另有 shieldDrawCount")
    }
}

/// 盾牌页"每次不一样"的轮换表。这里钉的是**不会连续重样**和**句子长度上限**——
/// 副标题在系统模板里只给一两行，句子长了会把"再答对几道"这个出口挤掉。
final class ShieldCopyTests: XCTestCase {
    func testConsecutiveDrawsNeverRepeat() {
        for draw in 1..<60 {
            XCTAssertNotEqual(ShieldCopy.voice(drawCount: draw).line,
                              ShieldCopy.voice(drawCount: draw + 1).line,
                              "第 \(draw) 次和第 \(draw + 1) 次撞句了")
        }
    }

    func testWrapsAroundAndCoversEveryVoice() {
        let n = ShieldCopy.voices.count
        XCTAssertEqual(ShieldCopy.voice(drawCount: 1).line, ShieldCopy.voice(drawCount: n + 1).line)
        var seen = Set<String>()
        for draw in 1...n { seen.insert(ShieldCopy.voice(drawCount: draw).line) }
        XCTAssertEqual(seen.count, n, "表里有重复句子，轮换会看起来卡住")
    }

    /// 反例：把长度闸改成 40 字这条必须红，否则"压到 10 字内"只是句注释。
    func testLinesAreShortEnoughForTheTemplate() {
        for voice in ShieldCopy.voices {
            XCTAssertFalse(voice.emoji.isEmpty)
            XCTAssertLessThanOrEqual(voice.line.count, 12, "这句会被截掉出口：\(voice.line)")
        }
    }
}
