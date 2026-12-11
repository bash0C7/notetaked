import CoreML
import Foundation
import NotetakeCore

public enum FinalizeRunnerError: Error, CustomStringConvertible {
    case noRawAudio(URL)

    public var description: String {
        switch self {
        case .noRawAudio(let directory):
            return "生音声がありません: \(directory.path)"
        }
    }
}

/// 一段目の認識。SpeechとFluidAudioを呼ぶ本物と、Speechが使えない環境のテストで使う固定の結果の偽物を、同じ形で扱う継ぎ目
public struct FinalizeEngines: Sendable {
    public typealias Transcribe =
        @Sendable (_ source: MappedPCMSampleSource, _ progress: @escaping @Sendable (Double) -> Void) async throws ->
        [DualBatchTranscriber.Item]
    public typealias Diarize =
        @Sendable (_ source: MappedPCMSampleSource, _ speakers: Int?, _ progress: @escaping @Sendable (Double) -> Void)
        async throws -> OfflineSpeakerDiarization.Output

    public var transcribe: Transcribe
    public var diarize: Diarize

    public init(transcribe: @escaping Transcribe, diarize: @escaping Diarize) {
        self.transcribe = transcribe
        self.diarize = diarize
    }

    #if canImport(Speech)
    /// SpeechとFluidAudioの本物。Speechの資産が無ければここで取得する
    @available(macOS 26, iOS 26, *)
    public static func system(
        locale: Locale, glossary: Glossary, mode: DualLiveTranscriber.Mode,
        computeUnits: MLComputeUnits = OfflineSpeakerDiarization.defaultComputeUnits, log: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> FinalizeEngines {
        try await Transcriber.ensureAssets(locale: locale)
        return FinalizeEngines(
            transcribe: { source, progress in
                try await DualBatchTranscriber.transcribe(
                    source: source, locale: locale, glossary: glossary, mode: mode, log: log, progress: progress)
            },
            diarize: { source, speakers, progress in
                try await OfflineSpeakerDiarization.run(
                    source: source, speakers: speakers, computeUnits: computeUnits, progress: progress)
            })
    }

    /// iPhone向けの本物。`system`に、話者分離を使えない時の縮退を足す。
    /// 縮退した時は話者の区間が無いので、全ての発話がownerの発話になる。理由は`notice`へ渡す（本文を含めない）
    @available(macOS 26, iOS 26, *)
    public static func device(
        locale: Locale, glossary: Glossary, mode: DualLiveTranscriber.Mode, owner: String,
        computeUnits: MLComputeUnits = OfflineSpeakerDiarization.defaultComputeUnits,
        prepareDiarizer: (@Sendable () async throws -> Void)? = nil,
        log: @escaping @Sendable (String) -> Void = { _ in }, notice: @escaping @Sendable (String) -> Void
    ) async throws -> FinalizeEngines {
        let engines = try await system(locale: locale, glossary: glossary, mode: mode, computeUnits: computeUnits, log: log)
        return try await engines.withoutDiarizerFallback(
            owner: owner, prepare: prepareDiarizer ?? { try await OfflineSpeakerDiarization.ensureModels(computeUnits: computeUnits) },
            log: log, notice: notice)
    }
    #endif

    /// 話者分離のmodelを用意できない（通信できない等）、または話者分離が失敗した時に、話者分離なしで一段目を続ける形にする。
    /// 話者の区間が空なので全発話がownerになる。取り消し（`CancellationError`、または取り消された文脈で投げられたerror）は縮退せずそのまま投げる
    public func withoutDiarizerFallback(
        owner: String, prepare: @Sendable () async throws -> Void,
        log: @escaping @Sendable (String) -> Void = { _ in }, notice: @escaping @Sendable (String) -> Void
    ) async throws -> FinalizeEngines {
        let reason = "話者分離を行えないため、全ての発話を「\(owner)」として確定しました。通信できる時に「確定し直す」と話者を分けられます"
        do {
            try await prepare()
        } catch {
            // 継続の打ち切りで取得が中断された時に、縮退の通知を書かない
            if CancellationJudge.isCancellation(error) { throw error }
            log("話者分離のmodelを用意できません: \(error)")
            notice(reason)
            var degraded = self
            degraded.diarize = { _, _, progress in
                progress(1)
                return OfflineSpeakerDiarization.Output(turns: [], centroids: [:])
            }
            return degraded
        }
        var tolerant = self
        let diarize = self.diarize
        tolerant.diarize = { source, speakers, progress in
            do {
                return try await diarize(source, speakers, progress)
            } catch {
                if CancellationJudge.isCancellation(error) { throw error }
                log("話者分離に失敗しました: \(error)")
                notice(reason)
                progress(1)
                return OfflineSpeakerDiarization.Output(turns: [], centroids: [:])
            }
        }
        return tolerant
    }
}

/// 一段目の結果。`result`が`finalize.json`、`candidates`が`<prefix>.candidates.jsonl`になる
public struct FinalizeOutput: Sendable {
    public var result: FinalizeResult
    public var candidates: [CandidatesLine]
}

/// 生音声ディレクトリの全sourceを、2系統の一括認識とオフライン話者分離で確定版の発話にする（一段目。合成はしない）。
/// sourceは並行に処理し、1つのsourceの中でも認識と話者分離を並行に走らせる
public enum FinalizeRunner {
    /// 生音声にmicの入力機器の記録が無い時の入力機器
    private static let unknownInput = InputDevice(name: "不明", uid: "unknown", spatial: false)

