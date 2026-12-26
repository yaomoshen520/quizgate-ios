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
                if board.contracts.isEmpty { empty } else { contractList }
            }
            .padding(Theme.Space.s4)
            .frame(maxWidth: Theme.Layout.maxContentWidth)
        }
        .background(Theme.pageGradient)
        .navigationTitle("我的任务")
        .task {
            await board.refresh(model: model)
            while board.link != nil && !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
                await board.refresh(model: model)
            }
        }
        .sheet(isPresented: $board.shooting) { ShootView(board: board, model: model) }
    }

    private var keyState: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s2) {
            Text(board.summary.title).font(.system(size: Theme.Text.control, weight: .bold))
            // 码只在「设备设置」那一屏画一次（`HomeView` 里那张）。这一屏原先也画一张同样的，
            // 家长站在两屏之间就得先判断该扫哪一张——而这两张本来就是一串东西。
            // `board.link` 仍要留着：上面那个轮询靠它判断"还在等批准"，只是不再画出来。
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
                        Text("第 \(item.doneCount) / \(item.targetCount) 张")
                            .font(.system(size: Theme.Text.control, weight: .bold))
                        Spacer()
                        Text(item.stateLabel).font(.system(size: Theme.Text.label))
                            .foregroundColor(Theme.Palette.inkFaint)
                    }
                    if let due = item.dueLabel {
                        Text(due).font(.system(size: Theme.Text.label))
                            .foregroundColor(item.dueSoon ? Theme.Palette.warn : Theme.Palette.inkSoft)
                    }
                    // 不留这一行，孩子只能靠"按钮还亮着"判断要不要再拍——可那张其实已经交上去了，
                    // 服务端只会回"这一张已经交过了"。计数没动是因为验收还在家长手里，不是照片丢了。
                    if item.pendingCount > 0 {
                        Text("已交 \(item.pendingCount) 张，等家长验收").font(.system(size: Theme.Text.label))
                            .foregroundColor(Theme.Palette.inkSoft)
                    }
                    Button {
                        board.beginShoot(contractId: item.id)
                    } label: {
                        Text(item.canShoot ? "拍照交作业" : "这条已经做完了")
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
            if let note = board.note {
                Text(note).font(.system(size: Theme.Text.label))
                    .foregroundColor(Theme.Palette.noteInk)
                    .padding(Theme.Space.s3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.note).fill(Theme.Palette.noteBg))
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
        /// 下一条打卡的序号，**服务端给的**（`Contract.next_seq`）。这里绝不能自己拿 doneCount 推：
        /// doneCount 只在家长验收那一刻 +1，交出去还没判的那几张它一格不动 ⇒ 第二张照片必然
        /// 撞上服务端的"序号不对"（12-23 安卓真机量到的就是这个洞）。0＝服务端没给，那就不给拍。
        var nextSeq: Int
        /// 压在家长那边还没判的张数，同样只能服务端说：被驳回的那一条还占着序号，
        /// 拿 nextSeq - 1 - doneCount 减会把它也算成"还在路上"。
        var pendingCount: Int
        var stateLabel: String
        var dueLabel: String?
        var dueSoon: Bool
        var canShoot: Bool
    }

    enum Tone { case ok, wait, blocked }

    struct Summary {
        var title: String
        var detail: String
        var tone: Tone
    }

    @Published var contracts: [Item] = []
    @Published var link: String?
    @Published var summary = Summary(title: "还没连接", detail: "回到这一屏会自动重试。", tone: .wait)
    @Published var note: String?
    @Published var busy = false
    @Published var shooting = false
    @Published var targetContract: String?

    func nextSeq(contractId: String) -> Int {
        // 服务端说的数，原样传下去。这里一旦变成 doneCount + 1，第二张照片就必然被拒。
        contracts.first { $0.id == contractId }?.nextSeq ?? 0
    }

    func beginShoot(contractId: String) {
        // 交作业必须有 CK：没有它连"这一版照片的密钥"都封不出去，服务端会直接拒收（缺 fk_ct）。
        guard collectionKeys[contractId] != nil else {
            note = "这台机还没拿到家庭密钥，拍不了。要家长在家长端把这台设备批准入网——批准之后回到这一屏会自动出现。"
            return
        }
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
            link = nil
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
                link = code.isEmpty ? nil : "QG1-" + code + "-" + fp.replacingOccurrences(of: "-", with: "")
                summary = Summary(title: "等待家长批准",
                                  detail: "钥匙还等家长批。码只在「设备设置」那一屏，去那里给他扫。", tone: .wait)
                return
            case let .available(key):
                link = nil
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
            link = nil
            summary = Summary(title: "暂时连不上", detail: error.message, tone: .blocked)
        } catch {
            link = nil
            summary = Summary(title: "暂时连不上", detail: "\(error)", tone: .blocked)
        }
    }

    private static func item(_ raw: Quizgate_Contract) -> Item {
        let due = raw.dueAtMs > 0 ? Self.dueText(raw.dueAtMs) : nil
        return Item(id: raw.id, targetCount: Int(raw.targetCount), doneCount: Int(raw.doneCount),
                    nextSeq: Int(raw.nextSeq), pendingCount: Int(raw.pendingCount),
                    stateLabel: Self.stateText(raw.state), dueLabel: due?.0, dueSoon: due?.1 ?? false,
                    canShoot: Self.canShoot(raw))
    }

    /// 三格一起才算"还能拍"：进行中、服务端肯给序号、已验收+在路上的没凑满名额。
    /// 服务端有一道同口径的闸（`FamilyService.submitCheckin`），这一格只是让孩子不必拍完一趟
    /// 才吃到那句 400。两边的数都来自服务端那句回复，所以不会各推一套。
    private static func canShoot(_ raw: Quizgate_Contract) -> Bool {
        raw.state == "ACTIVE" && raw.nextSeq > 0 &&
            Int(raw.doneCount) + Int(raw.pendingCount) < Int(raw.targetCount)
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
                Button("先不交") { board.shooting = false }
                    .font(.system(size: Theme.Text.control))
                    .foregroundColor(Theme.Palette.inkOnBrand)
                    .padding(.bottom, Theme.Space.s4)
            }
        }
        .task { preview = try? await camera.start() }
        .onDisappear { Task { await camera.stop() } }
    }

    @State private var preview: UIView?

    private func shoot() async {
        let store = DeviceKeyStore()
        guard let contractId = board.targetContract, let api = model.api,
              let token = model.state.deviceToken, token == board.approvedToken, let ck = board.collectionKeys[contractId],
              let keys = store.load(), let deviceId = store.deviceId() else {
            board.note = "这台机的家庭钥匙还没落盘，先让家长批准入网。"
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
            board.note = try await FamilySubmit.submit(sealed: sealed, contractId: contractId,
                                                      seq: board.nextSeq(contractId: contractId),
                                                      deviceId: deviceId, api: api, token: token, keys: keys)
            board.shooting = false
            await board.refresh(model: model)
        } catch {
            board.note = "没拍成：\(error)"
        }
    }
}
