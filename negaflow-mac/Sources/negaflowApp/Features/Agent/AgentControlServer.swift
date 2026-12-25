import AppKit
import Chromabase
import Combine

/// 플러그인의 요청을 받아 앱 동작으로 옮긴다. 실제 일은 `Tools/` 의 도구가 하고, 여기서는
/// 연결·권한·되돌리기 묶음만 다룬다.
///
/// 요청 한 줄: `{"id":1,"op":"tool","name":"develop_set","args":{…},"conversation":"…"}`
/// 답 한 줄: `{"id":1,"ok":true,"body":{…},"images":["<base64 jpeg>"]}` 또는 `{"id":1,"ok":false,"error":"…"}`
@MainActor
final class AgentControlServer {
    static let protocolVersion = 1

    private let model: AppModel
    private let router: AgentToolRouter
    private let approvals = AgentApprovals()
    private let decisions: AgentDecisions
    private let turns: AgentTurnHistory
    private var socket: AgentControlSocket?
    /// 대화창이 붙어 있는 연결. 확인 요청을 여기로 보낸다.
    private var windows: [ObjectIdentifier: AgentConnection] = [:]
    private var presentation: AnyCancellable?

    private let path: String

    init(model: AppModel, path: String = AgentControlSocket.defaultPath()) {
        self.model = model
        self.path = path
        turns = AgentTurnHistory(model: model)
        decisions = AgentDecisions(model: model)
        router = AgentToolRouter(model: model)
    }

    func start() throws {
        let socket = AgentControlSocket(
            path: path,
            receive: { [weak self] connection, line in
                Task { @MainActor in await self?.handle(line, from: connection) }
            },
            closed: { [weak self] connection in
                Task { @MainActor in self?.connectionClosed(connection) }
            }
        )
        try socket.start()
        self.socket = socket
        let preferences = model.presentationPreferencesStore
        // 값이 바뀌기 직전에 오므로 한 차례 뒤에 알린다.
        presentation = preferences.$appearanceMode.dropFirst().map { _ in () }
            .merge(with: preferences.$appLanguage.dropFirst().map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                // 언어나 밝기가 바뀌었다. 열린 대화창이 `hello` 로 다시 읽는다.
                MainActor.assumeIsolated { self?.announce(["event": "application"]) }
            }
    }

    private func announce(_ event: AgentJSON) {
        windows.values.forEach { $0.send(event) }
    }

    func stop() {
        presentation = nil
        socket?.stop()
        socket = nil
        windows.removeAll()
        approvals.cancelAll()
        decisions.cancelAll()
    }

    private func connectionClosed(_ connection: AgentConnection) {
        guard windows.removeValue(forKey: ObjectIdentifier(connection)) != nil, windows.isEmpty else { return }
        approvals.cancelAll()
        decisions.cancelAll()
    }

    private func handle(_ line: Data, from connection: AgentConnection) async {
        guard let request = try? JSONDecoder().decode(AgentJSON.self, from: line) else {
            connection.send(["ok": false, "error": "invalid JSON"])
            return
        }
        let id = request["id"] ?? .null
        do {
            let reply = try await respond(to: request, from: connection)
            var fields: [String: AgentJSON] = ["id": id, "ok": true, "body": reply.body]
            if !reply.images.isEmpty {
                fields["images"] = .array(reply.images.map { .string($0.jpeg.base64EncodedString()) })
            }
            connection.send(.object(fields))
        } catch {
            let message = (error as? AgentToolError)?.message ?? error.localizedDescription
            connection.send(["id": id, "ok": false, "error": .string(message)])
        }
    }

    private func respond(to request: AgentJSON, from connection: AgentConnection) async throws -> AgentReply {
        let arguments = AgentArguments(request["args"])
        let conversation = request["conversation"]?.stringValue
        switch request["op"]?.stringValue {
        case "hello":
            if request["window"]?.boolValue == true { windows[ObjectIdentifier(connection)] = connection }
            return AgentReply(hello)
        case "turn.begin":
            guard let conversation else { throw AgentToolError("conversation is required") }
            turns.begin(
                conversation: conversation,
                turn: try arguments.string("turn"),
                permission: try arguments.value("permission", as: AgentPermission.self) ?? .confirmRisky
            )
            return AgentReply()
        case "turn.end":
            if let conversation { turns.end(conversation: conversation) }
            return AgentReply()
        case "turn.revertible":
            guard let conversation else { throw AgentToolError("conversation is required") }
            return AgentReply(["turns": .array(turns.revertible(conversation: conversation).map(AgentJSON.string))])
        case "turn.revert":
            guard let conversation else { throw AgentToolError("conversation is required") }
            let count = try turns.revert(conversation: conversation, turn: try arguments.string("turn"))
            return AgentReply(["photos": AgentJSON(count)])
        case "approval.answer":
            approvals.answer(try arguments.string("approval"), allowed: arguments.bool("allow") == true)
            return AgentReply()
        case "decide.answer":
            decisions.answer(try arguments.string("decision"), request["args"] ?? .null)
            return AgentReply()
        case "tool":
            return try await runTool(
                try AgentArguments(request).string("name"), arguments: arguments, conversation: conversation,
                connection: connection
            )
        default:
            throw AgentToolError("unknown op")
        }
    }

