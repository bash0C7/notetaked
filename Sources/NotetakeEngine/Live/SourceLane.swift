import AVFoundation
import Foundation
import NotetakeCore

public enum SourceLaneError: Error, Equatable {
    /// 生音声は16kHzで、文字起こしの入力とsample数が一致する前提で時刻を求めている
    case unsupportedSampleRate(Double)
    case notIdle
}

/// 1つのsourceのライブ処理。渡された16kHz monoの音声を生音声（`.pcm` / `.meta.jsonl`）へ書き、
/// 同じ音声を`DualLiveTranscriber`へ流し、出てきた確定・暫定・合成の入力を、時刻を壁時計に直して`Event`で渡す。
/// 収録の記録（`timed.jsonl`）・seq・合成の提出は持たない。それは1収録を束ねる`LiveRecordingSession`の役目で、
/// 1収録に複数のlaneを置ける（lane同士は互いを知らない）。
///
/// 入力は`InputMode`で選ぶ。今は呼び出し側が`feed`で渡す`.push`（iPhone・Watch）だけで、
/// capture-daemonが書いたファイルを読む入力（Mac）は、`InputMode`へ足す
public actor SourceLane {
    public enum InputMode: Sendable {
        /// 呼び出し側が`feed`で渡す。生音声はこのlaneが書く
        case push
    }

    public struct Configuration: Sendable {
        public var source: Source
        /// `<source>.pcm`・`<source>.meta.jsonl`を書く先。発話の音量もここから読む
        public var captureDirectory: URL
        /// 収録の始めの入力機器。音声のmetaに入力機器の記録が無い発話の入力機器にもなる
        public var inputDevice: InputDevice
        public var inputMode: InputMode
        /// 合成の待ち行列での優先度。mic収録は`.mic`、Watch収録やsystem音声は`.watch`
        public var priority: FusionQueuePolicy.Priority
        /// 発話の壁時計の範囲の水平方位（空間収録だけ）。nilなら方位を付けない
        public var direction: (@Sendable (_ startMS: Int64, _ endMS: Int64) async -> Direction?)?

        public init(
            source: Source = .mic, captureDirectory: URL, inputDevice: InputDevice, inputMode: InputMode = .push,
            priority: FusionQueuePolicy.Priority = .mic,
            direction: (@Sendable (_ startMS: Int64, _ endMS: Int64) async -> Direction?)? = nil
        ) {
            self.source = source
            self.captureDirectory = captureDirectory
            self.inputDevice = inputDevice
            self.inputMode = inputMode
            self.priority = priority
            self.direction = direction
        }
    }

    /// Sの確定（L1）の候補。時刻は壁時計。収録の記録へ書くかは`LiveRecordingSession`が決める
    public struct Piece: Sendable, Equatable {
        /// 確定のsegのidと、後から届く合成の入力・結果の発話idを兼ねる
        public var id: UUID
        public var text: String
        public var startMS: Int64
        public var endMS: Int64
        public var confidence: Double?
        public var levelDBFS: Double
        public var input: InputDevice
        public var direction: Direction?
    }

    public enum Event: Sendable {
        /// L0（暫定）
        case volatile(String)
        /// Sの確定（L1）の候補
        case l1(Piece)
        /// 合成（L2）の入力の組。`l1`で出した発話と同じid。候補の時刻は壁時計のms
        case candidatesReady(id: UUID, primary: FusionCandidate, secondaries: [FusionCandidate])
        case log(String)
        case failure(LiveFailure)
        /// 失敗していた操作が戻った
        case recovered(LiveOperation)
    }

    private enum Phase {
        case idle
        case opened
        case running
        case stopping
        case closed
    }

    public nonisolated let source: Source
    public nonisolated let priority: FusionQueuePolicy.Priority

    private let configuration: Configuration
    private let transcriber: DualLiveTranscriber
    private let converter: AudioConverter

    private var phase = Phase.idle
    private var emit: @Sendable (Event) -> Void = { _ in }
    private var writer: RawAudioWriter?
    private var locator = LivePieceLocator(firstSample: 0)
    /// `l1`を出した発話の壁時計の範囲。合成の入力の主候補の時刻にする（出せなかった発話の入力は捨てる）
    private var located: [UUID: LivePieceLocator.Location] = [:]
    private var forwardTask: Task<Void, Never>?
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

    public init(configuration: Configuration, transcriber: DualLiveTranscriber) throws {
        let inputFormat = transcriber.inputFormat
        guard inputFormat.sampleRate == Double(CapturePCM.sampleRate) else {
            throw SourceLaneError.unsupportedSampleRate(inputFormat.sampleRate)
        }
        self.configuration = configuration
        self.source = configuration.source
        self.priority = configuration.priority
        self.transcriber = transcriber
        converter = try AudioConverter(from: PCMBuffer.captureFormat(), to: inputFormat)
    }

    /// 入力の用意（生音声を開く）。`LiveRecordingSession`が収録の記録を書いた後、文字起こしを始める前に呼ぶ
    public func open() throws {
        guard phase == .idle else { throw SourceLaneError.notIdle }
        switch configuration.inputMode {
        case .push:
            let writer = try RawAudioWriter(directory: configuration.captureDirectory, source: source)
            writer.noteDevice(configuration.inputDevice)
            self.writer = writer
        }
        phase = .opened
    }

    /// 文字起こしを始める。以後の出来事は`emit`へ、出た順に同期で渡す
    public func start(emit: @escaping @Sendable (Event) -> Void) async throws {
        guard phase == .opened else { throw SourceLaneError.notIdle }
        self.emit = emit
        let outputs = try await transcriber.start()
        phase = .running
        forwardTask = Task {
            for await output in outputs { await self.accept(output) }
        }
    }

    /// 16kHz monoのsampleを、生音声へ書き、文字起こしへ流す。`bufferStartMS`はその音声の先頭の壁時計（epoch ms）。
    /// 生音声の先頭sampleの番号を返す。書けなかった音声は文字起こしへも流さず（番号を生音声と揃えるため）、nilを返す。
    /// 呼び出しは逐次にする
    @discardableResult
    public func feed(samples: [Float], bufferStartMS: Int64) async -> Int64? {
        guard phase == .running, let writer, !samples.isEmpty else { return nil }
        isFeeding = true
        defer { isFeeding = false }
        let first: Int64
        do {
            try writeFault?()
            first = try writer.write(samples: samples, bufferStartMS: bufferStartMS)
            if writeFailing {
                writeFailing = false
                emit(.recovered(.rawAudio(source)))
            }
        } catch {
            // 書けなかった音声は文字起こしへも流さないので、収録が実質止まる。失敗が始まった時に1度だけ利用者へ伝える
            if !writeFailing {
                writeFailing = true
                emit(.failure(LiveFailure(operation: .rawAudio(source), message: "生音声を書けません。収録が止まっています: \(error)")))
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

    /// 生音声の今の位置。まとまり（Watchの小片など）を書く前に控える。書き手が無ければnil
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
            emit(.failure(LiveFailure(operation: .rawAudio(source), message: "生音声を書き直す位置へ戻せません: \(error)")))
        }
    }

    /// 入力機器の変更。次に書く音声から、生音声のmetaへdevice行を足し、以後の発話の入力機器にする
    public func noteInput(_ device: InputDevice) {
        writer?.noteDevice(device)
    }

    /// 生音声のmetaへ方位の行を足す。`sample`は`feed`が返した番号から数える
    public func noteDirection(sample: Int64, endSample: Int64, direction: Direction) {
        guard phase == .running, let writer else { return }
        do {
            try writer.appendDirection(sample: sample, endSample: endSample, direction: direction)
        } catch {
            report("方位を書けません: \(error)")
        }
    }

    /// 文字起こしの残りを出し切り、生音声を閉じる。出し切った分の`Event`は、戻る前に全て渡し終える
    public func stop() async {
        guard phase == .running else { return }
        phase = .stopping
        // 流している最中の音声を、finishの前に流し終える
        while isFeeding { try? await Task.sleep(for: .milliseconds(5)) }
        do {
            try await transcriber.finish()
        } catch {
            emit(.log("文字起こしの終了で失敗しました: \(error)"))
            await transcriber.cancel()
        }
        await forwardTask?.value
        forwardTask = nil
        closeWriter()
        phase = .closed
    }

    /// 出し切らずに打ち切る（アプリの終了、始めるのに失敗した収録の後始末）。始めていなくても呼べる
    public func abort() async {
        switch phase {
        case .idle, .closed:
            return
        case .opened:
            break
        case .running, .stopping:
            await transcriber.cancel()
            await forwardTask?.value
            forwardTask = nil
        }
        closeWriter()
        phase = .closed
    }

    private func closeWriter() {
        writer?.close()
        writer = nil
    }

    // MARK: - 文字起こしの出力

    private func accept(_ output: LiveLayerOutput) async {
        switch output {
        case .volatile(let text):
            emit(.volatile(text))
        case .primary(let id, let candidate):
            await acceptPrimary(id: id, candidate: candidate)
        case .candidatesReady(let id, let primary, let secondaries):
            // 確定を出せなかった発話は、合成しても書き込み先が無い
            guard let location = located.removeValue(forKey: id) else { return }
            var wallPrimary = primary
            wallPrimary.startMS = location.startMS
            wallPrimary.endMS = location.endMS
            emit(.candidatesReady(id: id, primary: wallPrimary, secondaries: secondaries.map(wallClock)))
        case .log(let message):
            emit(.log(message))
        case .error(let message):
            emit(
                .failure(
                    LiveFailure(
                        operation: .transcription(source),
                        message: "\(source.rawValue)のライブの文字起こしが止まりました: \(message)")))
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
        let pcmURL = CaptureSessionPaths.pcmURL(sessionDirectory: configuration.captureDirectory, source: source)
        let level: Double
        do {
            level = AudioLevel.dbfs(try PCMTailReader.samples(in: location.samples, of: pcmURL))
        } catch {
            report("発話の音量を読めません: \(error)")
            level = -120
        }
        let direction = await configuration.direction?(location.startMS, location.endMS)
        emit(
            .l1(
                Piece(
                    id: id, text: candidate.text, startMS: location.startMS, endMS: location.endMS,
                    confidence: candidate.confidence, levelDBFS: level,
                    input: location.input ?? configuration.inputDevice, direction: direction)))
    }

    /// 基準点が無ければ、feed開始からのmsのまま渡す（合成の文脈の並びが崩れるだけで、文は変わらない）
    private func wallClock(_ candidate: FusionCandidate) -> FusionCandidate {
        guard let location = locator.locate(startMS: candidate.startMS, endMS: candidate.endMS) else { return candidate }
        var moved = candidate
        moved.startMS = location.startMS
        moved.endMS = location.endMS
        return moved
    }

    /// 同じ失敗が続く間は1度だけ伝える
    private func report(_ message: String) {
        guard message != lastReported else { return }
        lastReported = message
        emit(.log(message))
    }
}
