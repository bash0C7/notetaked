import Foundation
import NotetakeCore

/// ライブの収録が失敗を伝える操作。同じ操作の失敗が続く間は、`LiveRecordingSession`が回復を1度だけ伝える。
/// Macのserveは`serveOperation`でエラーのkeyと回復の対応（`ServeErrorReporter`）へ渡す
public enum LiveOperation: Hashable, Sendable {
    /// そのsourceのライブの文字起こしが止まっている
    case transcription(Source)
    /// 収録の記録（`timed.jsonl`）を書けない
    case appendLive
    /// そのsourceの生音声を書けない（Macは取り込みdaemonが書くので、serveには対応が無い）
    case rawAudio(Source)
    /// 収録中の合成の結果（L2の改訂）を書けない。発話はL1のまま残るので、iPhoneはlogにとどめ、
    /// Macは収録の記録の書き込みの失敗（`appendLive`）として伝える
    case fusionWrite
    /// 収録を閉じる時の`session_end`・`final.md`を書けない。Macは確定の失敗のkey（`final.<prefix>`）で伝えるので、
    /// `serveOperation`には対応が無い
    case endRecording

    public var serveOperation: ServeOperation? {
        switch self {
        case .transcription(let source): .liveTranscription(source)
        case .appendLive, .fusionWrite: .appendLive
        case .rawAudio, .endRecording: nil
        }
    }
}

public struct LiveFailure: Sendable, Equatable {
    public var operation: LiveOperation
    /// 利用者へ見せる文。発話の本文は入れない
    public var message: String

    public init(operation: LiveOperation, message: String) {
        self.operation = operation
        self.message = message
    }
}
