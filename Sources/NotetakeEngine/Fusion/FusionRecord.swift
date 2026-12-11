import Foundation
import NotetakeCore

extension KeptReason {
    /// `timed.jsonl`の`kept`の値。case名だけで、`failed`の説明は`keptDetail`に分ける
    public var recordValue: String {
        switch self {
        case .unavailable: "unavailable"
        case .failed: "failed"
        case .rejected: "rejected"
        case .dropped: "dropped"
        case .skipped: "skipped"
        }
    }

    /// `recordValue`に添える補足。`failed`のmodelの説明だけ
    public var recordDetail: String? {
        if case .failed(let description) = self { description } else { nil }
    }

    /// `recordValue` / `recordDetail`から戻す。知らない値ならnil
    public init?(recordValue: String, detail: String?) {
        switch recordValue {
        case "unavailable": self = .unavailable
        case "failed": self = .failed(detail ?? "")
        case "rejected": self = .rejected
        case "dropped": self = .dropped
        case "skipped": self = .skipped
        default: return nil
        }
    }
}

extension FusionOutcome {
    /// 合成の結果を`layer`（ライブはL2、収録後はL3）の改訂にする。
    /// 不採用でも、理由を残すために改訂を書く（文はL1のまま）
    public func revisionRecord(segment: UUID, l1Text: String, layer: Layer = .L2) -> RevisionRecord {
        switch self {
        case .fused(let text, let basis):
            RevisionRecord(segment: segment, layer: layer, text: text, basis: basis.rawValue)
        case .kept(let reason):
            RevisionRecord(
                segment: segment, layer: layer, text: l1Text, kept: reason.recordValue, keptDetail: reason.recordDetail)
        }
    }

    /// `candidates.jsonl`へ残す形
    public var candidateFusion: CandidateFusion {
        switch self {
        case .fused(let text, let basis):
            CandidateFusion(text: text, basis: basis.rawValue)
        case .kept(let reason):
            CandidateFusion(kept: reason.recordValue, keptDetail: reason.recordDetail)
        }
    }

    /// `candidates.jsonl`の結果から戻す。採用でも不採用でもない（空の）結果と、知らない値はnil
    public init?(_ fusion: CandidateFusion) {
        if let text = fusion.text, let basis = fusion.basis.flatMap(FusionReply.Basis.init(rawValue:)) {
            self = .fused(text: text, basis: basis)
        } else if let kept = fusion.kept, let reason = KeptReason(recordValue: kept, detail: fusion.keptDetail) {
            self = .kept(reason: reason)
        } else {
            return nil
        }
    }
}
