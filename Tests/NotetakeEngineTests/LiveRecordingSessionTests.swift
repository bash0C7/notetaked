import NotetakeCore
import XCTest

@testable import NotetakeEngine

/// 1収録に複数のsourceのlaneを置く組み立てと、閉じる途中の収録の扱い。偽の認識で回すので、Speechが使えないiOSシミュレーターでも走る
final class LiveRecordingSessionTests: XCTestCase {
    private actor EventLog {
        private(set) var events: [LiveRecordingEvent] = []

        func run(_ stream: AsyncStream<LiveRecordingEvent>) async {
            for await event in stream { events.append(event) }
        }

        func waitUntil(timeout: TimeInterval = 5, _ predicate: @Sendable ([LiveRecordingEvent]) -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if predicate(events) { return true }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return predicate(events)
        }

        var errors: [LiveFailure] { events.compactMap { if case .error(let f) = $0 { f } else { nil } } }
        var recovered: [LiveOperation] { events.compactMap { if case .recovered(let o) = $0 { o } else { nil } } }
    }

    private struct LaneRig {
        let source: Source
        let speech: ScriptedRecognizer
        let dictation: ScriptedRecognizer
        let lane: SourceLane
    }

    private struct Rig {
        let session: LiveRecordingSession
        let lanes: [Source: LaneRig]
        let log: EventLog
        let documents: URL
        let prefix: String

        func records() throws -> [Record] {
            let text = try String(contentsOf: documents.appendingPathComponent("\(prefix).timed.jsonl"), encoding: .utf8)
            return SessionTranscript.records(timedText: text)
        }

        var segments: [Segment] {
            get throws { try records().compactMap { if case .segment(let s) = $0 { s } else { nil } } }
        }

        var revisions: [RevisionRecord] {
            get throws { try records().compactMap { if case .revision(let r) = $0 { r } else { nil } } }
        }

        var sessionEndCount: Int {
            get throws { try records().filter { if case .sessionEnd = $0 { true } else { false } }.count }
        }
    }

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("live-session-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeLane(source: Source, captureDirectory: URL) throws -> LaneRig {
        let speech = ScriptedRecognizer()
        let dictation = ScriptedRecognizer()
        let transcriber = DualLiveTranscriber(
            speech: speech, dictation: dictation, inputFormat: ScriptedRecognizer.format, tickMS: 10, nowMS: { 0 })
        let lane = try SourceLane(
            configuration: .init(
                source: source, captureDirectory: captureDirectory,
                inputDevice: source == .system
                    ? .system : InputDevice(name: "マイク", uid: "mic", spatial: false),
                priority: source == .mic ? .mic : .watch),
            transcriber: transcriber)
        return LaneRig(source: source, speech: speech, dictation: dictation, lane: lane)
    }

    private func makeRig(
        prefix: String, sources: [Source], fusion: FusionService, drainTimeout: Duration = .seconds(5)
    ) async throws -> Rig {
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let captureDirectory = root.appendingPathComponent("capture/\(prefix)", isDirectory: true)
        try FileManager.default.createDirectory(at: captureDirectory, withIntermediateDirectories: true)
        let laneRigs = try sources.map { try makeLane(source: $0, captureDirectory: captureDirectory) }
        let session = try LiveRecordingSession(
            configuration: .init(
                prefix: prefix, outputDirectory: documents, sessionInfoDirectory: captureDirectory,
                deviceID: "dev-1", deviceName: "テスト端末", owner: "私", drainTimeout: drainTimeout),
            lanes: laneRigs.map(\.lane), archive: SessionArchive(), fusion: fusion)
        try await session.begin()
        let log = EventLog()
        let stream = session.events
        Task { await log.run(stream) }
        return Rig(
            session: session, lanes: Dictionary(uniqueKeysWithValues: laneRigs.map { ($0.source, $0) }), log: log,
            documents: documents, prefix: prefix)
    }

    /// そのsourceへ1秒分の音声を流し、S・Dの確定を1組出す。`index`番目の1秒の範囲
    private func speak(_ rig: Rig, _ source: Source, _ text: String, index: Int, startMS: Int64 = 1_000_000) async {
        let lane = rig.lanes[source]!
        await rig.session.feed(
            samples: [Float](repeating: 0.1, count: 16_000), bufferStartMS: startMS + Int64(index) * 1_000,
            source: source)
        await lane.speech.emit(text, Int64(index) * 1_000, Int64(index + 1) * 1_000, final: true)
        await lane.dictation.emit(text, Int64(index) * 1_000, Int64(index + 1) * 1_000, final: true)
    }

    private func appending(_ suffix: String = "。") -> FakeFusionModel {
        FakeFusionModel { FusionReply(text: $0.primary.text + suffix, basis: .speech) }
    }

