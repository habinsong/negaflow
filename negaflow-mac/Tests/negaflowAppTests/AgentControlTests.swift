import Chromabase
import Darwin
import Foundation
import XCTest
@testable import negaflowApp
@testable import ScannerKit

/// 플러그인이 쓰는 통로를 실제 소켓으로 부른다.
@MainActor
final class AgentControlTests: XCTestCase {
    private var root: URL!
    private var model: AppModel!
    private var server: AgentControlServer!
    private var client: AgentTestClient!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("agent-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        model = AppModel(
            libraryCatalogURL: root.appendingPathComponent("library.json"),
            libraryDefectDirectoryURL: root.appendingPathComponent("defects"),
            libraryBackupDirectoryURL: root.appendingPathComponent("backups")
        )
        await model.restoreLibraryOnLaunch()
        model.frames = try (1...3).map(makeFrame)
        model.selectedFrameID = model.frames[0].id
        model.selectedFrameIDs = [model.frames[0].id]
        let path = root.appendingPathComponent("c.sock").path
        server = AgentControlServer(model: model, path: path)
        try server.start()
        client = try AgentTestClient(path: path)
        _ = try await client.call(["op": "hello", "window": true])
    }

    override func tearDown() async throws {
        client.close()
        server.stop()
        server = nil
        model = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func makeFrame(_ index: Int) throws -> ScanFrame {
        let source = root.appendingPathComponent("source-\(index).tif")
        try MockScannerBackend.writeSyntheticNegative(width: 48, height: 32, to: source)
        return ScanFrame(
            scanIndex: index, rawScanURL: source, filmType: .colorNegative,
            sourceMetadata: SourceMetadataReader.read(from: source)
        )
    }

    private func tool(_ name: String, _ arguments: AgentJSON, conversation: String? = "c") async throws -> AgentJSON {
        let reply = try await client.call([
            "op": "tool", "name": .string(name), "args": arguments, "conversation": AgentJSON(conversation),
        ])
        guard reply["ok"] == true else { throw AgentToolError(reply["error"]?.stringValue ?? "") }
        return reply["body"] ?? .null
    }

    private func beginTurn(_ turn: String, permission: String = "risky") async throws {
        _ = try await client.call([
            "op": "turn.begin", "conversation": "c",
            "args": ["turn": .string(turn), "permission": .string(permission)],
        ])
    }

    private func reference(_ index: Int) -> AgentJSON { .string(AgentPhotoIndex.reference(model.frames[index].id)) }

    private func assertFails(
        _ message: String, _ name: String, _ arguments: AgentJSON, line: UInt = #line
    ) async {
        do {
            _ = try await tool(name, arguments)
            XCTFail("expected failure", line: line)
        } catch {
            let text = (error as? AgentToolError)?.message ?? ""
            XCTAssertTrue(text.contains(message), text, line: line)
        }
    }

    // MARK: 현상

    func testSettingsApplyTogetherAndRevertWithTheTurn() async throws {
        try await beginTurn("t1")
        model.frames[1].updateParams { $0.exposure = 0.5 }
        _ = try await tool("develop_set", [
            "photos": [reference(0), reference(1)],
            "set": ["contrast": 0.2, "colorMixer": ["hue": ["orange": -0.1]]],
            "adjust": ["exposure": 0.25],
        ])
        _ = try await tool("library_edit", ["action": "rate", "photos": [reference(1)], "rating": 4])
        XCTAssertEqual(model.frames[0].params.exposure, 0.25, accuracy: 1e-9)
        XCTAssertEqual(model.frames[1].params.exposure, 0.75, accuracy: 1e-9)
        XCTAssertEqual(model.frames[1].params.contrast, 0.2, accuracy: 1e-9)
        XCTAssertEqual(model.frames[1].params.colorMixer.hue.filter { $0 != 0 }, [-0.1])
        XCTAssertEqual(model.frames[2].params.contrast, 0)

        _ = try await client.call(["op": "turn.end", "conversation": "c"])
        let turns = try await client.call(["op": "turn.revertible", "conversation": "c"])
        XCTAssertEqual(turns["body"]?["turns"], ["t1"])
        let reverted = try await client.call(["op": "turn.revert", "conversation": "c", "args": ["turn": "t1"]])
        XCTAssertEqual(reverted["body"]?["photos"], 2)
        XCTAssertEqual(model.frames[0].params.exposure, 0, accuracy: 1e-9)
        XCTAssertEqual(model.frames[1].params.exposure, 0.5, accuracy: 1e-9)
        XCTAssertEqual(model.frames[1].params.contrast, 0)
        XCTAssertEqual(model.frames[1].rating, 0)
    }

    func testABadValueChangesNothing() async throws {
        await assertFails("contrast must be", "develop_set", [
            "photos": ["all"], "set": ["exposure": 0.3, "contrast": 4],
        ])
        await assertFails("unknown setting", "develop_set", ["photos": ["all"], "set": ["brightness": 0.1]])
        await assertFails("wrong shape", "develop_set", [
            "photos": ["all"], "set": ["pointCurves": ["rgb": "steep"]],
        ])
        XCTAssertTrue(model.frames.allSatisfy { $0.params.exposure == 0 && $0.params.contrast == 0 })
    }

    func testProcessTargetAndLookFollowTheScreenRules() async throws {
        _ = try await tool("develop_set", ["photos": [reference(0)], "process": "bw_negative", "target": "print"])
        XCTAssertEqual(model.frames[0].filmType, .bwNegative)
        XCTAssertEqual(model.frames[0].params.developTarget, .print)
        let options = try await tool("develop_options", ["topics": ["targets", "looks", "film_looks", "settings"]])
        let look = try XCTUnwrap(options["looks"]?.arrayValue?.last?["id"]?.stringValue ?? options["looks"]?.arrayValue?.last?.stringValue)
        _ = try await tool("develop_set", ["photos": [reference(0)], "look": .string(look)])
        let applied = try XCTUnwrap(model.frames.first?.preset)
        XCTAssertTrue([applied.id, applied.name].contains(look))
    }

    func testChangingTheToneModeStartsFromItsOwnHues() async throws {
        for (mode, shadow) in [("selenium", 285.0), ("sepia", 32.0)] {
            _ = try await tool("develop_set", [
                "photos": [reference(0)], "process": "bw_negative", "set": ["bwToning": ["mode": .string(mode)]],
            ])
            XCTAssertEqual(model.frames[0].params.bwToning.shadowHue, shadow)
            XCTAssertEqual(model.frames[0].params.bwToning.strength, 0.45, accuracy: 1e-9)
        }
        _ = try await tool("develop_set", [
            "photos": [reference(0)], "set": ["bwToning": ["strength": 0.8, "shadowHue": 50]],
        ])
        XCTAssertEqual(model.frames[0].params.bwToning, BWToning(mode: .sepia, shadowHue: 50, strength: 0.8))
    }

    func testCropUsesTopLeftCoordinates() async throws {
        let reply = try await tool("transform", ["photos": [reference(0)], "crop": [0.1, 0.2, 0.5, 0.4]])
        let stored = try XCTUnwrap(model.frames[0].imageTransform.cropRect)
        XCTAssertEqual(stored.y, 0.4, accuracy: 1e-9)
        let crop = try XCTUnwrap(reply["transform"]?["crop"]?.arrayValue?.compactMap(\.doubleValue))
        for (value, expected) in zip(crop, [0.1, 0.2, 0.5, 0.4]) { XCTAssertEqual(value, expected, accuracy: 1e-3) }
        await assertFails("crop must be", "transform", ["photos": [reference(0)], "crop": [0.8, 0, 0.5, 0.5]])
    }

    func testThumbnailLookIsSmall() async throws {
        let reply = try await client.call([
            "op": "tool", "name": "photo_view", "args": ["photos": [reference(0)], "mode": "look"], "conversation": "c",
        ])
        XCTAssertEqual(reply["ok"], true, reply.text.prefix(400).description)
        let images = try XCTUnwrap(reply["images"]?.arrayValue)
        XCTAssertEqual(images.count, 1)
        XCTAssertNotNil(images[0].stringValue.flatMap { Data(base64Encoded: $0) })
        let measured = try await tool("photo_view", ["photos": [reference(0)], "mode": "measure"])
        XCTAssertEqual(measured.arrayValue?.first?["id"], reference(0))
    }

    // MARK: 라이브러리

    func testCollectionsCanBeBuiltAndUsedAsATarget() async throws {
        _ = try await tool("library_edit", [
            "action": "create_collection", "name": "바다", "photos": [reference(0)],
        ])
        _ = try await tool("library_edit", [
            "action": "add_to_collection", "collection": "바다", "photos": [reference(2)],
        ])
        _ = try await tool("develop_set", ["photos": ["collection:바다"], "set": ["shadow": 0.1]])
        XCTAssertEqual(model.frames.map(\.params.shadow), [0.1, 0, 0.1])
        let list = try await tool("library_browse", ["list": "photos", "in": ["collection:바다"]])
        XCTAssertEqual(list["photos"]?.arrayValue?.count, 2, list.text)
        await assertFails("unknown collection", "develop_get", ["photos": ["collection:산"]])
    }

    // MARK: 권한

    func testUnknownFilterAndProofWithoutSoftProofAreRefused() async throws {
        await assertFails("unknown filter process", "library_browse", ["filter": ["process": "c41"]])
        await assertFails("soft_proof", "library_edit", ["action": "proof_copy", "photos": [reference(0)]])
    }

    /// 화면의 내보내기는 현상이 끝난 사진만 받는다. 도구는 먼저 그린 다음 내보낸다.
    func testExportDevelopsUnrenderedPhotosFirst() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertFalse(model.frames[1].hasDevelopedOnce)
        let started = try await tool("export", [
            "action": "quick_export", "photos": [reference(1)],
            "quick_settings": ["format": "jpeg", "folder": .string(folder.path)],
        ])
        XCTAssertEqual(started["developing_first"], 1, started.text)
        let finished = try await tool("job", ["kind": "export", "wait_seconds": 30])
        XCTAssertEqual(finished["running"]?.boolValue, false, finished.text)
        XCTAssertTrue(model.frames[1].hasDevelopedOnce)
    }

    func testReadOnlyConversationCannotChangePhotos() async throws {
        try await beginTurn("t1", permission: "read")
        await assertFails("read-only", "develop_set", ["photos": ["all"], "set": ["contrast": 0.2]])
        _ = try await tool("library_browse", ["list": "photos"])
        XCTAssertEqual(model.frames[0].params.contrast, 0)
    }

    func testRiskyWorkWaitsForTheUser() async throws {
        try await beginTurn("t1", permission: "auto")
        let request: AgentJSON = [
            "op": "tool", "name": "library_edit", "conversation": "c",
            "args": ["action": "remove_from_library", "photos": [reference(2)]],
        ]
        let client = try XCTUnwrap(client)
        async let declined = client.call(request)
        var approval = try await client.nextEvent()
        XCTAssertEqual(approval["event"], "approval")
        XCTAssertEqual(model.frames.count, 3)
        _ = try await client.call([
            "op": "approval.answer", "args": ["approval": approval["approval"] ?? .null, "allow": false],
        ])
        let refusal = try await declined
        XCTAssertEqual(refusal["ok"], false)
        XCTAssertEqual(model.frames.count, 3)

        async let allowed = client.call(request)
        approval = try await client.nextEvent()
        _ = try await client.call([
            "op": "approval.answer", "args": ["approval": approval["approval"] ?? .null, "allow": true],
        ])
        let reply = try await allowed
        XCTAssertEqual(reply["ok"], true, reply.text)
        XCTAssertEqual(model.frames.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("source-3.tif").path))
    }

    func testNameFiltersMatchPartsAndIgnoreWildcards() async throws {
        func count(_ filter: AgentJSON) async throws -> Int? {
            let list = try await tool("library_browse", ["list": "photos", "filter": filter])
            return list["photos"]?.arrayValue?.count
        }
        let one = try await count(["fileName": ["*source-1*"]])
        let two = try await count(["fileName": ["source-1", "rce-2.tif"]])
        let all = try await count(["fileName": ["*"], "text": "*source*"])
        XCTAssertEqual([one, two, all], [1, 2, 3])
    }

    func testSmartCollectionsWorkAsATarget() async throws {
        _ = try await tool("library_edit", ["action": "rate", "photos": [reference(1)], "rating": 5])
        _ = try await tool("library_edit", [
            "action": "create_collection", "name": "Best", "filter": ["rating_min": 4],
        ])
        _ = try await tool("develop_set", ["photos": ["collection:Best"], "set": ["shadow": 0.1]])
        XCTAssertEqual(model.frames.map(\.params.shadow), [0, 0.1, 0])
    }

    func testAutomaticAsksOnlyBeforePhotosAreLost() async throws {
        try await beginTurn("t1", permission: "auto")
        _ = try await tool("library_edit", ["action": "create_collection", "name": "Temporary"])
        _ = try await tool("library_edit", ["action": "delete_collection", "collection": "Temporary"])
        XCTAssertTrue(model.manualCollections.isEmpty)
        _ = try await tool("library_edit", ["action": "virtual_copy", "photos": [reference(0)]])
        let turns = try await client.call(["op": "turn.revertible", "conversation": "c"])
        XCTAssertEqual(turns["body"]?["turns"]?.arrayValue?.count, 0, turns.text)
    }

    func testClosingTheWindowDeclinesWaitingRequests() async throws {
        try await beginTurn("t1")
        let second = try AgentTestClient(path: root.appendingPathComponent("c.sock").path)
        defer { second.close() }
        let request: AgentJSON = [
            "op": "tool", "name": "library_edit", "conversation": "c",
            "args": ["action": "remove_from_library", "photos": [reference(2)]],
        ]
        async let waiting = second.call(request)
        _ = try await client.nextEvent()
        client.close()
        let reply = try await waiting
        XCTAssertEqual(reply["ok"], false)
        XCTAssertEqual(model.frames.count, 3)
    }

    // MARK: 형식

    func testMalformedRequestsAreAnswered() async throws {
        let unknown = try await client.call(["op": "erase"])
        XCTAssertEqual(unknown["error"], "unknown op")
        let raw = try await client.raw("{not json}\n")
        XCTAssertEqual(raw["ok"], false)
        await assertFails("unknown tool", "format_disk", [:])
        await assertFails("unknown photo", "develop_get", ["photos": ["zzzzzzzz"]])
    }

    func testSameStateIsAlwaysTheSameText() throws {
        let one: AgentJSON = ["b": 1, "a": [1.5, true, .null]]
        XCTAssertEqual(one.text, #"{"a":[1.5,true,null],"b":1}"#)
        XCTAssertEqual(try AgentJSON.encoding(DevelopParameters()).text, try AgentJSON.encoding(DevelopParameters()).text)
    }
}