    public static func run(
        sessionDirectory: URL, run: Int, speakers: Int?, engines: FinalizeEngines,
        progress: @escaping @Sendable (Source, FinalizeProgress.Stage, Double) -> Void
    ) async throws -> FinalizeOutput {
        let sources = [Source.mic, .system].filter {
            FileManager.default.fileExists(atPath: CaptureSessionPaths.pcmURL(sessionDirectory: sessionDirectory, source: $0).path)
        }
        guard !sources.isEmpty else { throw FinalizeRunnerError.noRawAudio(sessionDirectory) }

        // 2つのsourceを順に処理すると、片方のFluidAudioとSpeechの待ちの間にもう片方が止まる。
        // managerはsourceごとに作るので、並行にしても共有の状態は無い
        let results = try await withThrowingTaskGroup(of: (Int, SourceOutput).self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask {
                    (
                        index,
                        try await runSource(
                            source, sessionDirectory: sessionDirectory, speakers: speakers, engines: engines,
                            progress: progress)
                    )
                }
            }
            var collected: [(Int, SourceOutput)] = []
            for try await item in group { collected.append(item) }
            return collected.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return FinalizeOutput(
            result: FinalizeResult(run: run, sources: results.map(\.result)),
            candidates: results.flatMap(\.candidates))
    }

    private struct SourceOutput: Sendable {
        var result: FinalizeSourceResult
        var candidates: [CandidatesLine]
    }

    private static func runSource(
        _ source: Source, sessionDirectory: URL, speakers: Int?, engines: FinalizeEngines,
        progress: @escaping @Sendable (Source, FinalizeProgress.Stage, Double) -> Void
    ) async throws -> SourceOutput {
        let pcm = try MappedPCMSampleSource(
            url: CaptureSessionPaths.pcmURL(sessionDirectory: sessionDirectory, source: source))
        let timeline = CaptureTimeline(
            lines: try MetaTailReader(url: CaptureSessionPaths.metaURL(sessionDirectory: sessionDirectory, source: source))
                .readNew())
        guard pcm.sampleCount > 0 else {
            return SourceOutput(
                result: FinalizeSourceResult(source: source, utterances: [], speakers: []), candidates: [])
        }

        async let transcribed = engines.transcribe(pcm) { progress(source, .transcribe, $0) }
        async let diarization = engines.diarize(pcm, speakers) { progress(source, .diarize, $0) }
        let (items, diarized) = try await (transcribed, diarization)

        let result = try FinalizeAssembler.sourceResult(
            source: source, phrases: items.map(\.phrase), turns: diarized.turns, centroids: diarized.centroids,
            timeline: timeline, levelDBFS: { AudioLevel.dbfs(pcm.samples(in: $0)) }, fallbackInput: unknownInput)
        let candidates = FinalizeAssembler.candidateLines(
            transcribed: items, turns: diarized.turns, utterances: result.utterances)
        return SourceOutput(result: result, candidates: candidates)
    }
}
