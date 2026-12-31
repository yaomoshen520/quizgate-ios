import Foundation
import SwiftProtobuf

/// 设备令牌被服务端认定无效。重试一万次也不会好，只能重新 enroll。
/// 单独标出来而不是混在网络错误里：401 一直重试的现场表现是「看起来像网络很差」，
/// 这是最难查的一种失败。
public struct ReportUnavailable: Error, Equatable {
    public let message: String
    public let needsReenroll: Bool

    public init(message: String, needsReenroll: Bool = false) {
        self.message = message
        self.needsReenroll = needsReenroll
    }
}

/// 设备端网络出口。只走 protobuf —— 后端没有 JSON 层，发 JSON 只会拿到 415。
/// 契约与 Android ApiClient.kt 逐条对齐：路径前缀、两个头、超时、401/403 语义。
public final class QuizGateAPI {

    public static let contentType = "application/x-protobuf"
    public static let tokenHeader = "X-Quizgate-Token"

    /// 单条应答的字节上界。服务端最重的应答是题库回显，也远不到这个量级；
    /// 超过它只可能是连错了对象（网页、代理页、别人家的接口），别把整坨喂给 protobuf 解析器。
    public static let maxResponseBytes = 2_097_152

    private let base: String
    private let configuration: URLSessionConfiguration
    /// 会话是 `var`，不是 `let` —— 这是"给了网络权限必须杀进程才有网"那个毛病的正面解法。
    ///
    /// 国行设备第一次启动会问「无线数据」。家长点了"允许"之后，**已经建好的那枚
    /// URLSession 仍然按被拒时的策略走**（策略挂在会话与连接池上，不是挂在每次请求上），
    /// 于是现场看起来像"权限给了但没用，只能退出重开"。
    /// 重建会话等于把连接池和策略重新取一份，绝大多数情况下不用重启进程就能通。
    private var session: URLSession

    public init(base: String, configuration: URLSessionConfiguration = .default) {
        self.base = base.hasSuffix("/") ? String(base.dropLast()) : base
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 13
        configuration.waitsForConnectivity = false
        self.configuration = configuration
        self.session = URLSession(configuration: configuration)
    }

    /// 换网、以及「刚在设置里给完网络权限」之后调这一条。
    public func rebuildSession() {
        let old = session
        old.invalidateAndCancel()
        session = URLSession(configuration: configuration)
    }

    /// 主 App 用这条：正常等响应。
    public func post<Request: Message, Reply: Message>(
        _ path: String,
        token: String?,
        request: Request,
        reply: Reply.Type
    ) async throws -> Reply {
        let (data, response) = try await transmit(path, token: token, body: try request.serializedData())
        return try decode(data: data, response: response, path: path, reply: reply)
    }

    /// 补发队列用这条：payload 是入队时就已经序列化好的字节，重传时不再依赖生成代码的版本。
    /// 返回原始应答字节，由调用方按那条路径的回包自己判「这笔账落了没有」。
    public func postRaw(_ path: String, token: String?, body: Data) async throws -> Data {
        let (data, response) = try await transmit(path, token: token, body: body)
        return try checked(data: data, response: response, path: path)
    }

    /// extension 用这条：发出去，最多硬等 waitMs，不等响应体、不重试。
    ///
    /// 为什么这么憋屈：extension 的回调一返回，进程随时可能被结束，
    /// 异步请求还没发出去就没了。社区库的做法是发完 sleep 1 秒，这里照做。
    /// **所以凡是「必须确认服务端收到了」的上报，都不能走这条**，要进 Outbox 由主 App 补发。
    public func fireAndForget<Request: Message>(
        _ path: String,
        token: String?,
        request: Request,
        waitMs: Int = 1000
    ) {
        guard let urlRequest = try? makeRequest(path, token: token, body: try request.serializedData()) else {
            return
        }
        let group = DispatchGroup()
        group.enter()
        // 持有 task：不持有的话请求可能被 URLSession 生命周期提前收掉。
        let task = session.dataTask(with: urlRequest) { _, _, _ in group.leave() }
        task.resume()
        _ = group.wait(timeout: .now() + .milliseconds(waitMs))
    }

