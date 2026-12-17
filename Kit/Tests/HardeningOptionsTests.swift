import XCTest
@testable import QuizGateKit

/// 严格模式那四格的纯逻辑部分。写 store 的那半在 iOS 模拟器外跑不了，
/// 所以这里只钉住"日志/上报用的串是怎么算出来的"——它一旦漂，
/// 后台看到的 `删=1 装=0 …` 就和界面上的开关不是同一份账了。
final class HardeningOptionsTests: XCTestCase {

    func testEmptyIsOffAndReadsAllZero() {
        XCTAssertTrue(HardeningWriter.Options.empty.isOff)
        XCTAssertEqual(HardeningWriter.Options.empty.signature, "删=0 装=0 时=0 账=0")
    }

    /// 顺序必须写死：四格任何一格单独翻起来，串都得跟着变，
    /// 否则 `signature != hardeningAppliedSignature` 这个重挂判据会漏掉那一格。
    func testEverySingleFlagChangesTheSignature() {
        let base = HardeningWriter.Options.empty
        var variants = [HardeningWriter.Options]()
        var o = base; o.denyAppRemoval = true; variants.append(o)
        o = base; o.denyAppInstallation = true; variants.append(o)
        o = base; o.requireAutomaticDateAndTime = true; variants.append(o)
        o = base; o.lockAccounts = true; variants.append(o)
        for v in variants {
            XCTAssertFalse(v.isOff)
            XCTAssertNotEqual(v.signature, base.signature)
        }
        XCTAssertEqual(Set(variants.map { $0.signature }).count, variants.count)
    }

    func testRoundTripsThroughCodable() throws {
        var o = HardeningWriter.Options.empty
        o.denyAppRemoval = true
        o.lockAccounts = true
        let data = try JSONEncoder().encode(o)
        XCTAssertEqual(try JSONDecoder().decode(HardeningWriter.Options.self, from: data), o)
    }
}
