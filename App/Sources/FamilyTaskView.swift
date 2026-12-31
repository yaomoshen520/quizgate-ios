import SwiftUI
import CryptoKit
import QuizGateKit

struct FamilyTaskView: View {
    @ObservedObject var model: AppModel
    @StateObject private var board = FamilyBoard()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.s4) {
                keyState
                if let note = board.note {
                    BannerView(text: note, tone: .warn)
                }
                if board.contracts.isEmpty { empty } else { contractList }
            }
            .padding(Theme.Space.s4)
            .frame(maxWidth: Theme.Layout.maxContentWidth)
        }
        .background(Theme.pageGradient)
        .navigationTitle("我的任务")
        .task { await board.refresh(model: model) }
        .refreshable { if !board.busy && !board.shooting { await board.refresh(model: model) } }
        .sheet(isPresented: $board.shooting) { ShootView(board: board, model: model) }
    }

    private var keyState: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s2) {
            Text(board.summary.title).font(.system(size: Theme.Text.control, weight: .bold))
            Text(board.summary.detail)
                .font(.system(size: Theme.Text.body))
                .foregroundColor(Theme.Palette.inkSoft)
        }
        .padding(Theme.Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(Theme.Palette.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).stroke(borderColor, lineWidth: 1))
    }

    private var borderColor: Color {
        switch board.summary.tone {
        case .ok: return Theme.Palette.okStroke
        case .wait: return Theme.Palette.warnStroke
        case .blocked: return Theme.Palette.dangerStroke
        }
    }

    private var empty: some View {
        Text("家长还没给你派任务。等他在家长端建一条，这里会自动出现。")
            .font(.system(size: Theme.Text.body))
            .foregroundColor(Theme.Palette.inkFaint)
            .padding(Theme.Space.s5)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(Theme.Palette.surfaceSunken))
    }

    private var contractList: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s3) {
            ForEach(board.contracts) { item in
                VStack(alignment: .leading, spacing: Theme.Space.s2) {
                    HStack {
                        Text("已通过 \(item.doneCount) / \(item.targetCount) 张")
                            .font(.system(size: Theme.Text.control, weight: .bold))
                        Spacer()
                        Text(item.stateLabel).font(.system(size: Theme.Text.label))
                            .foregroundColor(Theme.Palette.inkFaint)
                    }
                    if item.pendingCount > 0 {
                        Text("待验收 \(item.pendingCount) 张")
                            .font(.system(size: Theme.Text.label))
                    }
                    if let due = item.dueLabel {
                        Text(due).font(.system(size: Theme.Text.label))
                            .foregroundColor(item.dueSoon ? Theme.Palette.warn : Theme.Palette.inkSoft)
                    }
                    Button {
                        board.beginShoot(contractId: item.id)
                    } label: {
                        Text(item.buttonLabel)
                            .font(.system(size: Theme.Text.control, weight: .bold))
                            .foregroundColor(Theme.Palette.inkOnBrand)
                            .frame(maxWidth: .infinity)
                            .frame(height: Theme.Metric.controlHeight)
                    }
                    .buttonStyle(.plain)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.control)
                        .fill(item.canShoot ? AnyShapeStyle(Theme.primaryButton) : AnyShapeStyle(Theme.Palette.surfaceSunken)))
                    .disabled(!item.canShoot || board.busy)
                }
                .padding(Theme.Space.s4)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.card).fill(Theme.Palette.card))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card).stroke(Theme.Palette.cardStroke, lineWidth: 1))
            }
        }
    }
}

/// 一屏的账：钥匙状态、契约列表、交作业进度。放在这里而不是塞进 AppModel——
/// AppModel 已经 6 万字节，再往里加会把闸门那条路和这条混在一起改，风险不成比例。
@MainActor
final class FamilyBoard: ObservableObject {
    struct Item: Identifiable {
        var id: String
        var targetCount: Int
        var doneCount: Int
        var stateLabel: String
        var dueLabel: String?
        var dueSoon: Bool
        var nextSeq: Int
        var pendingCount: Int
        var active: Bool
        var canShoot: Bool { active && nextSeq > 0 && doneCount + pendingCount < targetCount }
        var buttonLabel: String {
            guard active else { return stateLabel }
            guard nextSeq > 0 else { return "暂时无法获取打卡序号，请刷新" }
            return canShoot ? "拍照交作业" : "等待家长验收"
        }
    }

