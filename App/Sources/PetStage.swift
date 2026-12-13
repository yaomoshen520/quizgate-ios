import SwiftUI
import WebKit
import Foundation
import QuizGateKit

struct PetStage: UIViewRepresentable {
    var pet: Int
    var outfit: Quizgate_PetOutfit
    var motion: String = ""
    var tick: Int = 0
    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var appearance = ""
        var loaded = false
        var lastTick = 0
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            webView.evaluateJavaScript(appearance)
        }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let stage = Bundle(for: Coordinator.self).url(forResource: "mobile-pet", withExtension: "html")
            decisionHandler(action.request.url == stage ? .allow : .cancel)
        }
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.scrollView.isScrollEnabled = false
        if let url = Bundle(for: Coordinator.self).url(forResource: "mobile-pet", withExtension: "html") {
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
        return web
    }

    static func appearanceScript(pet: Int, outfit: Quizgate_PetOutfit) -> String {
        let main = colorLiteral(outfit.mainColor)
        let belly = colorLiteral(outfit.bellyColor)
        return "window.PetApp && PetApp.setAppearance(\(pet),{head:\(outfit.head),face:\(outfit.face),neck:\(outfit.neck),hand:\(outfit.hand)}) && window.PetApp.setColors && PetApp.setColors(\(main),\(belly))"
    }

    private static func colorLiteral(_ color: String?) -> String {
        guard let color, !color.isEmpty else { return "null" }
        guard let data = try? JSONEncoder().encode(color),
              let literal = String(data: data, encoding: .utf8) else { return "null" }
        return literal
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        let call = Self.appearanceScript(pet: pet, outfit: outfit)
        if tick != context.coordinator.lastTick {
            context.coordinator.lastTick = tick
            if context.coordinator.loaded && ["idle", "wave", "jump", "dance", "spin", "sleep", "cover"].contains(motion) {
                web.evaluateJavaScript("PetApp.play('\(motion)')")
            }
        }
        guard call != context.coordinator.appearance else { return }
        context.coordinator.appearance = call
        if context.coordinator.loaded { web.evaluateJavaScript(call) }
    }
}
