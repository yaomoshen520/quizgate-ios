import SwiftUI
import QuizGateKit
import SwiftProtobuf

struct PetRoom: View {
    var wardrobe: Bool = false
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var shop: Quizgate_PetStateReply?
    @State private var pet: Quizgate_PetId?
    @State private var draft = Quizgate_PetOutfit()
    @State private var working = false
    @State private var note = ""
    private let slots = ["head", "face", "neck", "hand"]
    private let titles = ["head": "头饰", "face": "脸饰", "neck": "颈饰", "hand": "手持物"]
    // 与 bundled renderer 的九色主色板一致；肚皮色只取现有副色板中的颜色。
    private let mainColors = ["#ff9a5c", "#ffb3c8", "#f5f0ff", "#ffffff", "#5fe3b3",
                              "#b388ff", "#5fc8ff", "#8a6a50", "#ffd166"]
    private let bellyColors = ["#fff5ec", "#ffe0ec", "#e8dcff", "#ffffff", "#dcfff0",
                               "#e8dcff", "#dcf2ff", "#f0e0d0", "#fff3d0"]

    var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.s4) {
                    if let shop {
                        Text("可用积分 \(shop.pointsLeft)").font(.title2.bold())
                        if let pet {
                            PetStage(pet: pet.rawValue, outfit: draft).frame(height: 240)
                        }
                        if !wardrobe {
                        Text("萌宠商店").font(.headline)
                        ForEach(shop.priceList, id: \.petID) { item in
                            HStack {
                                Button(item.label) { preview(item.petID, shop) }
                                Spacer()
                                if shop.ownedPetIds.contains(item.petID) {
                                    Button(item.petID == shop.activePetID ? "使用中" : "换上") {
                                        var req = Quizgate_SelectPetRequest()
                                        req.petID = item.petID
                                        Task { await send("pet-wear", req, reset: true) }
                                    }.disabled(item.petID == shop.activePetID)
                                } else {
                                    Button("兑换 · \(item.cost) 积分") {
                                        var req = Quizgate_RedeemPetRequest()
                                        req.petID = item.petID
                                        req.expectedCost = item.cost
                                        Task { await send("pet-redeem", req, reset: false) }
                                    }.disabled(shop.pointsLeft < item.cost)
                                }
                            }
                        }
                        }
                        if wardrobe {
                            ScrollView(.horizontal) {
                                HStack { ForEach(shop.priceList, id: \.petID) { item in Button(item.label) { preview(item.petID, shop) } } }
                            }
                        }
                        if wardrobe, let pet {
                            colorSection
                            Text("装扮槽位").font(.title2.bold())
                            ForEach(slots, id: \.self) { slot in
                                VStack(alignment: .leading) {
                                    Text(titles[slot] ?? slot).font(.headline)
                                    Button("卸下") { select(0, slot) }
                                    ForEach(shop.accessoryPrices.filter { $0.slot == slot }, id: \.accessoryID) { item in
                                        HStack {
                                            Button(item.label) { select(item.accessoryID, slot) }
                                            if current(slot) == item.accessoryID { Image(systemName: "checkmark") }
                                            Spacer()
                                            if !shop.ownedAccessoryIds.contains(item.accessoryID) {
                                                Button("兑换 · \(item.cost) 积分") {
                                                    var req = Quizgate_RedeemAccessoryRequest()
                                                    req.accessoryID = item.accessoryID
                                                    req.expectedCost = item.cost
                                                    Task { await send("pet-accessory-redeem", req, reset: false) }
                                                }.disabled(shop.pointsLeft < item.cost)
                                            }
                                        }
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading).card()
                            }
                            Button("保存装扮") {
                                var request = Quizgate_SavePetOutfitRequest()
                                request.petID = pet
                                request.outfit = draft
                                Task { await send("pet-outfit", request, reset: true) }
                            }.disabled(!shop.ownedPetIds.contains(pet) ||
                                slots.contains { current($0) != 0 && !shop.ownedAccessoryIds.contains(current($0)) })
                        }
                    }
                    if !note.isEmpty { Text(note).accessibilityLabel(note) }
                    if working { ProgressView() }
                    Button("刷新商城") { Task { await refresh() } }
                }.frame(maxWidth: .infinity, alignment: .leading).disabled(working).padding().readableColumn()
            }
            .background(Theme.Palette.petPage.ignoresSafeArea())
            .navigationTitle(wardrobe ? "试衣间" : "萌宠商店")
            .toolbar { Button("完成") { dismiss() } }
        .task { await refresh() }
        .onChange(of: model.state.deviceBound) { if !$0 { dismiss() } }
    }

    private var colorSection: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s3) {
            HStack {
                Text("肤色配色").font(.title2.bold())
                Spacer()
                Button("恢复默认") { resetColors() }.font(.subheadline)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.Space.s2) {
                    ForEach(mainColors.indices, id: \.self) { index in
                        let chosen = draft.mainColor == mainColors[index] && draft.bellyColor == bellyColors[index]
                        Button { selectColor(index) } label: {
                            Circle().fill(swatchColor(mainColors[index]))
                                .frame(width: 32, height: 32)
                                .overlay(Circle().stroke(chosen ? Theme.Palette.brand600 : Theme.Palette.cardStroke,
                                                          lineWidth: chosen ? 3 : 1))
                        }
                        .buttonStyle(.plain)
                        .frame(width: 44, height: 44)
                        .accessibilityLabel("肤色 \(index + 1)")
                        .accessibilityValue(chosen ? "已选择" : "")
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).card()
    }

    private func swatchColor(_ hex: String) -> Color {
        Color(hex: UInt32(String(hex.dropFirst()), radix: 16) ?? 0)
    }

    private func selectColor(_ index: Int) {
        draft.mainColor = mainColors[index]
        draft.bellyColor = bellyColors[index]
    }

    private func resetColors() {
        // optional string 的 absent 表示保留服务端旧值；显式空串才是恢复物种默认色。
        draft.mainColor = ""
        draft.bellyColor = ""
    }

    private func preview(_ id: Quizgate_PetId, _ state: Quizgate_PetStateReply) {
        pet = id
        var next = id == state.activePetID ? state.outfit : Quizgate_PetOutfit()
        if id != state.activePetID {
            // 生成出来的颜色是非可选 String，「没选过」和「显式清空」都是空串，这里按空串回落本机配色。
            next.mainColor = draft.mainColor.isEmpty ? (model.state.outfitMainColor ?? "") : draft.mainColor
            next.bellyColor = draft.bellyColor.isEmpty ? (model.state.outfitBellyColor ?? "") : draft.bellyColor
        }
        draft = next
    }
    private func select(_ id: Int32, _ slot: String) {
        switch slot { case "head": draft.head = id; case "face": draft.face = id
        case "neck": draft.neck = id; default: draft.hand = id }
    }
    private func current(_ slot: String) -> Int32 {
        switch slot { case "head": return draft.head; case "face": return draft.face
        case "neck": return draft.neck; default: return draft.hand }
    }
    private func refresh() async { await send("pet-shop", Quizgate_SelectPetRequest(), reset: true) }
    @MainActor private func send<T: Message>(_ path: String, _ request: T, reset: Bool) async {
        guard !working, model.state.deviceBound, let token = model.state.deviceToken, let api = model.api else { return }
        working = true
        defer { working = false }
        do {
            let result = try await api.post(path, token: token, request: request, reply: Quizgate_PetStateReply.self)
            guard model.state.deviceBound, token == model.state.deviceToken else { return }
            model.cacheOutfitColors(result.outfit)
            shop = result
            note = result.reason.isEmpty && path != "pet-shop" ? "已保存" : result.reason
            if reset || pet == nil {
                let chosen = result.ownedPetIds.contains(result.activePetID) ? result.activePetID : result.priceList.first?.petID
                if let chosen { preview(chosen, result) }
            }
        } catch { note = "未能确认服务器结果，请刷新商城查看余额和装扮。" }
    }
}
