import SwiftUI

// Keep the panel mounted. A second tap retargets the same spring, without waiting
// for a presentation controller to complete or replaying touches from the window.
struct QuickAdd: View {
    @Binding var open: Bool
    let origin: CGPoint?
    let canAddCourse: Bool
    let onAssistant: () -> Void
    let onCourse: () -> Void
    let onTask: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @GestureState private var pull: CGFloat = 0
    @State private var height: CGFloat = 290
    private var motion: Animation { reduced ? .linear(duration: 0.12) : .spring(duration: 0.32, bounce: 0.05) }

    var body: some View {
        GeometryReader { proxy in
            let width = min(510, max(1, proxy.size.width - 20))
            let x = (proxy.size.width + width) / 2 - 40
            let y = proxy.size.height - height + 32
            let source = origin ?? CGPoint(x: proxy.size.width / 2, y: proxy.size.height - 54)
            let frame = proxy.frame(in: .global)
            ZStack(alignment: .bottom) {
                Color.black.opacity(open ? 0.20 : 0)
                    .contentShape(Rectangle()).onTapGesture { open = false }.accessibilityHidden(true)
                VStack(spacing: 14) {
                    Text("添加到日程").font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                        .overlay(alignment: .top) { Capsule().fill(.tertiary).frame(width: 36, height: 5) }
                        .padding(.top, 8).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 6)
                            .updating($pull) { value, state, _ in state = max(0, value.translation.height) }
                            .onEnded { if $0.predictedEndTranslation.height > 92 { open = false } })
                    Button(action: onCourse) {
                        Label("添加课程", systemImage: "book.closed")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }.disabled(!canAddCourse)
                    Button(action: onTask) {
                        Label("添加待办", systemImage: "checkmark.circle")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    Button(action: onAssistant) {
                        Label("智能助手", systemImage: "sparkles").font(.subheadline).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                }
                .buttonStyle(.glass).padding(.horizontal, 22).padding(.bottom, 30)
                .frame(width: width)
                .background(Color(uiColor: .systemGroupedBackground), in: .rect(cornerRadius: 38))
                .padding(.bottom, 10)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                .offset(y: open ? pull : (reduced ? 0 : height + 12))
                .opacity(open || !reduced ? 1 : 0)
                .animation(pull == 0 ? motion : nil, value: pull)
                Button { open = false } label: {
                    Image(systemName: "xmark").opacity(0).frame(width: 32, height: 32).contentShape(Circle())
                }
                    .buttonStyle(.glass).buttonBorderShape(.circle)
                    .frame(width: 48, height: 48).contentShape(Circle())
                    .accessibilityLabel("关闭")
                    .position(x: x, y: y + pull)
                    .animation(pull == 0 ? motion : nil, value: pull)
                    .opacity(open ? 1 : 0)
                Image(systemName: "plus").font(.system(size: 23, weight: .semibold))
                    .rotationEffect(.degrees(open || reduced ? 45 : 0))
                    .position(x: open || reduced ? x : source.x - frame.minX,
                              y: open || reduced ? y + pull : source.y - frame.minY)
                    .animation(pull == 0 ? motion : nil, value: pull)
                    .opacity(open ? 1 : 0).animation(.easeOut(duration: reduced ? 0.1 : 0.20), value: open).allowsHitTesting(false).accessibilityHidden(true)
            }
            .animation(motion, value: open)
        }
        .ignoresSafeArea()
        .allowsHitTesting(open)
        .accessibilityHidden(!open)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { open = false }
    }
}
