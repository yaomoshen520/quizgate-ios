import XCTest
import UIKit
import SwiftUI
import SwiftProtobuf
import QuizGateKit

private final class FixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let path = request.url!.lastPathComponent
        var data = Data()
        if path == "next-question" {
            var reply = Quizgate_NextQuestionReply()
            reply.question.questionID = UUID().uuidString
            reply.question.askID = "server-issued-42"
            reply.question.stem = "6 × 7 等于多少？"
            reply.question.options = ["42", "36", "48"]
            reply.rule.quizQuestionCount = 3
            reply.rule.thresholdMinutes = 30
            data = try! reply.serializedData()
        } else if path == "answer" {
            if let body = request.httpBody {
                XCTAssertEqual(try? Quizgate_AnswerRequest(serializedBytes: body).askID, "server-issued-42")
            }
            var reply = Quizgate_AnswerReply()
            reply.correct = true
            reply.pointsEarned = 3
            data = try! reply.serializedData()
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": QuizGateAPI.contentType])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor final class ChildParityTests: XCTestCase {
    private func model() -> AppModel {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        let model = AppModel(api: QuizGateAPI(base: "https://quizgate.invalid", configuration: config))
        model.state.deviceBound = true; model.state.deviceToken = "test-device"
        return model
    }

    func testRemoteActionsMatchServerEventFormat() async {
        var traces = [String]()
        var refreshes = 0
        let stream = RemoteCommandStream(onQuizNow: { traces.append($0) }, onRuleChange: { refreshes += 1 })
        let data = #"{"kind":"quiz-now","id":"9007199254740993"}"#
        await stream.dispatch(eventType: "command", data: data)
        await stream.dispatch(eventType: "command", data: data)
        await stream.dispatch(eventType: "rule-change", data: #"{"version":"3"}"#)
        XCTAssertEqual(traces, ["cmd-9007199254740993"])
        XCTAssertEqual(refreshes, 1)
    }

    func testFamilySequenceSurvivesRejectionPendingAndOldServers() {
        var item = Quizgate_Contract()
        item.id = "contract"
        item.state = "ACTIVE"
        item.targetCount = 2
        let board = FamilyBoard()
        board.contracts = [FamilyBoard.item(item)]
        XCTAssertNil(board.nextSeq(contractId: item.id))
        // 第一张已驳回，第二张待审。第三张仍可提交。
        item.nextSeq = 3
        item.pendingCount = 1
        board.contracts = [FamilyBoard.item(item)]
        XCTAssertEqual(board.nextSeq(contractId: item.id), 3)
        item.pendingCount = 2
        XCTAssertFalse(FamilyBoard.item(item).canShoot)
        item.pendingCount = 1
        item.doneCount = 1
        XCTAssertFalse(FamilyBoard.item(item).canShoot)
        item.state = "EXPIRED"
        item.pendingCount = 0
        XCTAssertFalse(FamilyBoard.item(item).canShoot)
    }

    func testThreeCorrectAnswersBeforeRelease() async {
        let model = model()
        await model.loadQuestion()
        XCTAssertEqual(model.roundTotal, 3)
        for count in 1...2 {
            await model.submitAnswer(index: 0)
            XCTAssertFalse(model.answeredCorrect)
            XCTAssertEqual(model.completedQuestions, count)
            XCTAssertEqual(model.state.quizCompletedCount, count)
            XCTAssertEqual(model.state.quizRoundTotal, 3)
            XCTAssertNil(model.state.ledger.unlockUntilMs)
        }
        await model.submitAnswer(index: 0)
        XCTAssertTrue(model.answeredCorrect)
        XCTAssertNil(model.state.quizRoundTotal)
        XCTAssertNil(model.state.quizCompletedCount)
    }

    private func screenshot<V: View>(_ view: V, name: String) async throws {
        let host = UIHostingController(rootView: NavigationStack { view })
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        try await Task.sleep(nanoseconds: 900_000_000)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let cgImage = try XCTUnwrap(image.cgImage)
        var pixels = [UInt8](repeating: 0, count: 48 * 88 * 4)
        let colorCount = try pixels.withUnsafeMutableBytes { bytes -> Int in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 48, height: 88,
                bitsPerComponent: 8, bytesPerRow: 48 * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 48, height: 88))
            var colors = Set<UInt32>()
            for i in stride(from: 0, to: bytes.count, by: 4) {
                colors.insert(UInt32(bytes[i]) << 16 | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2]))
            }
            return colors.count
        }
        XCTAssertGreaterThan(colorCount, 12, "\(name) rendered without visible interface content")
        let item = XCTAttachment(data: try XCTUnwrap(image.pngData()), uniformTypeIdentifier: "public.png")
        item.name = name + ".png"; item.lifetime = .keepAlways; add(item)
        window.isHidden = true
    }

    func testChildScreens() async throws {
        let model = model()
        var achievement = Quizgate_AchievementState()
        achievement.points = 35
        achievement.level = 2
        model.achievement = achievement
        try await screenshot(HomeView().environmentObject(model), name: "home")
        try await screenshot(SetupView().environmentObject(model), name: "setup")
        await model.loadQuestion()
        try await screenshot(QuizView().environmentObject(model), name: "quiz")
    }
}
