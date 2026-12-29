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
    var replay = false
    let finish: () -> Void
    var body: some View {
        JournalWorkspace(finishPractice: finish, replay: replay)
    }
}
