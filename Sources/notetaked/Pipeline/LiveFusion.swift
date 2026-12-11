import Foundation
import NotetakeCore
import NotetakeEngine

/// ライブの合成（L2）の結果を、確定済みのsegへの改訂（`revision`）にして表示へ当てる、serveの純ロジック部分。
/// segを書いた時に`register`し、合成の結果が届いたら`revision`で記録を作り、書けたら`applied`で表示へ当てる。
/// 書く前に表示を変えないのは、書けなかった改訂を表示だけに残さないため
struct LiveFusion {
    /// 合成の結果を待っている発話の、L1の文
    private var l1Texts: [UUID: String] = [:]

    mutating func register(id: UUID, l1Text: String) {
        l1Texts[id] = l1Text
    }

    func isWaiting(id: UUID) -> Bool {
        l1Texts[id] != nil
    }

    /// 合成の結果の改訂。`.kept`でも理由を残すために作る（文はL1のまま）。待っていない発話ならnil
    func revision(id: UUID, outcome: FusionOutcome) -> RevisionRecord? {
        guard let l1Text = l1Texts[id] else { return nil }
        return outcome.revisionRecord(segment: id, l1Text: l1Text)
    }

    /// 書けた改訂を`reconciler`へ当て、表示へ送り直す発話を返す。文が変わらない改訂（`.kept`など）はnil。
    /// 送り直す発話は同じidで、`l1Text`に直す前の文が入る
    mutating func applied(_ revision: RevisionRecord, to reconciler: inout Reconciler) -> Utterance? {
        l1Texts[revision.segment] = nil
        let before = reconciler.utterances.first { $0.sources.contains(revision.segment) }?.text
        let changed = reconciler.apply(.revision(revision))
        return changed.first { $0.text != before }
    }
}