    /// 密文进出的两条路（`/api/{parent|device}/family/blob/{fileId}`）。
    ///
    /// 这一条**不能**复用 `postRaw`：上传回来的不是 protobuf 而是空体，下载回来的
    /// content-type 是 `application/octet-stream`——`checked()` 那三道闸会把它们判成
    /// "回的不是 protobuf"，于是照片永远传不上去。字节本身已经是 AEAD 输出，
    /// 再套一层信封只会白涨体积，所以服务端也是裸字节（FamilyBlobApi 为此单独开了一类）。
    public func putBlob(_ path: String, token: String?, body: Data) async throws {
        let (data, response) = try await transmit(path, token: token, body: body, method: "POST")
        let receipt = try decode(data: data, response: response, path: path, reply: Quizgate_UploadBlobReply.self)
        guard receipt.stored, receipt.writtenBytes == UInt64(body.count) else {
            throw ReportUnavailable(message: "照片上传回执与发送长度不符")
        }
    }

    public func getBlob(_ path: String, token: String?, maxBytes: Int) async throws -> Data {
        guard let url = URL(string: "\(base)/api/device/\(path)") else {
            throw ReportUnavailable(message: "后端地址非法：\(base)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        if let token, !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: Self.tokenHeader)
        }
        let (data, response) = try await session.data(for: request)
        try checkedStatus(data: data, response: response, path: path)
        guard data.count <= maxBytes else {
            throw ReportUnavailable(message: "\(path) 密文 \(data.count) 字节，超过登记时的 \(maxBytes)")
        }
        return data
    }

    // MARK: - 内部

    /// 这一类失败共同点：**请求可能原样发出去就能成**——不是服务端拒了，是链路/策略
    /// 在这一刻还没落到这个进程上。只有这一类才重试，且每次重试前先重建会话。
    /// 401/415/坏 protobuf 那些是另一种病，重试一次都会把日志刷成"看起来像网络很差"。
    private static let retryableURLCodes: Set<URLError.Code> = [
        .timedOut,                    // -1001
        .cannotFindHost,              // -1003
        .cannotConnectToHost,         // -1004
        .networkConnectionLost,       // -1005
        .dnsLookupFailed,             // -1006
        .notConnectedToInternet,      // -1009 国行「无线数据」被拒时就是这一枚
        .secureConnectionFailed,      // -1200
    ]

    /// 一次传输 = 最多三趟。第 2、3 趟之前重建会话，间隔 0.6s / 2.0s。
    /// 三趟是上限而不是循环到成功：心跳每 30 秒本来就会重来，这里无限重试只会把一次
    /// 真断网变成一屏看不完的日志。
    private func transmit(_ path: String, token: String?, body: Data, method: String = "POST") async throws
        -> (Data, URLResponse) {
        var lastError: Error?
        for attempt in 0..<3 {
            if attempt > 0 {
                rebuildSession()
                let back: Double = attempt == 1 ? 0.6 : 2.0
                try? await Task.sleep(nanoseconds: UInt64(back * 1_000_000_000))
            }
            do {
                let request = try makeRequest(path, token: token, body: body, method: method)
                return try await session.data(for: request)
            } catch {
                guard let code = (error as? URLError)?.code,
                      Self.retryableURLCodes.contains(code) else {
                    // 带上地址：ATS 拦下来时也是走这里，不写地址就没人想到是安全配置。
                    throw ReportUnavailable(message: "连不上 \(base)：\(describe(error))")
                }
                lastError = error
            }
        }
        throw ReportUnavailable(message: "连不上 \(base)：\(describe(lastError ?? URLError(.unknown)))")
    }

    /// 把传输错误翻成人话。-1009 单独一句：它在这台机上绝大多数时候不是"没网"，
    /// 是系统还没把「无线数据」放行给这个进程——而这一格在设置里，不在我们界面上。
    private func describe(_ error: Error) -> String {
        guard let url = error as? URLError else { return error.localizedDescription }
        if url.code == .notConnectedToInternet {
            return "系统还没放行这个进程的网络（国行设备在 设置 > 无线数据 里）。已重建会话重试三趟仍不通，回到这一屏会自动再试，不用退出重开"
        }
        return "\(url.localizedDescription)（code=\(url.code.rawValue)）"
    }

    private func makeRequest(_ path: String, token: String?, body: Data,
                             method: String = "POST") throws -> URLRequest {
        guard let url = URL(string: "\(base)/api/device/\(path)") else {
            throw ReportUnavailable(message: "后端地址非法：\(base)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        // 密文那两条路走 octet-stream：类级 consumes=application/x-protobuf 会把 GET 判成 415，
        // 这一格是接服务端 FamilyBlobApi 时真跑出来的，不是推断。
        if method != "GET" {
            request.setValue(path.contains("/blob/") ? "application/octet-stream" : Self.contentType, forHTTPHeaderField: "Content-Type")
        }
        request.setValue(Self.contentType, forHTTPHeaderField: "Accept")
        if let token, !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: Self.tokenHeader)
        }
        return request
    }

    /// 只判状态码，不判 content-type：密文那两条路的应答本来就不是 protobuf。
    private func checkedStatus(data: Data, response: URLResponse, path: String) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        switch status {
        case 200...299: return
        case 401, 403:
            throw ReportUnavailable(message: "\(path) 认定令牌无效（http=\(status)）", needsReenroll: true)
        default:
            throw ReportUnavailable(message: "\(path) 被拒（http=\(status)）")
        }
    }

