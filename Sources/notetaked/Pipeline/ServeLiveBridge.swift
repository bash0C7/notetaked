import Foundation
import NotetakeCore
import NotetakeEngine

/// 収録のライブ処理（`LiveRecordingSession`）の出来事を、serveがすること（出力・エラーのkey・回復）へ直す。
/// 失敗と回復の対応は`LiveOperation.serveOperation`が持ち、ここでは本文を足さない
enum ServeLiveAction: Equatable {
    /// 画面の出力へそのまま送る
    case send(Event)
    /// keyを付けてエラーを伝える
    case fail(ServeOperation, String)
    /// そのkeyのエラーが治った
    case recovered(ServeOperation)
    /// 収録を閉じる時の`session_end`・`final.md`を書けなかった。確定の失敗として（`final.<prefix>`のkeyで）伝える
    case reportFinalizeFailure(String)
}

enum ServeLiveBridge {
    static func action(for event: LiveRecordingEvent) -> ServeLiveAction? {
        switch event {
        case .volatile(let source, let text):
            return .send(.volatile(source: source, text: text))
        case .utterance(let utterance):
            return .send(.utterance(utterance))
        case .log(let message):
            return .send(.log(message))
        case .error(let failure):
            if failure.operation == .endRecording {
                return .reportFinalizeFailure(failure.message)
            }
            // keyの対応が無い失敗（生音声はdaemonが書くので、serveには出ない）も、握りつぶさずlogへ出す
            guard let operation = failure.operation.serveOperation else { return .send(.log(failure.message)) }
            return .fail(operation, failure.message)
        case .recovered(let operation):
            return operation.serveOperation.map { .recovered($0) }
        }
    }
}
