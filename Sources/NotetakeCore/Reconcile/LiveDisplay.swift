import Foundation

/// ライブ表示（発話の一覧とL0の暫定文）の状態。MacとiPhoneで共有する。収録を閉じた後に遅れて届くL2の再送を、
/// 表示中の収録のprefixと照らして、今の表示へ混ぜずに扱う
public struct LiveDisplay: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        /// 表示中の収録の発話ではないので捨てた
        case rejected
        /// 新しい発話を足した（同じsourceのL0は消える）
        case added
        /// 同じidの発話を上書きした（L2で文が変わった。次の発話のL0を出している最中に届くので、L0は消さない）
        case replaced
    }

    /// `status`を受けた結果。呼び出し側が、音量の読み取りや区切りの時刻を張り直す判断に使う
    public struct StatusTransition: Sendable, Equatable {
        /// 収録が始まった、または区切りでprefixが変わった
        public var isNewRecording: Bool
        /// 直前の収録が完了したとみなせる時のそのprefix（停止、または区切り）
        public var finishedPrefix: String?
    }

    public private(set) var utterances: [Utterance] = []
    /// sourceごとのL0（暫定）の文
    public private(set) var volatile: [Source: String] = [:]
    /// 今`utterances`が表している収録のprefix。停止の後も、次の収録が始まるまで残す
    public private(set) var displayedPrefix: String?

    public init() {}

    /// 新しい収録の表示へ切り替える。前の収録の表示は消す
    public mutating func begin(prefix: String?) {
        displayedPrefix = prefix
        utterances = []
        volatile = [:]
    }

    public mutating func clearVolatile() {
        volatile = [:]
    }

    /// serveの`status`を表示へ反映する。`previousPrefix`は、直前の`status`が伝えた収録のprefix（無ければnil）
    public mutating func apply(status: StatusEvent, previousPrefix: String?) -> StatusTransition {
        let isNewRecording = status.recording && status.prefix != previousPrefix
        if isNewRecording { begin(prefix: status.prefix) }
        if !status.recording { clearVolatile() }
        // 停止（!recording）、または区切り（recordingのままprefixが変わった）のいずれかで直前の収録が完了したとみなす
        let finished = (!status.recording || isNewRecording) ? previousPrefix : nil
        return StatusTransition(isNewRecording: isNewRecording, finishedPrefix: finished)
    }

    /// 暫定文。`prefix`を渡した時は、表示中でない収録のものを捨てる（serveのeventは収録を区別しないので渡さない）
    public mutating func setVolatile(_ text: String, source: Source, prefix: String? = nil) {
        if let prefix, prefix != displayedPrefix { return }
        volatile[source] = text
    }

    @discardableResult
    public mutating func apply(_ utterance: Utterance) -> Outcome {
        guard LiveUtterances.accepts(utterance, displayedPrefix: displayedPrefix) else { return .rejected }
        let isNew = !utterances.contains { $0.id == utterance.id }
        if isNew { volatile[utterance.source] = nil }
        LiveUtterances.upsert(utterance, into: &utterances)
        return isNew ? .added : .replaced
    }
}
