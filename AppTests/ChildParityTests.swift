import XCTest
import UIKit
import WebKit
import SwiftUI
import SwiftProtobuf
import QuizGateKit

private final class FixtureProtocol: URLProtocol {
    static var lastSavedOutfit: Quizgate_PetOutfit?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    /// 取请求体。只读 `httpBody` 会拿到 nil：URLSession 在把请求交给 URLProtocol 之前，
    /// 可能已经把整段 body 挪进 `httpBodyStream`，于是"App 有没有把配色发出去"这条断言
    /// 会静默地什么都验不到（12-15 那趟 CI 就是这么红的）。
    private static func bodyBytes(from request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let capacity = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let read = stream.read(buffer, maxLength: capacity)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
    override func startLoading() {
        let path = request.url!.lastPathComponent
        var data = Data()
        if path == "next-question" {
            var reply = Quizgate_NextQuestionReply()
            reply.question.questionID = UUID().uuidString
            reply.question.stem = "6 × 7 等于多少？"
            reply.question.options = ["42", "36", "48"]
            reply.rule.quizQuestionCount = 3
            reply.rule.thresholdMinutes = 30
            data = try! reply.serializedData()
        } else if path == "answer" {
            var reply = Quizgate_AnswerReply()
            reply.correct = true
            reply.pointsEarned = 3
            data = try! reply.serializedData()
        } else if ["pet-shop", "pet-wear", "pet-outfit", "pet-redeem", "pet-accessory-redeem"].contains(path) {
            if path == "pet-outfit", let body = FixtureProtocol.bodyBytes(from: request) {
                FixtureProtocol.lastSavedOutfit = try? Quizgate_SavePetOutfitRequest(serializedData: body).outfit
            }
            var reply = Quizgate_PetStateReply()
            var pet = Quizgate_PetPrice()
            pet.petID = Quizgate_PetId(rawValue: 2)!
            pet.label = "猫咪"
            reply.priceList = [pet]; reply.ownedPetIds = [pet.petID]; reply.activePetID = pet.petID
            reply.pointsLeft = 35
            var item = Quizgate_AccessoryPrice()
            item.accessoryID = 9; item.slot = "hand"; item.label = "气球"; item.cost = 20
            reply.accessoryPrices = [item]; reply.ownedAccessoryIds = [9]; reply.outfit.hand = 9
            reply.outfit.mainColor = "#5fe3b3"; reply.outfit.bellyColor = "#dcfff0"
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

    func testPetColorsSurviveShopWearDressAndRendererBridge() async throws {
        FixtureProtocol.lastSavedOutfit = nil
        let api = try XCTUnwrap(model().api)
        let token = "test-device"
        let shop = try await api.post("pet-shop", token: token, request: Quizgate_SelectPetRequest(),
                                      reply: Quizgate_PetStateReply.self)
        XCTAssertEqual(shop.outfit.mainColor, "#5fe3b3")
        XCTAssertEqual(shop.outfit.bellyColor, "#dcfff0")

        var wear = Quizgate_SelectPetRequest()
        wear.petID = shop.activePetID
        let worn = try await api.post("pet-wear", token: token, request: wear,
                                      reply: Quizgate_PetStateReply.self)
        XCTAssertEqual(worn.outfit.mainColor, "#5fe3b3")
        XCTAssertEqual(worn.outfit.bellyColor, "#dcfff0")

        var save = Quizgate_SavePetOutfitRequest()
        save.petID = worn.activePetID
        save.outfit = worn.outfit
        let dressed = try await api.post("pet-outfit", token: token, request: save,
                                         reply: Quizgate_PetStateReply.self)
        let sent = try XCTUnwrap(FixtureProtocol.lastSavedOutfit,
                                 "夹具没抓到 pet-outfit 的请求体：httpBody 与 httpBodyStream 都是空")
        XCTAssertEqual(sent.mainColor, "#5fe3b3")
        XCTAssertEqual(sent.bellyColor, "#dcfff0")
        XCTAssertEqual(dressed.outfit.mainColor, "#5fe3b3")
        XCTAssertEqual(dressed.outfit.bellyColor, "#dcfff0")

        let script = PetStage.appearanceScript(pet: dressed.activePetID.rawValue, outfit: dressed.outfit)
        XCTAssertTrue(script.contains("PetApp.setColors(\"#5fe3b3\",\"#dcfff0\")"))
        var defaults = Quizgate_PetOutfit()
        XCTAssertTrue(PetStage.appearanceScript(pet: 2, outfit: defaults).contains("PetApp.setColors(null,null)"))
        defaults.mainColor = ""; defaults.bellyColor = ""
        XCTAssertTrue(PetStage.appearanceScript(pet: 2, outfit: defaults).contains("PetApp.setColors(null,null)"))
    }

    private func stage(in view: UIView) -> WKWebView? {
        if let web = view as? WKWebView { return web }
        for child in view.subviews { if let web = stage(in: child) { return web } }
        return nil
    }

    private func renderedStage(in window: UIWindow) async throws -> (UIImage, CGRect) {
        var diagnostic = "stage view missing"
        for _ in 0..<70 {
            if let web = stage(in: window) {
                let probe = """
                (() => {
                  if (!window.PetApp || !PetApp.inspect) return document.readyState + '/' + typeof window.THREE + '/' + typeof window.PetApp;
                  const state = PetApp.inspect();
                  if (state.species !== PetConfig.speciesForId(2) || state.outfit.hand !== 'balloon' || !state.petMeshes)
                    return JSON.stringify([state.species,state.outfit.hand,state.petMeshes]);
                  return PetApp.capture();
                })()
                """
                if let value = try? await web.evaluateJavaScript(probe) as? String {
                    let prefix = "data:image/png;base64,"
                    if value.hasPrefix(prefix), let data = Data(base64Encoded: String(value.dropFirst(prefix.count))),
                       let image = UIImage(data: data), image.size.width > 40 {
                        return (image, web.convert(web.bounds, to: window))
                    }
                    diagnostic = String(value.prefix(120))
                }
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        throw NSError(domain: "PetStage", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Equipped 3D pet failed to render: " + diagnostic])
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
        // WebKit draws WebGL in another process. Capture that live framebuffer after checking the outfit.
        let pet = name == "quiz" ? nil : try await renderedStage(in: window)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            if let (frame, rect) = pet { frame.draw(in: rect) }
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
        model.activePet = 2
        model.wornOutfit.hand = 9
        model.wornOutfit.mainColor = "#5fe3b3"
        model.wornOutfit.bellyColor = "#dcfff0"
        var achievement = Quizgate_AchievementState()
        achievement.points = 35
        achievement.level = 2
        model.achievement = achievement
        try await screenshot(HomeView().environmentObject(model), name: "home")
        try await screenshot(PetRoom().environmentObject(model), name: "shop")
        try await screenshot(PetRoom(wardrobe: true).environmentObject(model), name: "wardrobe")
        await model.loadQuestion()
        try await screenshot(QuizView().environmentObject(model), name: "quiz")
    }
}
