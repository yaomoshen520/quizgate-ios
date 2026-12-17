import Foundation
import QuizGateKit

/// 远程即时控制的 SSE 接收端。和安卓 RemoteCommandStream 同一口径：一台设备一条共享长连接，
/// 事件带类型，按类型分发（应用层多路复用）。收到 command/quiz-now 就取题弹答题页。
///
/// iOS 平台天花板：主 App 被划掉就死，这条连接只在 App 活着时收得到命令。
/// 后台常驻要放进某枚扩展进程再信号唤醒，但系统不允许扩展随意拉起已划掉的 App——那是后续单独攻坚。
///
/// 做成 @MainActor：读流是 async（逐行 suspend，不阻塞主线程），命令回调直接落在主 actor 上取题。
/// 令牌从 StateStore 读（线程安全的 App Group 快照），不碰主 App 的 @Published 状态。
@MainActor
final class RemoteCommandStream {
    private var task: Task<Void, Never>?
    private let onQuizNow: (String) async -> Void

    private let onRuleChange: () async -> Void
    private var lastCommand: Int64 = 0

    init(onQuizNow: @escaping (String) async -> Void, onRuleChange: @escaping () async -> Void) {
        self.onQuizNow = onQuizNow
        self.onRuleChange = onRuleChange
    }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in await self?.loop() }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// 回到前台时调这一条：退避最长 30 秒，家长在设置里点完"允许"再切回来，
    /// 不该还要等这半分钟、更不该要他杀掉重开。
    func restart() {
        stop()
        start()
    }

    private func loop() async {
        var backoff: UInt64 = 1_000_000_000
        while !Task.isCancelled {
            // 没登记/没令牌就连了也是 401，空等别刷服务端。
            guard case .ok(let state) = StateStore.load(),
                  let token = state.deviceToken, !token.isEmpty,
                  let base = AppGroup.apiBase else {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                continue
            }
            do {
                try await connect(base: base, token: token)
                backoff = 1_000_000_000
            } catch {
                if !Task.isCancelled {
                    DiagLog.record("remote", "SSE 断开：\(error.localizedDescription)，\(backoff / 1_000_000_000)s 后重连", level: .warn)
                }
            }
            if Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: backoff)
            backoff = min(backoff * 2, 30_000_000_000)
        }
    }

    private func connect(base: String, token: String) async throws {
        guard let url = URL(string: base + "/api/device/events") else { return }
        var request = URLRequest(url: url)
        request.setValue(token, forHTTPHeaderField: "X-Quizgate-Token")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        // 刻意不用 `URLSession.shared`：那枚会话是**进程级单例**，第一次用时就把
        // 当时的网络策略绑上了。第一次启动正卡在「无线数据」没给的那一刻，
        // 之后无论家长在设置里怎么放行，这条长连接都还挂在被拒的那份会话上——
        // 现场读起来就是"给了权限也没用，必须杀掉进程重开"。
        // 每次 connect 自己建一枚、退出时作废，策略就是每趟重连现取的新值。
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 7 * 24 * 3600
        // 唯一一处开 waitsForConnectivity：这一条是常驻流，等得起；
        // 心跳那几发是短请求，等反而会把「现在到底通不通」糊掉，所以那边保持 false。
        config.waitsForConnectivity = true
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        DiagLog.record("remote", "SSE 通道已连接")
        var eventType = ""
        var data = ""
        var buffer = Data()
        for try await byte in bytes {
            if Task.isCancelled { break }
            guard byte == 10 else {
                if buffer.count >= 8192 { throw URLError(.dataLengthExceedsMaximum) }
                buffer.append(byte)
                continue
            }
            if buffer.last == 13 { buffer.removeLast() }
            guard let line = String(data: buffer, encoding: .utf8) else { throw URLError(.cannotDecodeContentData) }
            buffer.removeAll(keepingCapacity: true)
            if line.hasPrefix("event:") {
                eventType = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("data:") {
                data += line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if data.utf8.count > 8192 { throw URLError(.dataLengthExceedsMaximum) }
            } else if line.isEmpty {
                if !data.isEmpty { await dispatch(eventType: eventType, data: data) }
                eventType = ""
                data = ""
            }
        }
    }

    func dispatch(eventType: String, data: String) async {
        if eventType == "rule-change" {
            await onRuleChange()
            return
        }
        guard eventType == "command",
              let object = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any],
              object["kind"] as? String == "quiz-now" else { return }
        // Java sends long identifiers as decimal strings to preserve precision in clients.
        let raw = (object["id"] as? String) ?? (object["id"] as? NSNumber)?.stringValue ?? ""
        guard let id = Int64(raw), id > lastCommand, String(id) == raw else { return }
        lastCommand = id
        let trace = "cmd-" + raw
        DiagLog.record("remote", "收到远程命令：quiz-now", trace: trace)
        await onQuizNow(trace)
    }
}