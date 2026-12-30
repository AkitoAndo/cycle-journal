import SwiftUI

struct TreowAppIcon: View {
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let ink = scheme == .dark
            ? Color(red:0.91,green:0.82,blue:0.68)
            : Color(red:0.31,green:0.22,blue:0.16)
        ink.frame(width:size,height:size)
            .mask {
                Image("CycleIcon").renderingMode(.original).resizable().scaledToFit()
                    .saturation(0).contrast(1.85).colorInvert()
                    .compositingGroup().luminanceToAlpha()
            }
            .accessibilityElement(children:.ignore)
            .accessibilityLabel("Treow")
    }
}

struct TreowBackdrop: View {
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var start = Date()
    var body: some View {
        TimelineView(.animation(minimumInterval:1.0/15,paused:reduce)){ context in
            let phase=reduce ? 0 : (1-cos(context.date.timeIntervalSince(start) * .pi/7))/2
            RadialGradient(colors:[Color(red:0.19,green:0.155,blue:0.115),Color(white:0.04)],
                           center:UnitPoint(x:0.32+0.24*phase,y:0.29+0.12*phase),
                           startRadius:0,endRadius:440)
        }.ignoresSafeArea().allowsHitTesting(false)
    }
}

@available(iOS 26.0,*)
enum Lesson: Int, CaseIterable {
    case diary, question, memo, reply
    var title: String { ["今日の出来事を残す","気になることを相談する","忘れたくないことをメモする","返事を送ってみましょう。"][rawValue] }
    var symbol: String { ["book.closed","bubble.left.and.bubble.right","note.text","arrowshape.turn.up.left"][rawValue] }
    var prompt: String { ["今日のことをひと言で。","同じ欄から相談してみましょう。","明日の予定をメモしてみましょう。","返事を送ってみましょう。"][rawValue] }
    var sample: String { ["今日は公園を散歩した。","散歩を続けるにはどうしたらいい？","明日の朝パンを買う","朝食のあとなら、少し歩けそう。"][rawValue] }
    var plan: [Lesson] {
        switch self {
        case .memo: [.memo,.diary,.question,.reply]
        case .question: [.question,.reply,.diary,.memo]
        default: [.diary,.memo,.question,.reply]
        }
    }
}

@available(iOS 26.0,*)
struct LessonProgress: View {
    let step: Int
    let exit: () -> Void
    var body: some View {
        HStack(spacing:16) {
            ProgressView(value:Double(step),total:6).tint(Color(red:0.91,green:0.77,blue:0.56))
                .scaleEffect(x:1,y:1.7)
            Text("\(step) / 6").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            if step < 6 {
                Button("スキップ",action:exit).font(.subheadline).frame(minHeight:44).accessibilityIdentifier("tourSkip")
            }
        }.frame(height:48).padding(.horizontal,22).animation(.easeOut(duration:0.3),value:step)
    }
}

@available(iOS 26.0,*)
struct WorkspaceTour: View {
    var replay = false
    let finish: () -> Void
    @State private var selected: Lesson?
    @State private var started = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    private let gold = Color(red:0.93,green:0.8,blue:0.61)
    var body: some View {
        Group {
            if started, let selected {
                JournalWorkspace(finishPractice:finish,replay:replay,plan:selected.plan,backToChoice:{started=false})
                    .transition(reduce ? .identity:.move(edge:.trailing))
            } else {
                VStack(spacing:0) {
                    LessonProgress(step:1,exit:finish)
                    ScrollView {
                        VStack(spacing:14) {
                            TreowAppIcon(size:92).padding(.top,34).padding(.bottom,8)
                            GuidedText(text:"何から試してみますか？").font(.title2.bold())
                            Text("ひとつ選ぶと、そこから練習できます。").font(.subheadline).foregroundStyle(.secondary).padding(.bottom,24)
                            ForEach([Lesson.diary,.memo,.question],id:\.self) { item in
                                option(item)
                            }
                        }.padding(.horizontal,22)
                    }.scrollBounceBehavior(.basedOnSize)
                    Text("練習中の内容は保存されません。").font(.footnote).foregroundStyle(.secondary).padding(.vertical,16)
                    Button {withAnimation(reduce ? nil:.snappy){started=true}} label:{
                        Text("次へ").font(.headline).frame(maxWidth:.infinity,minHeight:54)
                            .foregroundStyle(selected == nil ? Color.secondary:gold)
                            .glassEffect(.regular.tint(.black.opacity(0.35)).interactive(),in:.capsule)
                    }.disabled(selected == nil).accessibilityIdentifier("lessonNext").padding(.horizontal,22).padding(.bottom,12)
                }.background {TreowBackdrop()}.buttonStyle(.plain)
            }
        }.preferredColorScheme(.dark).environment(\.colorScheme,.dark)
    }
    private func option(_ item:Lesson) -> some View {
        let active = selected == item
        return Button {selected=item} label:{
            HStack(spacing:12) {
                Image(systemName:item.symbol).font(.title3).foregroundStyle(gold).frame(width:26)
                Text(item.title).font(.body.weight(.medium)).multilineTextAlignment(.leading)
                Spacer(minLength:0)
                Image(systemName:active ? "checkmark.circle.fill":"circle").foregroundStyle(active ? gold:.white.opacity(0.28))
            }.padding(.horizontal,16).padding(.vertical,12).frame(minHeight:68)
                .background(.white.opacity(active ? 0.09:0.045),in:.rect(cornerRadius:20))
                .overlay(RoundedRectangle(cornerRadius:20).strokeBorder(active ? gold:.white.opacity(0.12),lineWidth:active ? 1.5:1))
                .contentShape(Rectangle())
        }.accessibilityIdentifier("goal_\(item.rawValue)").accessibilityAddTraits(active ? .isSelected:[])
        .sensoryFeedback(.selection,trigger:active){_,new in new}
    }
}

/// Reveal grapheme clusters without splitting combining marks or emoji.
struct GuidedText: View {
    let text: String
    var delay = 0
    @State private var visible = ""
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private var line: AttributedString {
        if reduce || voiceOver {return AttributedString(text)}
        var rest = AttributedString(String(text.dropFirst(visible.count)))
        rest.foregroundColor = .clear
        return AttributedString(visible) + rest
    }

    var body: some View {
        Text(line)
        .accessibilityElement(children:.ignore).accessibilityLabel(text)
        .task(id:text) {
            visible = ""
            guard !reduce && !voiceOver else {return}
            do {
                try await Task.sleep(for:.milliseconds(delay))
                for character in text {
                    try Task.checkCancellation()
                    visible.append(character)
                    try await Task.sleep(for:.milliseconds(character == "、" ? 132 : 48))
                }
            } catch {return}
        }
    }
}
