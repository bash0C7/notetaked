import Foundation

/// 今まさに開いているマイクの収録（ライブの書き手が書き続けている）のprefixの控え。
/// 「直前に使ったprefix」のような途中経過の値でなく、開いたpipelineのprefixそのものを持つので、
/// 停止の直後に次の収録を始めても、止めた収録は閉じた扱いになり、開始の途中（まだprefixが無い間）はどれも開いていない
public struct OpenRecordingBook: Sendable, Equatable {
    private var prefixes: Set<String> = []

    public init() {}

    /// pipelineを開く前に呼ぶ（開く途中の`session.json`の書き込みを、開いている収録として見せるため）
    public mutating func opened(_ prefix: String) { prefixes.insert(prefix) }

    /// pipelineを閉じ終えた、または開けなかった時
    public mutating func closed(_ prefix: String) { prefixes.remove(prefix) }

    public func contains(_ prefix: String) -> Bool { prefixes.contains(prefix) }
}

/// 収録が開いていたため確定を見送った仕事の控え。閉じた後に`release`で積み直す
/// （見送った仕事を誰も積み直さないと、次の冷起動まで確定されない）
public struct DeferredJobs<Job: Sendable>: Sendable {
    private var jobs: [String: Job] = [:]

    public init() {}

    public var prefixes: [String] { jobs.keys.sorted() }

    public mutating func hold(_ job: Job, prefix: String) { jobs[prefix] = job }

    /// 新しい仕事が積まれた収録の控えを捨てる（控えより新しい仕事が優先）
    public mutating func discard(prefix: String) { jobs[prefix] = nil }

    /// 開いていない収録の控えを取り出す（順番は収録のprefix順）
    public mutating func release(isOpen: (String) -> Bool) -> [Job] {
        var released: [Job] = []
        for prefix in prefixes where !isOpen(prefix) {
            if let job = jobs.removeValue(forKey: prefix) { released.append(job) }
        }
        return released
    }
}
