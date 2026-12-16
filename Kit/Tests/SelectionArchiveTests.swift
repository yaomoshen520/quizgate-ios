import FamilyControls
import XCTest
@testable import QuizGateKit

/// 令牌的归档往返。这一格是 12-16 真机逼出来的：同一台机、同一枚包，
/// `.all(except: [])`（一个代号都不填）系统收下并且真拦了 3 秒，
/// `.all(except: 归档还原出来的那枚代号)` 回读是空。
/// 归档格式只有 Codable 一条路（`FamilyActivitySelection` 是 struct，不是 NSObject，
/// CI 已把 NSKeyedArchiver 那版编红过一次），所以这里钉的是"往返本身别再变形"。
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

    /// 往返必须是字节稳定的：同一份选择存两次、再各解一次，不能一次一个样。
    /// 反例自带：哪天 encode 里塞进时间戳或字典序漂了，这条会红。
    func testEncodeIsByteStableAcrossRounds() throws {
        let first = try XCTUnwrap(SelectionArchive.encode(FamilyActivitySelection()))
        let back = try XCTUnwrap(SelectionArchive.decode(first))
        let second = try XCTUnwrap(SelectionArchive.encode(back))
        XCTAssertEqual(first, second, "归档往返不幂等：存进去再取回来再存，字节变了")
    }

    func testGarbageDecodesToNilNotCrash() {
        XCTAssertNil(SelectionArchive.decode(Data([0x00, 0x11, 0x22, 0x33])))
        XCTAssertNil(SelectionArchive.decode(Data()))
        XCTAssertNil(SelectionArchive.decode(nil))
    }
}
