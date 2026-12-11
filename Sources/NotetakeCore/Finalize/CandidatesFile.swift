import Foundation

/// `<prefix>.candidates.jsonl`の1行。収録後の確定（L3）の発話1つぶんの、2系統の候補と合成の結果
public struct CandidatesLine: Codable, Sendable, Equatable {
    /// 確定版の発話のid（`final`の`seg`のid）
    public var utterance: UUID
    /// `SpeechTranscriber`の候補
    public var primary: FusionCandidate
    /// `DictationTranscriber`の候補
    public var secondaries: [FusionCandidate]
    /// 合成の結果。まだ合成していなければnil
    public var fused: CandidateFusion?

    public init(
        utterance: UUID, primary: FusionCandidate, secondaries: [FusionCandidate] = [], fused: CandidateFusion? = nil
    ) {
        self.utterance = utterance
        self.primary = primary
        self.secondaries = secondaries
        self.fused = fused
    }
}

/// `<prefix>.candidates.jsonl`の読み書き。
/// 最初に全行を原子的に書き、合成の結果は同じ発話の行を`fused`つきで末尾へ追記する（読む時は同じ発話の最後の行が勝つ）。
/// 追記の途中で落ちても、最後の壊れた行を飛ばして読める。全行を書き直さないのは、書き直しの途中で
/// 落ちると、済んだ合成を失うため
public enum CandidatesFile {
    /// 全行を原子的に書く（収録後の確定の一段目が、発話ぶんを一度に書く）
    public static func write(_ lines: [CandidatesLine], to url: URL) throws {
        var data = Data()
        for line in lines { data.append(try encode(line)) }
        try AtomicFile.write(data, to: url)
    }

    /// 1行を末尾へ足す。書き手が落ちて改行で終わっていない行は、先に改行で閉じる
    public static func append(_ line: CandidatesLine, to url: URL) throws {
        let data = try encode(line)
        let handle = try TimedFile.openForAppend(at: url)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
    }

    /// 確定し直しの一段目が書いた候補（`staging`）で、前回の`url`を原子的に置き換える。`staging`が無ければ何もしない
    /// （前回の取り込みで置き換え済み）。一段目が落ちた時に、前回の候補を失わないため、新しい候補は直接`url`へ書かない
    @discardableResult
    public static func promote(from staging: URL, to url: URL) throws -> Bool {
        guard FileManager.default.fileExists(atPath: staging.path) else { return false }
        guard rename(staging.path, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return true
    }

    /// 発話ごとの最新の行を、初めて出た順に返す。ファイルが無ければ空。読めない行は飛ばす
    public static func read(from url: URL) throws -> [CandidatesLine] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        let decoder = JSONDecoder()
        var order: [UUID] = []
        var latest: [UUID: CandidatesLine] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true) {
            guard let decoded = try? decoder.decode(CandidatesLine.self, from: Data(line.utf8)) else { continue }
            if latest.updateValue(decoded, forKey: decoded.utterance) == nil { order.append(decoded.utterance) }
        }
        return order.compactMap { latest[$0] }
    }

    private static func encode(_ line: CandidatesLine) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(line)
        data.append(0x0A)
        return data
    }
}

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
