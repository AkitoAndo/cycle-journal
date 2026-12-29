import SwiftUI

struct TreowAppIcon: View {
    let size: CGFloat
    var body: some View {
        Image("CycleIcon").renderingMode(.original).resizable().scaledToFit()
            .frame(width:size,height:size)
            .clipShape(RoundedRectangle(cornerRadius:size * 0.225,style:.continuous))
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
struct WorkspaceTour: View {
    @State private var page=0
    @State private var sent=false
    @State private var memo=false
    @State private var quoted=false
    @State private var reviewing=false
    @Environment(\.accessibilityReduceMotion) private var reduce
    let finish: () -> Void
    private let gold=Color(red:0.94,green:0.78,blue:0.55)
    private let titles=["思いついたまま、書く","そのまま、相談する","あとから、振り返る"]
    private let captions=[
        "書いた内容をもとに、日記とメモを自動で分けます。保存先はあとから変えられます。",
        "同じ入力欄に質問を書くと、AIが答えます。返信の一部を引用して、話を続けられます。",
        "下の時計をタップすると、日記・メモ・相談を日付ごとに読み返せます。"
    ]
    private let walk="川沿いを歩いて、気分転換。"
    private let question="散歩を続けるにはどうしたらいい？"
    private var motion:Animation? {reduce ? nil:.easeInOut(duration:0.25)}
    var body:some View {
        VStack(spacing:0){
            HStack {
                TreowAppIcon(size:44)
                Spacer()
                Button("スキップ",action:finish).font(.subheadline).foregroundStyle(.white.opacity(0.72))
                    .frame(minHeight:44).accessibilityIdentifier("tourSkip")
            }.padding(.horizontal,24).padding(.top,10)
            TabView(selection:$page){
                ForEach(0..<3,id:\.self){ index in
                    GeometryReader { geo in
                        ScrollView {
                            VStack(alignment:.leading,spacing:16){
                                Text(titles[index]).font(.title.bold()).minimumScaleFactor(0.85).accessibilityAddTraits(.isHeader)
                                Text(captions[index]).font(.body).lineSpacing(5).foregroundStyle(.white.opacity(0.76))
                                Spacer(minLength:10)
                                VStack(alignment:.leading,spacing:16){
                                    switch index {
                                    case 0: writing
                                    case 1: conversation
                                    default: history
                                    }
                                }.frame(maxWidth:.infinity,alignment:.leading)
                                .padding(18)
                                .background(.black.opacity(0.32),in:.rect(cornerRadius:28))
                                .overlay(RoundedRectangle(cornerRadius:28).strokeBorder(.white.opacity(0.11)))
                                Spacer(minLength:8)
                            }.padding(.horizontal,24).padding(.top,geo.size.height>530 ? 56:22)
                            .frame(minHeight:geo.size.height,alignment:.top)
                        }.scrollBounceBehavior(.basedOnSize)
                    }.tag(index)
                }
            }.tabViewStyle(.page(indexDisplayMode:.never))
            HStack(spacing:7){
                ForEach(0..<3,id:\.self){i in
                    Capsule().fill(i==page ? gold:.white.opacity(0.24)).frame(width:i==page ? 20:5,height:5)
                }
            }.accessibilityHidden(true).padding(.vertical,16)
            HStack {
                if page>0 {
                    Button {withAnimation(motion){page-=1}} label:{
                        Image(systemName:"chevron.left").frame(width:52,height:52).glassEffect()
                    }.accessibilityLabel("戻る")
                }
                Spacer()
                Button {
                    if page==2 {finish()} else {withAnimation(motion){page+=1}}
                } label:{
                    HStack(spacing:14){
                        Text(page==2 ? "はじめる":"次へ")
                        Image(systemName:"arrow.right").foregroundStyle(gold)
                    }.font(.headline).padding(.horizontal,24).frame(height:52)
                    .glassEffect(.regular.interactive(),in:.capsule)
                }.accessibilityIdentifier("tourNext")
            }.padding(.horizontal,24).padding(.bottom,16)
        }.buttonStyle(.plain).foregroundStyle(.white).tint(gold)
        .background {TreowBackdrop()}.environment(\.colorScheme,.dark).preferredColorScheme(.dark)
    }
    private func bubble(_ text:String)->some View {
        Text(text).font(.subheadline).lineSpacing(4).padding(14)
            .background(.white.opacity(0.085),in:.rect(cornerRadius:20))
            .padding(.leading,22).frame(maxWidth:.infinity,alignment:.trailing)
    }
    private func hint(_ text:String)->some View {
        Text(text).font(.footnote).foregroundStyle(.white.opacity(0.68)).fixedSize(horizontal:false,vertical:true)
    }
    @ViewBuilder private var writing:some View {
        if sent {
            bubble(walk)
            Menu {
                Button("日記",systemImage:"book.closed"){memo=false}
                Button("メモ",systemImage:"note.text"){memo=true}
            } label:{
                HStack {
                    Image(systemName:memo ? "note.text":"book.closed")
                    Text(memo ? "メモ":"日記")
                    Image(systemName:"chevron.down").font(.caption)
                }.foregroundStyle(gold).frame(minHeight:44)
            }.accessibilityIdentifier("tourCategory")
            hint("保存先をタップしてみましょう。")
        } else {
            hint("この例は保存されません。")
            Button {withAnimation(motion){sent=true}} label:{
                HStack(spacing:10){
                    Image(systemName:"plus").foregroundStyle(.secondary)
                    Text(walk).font(.subheadline).lineSpacing(4).multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
                    Image(systemName:"arrow.up").foregroundStyle(gold).frame(width:38,height:38).background(.black.opacity(0.6),in:.circle)
                }.padding(12).glassEffect(.regular.interactive(),in:.rect(cornerRadius:26))
            }.accessibilityLabel("例文を送信").accessibilityIdentifier("tourSend")
            hint("例文の矢印をタップしてみましょう。")
        }
    }
    @ViewBuilder private var conversation:some View {
        bubble(question)
        Text("歩いていて、また味わいたいと思ったのはどんな瞬間でしたか？").lineSpacing(4)
        if quoted {
            Text("「また味わいたい」朝の風を感じたときかな。").font(.subheadline).padding(14)
                .frame(maxWidth:.infinity,alignment:.leading).glassEffect(.regular,in:.rect(cornerRadius:22))
        } else {
            HStack {
                hint("引用ボタンをタップしてみましょう。")
                Spacer()
                Button {withAnimation(motion){quoted=true}} label:{
                    Image(systemName:"quote.bubble").foregroundStyle(gold).frame(width:44,height:44).glassEffect()
                }.accessibilityLabel("引用").accessibilityIdentifier("tourQuote")
            }
        }
    }
    private func row(_ icon:String,_ text:String)->some View {
        HStack(spacing:12){Image(systemName:icon).frame(width:22).foregroundStyle(.secondary);Text(text).font(.subheadline).fixedSize(horizontal:false,vertical:true)}
    }
    @ViewBuilder private var history:some View {
        if reviewing {
            hint("今日")
            row("bubble.left.and.bubble.right",question)
            row("note.text","明日、図書館に本を返す")
            Divider()
            hint("昨日")
            row(memo ? "note.text":"book.closed",walk)
        } else {
            bubble("明日、図書館に本を返す")
            hint("時計をタップしてみましょう。")
        }
        HStack {
            Spacer()
            Image(systemName:"square.and.pencil").foregroundStyle(.secondary)
            Spacer()
            Button {withAnimation(motion){reviewing.toggle()}} label:{
                Image(systemName:"clock.arrow.circlepath").foregroundStyle(gold).frame(width:68,height:44).glassEffect()
            }.accessibilityLabel("振り返る").accessibilityIdentifier("tourHistory")
            Spacer()
            Image(systemName:"circle.grid.2x2").foregroundStyle(.secondary)
            Spacer()
        }.font(.title3)
    }
}
