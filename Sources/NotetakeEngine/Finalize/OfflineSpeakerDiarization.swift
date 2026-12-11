import CoreML
import FluidAudio
import Foundation
import NotetakeCore

/// 生音声の全体に対するオフライン話者分離。話者ごとの区間と、`speakerDatabase`のcentroidを返す
public enum OfflineSpeakerDiarization {
    public struct Output: Sendable {
        public var turns: [SpeakerTurn]
        /// 話者id（`S1`）ごとの声の特徴
        public var centroids: [String: [Float]]

        public init(turns: [SpeakerTurn], centroids: [String: [Float]]) {
            self.turns = turns
            self.centroids = centroids
        }
    }

    /// 既定は`.cpuAndNeuralEngine`。`.all`と速さが同じでメモリのpeakが小さく、処理後にメモリが戻る。
    /// Macの`.cpuAndGPU`は`invalidConfiguration("Expected 256-dim embeddings, got 512")`で失敗する（spike節6）
    public static let defaultComputeUnits: MLComputeUnits = .cpuAndNeuralEngine

    /// - `speakers`は話者の人数の目標で、必ずその人数になるとは限らない（`clustering.numSpeakers`）
    /// - managerは呼ぶたびに作る（`Sendable`でなく、sourceの並行で共有するとisolationをまたぐため。
    ///   既定の`computeUnits`では共有しても時間とメモリが変わらなかった）
    /// - 話者のmodelは初回だけ取得する。取得できなければthrowする
    /// - 音声に発話が無ければ（`noSpeechDetected`）、区間の無い結果を返す
    public static func run(
        source: MappedPCMSampleSource, speakers: Int?, computeUnits: MLComputeUnits = defaultComputeUnits,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> Output {
        var config = OfflineDiarizerConfig.default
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
}
