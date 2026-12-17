import FamilyControls
import SwiftUI
import UserNotifications
import QuizGateKit

/// 一次性本机 setup。家长拿着孩子这台手机做完这四步，之后才回 Vue 后台调时长。
///
/// 为什么选 App 必须在这里做：FamilyActivitySelection 里的 token 是不透明的，
/// 不能转成 bundle id 传后端再传回来。家长在自己手机上选了也传不过来。
///
/// 2026-12-17 从"五张卡平铺"改成四屏 + 完成态（契约 §8）。判据是：家长做完一屏能说出
/// "还剩几屏"，而不是对着一屏卡片猜哪张先做。每一步都留「稍后设置」，不把人堵在某一屏。
struct SetupView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.horizontalSizeClass) private var horizontalSize

    private var wide: Bool { horizontalSize == .regular }

    /// 1…4 是四屏，5 是完成态。
    /// 不做"没做完不许进下一步"：家长常常是先看一遍要干什么再去弄账号，硬锁会把人堵在第一屏。
    @State private var step = 1

    private static let lastStep = 5

    var body: some View {
        ZStack {
            Theme.pageGradient.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.s4) {
                    header
                    switch step {
                    case 1: introCard
                    case 2: authorizationCard
                    case 3: selectionCard
                    case 4: promptCard
                    default: doneCard
                    }
                    if step < Self.lastStep { stepButtons }
                    if let banner = model.banner {
                        BannerView(text: banner, tone: .warn)
                    }
                }
                .padding(Theme.Space.s4)
                .readableColumn()
            }
        }
        .familyActivityPicker(isPresented: $model.showSelectionPicker, selection: $model.selection)
        .onChange(of: model.showSelectionPicker) { presented in
            // 选择器收起时才落盘：中途每勾一下就写一次会把 App Group 写爆。
            if !presented { model.saveSelection() }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s2) {
            Text("把这台设备交给家长")
                .font(.system(size: Theme.Text.title, weight: .bold))
                .foregroundStyle(Theme.Palette.ink)
            if step < Self.lastStep {
                Text("第 \(step) / 4 步")
                    .font(.system(size: Theme.Text.caption))
                    .foregroundStyle(Theme.Palette.inkFaint)
                // 进度条沿用首页倒计时那一档：胶囊 + brand_400→brand_600 横向渐变。
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.Palette.surfaceSunken)
                        Capsule()
                            .fill(LinearGradient(colors: [Theme.Palette.brand400, Theme.Palette.brand600],
                                                 startPoint: .leading, endPoint: .trailing))
                            .frame(width: geo.size.width * CGFloat(step) / 4)
                    }
                }
                .frame(height: Theme.Metric.progressHeight)
            }
        }
    }

    private var stepButtons: some View {
        HStack(spacing: Theme.Space.s3) {
            Button("稍后设置") { step += 1 }
                .frame(maxWidth: .infinity, minHeight: Theme.Metric.controlHeight)
                .buttonStyle(SecondaryButtonStyle())
            Button { step += 1 } label: {
                Text("下一步")
                    .frame(maxWidth: .infinity, minHeight: Theme.Metric.controlHeight)
            }
            .buttonStyle(PrimaryButtonStyle())
        }
    }

    /// 第一屏只做一件事：说清这套东西管什么、谁定规矩。这一屏不碰任何系统设置。
    private var introCard: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s4) {
            StepTitle(index: 1, text: "这台设备要怎么管", done: true)
            Text("到时间之后，这台设备上的 App 会被系统挡住；孩子答对一道题才放行。")
                .font(.system(size: Theme.Text.body))
                .foregroundStyle(Theme.Palette.inkSoft)
            Text("每天多长时间、哪些 App 归管，都在家长后台远程改，不用再来这台手机上做一次。")
                .font(.system(size: Theme.Text.label))
                .foregroundStyle(Theme.Palette.inkSoft)
            BannerView(text: "这一步不改任何东西，往下看才第一次动系统设置。", tone: .ok)
        }
        .card()
    }

    private var authorizationCard: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s4) {
            StepTitle(index: 2, text: "允许「学习闸门」管理屏幕使用时间",
                      done: model.state.authorization?.isApproved == true)
            Text("系统会弹出一个窗口，需要家长用自己的 Apple 账号批准。")
                .font(.system(size: Theme.Text.label))
                .foregroundStyle(Theme.Palette.inkSoft)
            // 退路写在界面上，不藏在系统里：授权类界面最怕家长以为"手机交出去了拿不回来"。
            Text("授权之后随时可以在系统的 设置 > 屏幕时间 里取消。")
                .font(.system(size: Theme.Text.label))
                .foregroundStyle(Theme.Palette.inkFaint)
            Button {
                Task { await model.requestAuthorization() }
            } label: {
                Text(model.state.authorization?.isApproved == true ? "已授权" : "去授权")
                    .frame(maxWidth: .infinity, minHeight: Theme.Metric.controlHeight)
            }
            .buttonStyle(PrimaryButtonStyle(disabled: model.busy))
            .disabled(model.busy)
            // 上面那个勾读的是扩展覆写后的账本，这一行才是主 App 当场问系统问到的。
            // 两格不一致，就说明卡的是「扩展看不到授权」而不是「没签」。
            Text(model.appAuthorizationNote)
                .font(.system(size: Theme.Text.label))
                .foregroundStyle(Theme.Palette.inkSoft)
        }
        .card()
        // 已经批过就别再问系统：这一格的 daemon 往返压在 @MainActor 上，
        // 而家长此刻正等着那张授权弹窗，多一次往返就多一次把它顶掉的机会。
        .task { if model.state.authorization?.isApproved != true { model.probeAuthorization() } }
    }

    private var selectionCard: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s4) {
            StepTitle(index: 3, text: "选出要管的 App", done: model.state.selectionData != nil)
            Text("到点以后，这台设备上的 App 会被系统一并挡住；答对一道题就自动解除。")
                .font(.system(size: Theme.Text.body))
                .foregroundStyle(Theme.Palette.inkSoft)
            Text("这里选的是家长要管的那批 App。当前这台机器上系统只认「全锁」这一种写法，"
                 + "所以清单先按家长的选择记账，等侧载通道能逐颗锁的时候再跟着收窄。")
                .font(.system(size: Theme.Text.label))
                .foregroundStyle(Theme.Palette.inkSoft)
            Button {
                model.showSelectionPicker = true
            } label: {
                Text(model.state.selectionData == nil ? "去选择" : "重新选择")
                    .frame(maxWidth: .infinity, minHeight: Theme.Metric.controlHeight)
            }
            .buttonStyle(PrimaryButtonStyle(disabled: model.state.authorization?.isApproved != true))
            .disabled(model.state.authorization?.isApproved != true)
            if model.state.authorization?.isApproved != true {
                Text("这一步要先把上一步的授权批下来。")
                    .font(.system(size: Theme.Text.caption))
                    .foregroundStyle(Theme.Palette.warn)
            }
        }
        .card()
    }

    private var promptCard: some View {
        let status = model.promptStatus
        let granted = status?.promptGranted == true
        return VStack(alignment: .leading, spacing: Theme.Space.s4) {
            StepTitle(index: 4, text: "到点之后怎么解开", done: granted)
            Text("盾牌只会把 App 挡住，不会替我们说「去答题」。这一项不开，孩子看到的就是一个打不开的图标，多半直接放弃，闸门就变成了纯粹的坏体验。")
                .font(.system(size: Theme.Text.label))
                .foregroundStyle(Theme.Palette.inkSoft)
            if status == .denied {
                // 被拒过一次之后，App 里再调 requestAuthorization 永远拿回 false，
                // 弹窗不会再出现。这一格里唯一有用的是那颗跳设置的按钮。
                Text("提醒被拒了，系统里不会再问第二次，只能去设置里手动打开。")
                    .font(.system(size: Theme.Text.label))
                    .foregroundStyle(Theme.Palette.warn)
                Button {
                    model.openPromptSettings()
                } label: {
                    Text("去系统设置")
                        .frame(maxWidth: .infinity, minHeight: Theme.Metric.controlHeight)
                }
                .buttonStyle(PrimaryButtonStyle())
            } else {
                Button {
                    Task { await model.enablePrompt() }
                } label: {
                    Text(granted ? "已开启" : "开启提醒")
                        .frame(maxWidth: .infinity, minHeight: Theme.Metric.controlHeight)
                }
                .buttonStyle(PrimaryButtonStyle(disabled: granted))
                .disabled(granted)
            }
        }
        .card()
    }

    /// 完成态：回显三行**当场量到的**事实，缺哪项标哪项。
    /// 不写"全部完成"——那是一句不看数据就能印出来的话。
    private var doneCard: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s4) {
            Text("太棒了，这台设备设好了")
                .font(.system(size: Theme.Text.title, weight: .bold))
                .foregroundStyle(Theme.Palette.ink)
            fact("屏幕使用时间授权",
                 ok: model.state.authorization?.isApproved == true,
                 yes: "已批准", no: "还没批，回到第 2 步")
            fact("要管的 App",
                 ok: model.state.selectionData != nil,
                 yes: "已选 \(model.selection.applicationTokens.count) 颗",
                 no: "一颗都没选，回到第 3 步")
            fact("答题提醒",
                 ok: model.promptStatus?.promptGranted == true,
                 yes: "已开启", no: "没开，孩子只会看到一个打不开的图标")
            if !model.state.deviceBound {
                Text("最后一步不在手机上：回首页把那六个字符抄进家长后台的「认领孩子手机」。")
                    .font(.system(size: Theme.Text.label))
                    .foregroundStyle(Theme.Palette.inkSoft)
            }
            Divider()
            shieldNote
        }
        .card()
    }

    private func fact(_ name: String, ok: Bool, yes: String, no: String) -> some View {
        HStack(spacing: Theme.Space.s3) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(ok ? Theme.Palette.ok : Theme.Palette.warn)
            Text(name)
                .font(.system(size: Theme.Text.body))
                .foregroundStyle(Theme.Palette.ink)
            Spacer()
            Text(ok ? yes : no)
                .font(.system(size: Theme.Text.label))
                .foregroundStyle(ok ? Theme.Palette.ok : Theme.Palette.warn)
        }
        .frame(minHeight: Theme.Metric.chipHeight)
    }

    /// 拦截只有一条腿：系统屏蔽（图标变灰、点开出现拦截页）。这一段不是编号步骤——
    /// 它不是一次性动作，而是每次判定之后都会被重写的现状，所以放在完成态下面当自检读数。
    private var shieldNote: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s4) {
            Text("本机自检")
                .font(.system(size: Theme.Text.body, weight: .bold))
                .foregroundStyle(Theme.Palette.ink)
            Text("勾上的 App 玩满时长之后，系统会把它挡住（图标变灰、点开出现拦截页），孩子答对一道题才放行。")
                .font(.system(size: Theme.Text.label))
                .foregroundStyle(Theme.Palette.inkSoft)
            let shieldSrc = model.state.shieldTokenSource ?? "?"
            Text("上次落盾：代号=\(shieldSrc) 写了\(model.state.shieldWroteApps.map(String.init) ?? "?") 回读\(model.state.shieldReadbackApps.map(String.init) ?? "?")")
                .font(.system(size: Theme.Text.label))
                .foregroundStyle(model.state.shieldApplied ? Theme.Palette.ok : Theme.Palette.warn)
            // 这颗按钮把"侧载签名"和"落盾形状"分开：按下会写一次「所有 App 上盾」，
            // 3 秒后自动解除。结论直接上报后台，不用连电脑读日志。
            Button {
                model.probeShieldSystemAcceptance()
            } label: {
                Text("验系统收不收（3 秒自动解除）")
                    .frame(maxWidth: .infinity, minHeight: Theme.Metric.controlHeight)
            }
            .buttonStyle(PrimaryButtonStyle(disabled: false))
        }
    }
}

