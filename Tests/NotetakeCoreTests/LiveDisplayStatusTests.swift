import Foundation
import Testing
@testable import NotetakeCore

private func status(recording: Bool, prefix: String?) -> StatusEvent {
    StatusEvent(recording: recording, prefix: prefix, sources: [.mic], outputDirectory: "/tmp")
}

private func utterance(_ prefix: String, source: Source = .mic, id: UUID = UUID()) -> Utterance {
    var utterance = Utterance(
        id: id, start: 0, end: 1, speakerID: nil, speaker: "私", text: "文", confidence: nil, source: source,
        platform: .mac, ownerLabel: "私", input: "mic", sources: [id], devices: ["mac"], direction: nil,
        locationInput: "mic", locationPlatform: .mac, locationSource: source, locationDirection: nil,
        locationLevelDBFS: nil)
    utterance.prefix = prefix
    return utterance
}

@Test func theFirstRecordingStatusStartsANewDisplayWithoutAFinishedRecording() {
    var display = LiveDisplay()
    let transition = display.apply(status: status(recording: true, prefix: "p1"), previousPrefix: nil)
    #expect(transition == LiveDisplay.StatusTransition(isNewRecording: true, finishedPrefix: nil))
    #expect(display.displayedPrefix == "p1")
}

@Test func aRepeatedStatusOfTheSameRecordingChangesNothing() {
    var display = LiveDisplay()
    display.begin(prefix: "p1")
    display.apply(utterance("p1"))
    let transition = display.apply(status: status(recording: true, prefix: "p1"), previousPrefix: "p1")
    #expect(transition == LiveDisplay.StatusTransition(isNewRecording: false, finishedPrefix: nil))
    #expect(display.utterances.count == 1)
}

@Test func aRotationFinishesThePreviousRecordingAndClearsTheDisplay() {
    var display = LiveDisplay()
    display.begin(prefix: "p1")
    display.apply(utterance("p1"))
    display.setVolatile("暫定", source: .mic)
    let transition = display.apply(status: status(recording: true, prefix: "p2"), previousPrefix: "p1")
    #expect(transition == LiveDisplay.StatusTransition(isNewRecording: true, finishedPrefix: "p1"))
    #expect(display.utterances.isEmpty)
    #expect(display.volatile.isEmpty)
    #expect(display.displayedPrefix == "p2")
}

@Test func stoppingKeepsTheUtterancesAndTheDisplayedPrefixButDropsTheVolatileText() {
    var display = LiveDisplay()
    display.begin(prefix: "p1")
    display.apply(utterance("p1"))
    display.setVolatile("暫定", source: .system)
    let transition = display.apply(status: status(recording: false, prefix: nil), previousPrefix: "p1")
    #expect(transition == LiveDisplay.StatusTransition(isNewRecording: false, finishedPrefix: "p1"))
    #expect(display.utterances.count == 1)
    #expect(display.volatile.isEmpty)
    // 停止の後に届く直前の収録の再送は、表示へ反映する
    #expect(display.apply(utterance("p1")) == .added)
    #expect(display.apply(utterance("p0")) == .rejected)
}

@Test func aStatusWhileStoppedWithNoPreviousRecordingFinishesNothing() {
    var display = LiveDisplay()
    let transition = display.apply(status: status(recording: false, prefix: nil), previousPrefix: nil)
    #expect(transition == LiveDisplay.StatusTransition(isNewRecording: false, finishedPrefix: nil))
}

@Test func volatileTextIsKeptPerSourceAndAnUtteranceClearsOnlyItsOwnSource() {
    var display = LiveDisplay()
    display.begin(prefix: "p1")
    display.setVolatile("マイク", source: .mic)
    display.setVolatile("システム", source: .system)
    #expect(display.apply(utterance("p1", source: .mic)) == .added)
    #expect(display.volatile == [.system: "システム"])
}

@Test func aVolatileTextWithoutAPrefixIsNotFiltered() {
    var display = LiveDisplay()
    display.begin(prefix: "p1")
    display.setVolatile("serveのevent", source: .mic)
    #expect(display.volatile[.mic] == "serveのevent")
}
