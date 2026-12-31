import SwiftUI
import QuizGateKit

/// 答题页。这页是闸门唯一的出口：答对才解盾，所以判分必须在服务端，
/// 客户端拿到的是「对不对 + 解析」，永远拿不到正确项下标（协议里就没有这个字段）。
struct QuizView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSize
    @State private var showEnlarge = false
    @State private var answerText = ""

    /// 和首页同一个判据：宽屏上题干和选项都收进限宽列，别拉成横幅。
    private var wide: Bool { horizontalSize == .regular }

    var body: some View {
        ZStack {
            Theme.pageGradient.ignoresSafeArea()
            if let question = model.question {
                content(question)
            }
            if model.answeredCorrect {
                successLayer
            }
        }
        .sheet(isPresented: $showEnlarge) { enlargeView }
    }

    /// 放大看勋章：等级积分徽章墙，孩子凑近看自己挣的成就。
    /// 2026-12-17 形象撤掉后这一屏换成勋章符号打头，"可放大看成就"这件事本身保留。
    private var enlargeView: some View {
        VStack(spacing: Theme.Space.s5) {
            Image(systemName: model.achievement?.latestBadge == nil ? "medal" : "crown.fill")
                .font(.system(size: 88))
                .foregroundStyle(Theme.Palette.brand500)
                .accessibilityHidden(true)
            if let ach = model.achievement {
                Text("Lv\(ach.level) \(ach.levelTitle) · \(ach.points) 积分")
                    .font(.system(size: Theme.Text.body, weight: .bold))
                    .foregroundStyle(Theme.Palette.ink)
                Text("徽章：" + (ach.badges.isEmpty ? "还没有，答对第一题点亮" : ach.badges.joined(separator: "、")))
                    .font(.system(size: Theme.Text.caption))
                    .foregroundStyle(Theme.Palette.inkSoft)
                    .multilineTextAlignment(.center)
            } else {
                Text("答对攒积分，升级戴皇冠、解锁勋章")
                    .font(.system(size: Theme.Text.body))
                    .foregroundStyle(Theme.Palette.inkSoft)
            }
            Button("关闭") { showEnlarge = false }
                .buttonStyle(PrimaryButtonStyle())
        }
        .padding(Theme.Space.s6)
    }

    /// 选项列数。宽屏两列、窄屏一列，和首页卡片同一个道理：
    /// 四个选项在 iPad 上竖成一列时，最后一个离题干有一屏远，孩子点它是靠记忆而不是靠读题。
    private var optionColumns: [GridItem] {
        if wide { return [GridItem(.adaptive(minimum: 280), spacing: Theme.Space.s4)] }
        return [GridItem(.flexible(), spacing: Theme.Space.s4)]
    }

    /// 主观题：自由文本输入 + 提交，服务端 AI 批改。参考答案孩子看不到，评语答完才回。
    private var subjectiveInput: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s3) {
            TextEditor(text: $answerText)
                .font(.system(size: Theme.Text.option))
                .foregroundStyle(Theme.Palette.ink)
                .frame(minHeight: 96)
                .padding(Theme.Space.s3)
                .background(Theme.Palette.card)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.control))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.control)
                        .strokeBorder(Theme.Palette.optionStroke, lineWidth: 1)
                )
                .disabled(model.busy || model.explanation != nil)
            Button {
                Task { await model.submitAnswer(text: answerText) }
            } label: {
                Text("提交答案")
                    .frame(maxWidth: .infinity, minHeight: Theme.Metric.controlHeight)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(model.busy || model.explanation != nil
                      || answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func content(_ question: Quizgate_Question) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.s4) {
                // 顶部一枚状态胶囊：这一屏**为什么存在**，孩子一眼要看到。
                // 句式跟拦截屏同一族（契约 §8 的「锁定中，剩余…」），别在这里再编第三种说法。
                HStack(spacing: Theme.Space.s2) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: Theme.Text.caption))
                        .foregroundStyle(Theme.Palette.brand600)
                    Text(model.dailyStatus == .stopped ? "今日娱乐时间已用完" :
                         "锁定中 · 答对 \(max(1, model.roundTotal - model.completedQuestions)) 题就放行")
                        .font(.system(size: Theme.Text.label))
                        .foregroundStyle(Theme.Palette.brand700)
                    Spacer(minLength: Theme.Space.s2)
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: Theme.Text.icon))
                            .foregroundStyle(Theme.Palette.inkFaint)
                    }
                    .frame(width: Theme.Metric.controlHeight, height: Theme.Metric.controlHeight)
                    .accessibilityLabel("关闭")
                }
                // 分段进度：答到第几题不用数，看填了几段。段数取本轮题数、上限 5，
                // 再多就会挤成一排虚线，反而读不出"进度"这件事。
                HStack(spacing: Theme.Space.s2) {
                    ForEach(0..<max(1, min(model.roundTotal, 5)), id: \.self) { step in
                        Capsule()
                            .fill(step < model.completedQuestions
                                  ? Theme.Palette.brand500 : Theme.Palette.surfaceSunken)
                            .frame(height: Theme.Metric.progressHeight)
                    }
                }
                .accessibilityHidden(true)
                HStack {
                    // 三枚标签在窄屏上会挤到「关闭」那颗按钮 off-screen，所以标签可截断、
                    // 按钮不可压缩：知识点名字长是常态，关闭入口消失了孩子就退不出这一屏。
                    Chip(text: label(question.subject))
                        .fixedSize(horizontal: true, vertical: false)
                    if question.grade > 0 {
                        Chip(text: "第 \(question.grade) 年级").fixedSize(horizontal: true, vertical: false)
                    }
                    if !question.knowledgePoint.isEmpty {
                        Chip(text: question.knowledgePoint)
                            .frame(maxWidth: wide ? Theme.Layout.chipMaxWide : Theme.Layout.chipMaxNarrow,
                                   alignment: .leading)
                    }
                    Spacer(minLength: Theme.Space.s2)
                }

                // 题干进 hero 卡：这一屏孩子唯一要读的就是它，压在页面底色上会和选项抢层级。
                Text(question.stem)
                    .font(.system(size: Theme.Text.stem, weight: .bold))
                    .foregroundStyle(Theme.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .heroCard()

                if question.type == .subjective {
                    subjectiveInput
                } else {
                    LazyVGrid(columns: optionColumns, alignment: .leading, spacing: Theme.Space.s4) {
                        ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                            OptionButton(letter: Self.letters[min(index, Self.letters.count - 1)],
                                         text: option, state: optionState(index)) {
                                Task { await model.submitAnswer(index: index) }
                            }
                            .disabled(model.busy || model.explanation != nil)
                        }
                    }
                }

                if model.busy && model.explanation == nil {
                    ProgressView().frame(maxWidth: .infinity, minHeight: Theme.Metric.controlHeight)
                }

                if let explanation = model.explanation {
                    VStack(alignment: .leading, spacing: Theme.Space.s2) {
                        Text("再想一步")
                            .font(.system(size: Theme.Text.label, weight: .bold))
                            .foregroundStyle(Theme.Palette.noteInk)
                        Text(explanation)
                            .font(.system(size: Theme.Text.body))
                            .foregroundStyle(Theme.Palette.noteInk)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.Space.s4)
                    .background(Theme.Palette.noteBg)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.note))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.note)
                            .strokeBorder(Theme.Palette.noteStroke, lineWidth: 1)
                    )

                    if question.type == .objective, Int64(question.questionID).map({ $0 > 0 }) == true {
                        ExplanationMedia(questionID: question.questionID)
                    }
                    Button {
                        Task { await model.loadQuestion() }
                    } label: {
                        // 「新题」两个字是承诺：答错之后屏幕上换掉的必须是另一道题，
                        // 而不是这一道再来一遍（旧服务端有过那条回退，现在客户端会重试抹平）。
                        Text("看一道新题")
                            .frame(maxWidth: .infinity, minHeight: Theme.Metric.controlHeight)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }

                if let banner = model.banner {
                    BannerView(text: banner, tone: .danger)
                }
            }
            .padding(Theme.Space.s4)
            .readableColumn()
            .onChange(of: model.question?.questionID) { _ in answerText = "" }
        }
    }

    /// 答对确认层：整屏铺满不透明，把题目收干净，只留「可以玩了」这一句。
    /// 和 Android 那版是同一个意图 —— 别让孩子在成功页上再点回题目。
    private var successLayer: some View {
        VStack(spacing: Theme.Space.s6) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: Theme.Text.successIcon))
                .foregroundStyle(Theme.Palette.ok)
            Text(model.decision.wantsShield ? "答对了" : Theme.Copy.quizSuccessTitle)
                .font(.system(size: Theme.Text.hero, weight: .bold))
                .foregroundStyle(Theme.Palette.ink)
            Text(model.decision.wantsShield ? "今天的娱乐时间已用完。" : "这一轮重新开始计时，去玩吧")
                .font(.system(size: Theme.Text.body))
                .foregroundStyle(Theme.Palette.inkSoft)
            // 答题养成：答对那一刻的即时反馈，和安卓答对页同一口径。离线本地判分没有成就，这一块不显示。
            if let ach = model.achievement {
                VStack(spacing: Theme.Space.s2) {
                    Text("+\(model.pointsEarned) 积分 · 连对 \(ach.currentStreak)")
                        .font(.system(size: Theme.Text.body, weight: .bold))
                        .foregroundStyle(Theme.Palette.ink)
                    Text(ach.pointsToNext > 0
                         ? "Lv\(ach.level) \(ach.levelTitle) · 距下一级还需 \(ach.pointsToNext) 积分"
                         : "Lv\(ach.level) \(ach.levelTitle) · 已满级")
                        .font(.system(size: Theme.Text.caption))
                        .foregroundStyle(Theme.Palette.inkSoft)
                    if !model.newBadges.isEmpty {
                        Text("新徽章：" + model.newBadges.joined(separator: "、"))
                            .font(.system(size: Theme.Text.caption, weight: .bold))
                            .foregroundStyle(Theme.Palette.brand700)
                    }
                }
            }
            // 一屏只留一颗主行动。「继续」是出口，「放大看勋章」是可选的成就感入口，
            // 两颗都用主按钮的渐变，孩子就分不清哪颗是该点的。
            Button {
                showEnlarge = true
            } label: {
                Text("放大看勋章")
                    .frame(maxWidth: .infinity, minHeight: Theme.Metric.controlHeight)
            }
            .buttonStyle(SecondaryButtonStyle())
            Button {
                model.question = nil
                dismiss()
            } label: {
                Text("继续")
                    .frame(maxWidth: .infinity, minHeight: Theme.Metric.controlHeightLarge)
            }
            .buttonStyle(PrimaryButtonStyle())
        }
        .padding(Theme.Space.s8)
        // 里层限宽、外层铺满：不这么写的话 iPad 上「答对了」三个字会横贯整屏，
        // 而渐变背景必须留在外层，不然两侧会露出页面底色。
        .frame(maxWidth: Theme.Layout.successColumnWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(colors: [Theme.Palette.card, Theme.Palette.successWash],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        )
    }

    /// 选项前缀用字母，不让孩子用"第几个"来记答案。
    private static let letters = ["A", "B", "C", "D", "E", "F"]

    /// 提交之后只标**孩子点的那一项**对还是错。
    /// 协议里没有"正确项下标"这个字段，所以这里**不许**把正确项点亮——
    /// 那等于把答案下发到客户端，"防抄"这一格就白设了。
    private func optionState(_ index: Int) -> OptionState {
        guard model.explanation != nil, index == model.pickedIndex else { return .idle }
        return model.answeredCorrect ? .right : .wrong
    }

    private func label(_ subject: Quizgate_Subject) -> String {
        switch subject {
        case .math: return "数学"
        case .chinese: return "语文"
        case .english: return "英语"
        default: return "题目"
        }
    }
}