    func testTwoLanesOfOneRecordingShareOneMonotonicSeqAndWriteSessionEndOnce() async throws {
        let rig = try await makeRig(
            prefix: "2026-12-11_153045-mac", sources: [.mic, .system], fusion: FusionService(model: { nil }))

        for index in 0..<3 {
            await speak(rig, .mic, "マイク\(index)", index: index)
            await speak(rig, .system, "システム\(index)", index: index)
        }
        let saved = await rig.log.waitUntil { events in
            events.filter { if case .utterance = $0 { true } else { false } }.count == 6
        }
        await rig.session.stop()
        await rig.session.stop()
        await rig.session.settled()

        XCTAssertTrue(saved)
        let segments = try rig.segments
        XCTAssertEqual(segments.map(\.seq), Array(1...6), "ファイルへ書いた順に、重ならず単調に増える")
        XCTAssertEqual(Set(segments.filter { $0.source == .mic }.map(\.text)), ["マイク0", "マイク1", "マイク2"])
        XCTAssertEqual(Set(segments.filter { $0.source == .system }.map(\.text)), ["システム0", "システム1", "システム2"])
        XCTAssertEqual(segments.filter { $0.source == .system }.map(\.input), Array(repeating: .system, count: 3))
        XCTAssertEqual(try rig.sessionEndCount, 1, "laneが2本でも、停止を2回呼んでも、session_endは1回")
        let records = try rig.records()
        XCTAssertEqual(records.filter { if case .session = $0 { true } else { false } }.count, 1)
        XCTAssertEqual(records.filter { if case .device = $0 { true } else { false } }.count, 1)
        if case .sessionEnd = records.last {} else { XCTFail("session_endが最後に無い") }
        let sessionJSON = root.appendingPathComponent("capture/\(rig.prefix)/session.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sessionJSON.path))
        for source in ["mic", "system"] {
            let pcm = root.appendingPathComponent("capture/\(rig.prefix)/\(source).pcm")
            XCTAssertEqual(CapturePCM.decode(try Data(contentsOf: pcm)).count, 48_000, "\(source)の生音声はlaneごとに別のファイル")
        }
    }

    func testTheFusionLedgerOfTwoLanesDoesNotMixTheirRevisions() async throws {
        let model = appending()
        let rig = try await makeRig(
            prefix: "2026-12-11_153045-mac", sources: [.mic, .system], fusion: FusionService(model: { model }))

        await speak(rig, .mic, "マイクの話", index: 0)
        await speak(rig, .system, "システムの話", index: 0)
        let fused = await rig.log.waitUntil { events in
            events.filter { if case .utterance(let u) = $0 { u.layer == .L2 } else { false } }.count == 2
        }
        await rig.session.stop()
        await rig.session.settled()

        XCTAssertTrue(fused)
        let segments = try rig.segments
        let revisions = try rig.revisions
        XCTAssertEqual(revisions.count, 2)
        for revision in revisions {
            let segment = try XCTUnwrap(segments.first { $0.id == revision.segment })
            XCTAssertEqual(revision.text, segment.text + "。", "改訂は、同じidの発話の文から作られる")
        }
        XCTAssertEqual(Set(revisions.map(\.segment)).count, 2)
    }

    func testLateResultsOfTwoClosingRecordingsEachLandInTheirOwnRecording() async throws {
        let model = FakeFusionModel(gateOpen: false) { FusionReply(text: $0.primary.text + "。", basis: .speech) }
        let shared = FusionService(model: { model })
        let first = try await makeRig(prefix: "2026-12-11_153045-iphone", sources: [.mic], fusion: shared)
        await speak(first, .mic, "最初の収録", index: 0)
        await model.waitForCalls(1)
        let second = try await makeRig(prefix: "2026-12-11_153100-iphone", sources: [.mic], fusion: shared)
        await speak(second, .mic, "次の収録", index: 0)
        // 2件目は、1件目がmodelの中にいる間は待ち行列で待つ
        try await Task.sleep(for: .milliseconds(100))

        // どちらも合成を待たずに閉じる（閉じる途中の収録が2つ）
        await first.session.stop()
        await second.session.stop()
        XCTAssertTrue(try first.revisions.isEmpty)
        XCTAssertTrue(try second.revisions.isEmpty)
        await model.openGate()
        await first.session.settled()
        await second.session.settled()

        XCTAssertEqual(try first.revisions.map(\.text), ["最初の収録。"])
        XCTAssertEqual(try second.revisions.map(\.text), ["次の収録。"])
        XCTAssertEqual(try first.sessionEndCount, 1)
        XCTAssertEqual(try second.sessionEndCount, 1)
        let firstFinal = try String(contentsOf: first.documents.appendingPathComponent("\(first.prefix).final.md"), encoding: .utf8)
        let secondFinal = try String(contentsOf: second.documents.appendingPathComponent("\(second.prefix).final.md"), encoding: .utf8)
        XCTAssertTrue(firstFinal.contains("最初の収録。") && !firstFinal.contains("次の収録"))
        XCTAssertTrue(secondFinal.contains("次の収録。") && !secondFinal.contains("最初の収録"))
    }

    func testARecordingThatGivesUpWaitingWithdrawsItsQueuedRequestsSoTheNextRecordingIsNotDelayed() async throws {
        let model = FakeFusionModel(gateOpen: false) { FusionReply(text: $0.primary.text + "。", basis: .speech) }
        let shared = FusionService(model: { model })
        let holder = try await makeRig(prefix: "2026-12-11_153045-iphone", sources: [.mic], fusion: shared)
        await speak(holder, .mic, "modelの中の発話", index: 0)
        await model.waitForCalls(1)
        let closing = try await makeRig(
            prefix: "2026-12-11_153100-iphone", sources: [.mic], fusion: shared, drainTimeout: .milliseconds(100))
        await speak(closing, .mic, "締め切られる発話", index: 0)
        try await Task.sleep(for: .milliseconds(100))

        await closing.session.stop()
        await closing.session.settled()
        let next = try await makeRig(prefix: "2026-12-11_153200-iphone", sources: [.mic], fusion: shared)
        await speak(next, .mic, "次の収録の発話", index: 0)
        try await Task.sleep(for: .milliseconds(100))
        await model.openGate()
        let fused = await next.log.waitUntil { events in
            events.contains { if case .utterance(let u) = $0 { u.layer == .L2 } else { false } }
        }

        XCTAssertTrue(fused)
        let asked = await model.requests.map(\.primary.text)
        XCTAssertEqual(asked, ["modelの中の発話", "次の収録の発話"], "締め切った収録の要求はmodelへ渡らない")
        XCTAssertTrue(try closing.revisions.isEmpty)
        for rig in [holder, next] {
            await rig.session.stop()
            await rig.session.settled()
        }
    }

    func testAFailureCarriesTheOperationKeyAndTheRecoveryIsReportedOnce() async throws {
        let rig = try await makeRig(
            prefix: "2026-12-11_153045-mac", sources: [.mic, .system], fusion: FusionService(model: { nil }))
        await rig.session.setWriteFault({ throw CocoaError(.fileWriteOutOfSpace) }, source: .system)

        await rig.session.feed(samples: [Float](repeating: 0.1, count: 16_000), bufferStartMS: 1_000_000, source: .system)
        await rig.session.feed(samples: [Float](repeating: 0.1, count: 16_000), bufferStartMS: 1_001_000, source: .system)
        let failed = await rig.log.waitUntil { !$0.isEmpty }
        await rig.session.setWriteFault(nil, source: .system)
        await rig.session.feed(samples: [Float](repeating: 0.1, count: 16_000), bufferStartMS: 1_002_000, source: .system)
        let recovered = await rig.log.waitUntil { events in
            events.contains { if case .recovered = $0 { true } else { false } }
        }
        await rig.session.stop()
        await rig.session.settled()

        XCTAssertTrue(failed)
        XCTAssertTrue(recovered)
        let errors = await rig.log.errors
        XCTAssertEqual(errors.map(\.operation), [.rawAudio(.system)], "失敗が続いても1度だけ")
        let recoveries = await rig.log.recovered
        XCTAssertEqual(recoveries, [.rawAudio(.system)])
        XCTAssertNil(LiveOperation.rawAudio(.system).serveOperation)
        XCTAssertEqual(LiveOperation.transcription(.system).serveOperation, .liveTranscription(.system))
        XCTAssertEqual(LiveOperation.appendLive.serveOperation, .appendLive)
    }

    func testARecognitionThatDiesIsReportedWithThatSourcesTranscriptionKey() async throws {
        let rig = try await makeRig(
            prefix: "2026-12-11_153045-mac", sources: [.mic, .system], fusion: FusionService(model: { nil }))

        await rig.lanes[.system]!.speech.endStream()
        let failed = await rig.log.waitUntil { events in
            events.contains { if case .error = $0 { true } else { false } }
        }
        await rig.session.stop()
        await rig.session.settled()

        XCTAssertTrue(failed)
        let errors = await rig.log.errors
        XCTAssertEqual(errors.first?.operation, .transcription(.system))
        XCTAssertEqual(errors.first?.operation.serveOperation?.errorKey, "live.system")
    }

    func testASessionNeedsAtLeastOneLaneAndNeverTwoOfTheSameSource() throws {
        let captureDirectory = root.appendingPathComponent("capture")
        let configuration = LiveRecordingSession.Configuration(
            prefix: "p", outputDirectory: root, deviceID: "d", deviceName: "n", owner: "私")
        XCTAssertThrowsError(
            try LiveRecordingSession(
                configuration: configuration, lanes: [], archive: SessionArchive(), fusion: FusionService(model: { nil }))
        ) { XCTAssertEqual($0 as? LiveRecordingSessionError, .noLanes) }
        let twins = try [makeLane(source: .mic, captureDirectory: captureDirectory).lane, makeLane(source: .mic, captureDirectory: captureDirectory).lane]
        XCTAssertThrowsError(
            try LiveRecordingSession(
                configuration: configuration, lanes: twins, archive: SessionArchive(),
                fusion: FusionService(model: { nil }))
        ) { XCTAssertEqual($0 as? LiveRecordingSessionError, .duplicateSource(.mic)) }
    }
}
