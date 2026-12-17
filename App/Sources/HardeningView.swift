import SwiftUI
import QuizGateKit

/// 「严格模式」面板：四格系统级约束的开关。形状照竞品那张面板，
/// 但**每一行只写这台机器上真做得到的事**——做不到的宁可写明"只能知道"，
/// 不许挂一个拨杆让家长以为拦住了。
///
/// 四格全是 `Bool?`、零令牌，是这台侧载机上唯一被证实收得下的那一类写法
/// （带 ApplicationToken 的盾牌写 123/123 回读 nil）。所以这一屏比"选谁锁谁"更可能当场见效。
struct HardeningView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var options = HardeningWriter.Options.empty

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.s4) {
                    header
                    rows
                    statusCard
                }
                .padding(.horizontal, Theme.Space.s4)
                .padding(.bottom, Theme.Space.s8)
            }
            .background(Theme.pageGradient.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .onAppear { options = model.state.hardening ?? .empty }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s2) {
            Text("严格模式")
                .font(.system(size: Theme.Text.title, weight: .bold))
                .foregroundStyle(Theme.Palette.ink)
            Text("这四格改的是系统设置本身，不是「哪些 App 打不开」。答对题不会放开它们——只有回到这一屏关掉才会。")
                .font(.system(size: Theme.Text.label))
                .foregroundStyle(Theme.Palette.inkSoft)
        }
        .padding(.top, Theme.Space.s4)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s3) {
            row(symbol: "trash.slash",
                title: "禁止删除 App",
                note: "孩子长按图标看不到「删除 App」，巨魔/描述文件里的卸载也会灰掉。",
                warn: "开了之后你自己也卸不掉这枚 App：必须先进这一屏关掉。测试机上尤其注意。",
                isOn: $options.denyAppRemoval)
            row(symbol: "plus.app",
                title: "禁止安装新 App",
                note: "App Store 里的「获取」会变灰，也挡掉用 TestFlight / 描述文件装新包这条路。",
                isOn: $options.denyAppInstallation)
            row(symbol: "clock.badge.checkmark",
                title: "锁定系统时间",
                note: "做法是「必须用自动对时」：孩子改不了时间，也关不掉自动。改时间是本机最常见的绕道。",
                isOn: $options.requireAutomaticDateAndTime)
            row(symbol: "person.crop.circle.badge.xmark",
                title: "锁定账户设置",
                note: "挡住退出 Apple 账号——那正是关掉整台设备屏幕使用时间的入口。",
                isOn: $options.lockAccounts)
        }
        .card()
    }

    private func row(symbol: String, title: String, note: String,
                     warn: String? = nil, isOn: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s2) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s3) {
                Image(systemName: symbol)
                    .font(.system(size: Theme.Text.icon))
                    .foregroundStyle(isOn.wrappedValue ? Theme.Palette.brand500 : Theme.Palette.inkFaint)
                    .frame(width: 26)
                Text(title)
                    .font(.system(size: Theme.Text.body, weight: .bold))
                    .foregroundStyle(Theme.Palette.ink)
                Spacer(minLength: Theme.Space.s2)
                Toggle("", isOn: isOn)
                    .labelsHidden()
                    .tint(Theme.Palette.brand500)
            }
            Text(note)
                .font(.system(size: Theme.Text.caption))
                .foregroundStyle(Theme.Palette.inkSoft)
            if let warn {
                Text(warn)
                    .font(.system(size: Theme.Text.caption))
                    .foregroundStyle(Theme.Palette.danger)
            }
            Divider()
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s3) {
            Text(model.hardeningNote)
                .font(.system(size: Theme.Text.label))
                .foregroundStyle(Theme.Palette.inkSoft)
            // 写过几次必须上屏：没有这格，"拨了没写"和"写了没生效"在这一屏上长得一样。
            Text("已向系统写入 \(model.hardeningTicks) 次")
                .font(.system(size: Theme.Text.caption))
                .foregroundStyle(Theme.Palette.inkFaint)
            Button {
                model.applyHardening(options)
            } label: {
                Text(options.isOff ? "全部放开" : "应用到这台设备")
                    .frame(maxWidth: .infinity, minHeight: Theme.Metric.controlHeight)
            }
            .buttonStyle(PrimaryButtonStyle())
            Button("四格全部关掉") {
                options = .empty
                model.applyHardening(.empty)
            }
            .buttonStyle(SecondaryButtonStyle())
        }
        .card()
    }
}
