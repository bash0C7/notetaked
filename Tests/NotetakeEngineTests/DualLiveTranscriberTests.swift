import AVFoundation
import NotetakeCore
import XCTest

@testable import NotetakeEngine

/// 固定の結果を流す偽の認識。Speechが動かないiOSシミュレーターでも`DualLiveTranscriber`の振り分けを試せる
actor ScriptedRecognizer: LiveRecognizer {
    nonisolated let inputFormat: AVAudioFormat
    private var continuation: AsyncStream<TranscriptPiece>.Continuation?
    private(set) var fedFrames = 0
    private(set) var cancelled = false
    private(set) var finished = false
    var finishError: Error?

    init(format: AVAudioFormat = ScriptedRecognizer.format) {
        inputFormat = format
    }

    static let format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    func start() async throws -> AsyncStream<TranscriptPiece> {
        let (stream, continuation) = AsyncStream<TranscriptPiece>.makeStream()
        self.continuation = continuation
        return stream
    }

    func emit(_ text: String, _ start: Int64, _ end: Int64, final: Bool) {
        continuation?.yield(
            TranscriptPiece(text: text, startMS: start, endMS: end, confidence: nil, isFinal: final))
    }

    func feed(_ buffer: sending AVAudioPCMBuffer, at sampleTime: AVAudioFramePosition) {
        fedFrames += Int(buffer.frameLength)
    }

    func finish() async throws {
        finished = true
        continuation?.finish()
        if let finishError { throw finishError }
    }

    func cancel() async {
        cancelled = true
        continuation?.finish()
    }

    func setFinishError(_ error: Error) { finishError = error }
}

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var ms: Int64 = 0

    var now: Int64 { lock.withLock { ms } }
    func advance(toMS value: Int64) { lock.withLock { ms = value } }
}

/// 出力のstreamを別Taskで集める
actor OutputCollector {
    private(set) var outputs: [LiveLayerOutput] = []
    private(set) var ended = false

    func run(_ stream: AsyncStream<LiveLayerOutput>) async {
        for await output in stream { outputs.append(output) }
        ended = true
    }

    func waitUntil(timeout: TimeInterval = 5, _ predicate: @Sendable ([LiveLayerOutput]) -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate(outputs) { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return predicate(outputs)
    }

    func waitUntilEnded(timeout: TimeInterval = 5) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !ended { try? await Task.sleep(for: .milliseconds(5)) }
        return ended
    }

    var volatileTexts: [String] { outputs.compactMap { if case .volatile(let t) = $0 { t } else { nil } } }
    var primaryCount: Int { outputs.filter { if case .primary = $0 { true } else { false } }.count }
    var logs: [String] { outputs.compactMap { if case .log(let t) = $0 { t } else { nil } } }
    var readies: [(primary: FusionCandidate, secondaries: [FusionCandidate])] {
        outputs.compactMap {
            if case .candidatesReady(_, let primary, let secondaries) = $0 { (primary, secondaries) } else { nil }
        }
    }
}

final class DualLiveTranscriberTests: XCTestCase {
    private struct Rig {
        let transcriber: DualLiveTranscriber
        let speech: ScriptedRecognizer
        let dictation: ScriptedRecognizer?
        let clock: TestClock
        let collector: OutputCollector
    }

    private func makeRig(dual: Bool) async throws -> Rig {
        let speech = ScriptedRecognizer()
        let dictation = dual ? ScriptedRecognizer() : nil
        let clock = TestClock()
        let transcriber = DualLiveTranscriber(
            speech: speech, dictation: dictation, inputFormat: ScriptedRecognizer.format,
            tickMS: 10, nowMS: { clock.now })
        let collector = OutputCollector()
        let stream = try await transcriber.start()
        Task { await collector.run(stream) }
        return Rig(transcriber: transcriber, speech: speech, dictation: dictation, clock: clock, collector: collector)
    }

