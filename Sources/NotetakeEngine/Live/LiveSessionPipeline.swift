import AVFoundation
import Foundation
import NotetakeCore

/// 収録中の表示へ送る出来事
public enum LiveSessionEvent: Sendable {
    /// L0（暫定）
    case volatile(String)
    /// L1の確定と、L2で文が変わった時の同じidの再送。`Utterance.l1Text`があれば直した発話
    case utterance(Utterance)
    case log(String)
    /// 以後の発話が出なくなる失敗など、利用者へ見せる失敗
    case error(String)
}

public enum LiveSessionPipelineError: Error, Equatable {
    /// 生音声は16kHzで、文字起こしの入力とsample数が一致する前提で時刻を求めている
    case unsupportedSampleRate(Double)
    case notIdle
}

/// 端末の中で完結する1回の収録（1つのsource）のライブ処理。iPhoneのmic収録とWatch収録は別のインスタンスを同時に動かせる。
/// 渡された16kHz monoの音声を生音声（`.pcm` / `.meta.jsonl`）へ書き、同じ音声を`DualLiveTranscriber`へ流し、
/// Sの確定（L1）を`timed.jsonl` / `live.txt`へ書き、合成（L2）の結果を同じ発話への改訂として書く。
/// 合成の待ち行列は`FusionService`を他の収録と共有する。
/// Macの`ServeSession`と違い、音声は生音声ファイルを読み直さずに直接受け取る。
///
/// Macの`ServeSession` / `LiveTranscription`と同じ処理を、収録ごとのインスタンスとして持ち直している（統合は見送り）。
/// 片方を直したらもう片方も確かめる。対応:
/// - `acceptPrimary` ← `LiveTranscription.acceptPrimary`（発話の壁時計・音量・入力機器）と`ServeSession.handleFinal`（segの保存・`LiveFusion.register`・表示への送出）
/// - `submitFusion` ← `LiveTranscription.accept`の`.candidatesReady`（候補の壁時計）と`ServeSession.submitFusion`
/// - `handleFusion` ← `ServeSession.handleFusion`（収録中はL2の改訂、閉じた後は`applyRevisions`）
/// - `stop` / `drainFusion` ← `ServeSession.finishRecording` / `drainFusion`（停止は合成を待たず、残りは裏で上限まで待つ）
/// - 区切り（新しいpipelineへ差し替えて古い方を閉じる）は`Recorder.rotate`が行う ← `ServeSession.rotate`
public actor LiveSessionPipeline {
    public struct Configuration: Sendable {
        public var prefix: String
        /// `<prefix>.timed.jsonl`・`.live.txt`を書く先（iPhoneでは`Documents`）
        public var outputDirectory: URL
        /// `<source>.pcm`・`<source>.meta.jsonl`を書く先
        public var captureDirectory: URL
        public var source: Source
        public var platform: Platform
        public var deviceID: String
        public var deviceName: String
        public var owner: String
        public var glossary: Glossary
        /// 合成の待ち行列での優先度。mic収録は`.mic`、Watch収録は`.watch`
        public var priority: FusionQueuePolicy.Priority
        /// 収録の始めの入力機器
        public var input: InputDevice
        /// 収録を閉じた後、残った合成を待つ上限。応答しないmodelで`settled()`が長引かないようにする
        public var drainTimeout: Duration
        public var now: @Sendable () -> Date
        /// 発話の壁時計の範囲の水平方位（空間収録だけ）。nilなら方位を付けない
        public var direction: (@Sendable (_ startMS: Int64, _ endMS: Int64) async -> Direction?)?

        public init(
            prefix: String, outputDirectory: URL, captureDirectory: URL, source: Source = .mic, platform: Platform = .ios,
            deviceID: String, deviceName: String, owner: String, glossary: Glossary = Glossary(),
            priority: FusionQueuePolicy.Priority = .mic, input: InputDevice,
            drainTimeout: Duration = .seconds(5), now: @escaping @Sendable () -> Date = { Date() },
            direction: (@Sendable (_ startMS: Int64, _ endMS: Int64) async -> Direction?)? = nil
        ) {
            self.prefix = prefix
            self.outputDirectory = outputDirectory
            self.captureDirectory = captureDirectory
            self.source = source
            self.platform = platform
            self.deviceID = deviceID
            self.deviceName = deviceName
            self.owner = owner
            self.glossary = glossary
            self.priority = priority
            self.input = input
            self.drainTimeout = drainTimeout
            self.now = now
            self.direction = direction
        }
    }

    private enum Phase {
        case idle
        case recording
        case stopping
        case closed
    }

    public nonisolated let prefix: String
    public nonisolated let events: AsyncStream<LiveSessionEvent>

    private let configuration: Configuration
    private let transcriber: DualLiveTranscriber
    private let fusionQueue: FusionService
    private let archive = SessionArchive()
    private let converter: AudioConverter
    private let continuation: AsyncStream<LiveSessionEvent>.Continuation

    private var phase = Phase.idle
    private var writer: RawAudioWriter?
    private var locator = LivePieceLocator(firstSample: 0)
    private var reconciler = Reconciler()
    private var fusion = LiveFusion()
    private var seq = 0
    /// `primary`を出した発話の壁時計の範囲。合成の入力の主候補の時刻にする
    private var located: [UUID: LivePieceLocator.Location] = [:]
    /// 合成へ出して、結果がまだ届いていない発話
    private var waiting: Set<UUID> = []
    private var forwardTask: Task<Void, Never>?
    private var drainTask: Task<Void, Never>?
    private var isFeeding = false
    /// 文字起こしへ渡したsample番号の端。生音声を`rollback`で戻して同じ範囲を書き直しても、
    /// 文字起こしへは二度渡さない（同じ範囲の重複で、同じ発話が二重に出ないように）
    private var transcribedUpTo: Int64 = 0
    private var lastReported: String?
    /// 生音声を書けない状態が続いている。書けたら戻し、次の失敗でまた伝える
    private var writeFailing = false
    /// テストが生音声の書き込みの失敗を起こすための差し込み口。書き込みの直前に呼び、投げたら書けなかった扱いにする
    var writeFault: (@Sendable () throws -> Void)?

    func setWriteFault(_ fault: (@Sendable () throws -> Void)?) {
        writeFault = fault
    }

    public init(configuration: Configuration, transcriber: DualLiveTranscriber, fusion: FusionService) throws {
        let inputFormat = transcriber.inputFormat
        guard inputFormat.sampleRate == Double(CapturePCM.sampleRate) else {
            throw LiveSessionPipelineError.unsupportedSampleRate(inputFormat.sampleRate)
        }
        self.configuration = configuration
        self.prefix = configuration.prefix
        self.transcriber = transcriber
        self.fusionQueue = fusion
        converter = try AudioConverter(from: PCMBuffer.captureFormat(), to: inputFormat)
        (events, continuation) = AsyncStream.makeStream()
    }

    /// 収録を始める。出力ファイルへ収録の記録を書き、生音声を開き、文字起こしを始める。
    /// 失敗したら書きかけの収録を閉じて投げる（`events`も閉じる）
    public func begin() async throws {
        guard phase == .idle else { throw LiveSessionPipelineError.notIdle }
        let configuration = self.configuration
        let startedMS = Self.ms(configuration.now())
        await archive.begin(prefix: configuration.prefix, in: configuration.outputDirectory, livePlatform: configuration.platform)
        do {
            try FileManager.default.createDirectory(at: configuration.outputDirectory, withIntermediateDirectories: true)
            try await archive.appendLive(
                .session(SessionRecord(id: configuration.prefix, started: startedMS, owner: configuration.owner)))
            try await archive.appendLive(
                .device(
                    DeviceRecord(
                        device: configuration.deviceID, deviceName: configuration.deviceName, owner: configuration.owner,
                        platform: configuration.platform, offsetMS: 0)))
            let writer = try RawAudioWriter(directory: configuration.captureDirectory, source: configuration.source)
            writer.noteDevice(configuration.input)
            self.writer = writer
            // 収録後の確定（L3）と、落ちた後の続きが、出力先と端末・ownerを辿るための記録（Macのserveが書く`session.json`と同じ）
            try JSONFile.write(
                CaptureSessionInfo(
                    outputDirectory: configuration.outputDirectory.path, device: configuration.deviceID,
                    deviceName: configuration.deviceName, owner: configuration.owner,
                    platform: configuration.platform),
                to: CaptureSessionPaths.sessionInfoURL(sessionDirectory: configuration.captureDirectory))
            let outputs = try await transcriber.start()
            phase = .recording
            forwardTask = Task {
                for await output in outputs { await self.accept(output) }
            }
        } catch {
            writer?.close()
            writer = nil
            await archive.abandonCurrent()
            phase = .closed
            continuation.finish()
            throw error
        }
    }

    /// 16kHz monoのsampleを、生音声へ書き、文字起こしへ流す。`bufferStartMS`はその音声の先頭の壁時計（epoch ms）。
    /// 生音声の先頭sampleの番号を返す。書けなかった音声は文字起こしへも流さず（番号を生音声と揃えるため）、nilを返す。
    /// 呼び出しは逐次にする
    @discardableResult
    public func feed(samples: [Float], bufferStartMS: Int64) async -> Int64? {
        guard phase == .recording, let writer, !samples.isEmpty else { return nil }
        isFeeding = true
        defer { isFeeding = false }
        let first: Int64
        do {
            try writeFault?()
            first = try writer.write(samples: samples, bufferStartMS: bufferStartMS)
            writeFailing = false
        } catch {
            // 書けなかった音声は文字起こしへも流さないので、収録が実質止まる。失敗が始まった時に1度だけ利用者へ伝える
            if !writeFailing {
                writeFailing = true
                continuation.yield(.error("生音声を書けません。収録が止まっています: \(error)"))
            }
            return nil
        }
        // 書き直した範囲は渡し済みなので、まだ渡していない先の分だけを渡す
        let skip = Int(max(0, min(Int64(samples.count), transcribedUpTo - first)))
        transcribedUpTo = max(transcribedUpTo, first + Int64(samples.count))
        guard skip < samples.count else { return first }
        do {
            let fresh = skip == 0 ? samples : Array(samples[skip...])
            let converted = try converter.convert(try PCMBuffer.make(samples: fresh, format: PCMBuffer.captureFormat()))
            await transcriber.feed(converted, at: first + Int64(skip))
        } catch {
            report("文字起こしへ音声を渡せません: \(error)")
        }
        return first
    }

    /// 生音声の今の位置。まとまり（Watchの小片など）を書く前に控える。収録中でなければnil
    public func checkpoint() -> RawAudioCheckpoint? {
        try? writer?.checkpoint()
    }

    /// `checkpoint`より後に書いた生音声を捨てて戻す（まとまりの途中で失敗した時、書き手が落ちて開き直した時）。
    /// 失敗は伝える（戻せないと、続きの音声が二重になる）
    public func rollback(to checkpoint: RawAudioCheckpoint) {
        guard let writer else { return }
        do {
            try writer.rollback(to: checkpoint)
        } catch {
            continuation.yield(.error("生音声を書き直す位置へ戻せません: \(error)"))
        }
    }

    /// 入力機器の変更。次に書く音声から、生音声のmetaへdevice行を足し、以後の発話の入力機器にする
    public func noteInput(_ device: InputDevice) {
        writer?.noteDevice(device)
    }

    /// 生音声のmetaへ方位の行を足す。`sample`は`feed`が返した番号から数える
    public func noteDirection(sample: Int64, endSample: Int64, direction: Direction) {
        guard phase == .recording, let writer else { return }
        do {
            try writer.appendDirection(sample: sample, endSample: endSample, direction: direction)
        } catch {
            report("方位を書けません: \(error)")
        }
    }

    /// 収録を閉じる。文字起こしの残りを出し切って`session_end`を書き、その時点の発話で`final.md`を書く。
    /// 合成の残りは待たない（止める操作の応答を遅らせないため）。残りは裏で上限まで待ち、届いた分を閉じた収録へ足す
    /// （待ち終えるのは`settled()`）。2回目以降は何もしない
    public func stop() async {
        guard phase == .recording else { return }
        phase = .stopping
        // 流している最中の音声を、finishの前に流し終える
        while isFeeding { try? await Task.sleep(for: .milliseconds(5)) }
        do {
            try await transcriber.finish()
        } catch {
            continuation.yield(.log("文字起こしの終了で失敗しました: \(error)"))
            await transcriber.cancel()
        }
        await forwardTask?.value
        forwardTask = nil
        // 閉じた後の状態へ先に移す。`endCurrent`の待ちの間に届く結果が、書けない収録中の入口へ入らないようにする
        phase = .closed
        do {
            try await archive.endCurrent(endedMS: Self.ms(configuration.now()))
        } catch {
            continuation.yield(.error("収録の終了を書けません: \(error)"))
        }
        writer?.close()
        writer = nil
        drainTask = Task { await self.drainFusion() }
    }

    /// 開始した収録を、`session_end`を書かずに打ち切る（アプリの終了など）。以後`events`は閉じる
    public func abort() async {
        guard phase == .recording || phase == .stopping else { return }
        phase = .closed
        await transcriber.cancel()
        await forwardTask?.value
        forwardTask = nil
        await archive.abandonCurrent()
        writer?.close()
        writer = nil
        await fusionQueue.forget(waiting)
        waiting = []
        continuation.finish()
    }

    /// `stop()`の後、合成の残りを待ち終えて`events`が閉じるまで待つ。`stop()`の前に呼んでも待たない
    public func settled() async {
        await drainTask?.value
    }

    // MARK: - 文字起こしの出力

    private func accept(_ output: LiveLayerOutput) async {
        switch output {
        case .volatile(let text):
            continuation.yield(.volatile(text))
        case .primary(let id, let candidate):
            await acceptPrimary(id: id, candidate: candidate)
        case .candidatesReady(let id, let primary, let secondaries):
            await submitFusion(id: id, primary: primary, secondaries: secondaries)
        case .log(let message):
            continuation.yield(.log(message))
        case .error(let message):
            continuation.yield(.error("\(configuration.source.rawValue)のライブの文字起こしが止まりました: \(message)"))
        }
    }

    private func acceptPrimary(id: UUID, candidate: FusionCandidate) async {
        guard !candidate.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let writer { locator.timeline = writer.timeline }
        guard let location = locator.locate(startMS: candidate.startMS, endMS: candidate.endMS) else {
            // 本文は端末の外へ出るlog（診断の取り出し）に残さない
            report("時刻の基準点が無いため発話を出せません（\(candidate.text.count)文字、\(candidate.startMS)〜\(candidate.endMS)ms）")
            return
        }
        located[id] = location
        let pcmURL = CaptureSessionPaths.pcmURL(sessionDirectory: configuration.captureDirectory, source: configuration.source)
        let level: Double
        do {
            level = AudioLevel.dbfs(try PCMTailReader.samples(in: location.samples, of: pcmURL))
        } catch {
            report("発話の音量を読めません: \(error)")
            level = -120
        }
        let direction = await configuration.direction?(location.startMS, location.endMS)
        seq += 1
        let segment = Segment(
            id: id, session: configuration.prefix, seq: seq, device: configuration.deviceID,
            deviceName: configuration.deviceName, owner: configuration.owner, platform: configuration.platform,
            source: configuration.source, input: location.input ?? configuration.input, start: location.startMS,
            end: location.endMS, text: candidate.text, confidence: candidate.confidence, levelDBFS: level,
            direction: direction, clockOffsetMS: 0, receivedAt: Self.ms(configuration.now()))
        do {
            try await archive.appendLive(.segment(segment))
        } catch {
            continuation.yield(.error("発話を保存できません: \(error)"))
            return
        }
        fusion.register(id: id, l1Text: candidate.text)
        for utterance in reconciler.apply(.segment(segment)) {
            continuation.yield(.utterance(utterance))
        }
    }

    private func submitFusion(id: UUID, primary: FusionCandidate, secondaries: [FusionCandidate]) async {
        // 確定を保存できなかった発話は、合成しても書き込み先が無い
        guard fusion.isWaiting(id: id), let location = located.removeValue(forKey: id) else { return }
        var wallPrimary = primary
        wallPrimary.startMS = location.startMS
        wallPrimary.endMS = location.endMS
        let request = FusionRequest(
            primary: wallPrimary, secondaries: secondaries.map(wallClock), glossary: configuration.glossary.all)
        waiting.insert(id)
        await fusionQueue.submit(id: id, request: request, priority: configuration.priority) { [weak self] outcome in
            await self?.handleFusion(id: id, outcome: outcome)
        }
    }

    /// 基準点が無ければ、feed開始からのmsのまま渡す（合成の文脈の並びが崩れるだけで、文は変わらない）
    private func wallClock(_ candidate: FusionCandidate) -> FusionCandidate {
        guard let location = locator.locate(startMS: candidate.startMS, endMS: candidate.endMS) else { return candidate }
        var moved = candidate
        moved.startMS = location.startMS
        moved.endMS = location.endMS
        return moved
    }

    // MARK: - 合成の結果

    /// 同じidのsegへのL2の改訂として書き、文が変わったら同じidの発話を送り直す。
    /// 収録を閉じた後に届いた結果は、閉じた収録の`timed.jsonl`へ足して`final.md`を書き直す
    private func handleFusion(id: UUID, outcome: FusionOutcome) async {
        waiting.remove(id)
        guard let revision = fusion.revision(id: id, outcome: outcome) else { return }
        do {
            if phase == .closed {
                try await archive.applyRevisions([revision], prefix: configuration.prefix, in: configuration.outputDirectory)
            } else {
                do {
                    try await archive.appendLive(.revision(revision))
                } catch SessionArchiveError.recording {
                    // 待つ間に収録が閉じた
                    try await archive.applyRevisions(
                        [revision], prefix: configuration.prefix, in: configuration.outputDirectory)
                }
            }
        } catch {
            continuation.yield(.log("合成の結果を書けません（L1のまま）: \(error)"))
            return
        }
        if let utterance = fusion.applied(revision, to: &reconciler) {
            continuation.yield(.utterance(utterance))
        }
    }

    /// 合成の残りを上限まで待つ。上限を過ぎたら取り下げる（残りはL1のまま。収録後の確定（L3）が合成し直す）
    private func drainFusion() async {
        let deadline = ContinuousClock.now.advanced(by: configuration.drainTimeout)
        while !waiting.isEmpty, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        if !waiting.isEmpty {
            await fusionQueue.forget(waiting)
            waiting = []
            continuation.yield(.log("\(configuration.prefix): ライブの合成が間に合わなかったため、残りはL1のまま閉じます"))
        }
        continuation.finish()
    }

    /// 同じ失敗が続く間は1度だけ伝える
    private func report(_ message: String) {
        guard message != lastReported else { return }
        lastReported = message
        continuation.yield(.log(message))
    }

    private static func ms(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }
}
