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
struct WorkspaceTour: View {
    var replay = false
    let finish: () -> Void
    var body: some View {
        JournalWorkspace(finishPractice: finish, replay: replay)
    }
}
