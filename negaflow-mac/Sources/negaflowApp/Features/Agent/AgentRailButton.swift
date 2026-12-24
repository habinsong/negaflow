import SwiftUI

private struct AgentControllerKey: EnvironmentKey {
    static let defaultValue: AgentController? = nil
}

extension EnvironmentValues {
    var agentController: AgentController? {
        get { self[AgentControllerKey.self] }
        set { self[AgentControllerKey.self] = newValue }
    }
}

/// 라이브러리·현상·인화의 왼쪽 레일 맨 아래에 놓는 N 단추. 플러그인이 설치돼 있을 때만 보인다.
struct AgentRailButton: View {
    @Environment(\.agentController) private var controller

    var body: some View {
        if let controller { InstalledAgentRailButton(controller: controller) }
    }
}

private struct InstalledAgentRailButton: View {
    @ObservedObject var controller: AgentController

    var body: some View {
        if let plugin = controller.plugin {
            Button(action: controller.openWindow) {
                Text(verbatim: "N")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .frame(width: 26, height: 26)
                    .overlay(Circle().strokeBorder(lineWidth: 1.5))
                    .frame(width: 32, height: 32)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(plugin.name)
            .accessibilityLabel(plugin.name)
            .accessibilityIdentifier("agent.rail.button")
            .padding(.bottom, 10)
        }
    }
}
