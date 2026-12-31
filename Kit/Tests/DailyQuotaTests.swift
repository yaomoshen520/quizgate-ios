import XCTest
@testable import QuizGateKit

final class DailyQuotaTests: XCTestCase {
    private let now: Int64 = 1_700_000_000_000

    private func device(_ policy: Int, times: Int = 1) -> SharedState {
        var s = SharedState()
        s.deviceBound = true
        s.authorization = AuthorizationState(raw: "approved", checkedAtMs: now)
        s.selectionData = Data([1])
        s.rule = RuleState(thresholdMinutes: 30, dailyLimitMinutes: 90, graceMinutes: 5,
                           enabled: true, version: 55, dailyPolicy: policy, dailyExchangeTimes: times)
        s.ledger.unlockUntilMs = now + 30 * 60_000
        return s
    }

    func testHardStopBeatsNormalUnlockAndCannotExchange() {
        var s = device(1)
        XCTAssertTrue(DailyQuota.reached(0, state: &s, nowMs: now))
        XCTAssertEqual(GatePolicy.decide(s, nowMs: now), .shield(.dailyLimitReached))
        XCTAssertFalse(DailyQuota.exchange(state: &s, nowMs: now))
        XCTAssertEqual(GatePolicy.decide(s, nowMs: now + 86_400_000), .allow(.underThreshold))
    }

    func testReminderDoesNotOverrideNormalThreshold() {
        var s = device(3)
        DailyQuota.reached(0, state: &s, nowMs: now)
        XCTAssertEqual(DailyQuota.status(s, nowMs: now), .remind)
        XCTAssertFalse(DailyQuota.exchange(state: &s, nowMs: now))
        XCTAssertEqual(GatePolicy.decide(s, nowMs: now), .allow(.quizPassed))
        s.ledger.unlockUntilMs = nil
        s.ledger.playedMs = 30 * 60_000
        XCTAssertEqual(GatePolicy.decide(s, nowMs: now), .shield(.thresholdReached))
    }

    func testTwoExchangesSurviveRestartAndDuplicateCallbacks() throws {
        var s = device(2, times: 2)
        DailyQuota.reached(0, state: &s, nowMs: now)
        XCTAssertEqual(DailyQuota.status(s, nowMs: now), .mayExchange)
        XCTAssertTrue(DailyQuota.exchange(state: &s, nowMs: now))
        XCTAssertFalse(DailyQuota.exchange(state: &s, nowMs: now))
        s = try JSONDecoder().decode(SharedState.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(GatePolicy.decide(s, nowMs: now), .allow(.quizPassed))
        XCTAssertFalse(DailyQuota.reached(1, state: &s, nowMs: now))
        XCTAssertFalse(DailyQuota.reached(0, state: &s, nowMs: now))
        XCTAssertEqual(GatePolicy.decide(s, nowMs: now), .shield(.dailyLimitReached))
        XCTAssertTrue(DailyQuota.exchange(state: &s, nowMs: now))
        DailyQuota.reached(2, state: &s, nowMs: now)
        XCTAssertEqual(DailyQuota.status(s, nowMs: now), .stopped)
        XCTAssertFalse(DailyQuota.exchange(state: &s, nowMs: now))
        DailyQuota.reached(0, state: &s, nowMs: now + 86_400_000)
        XCTAssertEqual(s.dailyExchangesUsed, 0)
    }

    func testSingleExchangeAndLocalDay() {
        var s = device(2)
        DailyQuota.reached(0, state: &s, nowMs: now)
        XCTAssertTrue(DailyQuota.exchange(state: &s, nowMs: now))
        DailyQuota.reached(1, state: &s, nowMs: now)
        XCTAssertEqual(DailyQuota.status(s, nowMs: now), .stopped)
        let zone = TimeZone(secondsFromGMT: 8 * 3600)!
        let midnight: Int64 = 16 * 3600 * 1000
        XCTAssertEqual(GatePolicy.dayIndex(midnight - 1, timeZone: zone), 0)
        XCTAssertEqual(GatePolicy.dayIndex(midnight, timeZone: zone), 1)
        for level in 0...2 {
            XCTAssertEqual(MonitoringNames.dailyLevel(event: MonitoringNames.dailyEvent(level: level)), level)
        }
        XCTAssertNil(MonitoringNames.dailyLevel(event: "step-0"))
    }

    func testStaleSnapshotsCannotEraseNewerLimitsOrExchanges() {
        var monitor = device(2)
        var app = monitor
        DailyQuota.reached(0, state: &monitor, nowMs: now)
        DailyQuota.merge(monitor, into: &app, nowMs: now)
        XCTAssertTrue(DailyQuota.exchange(state: &app, nowMs: now))
        DailyQuota.reached(1, state: &monitor, nowMs: now)
        DailyQuota.merge(app, into: &monitor, nowMs: now)
        XCTAssertEqual(monitor.dailyReachedLevel, 1)
        XCTAssertEqual(monitor.dailyExchangesUsed, 1)
        XCTAssertEqual(DailyQuota.status(monitor, nowMs: now), .stopped)
        app.deviceToken = "another-binding"
        DailyQuota.merge(monitor, into: &app, nowMs: now)
        XCTAssertEqual(app.dailyReachedLevel, 0)
    }

    func testAppliedVersionRequiresConfirmedMonitorsAndShield() {
        var s = device(1)
        XCTAssertEqual(DailyQuota.appliedVersion(s, nowMs: now), 0)
        s.monitoringActivity = "cycle"
        s.monitoringRuleVersion = 55
        XCTAssertEqual(DailyQuota.appliedVersion(s, nowMs: now), 55)
        DailyQuota.reached(0, state: &s, nowMs: now)
        XCTAssertEqual(DailyQuota.appliedVersion(s, nowMs: now), 0)
        s.shieldApplied = true
        XCTAssertEqual(DailyQuota.appliedVersion(s, nowMs: now), 55)
        s.rule?.version = 56
        XCTAssertEqual(DailyQuota.appliedVersion(s, nowMs: now), 0)
        XCTAssertEqual(DailyQuota.capabilityMask, 15)
    }
}
