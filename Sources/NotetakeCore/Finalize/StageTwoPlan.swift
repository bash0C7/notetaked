import Foundation

/// 二段目（発話ごとの合成）の残りの判断。`timed.jsonl`の記録と`candidates.jsonl`の行から決める純粋関数
public enum StageTwoPlan {
    /// 取り込み済みの最新の確定版の発話（id → 合成前の文）。描画に使う確定版の`seg`だけを数える
    public static func finalTexts(records: [Record]) -> [UUID: String] {
        let runs = FinalizedRuns(records: records)
        var texts: [UUID: String] = [:]
        for record in records {
            guard case .segment(let segment) = record, segment.pass == .final, runs.includes(record) else { continue }
            texts[segment.id] = segment.text
        }
        return texts
    }

    /// 取り込み済みの最新の確定版の発話の開始時刻（壁時計のepoch ms）。mic / systemの音声先頭からのmsは
    /// sourceごとに原点が違うので、発話を時系列に並べる時はこちらを使う（取り込みが付けた時刻）
    public static func finalStarts(records: [Record]) -> [UUID: Int64] {
        let runs = FinalizedRuns(records: records)
        var starts: [UUID: Int64] = [:]
        for record in records {
            guard case .segment(let segment) = record, segment.pass == .final, runs.includes(record) else { continue }
            starts[segment.id] = segment.start + segment.clockOffsetMS
        }
        return starts
    }

    /// L3の改訂を既に書いた発話のid
    public static func revisedIDs(records: [Record]) -> Set<UUID> {
        var ids: Set<UUID> = []
        for record in records {
            if case .revision(let revision) = record, revision.layer == .L3 { ids.insert(revision.segment) }
        }
        return ids
    }

    /// 合成が済んだ発話のid。`.kept(.unavailable)`のL3の改訂は、modelが使えるようになったら書き直すので数えない
    public static func settledIDs(records: [Record]) -> Set<UUID> {
        var ids: Set<UUID> = []
        for record in records {
            if case .revision(let revision) = record, revision.layer == .L3, revision.kept != "unavailable" {
                ids.insert(revision.segment)
            }
        }
        return ids
    }

    /// 二段目の仕事が残っている行。取り込み済みの確定版に無い発話（確定し直しで置き換わった古い行）は数えない。
    /// 合成の結果が無い行と、結果はあるのにL3の改訂が`timed.jsonl`に無い行（改訂を書く前に落ちた）の両方。
    /// `.kept(.unavailable)`の行は、`retryUnavailable`の時（modelが使える時）だけ数える。
    /// modelが無いまま数えると、回復のたびに仕事を積み直し続ける
    public static func remaining(
        records: [Record], lines: [CandidatesLine], retryUnavailable: Bool = false
    ) -> [CandidatesLine] {
        let active = finalTexts(records: records)
        let revised = revisedIDs(records: records)
        let settled = settledIDs(records: records)
        return lines.filter { line in
            guard active[line.utterance] != nil else { return false }
            guard let fused = line.fused else { return true }
            // 結果が`unavailable`の行は、改訂があれば済み（modelがあれば合成し直す）。それ以外の結果の行は、
            // `unavailable`でない改訂が`timed.jsonl`に反映されて初めて済み。合成し直しの途中で落ちると、
            // 結果は`candidates.jsonl`にあり、`timed.jsonl`には前の`unavailable`の改訂だけが残る
            if fused.isUnavailable { return !revised.contains(line.utterance) || retryUnavailable }
            return !settled.contains(line.utterance)
        }
    }
}