/// 한 줄에 하나씩 주고받는 소켓 손님.
private final class AgentTestClient: @unchecked Sendable {
    private let descriptor: Int32
    private let lock = NSLock()
    private var serial = 0
    private var waiting: [Double: CheckedContinuation<AgentJSON, Error>] = [:]
    private var anonymous: CheckedContinuation<AgentJSON, Error>?
    private let events: AsyncStream<AgentJSON>
    private let put: AsyncStream<AgentJSON>.Continuation

    init(path: String) throws {
        (events, put) = AsyncStream.makeStream()
        descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let length = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, length) }
        }
        guard connected == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        Thread.detachNewThread { [self] in read() }
    }

    func close() { shutdown(descriptor, SHUT_RDWR) }

    func call(_ request: AgentJSON) async throws -> AgentJSON {
        let id = lock.withLock { () -> Double in serial += 1; return Double(serial) }
        let line = request.merging(["id": .number(id)]).text + "\n"
        return try await withCheckedThrowingContinuation { continuation in
            lock.withLock { waiting[id] = continuation }
            write(line)
        }
    }

    func raw(_ line: String) async throws -> AgentJSON {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock { anonymous = continuation }
            write(line)
        }
    }

    func nextEvent() async throws -> AgentJSON {
        for await event in events { return event }
        throw POSIXError(.ECONNRESET)
    }

    private func write(_ line: String) { _ = line.withCString { Darwin.write(descriptor, $0, strlen($0)) } }

    private func read() {
        var pending = Data()
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(descriptor, &chunk, chunk.count)
            guard count > 0 else { break }
            pending.append(contentsOf: chunk[0..<count])
            while let end = pending.firstIndex(of: 0x0A) {
                let line = Data(pending[pending.startIndex..<end])
                pending = Data(pending[pending.index(after: end)...])
                guard let message = try? JSONDecoder().decode(AgentJSON.self, from: line) else { continue }
                if message["event"] != nil { put.yield(message); continue }
                let target = lock.withLock { () -> CheckedContinuation<AgentJSON, Error>? in
                    if let id = message["id"]?.doubleValue { return waiting.removeValue(forKey: id) }
                    defer { anonymous = nil }
                    return anonymous
                }
                target?.resume(returning: message)
            }
        }
        put.finish()
        let left = lock.withLock { () -> [CheckedContinuation<AgentJSON, Error>] in
            defer { waiting.removeAll(); anonymous = nil }
            return Array(waiting.values) + [anonymous].compactMap { $0 }
        }
        left.forEach { $0.resume(throwing: POSIXError(.ECONNRESET)) }
        Darwin.close(descriptor)
    }
}
