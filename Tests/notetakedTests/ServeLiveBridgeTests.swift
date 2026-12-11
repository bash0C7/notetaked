import Foundation
import NotetakeCore
import NotetakeEngine
import Testing

@testable import notetaked

private func utterance(text: String = "文") -> Utterance {
    var reconciler = Reconciler()
    let segment = Segment(
        id: UUID(), session: "p", seq: 1, device: "mac", deviceName: "Mac", owner: "私", platform: .mac, source: .mic,
        input: InputDevice(name: "内蔵マイク", uid: "builtin", spatial: false), start: 1_000, end: 2_000, text: text)
    return reconciler.apply(.segment(segment))[0]
}

@Test func displayEventsGoToTheOutputAsTheyAre() {
    let spoken = utterance()
    #expect(ServeLiveBridge.action(for: .volatile(source: .system, text: "途中")) == .send(.volatile(source: .system, text: "途中")))
    #expect(ServeLiveBridge.action(for: .utterance(spoken)) == .send(.utterance(spoken)))
    #expect(ServeLiveBridge.action(for: .log("説明")) == .send(.log("説明")))
}

@Test func aTranscriptionFailureIsReportedUnderThatSourcesKeyAndItsRecoveryResolvesTheSameKey() {
    let failure = LiveFailure(operation: .transcription(.system), message: "systemのライブの文字起こしが止まりました: x")
    #expect(ServeLiveBridge.action(for: .error(failure)) == .fail(.liveTranscription(.system), failure.message))
    #expect(ServeLiveBridge.action(for: .recovered(.transcription(.system))) == .recovered(.liveTranscription(.system)))
    #expect(ServeOperation.liveTranscription(.system).errorKey == "live.system")
}

@Test func failuresToWriteTheRecordingsFilesShareTheArchiveKey() {
    let append = LiveFailure(operation: .appendLive, message: "発話を保存できません: x")
    let fusion = LiveFailure(operation: .fusionWrite, message: "合成の結果を書けません（L1のまま）: x")
    #expect(ServeLiveBridge.action(for: .error(append)) == .fail(.appendLive, append.message))
    #expect(ServeLiveBridge.action(for: .error(fusion)) == .fail(.appendLive, fusion.message))
    #expect(ServeLiveBridge.action(for: .recovered(.fusionWrite)) == .recovered(.appendLive))
    #expect(ServeLiveBridge.action(for: .recovered(.appendLive)) == .recovered(.appendLive))
}

@Test func aFailureToCloseTheRecordingIsReportedAsAFinalizeFailureNotAnAppendFailure() {
    let failure = LiveFailure(operation: .endRecording, message: "収録の終了を書けません: x")
    #expect(ServeLiveBridge.action(for: .error(failure)) == .reportFinalizeFailure(failure.message))
}

@Test func aFailureWithoutAServeKeyIsLoggedNotSwallowed() {
    // 生音声はcapture-daemonが書くので、serveには出ないはずの失敗。出たら握りつぶさず、logへ残す
    let failure = LiveFailure(operation: .rawAudio(.mic), message: "生音声を書けません")
    #expect(ServeLiveBridge.action(for: .error(failure)) == .send(.log("生音声を書けません")))
    #expect(ServeLiveBridge.action(for: .recovered(.rawAudio(.mic))) == nil)
}
