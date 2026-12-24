import SwiftUI

/// 하단 상태바 한 줄 배치 — 단계 표시, 중앙 상태 메시지, 후행 컨트롤.
///
/// StatusMessageCenter 는 이 뷰가 직접 관찰한다 — 메시지 갱신이 ContentView 전체를 무효화하지 않는다.
struct StatusBarMessageRow<Leading: View, Trailing: View>: View {
    @ObservedObject var center: StatusMessageCenter
    let isScanning: Bool
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    /// 중앙 메시지 최대 폭.
    private static var messageMaximumWidth: CGFloat { 320 }

    @State private var messageVisible = false
    @State private var dismissTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            HStack(spacing: 10) {
                leading()
                Spacer()
                trailing()
            }
            if messageVisible {
                Text(center.message)
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(AppTypography.minimumScaleFactor)
                    .allowsTightening(true)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: Self.messageMaximumWidth)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .onChange(of: center.message) { _, _ in scheduleDismissal() }
        .onChange(of: isScanning) { _, _ in scheduleDismissal() }
        .onDisappear { dismissTask?.cancel() }
    }

    private func scheduleDismissal() {
        dismissTask?.cancel()
        guard !center.message.isEmpty else {
            messageVisible = false
            return
        }
        messageVisible = true
        guard !isScanning else { return }
        let message = center.message
        dismissTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, center.message == message else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                messageVisible = false
            }
        }
    }
}