struct Chip: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: Theme.Text.caption))
            .foregroundStyle(Theme.Palette.brand700)
            // 限了宽度就得截断，不能让知识点名字在两行里把标签撑成一块砖。
            .lineLimit(1)
            .padding(.horizontal, Theme.Space.s3)
            .frame(height: Theme.Metric.chipHeight)
            .background(Theme.Palette.brand100)
            .clipShape(Capsule())
    }
}

/// 选项的三种状态。没有"正确项"这一档——见 QuizView.optionState 的注释。
enum OptionState { case idle, right, wrong }

struct OptionButton: View {
    let letter: String
    let text: String
    let state: OptionState
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.s3) {
                Text(mark)
                    .font(.system(size: Theme.Text.label, weight: .bold))
                    .foregroundStyle(markInk)
                    .frame(width: Theme.Metric.stepBadge, height: Theme.Metric.stepBadge)
                    .background(markBack)
                    .clipShape(Circle())
                Text(text)
                    .font(.system(size: Theme.Text.option))
                    .foregroundStyle(state == .wrong ? Theme.Palette.inkSoft : Theme.Palette.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: Theme.Metric.controlHeight, alignment: .leading)
            .padding(.horizontal, Theme.Space.s4)
            .background(surface)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.control))
            .overlay(
                // 有结论的那一项描边加粗到 2pt：孩子扫一眼就知道自己刚点了哪个，
                // 不用靠颜色区分（色弱孩子占这一屏的全部受众里不可忽略的一小撮）。
                RoundedRectangle(cornerRadius: Theme.Radius.control)
                    .strokeBorder(stroke, lineWidth: state == .idle ? 1 : 2)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(letter) \(text)")
    }

    private var mark: String {
        switch state {
        case .idle: return letter
        case .right: return "✓"
        case .wrong: return "✕"
        }
    }

    private var markInk: Color {
        switch state {
        case .idle: return Theme.Palette.brand700
        case .right: return Theme.Palette.ok
        case .wrong: return Theme.Palette.danger
        }
    }

    private var markBack: Color {
        switch state {
        case .idle: return Theme.Palette.brand100
        case .right: return Theme.Palette.okBg
        case .wrong: return Theme.Palette.dangerBg
        }
    }

    private var surface: Color {
        switch state {
        case .idle: return Theme.Palette.card
        case .right: return Theme.Palette.okBg
        case .wrong: return Theme.Palette.dangerBg
        }
    }

    private var stroke: Color {
        switch state {
        case .idle: return Theme.Palette.optionStroke
        case .right: return Theme.Palette.okStroke
        case .wrong: return Theme.Palette.dangerStroke
        }
    }
}