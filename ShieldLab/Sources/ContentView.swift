import Combine
import DeviceActivity
import FamilyControls
import Foundation
import SwiftUI

@main
struct LabApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

/// demo 只答一个问题：**勾上的 App 到点能不能被锁住**，以及"哪一格写法能被系统收下"。
/// 没有界面设计、没有服务端、没有萌宠——屏幕上每一行都是读数。
struct ContentView: View {

    @State private var status = "还没授权"
    @State private var selection = FamilyActivitySelection()
    @State private var showPicker = false
    @State private var lines: [String] = Lab.log()
    @State private var armedNote = "定时没排"
    @State private var autoVariant = Lab.autoVariant()
    @State private var lastCmd = ""

    private static let variants: [String] = {
        var list = ["V1 一颗App", "V2 全部选中App", "V3 全拦不留名单",
                   "V4 全拦但留一颗", "V5 两格一起写", "V6 写空集合不写nil",
                   "V7 按已选类别锁", "V8 具名store写一颗"]
        return list
    }()
    private let labTag = "本机装的哪一版 " + Lab.buildTag
    private static let activity = DeviceActivityName("lab.cycle")
    private static let threshold = DeviceActivityEvent.Name("lab.t5")

    var body: some View {
        NavigationView {
            List {
                Section("1 授权") {
                    Text(status)
                    Button("申请屏幕使用时间授权") { askAuth() }
                    Text("扩展侧授权状态由扩展自己写，这里看不到；到点后看下面的日志有没有\"" + autoVariant + "\"那行。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("2 选 App") {
                    Button(selection.applicationTokens.isEmpty ? "去选择要管的 App" : "重新选择（已选 \(selection.applicationTokens.count) 颗）") {
                        showPicker = true
                    }
                    Button("清除已选") {
                        selection = FamilyActivitySelection()
                        Lab.defaults?.removeObject(forKey: "selection")
                        Lab.sync()
                        Lab.record("手动清除已选 App")
                        refresh()
                    }
                }

                Section("3 手动逐个变体（写完 25 秒自动解除）") {
                    ForEach(Self.variants, id: \.self) { name in
                        Button(name) { fire(name) }
                            .disabled(Lab.needsAppTokens(name) && selection.applicationTokens.isEmpty)
                            .disabled(name == "V7 按已选类别锁" && selection.categoryTokens.isEmpty)
                    }
                    Button("立刻解除全部盾牌") { Lab.clear(); refresh() }
                }

                Section("4 定时 5 分钟到点自动锁（主 App 被划掉也要成立）") {
                    Picker("到点用哪一格写法", selection: $autoVariant) {
                        ForEach(Self.variants, id: \.self) { Text($0).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .onChange(of: autoVariant) { next in
                        Lab.setAutoVariant(next)
                        Lab.record("定时落盾写法改为 " + next)
                    }
                    Button("排 5 分钟定时") { arm() }
                    Button("停掉定时") {
                        DeviceActivityCenter().stopMonitoring([Self.activity])
                        Lab.record("手动停止定时")
                        armedNote = "定时已停"
                        refresh()
                    }
                    Text(armedNote)
                }

                Section(labTag) {
                    Text("上面这串就是 CI 判「哪一版编进了包」用的同一串，两边对得上才说明手里这枚是新版。")
                        .font(.caption2).foregroundStyle(.secondary)
                }

                Section("读数（这份日志在 App Group 里，扩展写的也在里面）") {
                    ForEach(lines.reversed().prefix(40), id: \.self) { Text($0).font(.system(.caption, design: .monospaced)) }
                    Button("刷新") { refresh() }
                }
            }
            .navigationTitle("ShieldLab")
            .onAppear {
                refresh()
                restore()
            }
            .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in pump() }
            .familyActivityPicker(isPresented: $showPicker, selection: $selection)
            .onChange(of: selection) { next in
                Lab.save(next)
                Lab.record("选完 App apps=" + String(next.applicationTokens.count)
                           + " cats=" + String(next.categoryTokens.count)
                           + " web=" + String(next.webDomainTokens.count))
                refresh()
            }
        }
    }

    private func askAuth() {
        Task {
            do {
                try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
                await MainActor.run {
                    status = "本进程核实：" + String(describing: AuthorizationCenter.shared.authorizationStatus)
                    Lab.record("主 App 申请授权 " + status)
                }
            } catch {
                await MainActor.run {
                    status = "申请失败：" + error.localizedDescription
                    Lab.record("主 App 申请授权失败 " + error.localizedDescription)
                }
            }
        }
    }

    private func fire(_ name: String) {
        let outcome = Lab.apply(name, selection: selection)
        lines = Lab.log()
        Lab.record("手动 " + outcome.line + "（25 秒后自动解除）")
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) {
            Lab.clear()
            lines = Lab.log()
        }
    }

    private func arm() {
        // 只勾了类别、没勾单 App 也要能排——V7 写的是类别那一格，不碰 applications。
        guard !selection.applicationTokens.isEmpty || !selection.categoryTokens.isEmpty else {
            Lab.record("排定时失败：App 和类别都还没选")
            refresh()
            return
        }
        let center = DeviceActivityCenter()
        center.stopMonitoring([Self.activity])

        let start = Date().addingTimeInterval(5)
        let cal = Calendar.current
        // A/B 的刀：区间形状逐字照抄生产那条今天真的被系统上过表的写法——
        // 起点只给时分秒，终点固定写成当天 23:59（生产那边窗口约 20 小时，lab 原来是起点+60 分钟）。
        let end = cal.date(bySettingHour: 23, minute: 59, second: 0, of: start)
            ?? start.addingTimeInterval(60 * 60)
        let schedule = DeviceActivitySchedule(
            intervalStart: cal.dateComponents([.hour, .minute, .second], from: start),
            intervalEnd: DateComponents(hour: 23, minute: 59),
            repeats: false)

        let event = DeviceActivityEvent(applications: selection.applicationTokens,
                                        categories: selection.categoryTokens,
                                        webDomains: selection.webDomainTokens,
                                        threshold: DateComponents(minute: 5))
        do {
            try center.startMonitoring(Self.activity, during: schedule, events: [Self.threshold: event])
            armedNote = "已排：5 分钟阈值，区间到 " + end.formatted(date: .omitted, time: .standard)
            Lab.record("排定时成功 armed=" + String(center.activities.contains(Self.activity)))
        } catch {
            armedNote = "排定时失败：" + error.localizedDescription
            Lab.record("排定时失败 " + error.localizedDescription)
        }
        refresh()
    }

    private func refresh() {
        lines = Lab.log()
        status = "本进程核实：" + String(describing: AuthorizationCenter.shared.authorizationStatus)
    }

    /// 冷启动时 `selection` 是全新空对象，而扩展读的是共享格里那份——
    /// 不读回来就会看见"一颗 App 都没选"的假象（V1/V2/V7 全灰），与盘上的令牌无关。
    private func restore() {
        guard let s = Lab.load() else {
            Lab.record("开屏恢复：共享格里没有已选")
            return
        }
        selection = s
        Lab.record("开屏恢复已选 apps=" + String(s.applicationTokens.count)
            + " 类别=" + String(s.categoryTokens.count)
            + " 域名=" + String(s.webDomainTokens.count))
    }

    private func pump() {
        guard let text = Lab.commandText(), text != lastCmd else { return }
        lastCmd = text
        Lab.record("收到命令 [" + text.replacingOccurrences(of: "\n", with: " ; ") + "]")
        for raw in text.split(whereSeparator: { $0 == "\n" || $0 == ";" }) {
            run(String(raw).trimmingCharacters(in: .whitespaces))
        }
        refresh()
    }

    private func run(_ cmd: String) {
        let parts = cmd.split(separator: " ").map(String.init)
        guard let verb = parts.first else { return }
        func variant(_ token: String) -> String? {
            Self.variants.first { $0.hasPrefix(token) }
        }
        switch verb {
        case "dial":
            guard parts.count > 1, let hit = variant(parts[1]) else {
                Lab.record("命令 dial 没有那一格 " + (parts.count > 1 ? parts[1] : "（缺参数）"))
                return
            }
            autoVariant = hit
            Lab.setAutoVariant(hit)
            Lab.record("定时落盾写法改为 " + hit)
        case "arm":
            arm()
        case "stop":
            DeviceActivityCenter().stopMonitoring([Self.activity])
            Lab.record("远程停掉定时")
            armedNote = "定时已停"
        case "press":
            guard parts.count > 1, let hit = variant(parts[1]) else {
                Lab.record("命令 press 没有那一格 " + (parts.count > 1 ? parts[1] : "（缺参数）"))
                return
            }
            fire(hit)
        case "clear":
            Lab.clear()
            refresh()
        case "reload":
            restore()
        case "status":
            Lab.record("状态 apps=" + String(selection.applicationTokens.count)
                + " 类别=" + String(selection.categoryTokens.count)
                + " 拨档=" + Lab.autoVariant() + " " + status)
        default:
            Lab.record("不认识的命令 " + cmd)
        }
    }
}