struct StepTitle: View {
    let index: Int
    let text: String
    let done: Bool

    var body: some View {
        HStack(spacing: Theme.Space.s3) {
            Text(done ? "✓" : "\(index)")
                .font(.system(size: Theme.Text.label, weight: .bold))
                .foregroundStyle(done ? Theme.Palette.ok : Theme.Palette.inkOnBrand)
                .frame(width: Theme.Metric.stepBadge, height: Theme.Metric.stepBadge)
                .background(done ? Theme.Palette.okBg : Theme.Palette.brand500)
                .clipShape(Circle())
            Text(text)
                .font(.system(size: Theme.Text.control, weight: .bold))
                .foregroundStyle(Theme.Palette.ink)
            Spacer()
        }
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var disabled: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            // Android `Button.Primary` 是 17sp + `textStyle=bold`，不是 semibold。
            .font(.system(size: Theme.Text.control, weight: .bold))
            .foregroundStyle(Theme.Palette.inkOnBrand)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.control)
                    .fill(fill(pressed: configuration.isPressed))
            )
            .contentShape(Rectangle())
    }

    /// 常态是 brand_500 → brand_600 的纵向渐变（`bg_primary_button.xml` 里 angle=270 那一档），
    /// 按下换成 brand_600 纯色。禁用那档 Android 没有对应物，iOS 这边用 brand_300。
    private func fill(pressed: Bool) -> AnyShapeStyle {
        if disabled { return AnyShapeStyle(Theme.Palette.brand300) }
        if pressed { return AnyShapeStyle(Theme.Palette.brand600) }
        return AnyShapeStyle(Theme.primaryButton)
    }
}

/// 次级按钮。Android 侧没有独立档，这里全部取现成令牌：`brand_100` 底 + `brand_700` 字
/// + `radius_control`，不引入新颜色。它存在的唯一理由是让"一屏只有一颗主行动"能落地。
struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: Theme.Text.control, weight: .bold))
            .foregroundStyle(Theme.Palette.brand700)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.control)
                    .fill(configuration.isPressed ? Theme.Palette.brand200 : Theme.Palette.brand100)
            )
            .contentShape(Rectangle())
    }
}

struct BannerView: View {
    enum Tone { case ok, warn, danger }
    let text: String
    var tone: Tone = .warn

    var body: some View {
        Text(text)
            .font(.system(size: Theme.Text.label))
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.Space.s4)
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.control))
    }

    private var foreground: Color {
        switch tone {
        case .ok: return Theme.Palette.ok
        case .warn: return Theme.Palette.warn
        case .danger: return Theme.Palette.danger
        }
    }

    private var background: Color {
        switch tone {
        case .ok: return Theme.Palette.okBg
        case .warn: return Theme.Palette.warnBg
        case .danger: return Theme.Palette.dangerBg
        }
    }
}
