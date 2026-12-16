import FamilyControls
import XCTest
@testable import QuizGateKit

/// 令牌的归档往返。这一格是 12-16 真机逼出来的：同一个进程、同一个 store、同一个形状，
/// `.all(except: [])` 系统收下并且真拦了 3 秒，`.all(except: 归档还原出来的代号)` 回读是空。
/// 也就是说"存了再取回来"这一步是最后一个还没排掉的嫌疑，改之前先给它钉一条能跑的断言。
final class SelectionArchiveTests: XCTestCase {

    func testEmptySelectionRoundTrips() {
        let selection = FamilyActivitySelection(includeEntireCategory: true)
        guard let blob = SelectionArchive.encode(selection) else {
            return XCTFail("空选择也必须归档得出去")
        }
        guard let back = SelectionArchive.decode(blob) else {
            return XCTFail("归档回来的东西解不出去")
        }
        XCTAssertEqual(back.applicationTokens.count, 0)
        XCTAssertEqual(back.categoryTokens.count, 0)
        XCTAssertEqual(back.webDomainTokens.count, 0)
    }

    /// 老 payload 是 JSON 那一版。升级当天如果它解不出来，所有已配好的设备都会变成
    /// "没选过 App"，闸门当场掉地——所以这条不是兼容性装饰，是闸门会不会自己关掉的边界。
    func testLegacyJSONBlobStillDecodes() throws {
        let json = """
        {"applicationTokens":[],"categoryTokens":[],"webDomainTokens":[],"includeEntireCategory":true,\
        "untokenizedApplicationIdentifiers":[],"untokenizedCategoryIdentifiers":[],\
        "untokenizedWebDomainIdentifiers":[]}
        """.data(using: .utf8)!
        let back = SelectionArchive.decode(json)
        XCTAssertNotNil(back, "JSON 那版归档必须还能解，否则升级即失配")
        XCTAssertEqual(back?.applicationTokens.count, 0)
    }

    /// 新格式必须是 keyed 归档（bplist 头），不是 JSON 的 `{` 开头。
    /// 反例自带：哪天 keyed 静默失败退回 JSON，这一条就红，而不是等到真机上又拿到一个 nil。
    func testEncodePrefersKeyedArchive() throws {
        let blob = try XCTUnwrap(SelectionArchive.encode(FamilyActivitySelection()))
        XCTAssertEqual(blob.prefix(6), Data("bplist".utf8),
                       "归档应走 NSKeyedArchiver；退回 JSON 说明 keyed 那条路静默失败了")
    }

    func testGarbageDecodesToNilNotCrash() {
        XCTAssertNil(SelectionArchive.decode(Data([0x00, 0x11, 0x22, 0x33])))
        XCTAssertNil(SelectionArchive.decode(Data()))
        XCTAssertNil(SelectionArchive.decode(nil))
    }
}