    enum Tone { case ok, wait, blocked }

    struct Summary {
        var title: String
        var detail: String
        var tone: Tone
    }

    @Published var contracts: [Item] = []
    @Published var summary = Summary(title: "还没连接", detail: "回到这一屏会自动重试。", tone: .wait)
    @Published var note: String?
    @Published var busy = false
    @Published var shooting = false
    @Published var targetContract: String?

    // 已驳回和待验收的照片均占用过序号，只有服务端能给出下一张的序号。
    func nextSeq(contractId: String) -> Int? {
        contracts.first { $0.id == contractId && $0.canShoot }?.nextSeq
    }

    func beginShoot(contractId: String) {
        // 交作业必须有 CK：没有它连"这一版照片的密钥"都封不出去，服务端会直接拒收（缺 fk_ct）。
        guard collectionKeys[contractId] != nil else {
            note = "这台机还没拿到家庭密钥，拍不了。要家长在家长端把这台设备批准入网——批准之后回到这一屏会自动出现。"
            return
        }
        guard nextSeq(contractId: contractId) != nil else { return }
        note = nil
        targetContract = contractId
        shooting = true
    }

    private(set) var approvedToken: String?
    private(set) var collectionKeys: [String: SymmetricKey] = [:]

    func refresh(model: AppModel) async {
        approvedToken = nil
        collectionKeys.removeAll()
        contracts.removeAll()
        guard let api = model.api, let token = model.state.deviceToken else {
            summary = Summary(title: "这台机还没绑定", detail: "先在首页完成绑定，再回来看任务。", tone: .wait)
            return
        }
        do {
            var request = Quizgate_ListContractsRequest()
            request.includeFinished = false
            let reply = try await api.post("family/contract/list", token: token, request: request,
                                           reply: Quizgate_ListContractsReply.self)
            let status = try await FamilyPairing.refresh(api: api, token: token, store: DeviceKeyStore())
            guard model.state.deviceToken == token else { return }
            switch status {
            case let .waiting(code, fp):
                summary = Summary(title: "等待家长批准", detail: "配对码 \(code)  设备指纹 \(fp)", tone: .wait)
                return
            case let .available(key):
                approvedToken = token
                for contract in reply.contracts {
                    collectionKeys[contract.id] = FamilyPairing.collection(contract, family: key)
                }
            }
            contracts = reply.contracts.map(Self.item)
            summary = contracts.isEmpty
                ? Summary(title: "暂无待做的任务", detail: "家长建好任务后会自动出现在这里。", tone: .wait)
                : Summary(title: "已连上，共 \(contracts.count) 条", detail: "做完一条，家长那边会当场验收。", tone: .ok)
        } catch let error as ReportUnavailable {
            summary = Summary(title: "暂时连不上", detail: error.message, tone: .blocked)
        } catch {
            summary = Summary(title: "暂时连不上", detail: "\(error)", tone: .blocked)
        }
    }

    static func item(_ raw: Quizgate_Contract) -> Item {
        let due = raw.dueAtMs > 0 ? Self.dueText(raw.dueAtMs) : nil
        return Item(id: raw.id, targetCount: Int(raw.targetCount), doneCount: Int(raw.doneCount),
                    stateLabel: Self.stateText(raw.state), dueLabel: due?.0, dueSoon: due?.1 ?? false,
                    nextSeq: Int(raw.nextSeq), pendingCount: Int(raw.pendingCount), active: raw.state == "ACTIVE")
    }