    private var hello: AgentJSON {
        [
            "protocol": AgentJSON(Self.protocolVersion),
            "version": .string(NegaflowProductVersion.applicationVersion()),
            "language": .string(model.appLanguage.rawValue),
            "appearance": .string(model.appearanceMode.rawValue),
            "bundle": AgentJSON(Bundle.main.bundleIdentifier),
        ]
    }

    private func runTool(
        _ name: String, arguments: AgentArguments, conversation: String?, connection: AgentConnection
    ) async throws -> AgentReply {
        guard let tool = router.tool(named: name) else { throw AgentToolError("unknown tool \(name)") }
        let effect = tool.effect(of: arguments)
        if effect != .read {
            guard model.allowsLibraryMutation || name == "scan" else {
                throw AgentToolError("the library is busy; wait and try again")
            }
            try await authorize(effect, tool: tool, arguments: arguments, conversation: conversation)
            if tool.canRevert(arguments), let photos = try? tool.affectedPhotos(arguments) {
                turns.record(photos, conversation: conversation)
            }
        }
        let report = { (step: AgentJSON) in
            let event = step.merging(["event": "progress", "conversation": AgentJSON(conversation)])
            if conversation != nil { self.announce(event) }
            if self.windows[ObjectIdentifier(connection)] == nil { connection.send(event) }
        }
        if let tool = tool as? AgentDevelopSetTool, arguments["asks"] != nil {
            guard let conversation, !windows.isEmpty else {
                throw AgentToolError("asks works only in the negaflow window; look at the photos and give each")
            }
            return try await tool.run(arguments, report: report) { asks in
                try await decisions.values(for: asks, conversation: conversation, send: announce, report: report)
            }
        }
        guard let tool = tool as? any AgentReportingTool else { return try await tool.run(arguments) }
        return try await tool.run(arguments, report: report)
    }

    /// 원본이나 보정을 잃는 일은 어떤 모델이 어떤 권한으로 부르든 사용자가 허락해야 한다.
    private func authorize(
        _ effect: AgentToolEffect, tool: any AgentTool, arguments: AgentArguments, conversation: String?
    ) async throws {
        switch turns.permission(conversation: conversation) {
        case .readOnly: throw AgentToolError("this conversation is read-only; the user has to change the permission mode")
        case .automatic where effect != .destructive: return
        case .confirmRisky where effect == .change: return
        case .automatic, .confirmRisky, .confirmAll: break
        }
        let detail = tool.approvalDetail(arguments)
        let action = arguments.optionalString("action")
        let allowed = await approvals.ask(
            tool: tool.name, action: action, detail: detail, conversation: conversation
        ) { message in
            guard !windows.isEmpty, conversation != nil else { return false }
            announce(message)
            return true
        } fallback: {
            self.askInApplication(action: action, detail: detail)
        }
        guard allowed else { throw AgentToolError("the user declined this action") }
    }

    /// 대화창 없이 외부 앱이 부른 경우의 확인창.
    private func askInApplication(action: String?, detail: String) -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = AgentApprovalText.title.text(model.appLanguage)
        alert.informativeText = [action.map { AgentApprovalText(rawValue: $0)?.text(model.appLanguage) ?? $0 }, detail]
            .compactMap { $0 }.joined(separator: "\n")
        alert.addButton(withTitle: model.text(AppLocalizedPhrase.cancel))
        alert.addButton(withTitle: AgentApprovalText.allow.text(model.appLanguage))
        return alert.runModal() == .alertSecondButtonReturn
    }
}

/// 사용자의 답을 기다리는 확인 요청들.
@MainActor
final class AgentApprovals {
    private var waiting: [String: CheckedContinuation<Bool, Never>] = [:]

    func ask(
        tool: String,
        action: String?,
        detail: String,
        conversation: String?,
        send: (AgentJSON) -> Bool,
        fallback: () -> Bool
    ) async -> Bool {
        let id = UUID().uuidString
        let message: AgentJSON = [
            "event": "approval", "approval": .string(id), "tool": .string(tool), "action": AgentJSON(action),
            "detail": .string(detail), "conversation": AgentJSON(conversation),
        ]
        return await withCheckedContinuation { continuation in
            waiting[id] = continuation
            if !send(message) { answer(id, allowed: fallback()) }
        }
    }

    func answer(_ id: String, allowed: Bool) {
        waiting.removeValue(forKey: id)?.resume(returning: allowed)
    }

    func cancelAll() {
        let pending = waiting
        waiting.removeAll()
        pending.values.forEach { $0.resume(returning: false) }
    }
}
