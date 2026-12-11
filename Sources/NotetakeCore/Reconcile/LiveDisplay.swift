import Foundation

/// ライブ表示（発話の一覧とL0の暫定文）の状態。収録を閉じた後に遅れて届くL2の再送を、
/// 表示中の収録のprefixと照らして、今の表示へ混ぜずに扱う
public struct LiveDisplay: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        /// 表示中の収録の発話ではないので捨てた
        case rejected
        /// 新しい発話を足した（L0は消える）
        case added
        /// 同じidの発話を上書きした（L2で文が変わった。次の発話のL0を出している最中に届くので、L0は消さない）
        case replaced
    }

    public private(set) var utterances: [Utterance] = []
    /// L0（暫定）の文
    public private(set) var volatileText = ""
    /// 今`utterances`が表している収録のprefix。停止の後も、次の収録が始まるまで残す
    public private(set) var displayedPrefix: String?

    public init() {}

    /// 新しい収録の表示へ切り替える。前の収録の表示は消す
    public mutating func begin(prefix: String) {
        displayedPrefix = prefix
        utterances = []
        volatileText = ""
    }

    public mutating func clearVolatile() {
        volatileText = ""
    }

    /// 暫定文。表示中でない収録のものは捨てる
    public mutating func setVolatile(_ text: String, prefix: String) {
        guard prefix == displayedPrefix else { return }
        volatileText = text
    }

    @discardableResult
    public mutating func apply(_ utterance: Utterance) -> Outcome {
        guard LiveUtterances.accepts(utterance, displayedPrefix: displayedPrefix) else { return .rejected }
        let isNew = !utterances.contains { $0.id == utterance.id }
        if isNew { volatileText = "" }
        LiveUtterances.upsert(utterance, into: &utterances)
        return isNew ? .added : .replaced
    }
}
