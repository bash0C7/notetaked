import CoreML
import FluidAudio
import Foundation
import NotetakeCore

/// 話者分離の方式
public enum DiarizerKind: String, Codable, Sendable, CaseIterable {
    /// pyannote系（segmentation + embedding + クラスタリング）。音声の全体を見て声の特徴で集める
    case offline
    /// Sortformer（end-to-end。同時に4人まで）
    case sortformer
    /// LS-EEND（end-to-end）
    case lseend
}

/// 話者分離の調整値。方式ごとに効くものだけが使われる
public struct DiarizerTuning: Sendable, Equatable {
    /// offline: クラスタリングの併合の距離。大きいほど併合して話者が減る
    public var clusteringThreshold: Double
    /// offline: 人数を指定した時の併合の距離。人数が決まっていれば過分割を距離で抑える必要が無く、
    /// 高い距離は指定した人数に届かない（0.9で3人を指定しても2人）ため、`clusteringThreshold`とは別にする
    public var clusteringThresholdWithSpeakers: Double
    /// offline: VBxの`Fa`。大きいほど声の特徴を信じて話者が増えやすい
    public var vbxFa: Double
    /// offline: embeddingを取る区間の最短。これより短い区間は捨てられる
    public var minSegmentDuration: Double
    /// この秒数より短い区間を捨てる
    public var minDurationOn: Double
    /// この秒数より短い同じ話者の区間の隙間を埋める
    public var minDurationOff: Double
    /// sortformer / lseend: 発話の始まり・終わりと見なす確率
    public var onsetThreshold: Float
    public var offsetThreshold: Float

    public init(
        clusteringThreshold: Double = 0.6, clusteringThresholdWithSpeakers: Double = 0.6, vbxFa: Double = 0.07, minSegmentDuration: Double = 1.0,
        minDurationOn: Double = 0, minDurationOff: Double = 0, onsetThreshold: Float = 0.5,
        offsetThreshold: Float = 0.5
    ) {
        self.clusteringThreshold = clusteringThreshold
        self.clusteringThresholdWithSpeakers = clusteringThresholdWithSpeakers
        self.vbxFa = vbxFa
        self.minSegmentDuration = minSegmentDuration
        self.minDurationOn = minDurationOn
        self.minDurationOff = minDurationOff
        self.onsetThreshold = onsetThreshold
        self.offsetThreshold = offsetThreshold
    }

    /// FluidAudioの既定そのまま（改修前の値）
    public static let fluidAudioDefault = DiarizerTuning()

    /// 計測で選んだofflineの調整値（`docs/eval/2026-12-11-diarization.md`）。
    /// 過統合（`vbxFa`を上げて直す）と過分割（`clusteringThreshold`を上げて直す）が両立する範囲は狭く、
    /// 全fixtureで人数が合う組は無かった。`clusteringThreshold`は0.85〜0.9で人数が合う数が最大になり、
    /// 0.825で過分割が出るため、その中央。過分割を避ける側へ倒した
    public static let offlineTuned = DiarizerTuning(
        clusteringThreshold: 0.875, clusteringThresholdWithSpeakers: 0.7, vbxFa: 0.3, minSegmentDuration: 0.5)
}

/// 生音声の全体に対する話者分離。話者ごとの区間と、`speakerDatabase`のcentroidを返す
public enum OfflineSpeakerDiarization {
    public struct Output: Sendable {
        public var turns: [SpeakerTurn]
        /// 話者id（`S1`）ごとの声の特徴。offline以外の方式では空
        public var centroids: [String: [Float]]

        public init(turns: [SpeakerTurn], centroids: [String: [Float]]) {
            self.turns = turns
            self.centroids = centroids
        }
    }

    /// 既定は`.cpuAndNeuralEngine`。`.all`と速さが同じでメモリのpeakが小さく、処理後にメモリが戻る。
    /// Macの`.cpuAndGPU`は`invalidConfiguration("Expected 256-dim embeddings, got 512")`で失敗する（spike節6）
    public static let defaultComputeUnits: MLComputeUnits = .cpuAndNeuralEngine

    /// 確定処理の既定の方式
    public static let defaultKind: DiarizerKind = .offline

    /// `kind`の既定の調整値
    public static func defaultTuning(for kind: DiarizerKind) -> DiarizerTuning {
        kind == .offline ? .offlineTuned : .fluidAudioDefault
    }

    /// - `speakers`は話者の人数の目標で、必ずその人数になるとは限らない（`clustering.numSpeakers`）。
    ///   sortformer / lseendは人数を受けない
    /// - `tuning`がnilなら`defaultTuning(for: kind)`
    /// - managerは呼ぶたびに作る（`Sendable`でなく、sourceの並行で共有するとisolationをまたぐため。
    ///   既定の`computeUnits`では共有しても時間とメモリが変わらなかった）
    /// - 話者のmodelは初回だけ取得する。取得できなければthrowする
    /// - 音声に発話が無ければ（`noSpeechDetected`）、区間の無い結果を返す
    public static func run(
        source: MappedPCMSampleSource, speakers: Int?, kind: DiarizerKind = defaultKind, tuning: DiarizerTuning? = nil,
        computeUnits: MLComputeUnits = defaultComputeUnits, progress: @escaping @Sendable (Double) -> Void
    ) async throws -> Output {
        let tuning = tuning ?? defaultTuning(for: kind)
        switch kind {
        case .offline:
            return try await runOffline(
                source: source, speakers: speakers, tuning: tuning, computeUnits: computeUnits, progress: progress)
        case .sortformer:
            return try await runSortformer(source: source, tuning: tuning, computeUnits: computeUnits, progress: progress)
        case .lseend:
            return try await runLSEEND(source: source, tuning: tuning, computeUnits: computeUnits, progress: progress)
        }
    }

