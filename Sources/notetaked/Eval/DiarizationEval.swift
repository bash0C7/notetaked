@preconcurrency import AVFoundation
import CoreML
import Foundation
import NotetakeCore
import NotetakeEngine

enum DiarizationEval {
    /// 改修前の既定（FluidAudioの既定のoffline）
    static let baseline = DiarizationVariant(kind: .offline, tuning: .fluidAudioDefault)

    /// 現在の既定
    static var current: DiarizationVariant {
        DiarizationVariant(kind: OfflineSpeakerDiarization.defaultKind, tuning: OfflineSpeakerDiarization.defaultTuning(for: OfflineSpeakerDiarization.defaultKind))
    }

    /// 比較用の設定の全部（`notetaked eval --diarize-grid`）
    static let grid: [DiarizationVariant] = [
        "baseline", "baseline:speakers=ref", "offline:threshold=0.4", "offline:threshold=0.8",
        "offline:minSeg=0.5", "offline:minOn=0.3", "offline:minOff=0.3",
        // 旧い既定の距離（0.6）でFaを振る。過統合は直るが、過分割が残る
        "offline:fa=0.1,minSeg=0.5", "offline:fa=0.2,minSeg=0.5", "offline:fa=0.3,minSeg=0.5",
        "offline:fa=0.4,minSeg=0.5", "offline:fa=0.5,minSeg=0.5",
        // 距離を上げて過分割を抑えた上でFaを振る
        "offline:threshold=0.875,fa=0.07,minSeg=0.5", "offline:threshold=0.875,fa=0.1,minSeg=0.5",
        "offline:threshold=0.875,fa=0.2,minSeg=0.5", "default", "offline:threshold=0.875,fa=0.4,minSeg=0.5",
        "offline:threshold=0.875,fa=0.5,minSeg=0.5",
        // 既定の周りの距離
        "offline:threshold=0.8,fa=0.3,minSeg=0.5", "offline:threshold=0.825,fa=0.3,minSeg=0.5",
        "offline:threshold=0.85,fa=0.3,minSeg=0.5", "offline:threshold=0.9,fa=0.3,minSeg=0.5",
        "offline:threshold=0.95,fa=0.3,minSeg=0.5", "offline:threshold=1.0,fa=0.3,minSeg=0.5",
        "default:speakers=ref", "default:speakers=ref,givenThreshold=0.875", "default:minOn=0.3", "default:minOff=0.3",
        "sortformer", "sortformer:minOn=0.3", "sortformer:minOff=0.5", "sortformer:onset=0.3,offset=0.3",
        "sortformer:onset=0.7,offset=0.7",
        "lseend", "lseend:minOn=0.3", "lseend:minOff=0.5", "lseend:onset=0.3,offset=0.3", "lseend:onset=0.7,offset=0.7",
    ].compactMap(DiarizationVariant.init(spec:))

    struct Result: Sendable {
        var score: DiarizationScoring.Score
        var audioSeconds: Double
        /// 方式のmodelの準備を含む、`run`の壁時計
        var elapsedSeconds: Double
        var turns: [SpeakerTurn]
        /// 実時間の何倍で処理したか
        var realtimeFactor: Double { audioSeconds / max(elapsedSeconds, 0.001) }
    }

    /// WAVを16kHz monoのFloat32の生音声（headerなし）へ直して返す。後始末は呼び出し側
    static func writeRawPCM(wav: URL) throws -> (url: URL, seconds: Double) {
        let file = try AVAudioFile(forReading: wav)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        else { throw CocoaError(.fileReadUnknown) }
        try file.read(into: buffer)
        let converted = try AudioConverter(from: file.processingFormat, to: PCMBuffer.captureFormat()).convert(buffer)
        guard let channel = converted.floatChannelData?[0] else { throw CocoaError(.fileReadUnknown) }
        let samples = Array(UnsafeBufferPointer(start: channel, count: Int(converted.frameLength)))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("diarization-eval-\(UUID().uuidString).f32")
        try CapturePCM.encode(samples).write(to: url)
        return (url, Double(samples.count) / Double(CapturePCM.sampleRate))
    }

    static func evaluate(
        variant: DiarizationVariant, wav: URL, reference: [SpeakerTurn],
        computeUnits: MLComputeUnits = OfflineSpeakerDiarization.defaultComputeUnits
    ) async throws -> Result {
        let (raw, seconds) = try writeRawPCM(wav: wav)
        defer { try? FileManager.default.removeItem(at: raw) }
        let source = try MappedPCMSampleSource(url: raw)
        let clock = ContinuousClock()
        let started = clock.now
        let output = try await OfflineSpeakerDiarization.run(
            source: source, speakers: variant.givesSpeakerCount ? Set(reference.map(\.speaker)).count : nil,
            kind: variant.kind, tuning: variant.tuning, computeUnits: computeUnits, progress: { _ in })
        let elapsed = (clock.now - started) / .seconds(1)
        return Result(
            score: DiarizationScoring.score(reference: reference, hypothesis: output.turns), audioSeconds: seconds,
            elapsedSeconds: elapsed, turns: output.turns)
    }
}
