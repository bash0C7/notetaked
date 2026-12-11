import Foundation
import NotetakeCore
import NotetakeEngine

/// 閉じた収録の、まだ届いていない合成の結果の受け皿。収録を閉じた時点の台帳と表示を持ち、
/// 閉じた後に届いた結果を、新しい収録の状態と混ぜずに扱う。待ちを`seal`した後に届いた結果は受けない
struct ClosingFusions {
    private var entries: [String: (fusion: LiveFusion, reconciler: Reconciler)] = [:]

    mutating func open(prefix: String, fusion: LiveFusion, reconciler: Reconciler) {
        entries[prefix] = (fusion, reconciler)
    }

    func isOpen(prefix: String) -> Bool {
        entries[prefix] != nil
    }

    func revision(prefix: String, id: UUID, outcome: FusionOutcome) -> RevisionRecord? {
        entries[prefix]?.fusion.revision(id: id, outcome: outcome)
    }

    /// 書けた改訂を、閉じた時点の表示へ当てる。送り直す発話の規則は`LiveFusion.applied`と同じ
    mutating func applied(prefix: String, _ revision: RevisionRecord) -> Utterance? {
        guard var entry = entries[prefix] else { return nil }
        let utterance = entry.fusion.applied(revision, to: &entry.reconciler)
        entries[prefix] = entry
        return utterance
    }

    mutating func seal(prefix: String) {
        entries[prefix] = nil
    }
}