    /// 話者分離のmodelを取得して使える形にしておく（取得済みなら読み込むだけ）。音声も文字も送らず、modelだけを
    /// FluidAudioの配布元から取る。取得できなければthrowする（通信できない時に、確定の前に話者分離なしへ切り替える判断に使う）
    public static func ensureModels(computeUnits: MLComputeUnits = defaultComputeUnits) async throws {
        let manager = OfflineDiarizerManager(config: .default)
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        try await manager.prepareModels(configuration: configuration)
    }

    private static func runOffline(
        source: MappedPCMSampleSource, speakers: Int?, tuning: DiarizerTuning, computeUnits: MLComputeUnits,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> Output {
        var config = OfflineDiarizerConfig.default
        config.clustering.threshold = speakers == nil ? tuning.clusteringThreshold : tuning.clusteringThresholdWithSpeakers
        config.segmentation.minDurationOn = tuning.minDurationOn
        config.segmentation.minDurationOff = tuning.minDurationOff
        config.embedding.minSegmentDurationSeconds = tuning.minSegmentDuration
        config.clustering.warmStartFa = tuning.vbxFa
        if let speakers {
            config.clustering.numSpeakers = speakers
        }
        let manager = OfflineDiarizerManager(config: config)
        let configuration = MLModelConfiguration()
        configuration.computeUnits = computeUnits
        try await manager.prepareModels(configuration: configuration)
        do {
            let result = try await manager.process(audioSource: source, audioLoadingSeconds: 0) { processed, total in
                progress(Double(processed) / Double(max(1, total)))
            }
            let turns = result.segments.map { segment in
                SpeakerTurn(
                    speaker: segment.speakerId, startMS: Int64((Double(segment.startTimeSeconds) * 1000).rounded()),
                    endMS: Int64((Double(segment.endTimeSeconds) * 1000).rounded()))
            }
            return Output(turns: turns, centroids: result.speakerDatabase ?? [:])
        } catch OfflineDiarizationError.noSpeechDetected {
            return Output(turns: [], centroids: [:])
        }
    }

    private static func runSortformer(
        source: MappedPCMSampleSource, tuning: DiarizerTuning, computeUnits: MLComputeUnits,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> Output {
        let config = SortformerConfig.default
        let models = try await SortformerModels.loadFromHuggingFace(config: config, computeUnits: computeUnits)
        var timelineConfig = DiarizerTimelineConfig.sortformerDefault
        applyTimeline(tuning, to: &timelineConfig)
        let diarizer = SortformerDiarizer(config: config, timelineConfig: timelineConfig)
        diarizer.initialize(models: models)
        return try await Task.detached(priority: .userInitiated) {
            let samples = source.samples(in: 0..<Int64(source.sampleCount))
            let timeline = try diarizer.processComplete(samples, sourceSampleRate: Double(CapturePCM.sampleRate)) { processed, total, _ in
                progress(Double(processed) / Double(max(1, total)))
            }
            return Output(turns: turns(of: timeline), centroids: [:])
        }.value
    }

    private static func runLSEEND(
        source: MappedPCMSampleSource, tuning: DiarizerTuning, computeUnits: MLComputeUnits,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> Output {
        var timelineConfig = DiarizerTimelineConfig.default(numSpeakers: 1, frameDurationSeconds: 0.1)
        applyTimeline(tuning, to: &timelineConfig)
        let diarizer = LSEENDDiarizer(timelineConfig: timelineConfig)
        try await diarizer.initialize(variant: .dihard3, computeUnits: computeUnits)
        return try await Task.detached(priority: .userInitiated) {
            let samples = source.samples(in: 0..<Int64(source.sampleCount))
            let timeline = try diarizer.processComplete(samples, sourceSampleRate: Double(CapturePCM.sampleRate)) { processed, total, _ in
                progress(Double(processed) / Double(max(1, total)))
            }
            return Output(turns: turns(of: timeline), centroids: [:])
        }.value
    }

    private static func applyTimeline(_ tuning: DiarizerTuning, to config: inout DiarizerTimelineConfig) {
        config.onsetThreshold = tuning.onsetThreshold
        config.offsetThreshold = tuning.offsetThreshold
        config.minDurationOn = Float(tuning.minDurationOn)
        config.minDurationOff = Float(tuning.minDurationOff)
    }

    /// 話者のslot番号（0始まり）を`S1`...へ。区間は開始時刻順
    private static func turns(of timeline: DiarizerTimeline) -> [SpeakerTurn] {
        var result: [SpeakerTurn] = []
        for (slot, speaker) in timeline.speakers {
            for segment in speaker.finalizedSegments {
                result.append(
                    SpeakerTurn(
                        speaker: "S\(slot + 1)", startMS: Int64((Double(segment.startTime) * 1000).rounded()),
                        endMS: Int64((Double(segment.endTime) * 1000).rounded())))
            }
        }
        return result.sorted { ($0.startMS, $0.speaker) < ($1.startMS, $1.speaker) }
    }
}
