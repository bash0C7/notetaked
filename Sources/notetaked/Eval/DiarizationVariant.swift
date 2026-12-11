@preconcurrency import AVFoundation
import CoreML
import Foundation
import NotetakeCore
import NotetakeEngine

/// 評価する話者分離の1設定。`spec`の書式は`<kind>[:<key>=<value>,...]`（例は`offline:threshold=0.8,speakers=ref`）。
/// `kind`はFluidAudioの既定の調整値から始め、`default`は今の既定、`baseline`は改修前の既定から始める。
/// keyは`threshold` / `givenThreshold` / `fa` / `minSeg` / `minOn` / `minOff` / `onset` / `offset` / `speakers`（`ref`は正解の人数を渡す）
struct DiarizationVariant: Sendable, Equatable {
    var kind: DiarizerKind
    var tuning: DiarizerTuning
    /// 正解の話者数を`speakers`として渡すか
    var givesSpeakerCount: Bool

    init(kind: DiarizerKind, tuning: DiarizerTuning, givesSpeakerCount: Bool = false) {
        self.kind = kind
        self.tuning = tuning
        self.givesSpeakerCount = givesSpeakerCount
    }

    var label: String {
        let base = DiarizerTuning.fluidAudioDefault
        var parts: [String] = []
        func add<T: Equatable & CustomStringConvertible>(_ key: String, _ value: T, _ other: T) {
            if value != other { parts.append("\(key)=\(value)") }
        }
        add("threshold", tuning.clusteringThreshold, base.clusteringThreshold)
        add("givenThreshold", tuning.clusteringThresholdWithSpeakers, base.clusteringThresholdWithSpeakers)
        add("minOn", tuning.minDurationOn, base.minDurationOn)
        add("minOff", tuning.minDurationOff, base.minDurationOff)
        add("fa", tuning.vbxFa, base.vbxFa)
        add("minSeg", tuning.minSegmentDuration, base.minSegmentDuration)
        add("onset", tuning.onsetThreshold, base.onsetThreshold)
        add("offset", tuning.offsetThreshold, base.offsetThreshold)
        if givesSpeakerCount { parts.append("speakers=ref") }
        return parts.isEmpty ? kind.rawValue : "\(kind.rawValue):\(parts.joined(separator: ","))"
    }

    init?(spec: String) {
        let halves = spec.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard let first = halves.first else { return nil }
        let start: DiarizationVariant
        switch first {
        case "default": start = DiarizationEval.current
        case "baseline": start = DiarizationEval.baseline
        default:
            guard let kind = DiarizerKind(rawValue: String(first)) else { return nil }
            start = DiarizationVariant(kind: kind, tuning: .fluidAudioDefault)
        }
        let kind = start.kind
        var tuning = start.tuning
        var gives = false
        if halves.count == 2, !halves[1].isEmpty {
            for pair in halves[1].split(separator: ",") {
                let keyValue = pair.split(separator: "=", maxSplits: 1)
                guard keyValue.count == 2, let number = Double(keyValue[1]) ?? (keyValue[1] == "ref" ? 0 : nil) else {
                    return nil
                }
                switch keyValue[0] {
                case "threshold": tuning.clusteringThreshold = number
                case "minOn": tuning.minDurationOn = number
                case "minOff": tuning.minDurationOff = number
                case "givenThreshold": tuning.clusteringThresholdWithSpeakers = number
                case "fa": tuning.vbxFa = number
                case "minSeg": tuning.minSegmentDuration = number
                case "onset": tuning.onsetThreshold = Float(number)
                case "offset": tuning.offsetThreshold = Float(number)
                case "speakers": gives = keyValue[1] == "ref"
                default: return nil
                }
            }
        }
        self.init(kind: kind, tuning: tuning, givesSpeakerCount: gives)
    }
}