    private func decode<Reply: Message>(data: Data, response: URLResponse,
                                        path: String, reply: Reply.Type) throws -> Reply {
        let bytes = try checked(data: data, response: response, path: path)
        do {
            return try reply.init(serializedBytes: bytes)
        } catch {
            throw ReportUnavailable(message: "\(path) 应答不是合法 protobuf：\(error.localizedDescription)")
        }
    }

    /// 状态码 → Content-Type → 大小上界，三关都过了才把字节交出去。
    /// post 和 postRaw 共用这一条：补发链路单独写一份校验，迟早会和主链路对不上。
    private func checked(data: Data, response: URLResponse, path: String) throws -> Data {
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? -1
        switch status {
        case 200...299:
            // 服务端每个应答都由 ProtobufHttp.reply 发出，一定带这个头。
            // 没带就说明我们连的根本不是它，内容再像 protobuf 也不能信。
            let mime = http?
                .value(forHTTPHeaderField: "Content-Type")?
                .split(separator: ";").first?
                .trimmingCharacters(in: .whitespaces)
            guard mime == Self.contentType else {
                throw ReportUnavailable(message: "\(path) 回的不是 protobuf（content-type=\(mime ?? "无")）")
            }
            guard data.count <= Self.maxResponseBytes else {
                throw ReportUnavailable(message: "\(path) 应答 \(data.count) 字节，超过 \(Self.maxResponseBytes) 上界")
            }
            return data
        case 400 where path == "family/checkin/create":
            let text = data.count <= 1024 && http?.mimeType == "text/plain"
                ? String(data: data, encoding: .utf8) : nil
            throw ReportUnavailable(message: text ?? "任务状态已变，请查看最新进度。")
        case 401, 403:
            throw ReportUnavailable(message: "\(path) 认定令牌无效（http=\(status)）", needsReenroll: true)
        default:
            throw ReportUnavailable(message: "\(path) 被拒（http=\(status)）")
        }
    }
}
