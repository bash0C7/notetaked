import Foundation
import NotetakeCore

extension KeptReason {
    /// `timed.jsonl`の`kept`の値。case名に揃え、`failed`だけ説明を添える
    public var recordValue: String {
        switch self {
        case .unavailable: "unavailable"
        case .failed(let description): "failed: \(description)"
        case .rejected: "rejected"
        case .dropped: "dropped"
        case .skipped: "skipped"
        }
    }
}

extension FusionOutcome {
    /// 合成の結果をL2の改訂にする。不採用でも、理由を残すために改訂を書く（文はL1のまま）
    public func revisionRecord(segment: UUID, l1Text: String) -> RevisionRecord {
        switch self {
        case .fused(let text, let basis):
            RevisionRecord(segment: segment, layer: .L2, text: text, basis: basis.rawValue)
        case .kept(let reason):
            RevisionRecord(segment: segment, layer: .L2, text: l1Text, kept: reason.recordValue)
        }
    }
}
