import AVFoundation
import Foundation
import NotetakeCore
import NotetakeEngine

/// 収録中、1つのsourceの生音声を末尾まで追いかけて文字起こしする（S・Dの2系統。暫定L0、Sの確定L1、合成の入力）。
/// `DualLiveTranscriber`の時刻は文字起こしへ最初に渡したsampleを0とするmsなので、`.meta.jsonl`のanchorから壁時計に直す
/// （確定のsegと同じ基準。合成の入力の候補も直し、複数sourceの文脈を時系列に並べられるようにする）。
/// 入力機器はdevice行から、音量は発話の範囲のsampleから求める
actor LiveTranscription {
    struct Piece: Sendable {
        /// 確定のsegのidと、後から届く合成の入力・結果の発話idを兼ねる
        let id: UUID
        let text: String
        let startMS: Int64
        let endMS: Int64
        let confidence: Double?
        let levelDBFS: Double
        let input: InputDevice
    }

    enum Output: Sendable {
        case volatile(String)
        /// Sの確定（L1）
        case final(Piece)
        /// 合成（L2）の入力。`final`で出した発話と同じid。候補の時刻は壁時計のms
        case candidates(id: UUID, primary: FusionCandidate, secondaries: [FusionCandidate])
        case log(String)
        /// 文字起こしが途中で止まるなど、以後の発話が出なくなる失敗
        case error(String)
    }

    enum SetupError: Error, Equatable {
        /// 生音声は16kHzで、文字起こしの入力とsample数が一致する前提で時刻を求めている
        case unsupportedSampleRate(Double)
    }

    /// 文字起こしの入力が生音声と同じsample rateか確かめる。違えば時刻の対応が崩れる
    static func validateInputSampleRate(_ rate: Double) throws {
        guard rate == Double(CapturePCM.sampleRate) else { throw SetupError.unsupportedSampleRate(rate) }
    }

    private static let pollInterval: Duration = .milliseconds(100)

    private let source: Source
    private let pcmURL: URL
    private let pcm: PCMTailReader
    private let meta: MetaTailReader
    private var locator: LivePieceLocator
    private let transcriber: DualLiveTranscriber
    private let sourceFormat: AVAudioFormat
    private let converter: AudioConverter
    private var fedFrames: AVAudioFramePosition = 0
    private var pollTask: Task<Void, Never>?
    private var forwardTask: Task<Void, Never>?
    private var continuation: AsyncStream<Output>.Continuation?
    /// `final`を出した発話の壁時計の範囲。合成の入力の主候補の時刻にする（出せなかった発話の入力は捨てる）
    private var located: [UUID: LivePieceLocator.Location] = [:]
    private var lastReportedError: String?

    /// `startAtEnd`がtrueなら、生音声の現在の末尾から読む（serveが収録を途中から引き継ぐ時）
    init(
        source: Source, sessionDirectory: URL, locale: Locale, glossary: Glossary, mode: DualLiveTranscriber.Mode,
        startAtEnd: Bool
    ) async throws {
        self.source = source
        pcmURL = CaptureSessionPaths.pcmURL(sessionDirectory: sessionDirectory, source: source)
        let firstSample = startAtEnd ? PCMTailReader.sampleCount(of: pcmURL) : 0
        pcm = PCMTailReader(url: pcmURL, startSample: firstSample)
        meta = MetaTailReader(url: CaptureSessionPaths.metaURL(sessionDirectory: sessionDirectory, source: source))
        locator = LivePieceLocator(firstSample: firstSample)
        transcriber = try await DualLiveTranscriber(locale: locale, glossary: glossary, mode: mode)
        try Self.validateInputSampleRate(transcriber.inputFormat.sampleRate)
        let sourceFormat = PCMBuffer.captureFormat()
        self.sourceFormat = sourceFormat
        converter = try AudioConverter(from: sourceFormat, to: transcriber.inputFormat)
    }

    func start() async throws -> AsyncStream<Output> {
        let outputs = try await transcriber.start()
        let (stream, continuation) = AsyncStream<Output>.makeStream()
        self.continuation = continuation
        forwardTask = Task {
            for await output in outputs {
                self.accept(output)
            }
        }
        pollTask = Task {
            while !Task.isCancelled {
                await self.pollOnce()
                try? await Task.sleep(for: Self.pollInterval)
            }
        }
        return stream
    }

    /// 文字起こしを打ち切る。最後の数秒の発話は出ないことがある（確定済みの発話の合成の入力は出し切る）
    func stop() async {
        pollTask?.cancel()
        await pollTask?.value
        await transcriber.cancel()
        await forwardTask?.value
        continuation?.finish()
    }

    private func pollOnce() async {
        let samples: [Float]
        do {
            samples = try pcm.readNew()
        } catch {
            report("ライブの文字起こしで生音声を読めません: \(error)")
            return
        }
        // 書き手はsampleより先にそのanchorを書くため、sampleを読んだ後にmetaを読めば時刻が揃う。
        // metaを読めなくても、読んだsampleは文字起こしへ渡す
        do {
            for line in try meta.readNew() {
                locator.timeline.apply(line)
            }
        } catch {
            report("ライブの文字起こしで時刻の記録を読めません: \(error)")
        }
        guard !samples.isEmpty else { return }
        do {
            let converted = try converter.convert(try PCMBuffer.make(samples: samples, format: sourceFormat))
            let frames = AVAudioFramePosition(converted.frameLength)
            await transcriber.feed(converted, at: fedFrames)
            fedFrames += frames
        } catch {
            // 渡せなかった分も数え、以後の発話の時刻とsampleの対応を保つ（入力は生音声と同じsample rate）
            fedFrames += AVAudioFramePosition(samples.count)
            report("ライブの文字起こしへ生音声を渡せません: \(error)")
        }
    }

    private func accept(_ output: LiveLayerOutput) {
        switch output {
        case .volatile(let text):
            continuation?.yield(.volatile(text))
        case .primary(let id, let candidate):
            acceptPrimary(id: id, candidate: candidate)
        case .candidatesReady(let id, let primary, let secondaries):
            // 確定を出せなかった発話は、合成しても書き込み先が無い
            guard let location = located.removeValue(forKey: id) else { return }
            var wallPrimary = primary
            wallPrimary.startMS = location.startMS
            wallPrimary.endMS = location.endMS
            continuation?.yield(
                .candidates(id: id, primary: wallPrimary, secondaries: secondaries.map(wallClock)))
        case .log(let message):
            continuation?.yield(.log(message))
        case .error(let message):
            continuation?.yield(.error("\(source.rawValue)のライブの文字起こしが止まりました: \(message)"))
        }
    }

    private func acceptPrimary(id: UUID, candidate: FusionCandidate) {
        guard let location = locator.locate(startMS: candidate.startMS, endMS: candidate.endMS) else {
            // 本文はlog（serve.log）に残さない
            report("時刻の基準点が無いため発話を出せません（\(candidate.text.count)文字、\(candidate.startMS)〜\(candidate.endMS)ms）")
            return
        }
        located[id] = location
        let level: Double
        do {
            level = AudioLevel.dbfs(try PCMTailReader.samples(in: location.samples, of: pcmURL))
        } catch {
            report("発話の音量を読めません: \(error)")
            level = -120
        }
        let input = source == .system ? InputDevice.system : (location.input ?? InputDeviceProbe.current())
        continuation?.yield(
            .final(
                Piece(
                    id: id, text: candidate.text, startMS: location.startMS, endMS: location.endMS,
                    confidence: candidate.confidence, levelDBFS: level, input: input)))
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
        guard message != lastReportedError else { return }
        lastReportedError = message
        continuation?.yield(.log(message))
    }
}