    private static func makeBuffer(frames: Int) -> sending AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: ScriptedRecognizer.format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        return buffer
    }

    func testVolatilePrimaryAndPairedCandidatesFlowThrough() async throws {
        let rig = try await makeRig(dual: true)

        await rig.speech.emit("こんに", 0, 500, final: false)
        await rig.speech.emit("こんにちは", 0, 1_000, final: true)
        await rig.dictation?.emit("こんにちは", 0, 1_100, final: true)

        let paired = await rig.collector.waitUntil { outputs in
            outputs.contains { if case .candidatesReady = $0 { true } else { false } }
        }
        XCTAssertTrue(paired)
        let volatile = await rig.collector.volatileTexts
        let primaries = await rig.collector.primaryCount
        let readies = await rig.collector.readies
        XCTAssertEqual(volatile, ["こんに"])
        XCTAssertEqual(primaries, 1)
        XCTAssertEqual(readies.count, 1)
        XCTAssertEqual(readies.first?.secondaries.map(\.engine), [.dictation])
        try await rig.transcriber.finish()
    }

    func testPrimaryWithoutDictationIsReleasedAfterWaitByTick() async throws {
        let rig = try await makeRig(dual: true)
        await rig.speech.emit("Sだけ", 0, 1_000, final: true)
        _ = await rig.collector.waitUntil { outputs in
            outputs.contains { if case .primary = $0 { true } else { false } }
        }

        rig.clock.advance(toMS: 4_000)

        let released = await rig.collector.waitUntil { outputs in
            outputs.contains { if case .candidatesReady = $0 { true } else { false } }
        }
        XCTAssertTrue(released)
        let readies = await rig.collector.readies
        XCTAssertEqual(readies.count, 1)
        XCTAssertEqual(readies.first?.secondaries.count, 0)
        try await rig.transcriber.finish()
        let after = await rig.collector.readies
        XCTAssertEqual(after.count, 1, "finishで同じprimaryが2回出ない")
    }

    func testFinishReleasesPendingPrimariesAndClosesTheStream() async throws {
        let rig = try await makeRig(dual: true)
        await rig.speech.emit("一つ目", 0, 1_000, final: true)
        await rig.speech.emit("二つ目", 2_000, 3_000, final: true)
        let seen = await rig.collector.waitUntil { outputs in
            outputs.filter { if case .primary = $0 { true } else { false } }.count == 2
        }
        XCTAssertTrue(seen)

        try await rig.transcriber.finish()

        let closed = await rig.collector.waitUntilEnded()
        XCTAssertTrue(closed)
        let readies = await rig.collector.readies
        XCTAssertEqual(readies.map(\.primary.text), ["一つ目", "二つ目"])
    }

    func testSingleModeNeverHasSecondaries() async throws {
        let rig = try await makeRig(dual: false)

        await rig.speech.emit("Sだけで認識", 0, 1_000, final: true)

        let released = await rig.collector.waitUntil { outputs in
            outputs.contains { if case .candidatesReady = $0 { true } else { false } }
        }
        XCTAssertTrue(released)
        let readies = await rig.collector.readies
        XCTAssertEqual(readies.count, 1)
        XCTAssertEqual(readies.first?.secondaries.count, 0)
        let mode = await rig.transcriber.activeMode()
        XCTAssertEqual(mode, .single)
        try await rig.transcriber.finish()
    }

    func testFeedSendsTheSameAudioToBothRecognizers() async throws {
        let rig = try await makeRig(dual: true)

        await rig.transcriber.feed(Self.makeBuffer(frames: 1_600), at: 0)
        await rig.transcriber.feed(Self.makeBuffer(frames: 1_600), at: 1_600)

        let speechFrames = await rig.speech.fedFrames
        let dictationFrames = await rig.dictation?.fedFrames
        XCTAssertEqual(speechFrames, 3_200)
        XCTAssertEqual(dictationFrames, 3_200)
        try await rig.transcriber.finish()
    }

    func testDegradesToSingleWhenDictationLagsForThirtySeconds() async throws {
        let rig = try await makeRig(dual: true)
        // 流した音声は60秒。Dの結果は10秒より遅れた位置のまま、30秒かけて届き続ける
        await rig.transcriber.feed(Self.makeBuffer(frames: 16_000), at: 16_000 * 59)

        await rig.dictation?.emit("遅れた結果", 0, 20_000, final: false)
        // 時計を進める前に、1件目が処理され終わっていること
        let firstSeen = await rig.collector.waitUntil { !$0.isEmpty }
        XCTAssertTrue(firstSeen)
        let before = await rig.transcriber.activeMode()
        XCTAssertEqual(before, .dual)
        rig.clock.advance(toMS: 30_000)
        await rig.dictation?.emit("遅れた結果", 0, 21_000, final: false)

        let logged = await rig.collector.waitUntil { outputs in
            outputs.contains { if case .log = $0 { true } else { false } }
        }
        XCTAssertTrue(logged)
        let mode = await rig.transcriber.activeMode()
        XCTAssertEqual(mode, .single)
        let cancelled = await rig.dictation?.cancelled
        XCTAssertEqual(cancelled, true)
        try await rig.transcriber.finish()
    }

    func testSpeechFinishFailureIsThrownAfterOutputIsClosed() async throws {
        struct Boom: Error {}
        let rig = try await makeRig(dual: true)
        await rig.speech.setFinishError(Boom())

        do {
            try await rig.transcriber.finish()
            XCTFail("Sの失敗は投げる")
        } catch {
            XCTAssertTrue(error is Boom)
        }
        let ended = await rig.collector.waitUntilEnded()
        XCTAssertTrue(ended)
    }

    func testCancelStopsBothAndStillReleasesPrimaries() async throws {
        let rig = try await makeRig(dual: true)
        await rig.speech.emit("途中", 0, 1_000, final: true)
        _ = await rig.collector.waitUntil { outputs in
            outputs.contains { if case .primary = $0 { true } else { false } }
        }

        await rig.transcriber.cancel()

        let ended = await rig.collector.waitUntilEnded()
        XCTAssertTrue(ended)
        let speechCancelled = await rig.speech.cancelled
        let dictationCancelled = await rig.dictation?.cancelled
        let readies = await rig.collector.readies
        XCTAssertTrue(speechCancelled)
        XCTAssertEqual(dictationCancelled, true)
        XCTAssertEqual(readies.count, 1)
    }
}