    private static func stateText(_ raw: String) -> String {
        ["PENDING_CONDITION": "等家长补条件", "ACTIVE": "进行中", "AWAITING_FULFILLMENT": "等家长兑现",
         "FULFILLED": "已完成", "EXPIRED": "已过期", "CANCELLED": "已取消"][raw] ?? raw
    }

    private static func dueText(_ ms: Int64) -> (String, Bool) {
        let seconds = Double(ms - Int64(Date().timeIntervalSince1970 * 1000)) / 1000
        if seconds <= 0 { return ("已到期", true) }
        let hours = Int(seconds / 3600)
        if hours < 1 { return ("不到 1 小时到期", true) }
        if hours < 24 { return ("还有 \(hours) 小时", hours < 6) }
        return ("还有 \(hours / 24) 天", false)
    }
}

/// 取景 + 快门 + 交上去。相机的活全在 PhotoCapture 里，这里只管状态机。
private struct FamilyPreview: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

struct ShootView: View {
    @ObservedObject var board: FamilyBoard
    @ObservedObject var model: AppModel
    @State private var camera = PhotoCapture()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let preview = preview {
                FamilyPreview(view: preview).ignoresSafeArea()
            }
            VStack {
                Spacer()
                Button {
                    Task { await shoot() }
                } label: {
                    Text(board.busy ? "正在加密上传…" : "拍这张")
                        .font(.system(size: Theme.Text.control, weight: .bold))
                        .foregroundColor(Theme.Palette.inkOnBrand)
                        .frame(maxWidth: .infinity)
                        .frame(height: Theme.Metric.controlHeightLarge)
                        .background(RoundedRectangle(cornerRadius: Theme.Radius.control).fill(Theme.primaryButton))
                }
                .disabled(board.busy)
                .padding(Theme.Space.s4)
                if let note = board.note {
                    Text(note).foregroundColor(.white)
                }
                Button("先不交") { board.shooting = false }
                    .disabled(board.busy)
                    .font(.system(size: Theme.Text.control))
                    .foregroundColor(Theme.Palette.inkOnBrand)
                    .padding(.bottom, Theme.Space.s4)
            }
        }
        .interactiveDismissDisabled(board.busy)
        .task { preview = try? await camera.start() }
        .onDisappear { Task { await camera.stop() } }
    }

    @State private var preview: UIView?

    private func shoot() async {
        guard !board.busy else { return }
        let store = DeviceKeyStore()
        guard let contractId = board.targetContract, let api = model.api,
              let token = model.state.deviceToken, token == board.approvedToken, let ck = board.collectionKeys[contractId],
              let keys = store.load(), let deviceId = store.deviceId() else {
            board.note = "这台机的家庭钥匙还没落盘，先让家长批准入网。"
            return
        }
        guard let next = board.nextSeq(contractId: contractId) else {
            board.shooting = false
            board.note = "请刷新任务后再试。"
            return
        }
        board.busy = true
        defer { board.busy = false }
        do {
            let shot = try await camera.capture()
            guard let sealed = FamilyPhoto.seal(plaintext: shot.jpeg, width: shot.width, height: shot.height,
                                                capturedAtMs: shot.capturedAtMs, collectionKey: ck,
                                                contractId: contractId) else {
                board.note = "这张没加密成功，重拍一次。"
                return
            }
            guard model.state.deviceToken == token else {
                board.shooting = false
                await board.refresh(model: model)
                return
            }
            board.note = try await FamilySubmit.submit(sealed: sealed, contractId: contractId,
                                                      seq: next,
                                                      deviceId: deviceId, api: api, token: token, keys: keys)
            board.shooting = false
            await board.refresh(model: model)
        } catch let error as ReportUnavailable {
            // 另一台设备也可能刚提交，或请求已成功但回执丢失。先刷新再让用户决定，避免重拍自动占用新序号。
            board.shooting = false
            board.note = error.message
            await board.refresh(model: model)
        } catch FamilySubmit.Failure.rejected(let message) {
            board.shooting = false
            board.note = message
            await board.refresh(model: model)
        } catch {
            board.note = "没拍成，请重试。"
        }
    }
}
