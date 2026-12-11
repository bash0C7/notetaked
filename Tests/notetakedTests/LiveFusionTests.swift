import Foundation
import NotetakeCore
import NotetakeEngine
import Testing

@testable import notetaked

private func segment(id: UUID, text: String, layer: Layer = .L1) -> Segment {
    Segment(
        id: id, session: "p", seq: 1, device: "mac", deviceName: "Mac", owner: "私", platform: .mac, source: .mic,
        input: InputDevice(name: "内蔵マイク", uid: "builtin", spatial: false), start: 1_000, end: 2_000, text: text,
        layer: layer)
}

private func shown(_ text: String, id: UUID) -> (reconciler: Reconciler, fusion: LiveFusion) {
    var reconciler = Reconciler()
    reconciler.apply(.segment(segment(id: id, text: text)))
    var fusion = LiveFusion()
    fusion.register(id: id, l1Text: text)
    return (reconciler, fusion)
}

@Test func fusedOutcomeBecomesAnL2RevisionOfTheSameSegmentAndResendsTheUtterance() throws {
    let id = UUID()
    var (reconciler, fusion) = shown("きょうは晴れ", id: id)

    let revision = try #require(fusion.revision(id: id, outcome: .fused(text: "今日は晴れ", basis: .mixed)))
    #expect(revision.segment == id)
    #expect(revision.layer == .L2)
    #expect(revision.text == "今日は晴れ")
    #expect(revision.basis == "mixed")

    let resent = try #require(fusion.applied(revision, to: &reconciler))
    #expect(resent.id == id)
    #expect(resent.text == "今日は晴れ")
    #expect(resent.l1Text == "きょうは晴れ")
    #expect(resent.layer == .L2)
}

@Test func keptOutcomeWritesTheReasonButDoesNotResendTheUtterance() throws {
    let id = UUID()
    var (reconciler, fusion) = shown("今日は晴れ", id: id)

    let revision = try #require(fusion.revision(id: id, outcome: .kept(reason: .failed("timeout"))))
    #expect(revision.layer == .L2)
    #expect(revision.text == "今日は晴れ")
    #expect(revision.kept == "failed")
    #expect(revision.keptDetail == "timeout")

    #expect(fusion.applied(revision, to: &reconciler) == nil)
    #expect(reconciler.utterances.first?.text == "今日は晴れ")
}

@Test func fusedTextEqualToTheL1TextIsNotResent() throws {
    let id = UUID()
    var (reconciler, fusion) = shown("今日は晴れ", id: id)
    let revision = try #require(fusion.revision(id: id, outcome: .fused(text: "今日は晴れ", basis: .speech)))
    #expect(fusion.applied(revision, to: &reconciler) == nil)
}

@Test func unknownOrAlreadyResolvedIdsGetNoRevision() throws {
    let id = UUID()
    var (reconciler, fusion) = shown("今日は晴れ", id: id)
    #expect(fusion.revision(id: UUID(), outcome: .kept(reason: .dropped)) == nil)
    #expect(!fusion.isWaiting(id: UUID()))

    let revision = try #require(fusion.revision(id: id, outcome: .kept(reason: .dropped)))
    _ = fusion.applied(revision, to: &reconciler)
    #expect(fusion.revision(id: id, outcome: .kept(reason: .dropped)) == nil)
}

@Test func theRevisionIsFoldedIntoTheSavedRecordsAsTheL2Sentence() throws {
    let id = UUID()
    var (reconciler, fusion) = shown("きょうは晴れ", id: id)
    let revision = try #require(fusion.revision(id: id, outcome: .fused(text: "今日は晴れ", basis: .dictation)))
    _ = fusion.applied(revision, to: &reconciler)

    let folded = Reconciler.fold([.segment(segment(id: id, text: "きょうは晴れ")), .revision(revision)])
    #expect(folded.map(\.text) == ["今日は晴れ"])
    #expect(folded.first?.layer == .L2)
}

@Test func waitUpToReturnsTrueWhenTheWorkFinishesInTime() async {
    let finished = await waitUpTo(.seconds(5)) {}
    #expect(finished)
}

@Test(.timeLimit(.minutes(1))) func waitUpToGivesUpWithoutWaitingForWorkThatIgnoresCancellation() async {
    let finished = await waitUpTo(.milliseconds(100)) {
        await withCheckedContinuation { (_: CheckedContinuation<Void, Never>) in }
    }
    #expect(!finished)
}

@Test func resultsArrivingAfterTheRecordingClosedAreAppliedToTheClosedRecordingsDisplay() throws {
    let id = UUID()
    let (reconciler, fusion) = shown("きょうは晴れ", id: id)
    var closing = ClosingFusions()
    closing.open(prefix: "old", fusion: fusion, reconciler: reconciler)

    #expect(closing.isOpen(prefix: "old"))
    let revision = try #require(closing.revision(prefix: "old", id: id, outcome: .fused(text: "今日は晴れ", basis: .mixed)))
    #expect(revision.segment == id)
    #expect(revision.layer == .L2)
    let applied = closing.applied(prefix: "old", revision)
    let resent = try #require(applied)
    #expect(resent.id == id)
    #expect(resent.text == "今日は晴れ")
    #expect(resent.l1Text == "きょうは晴れ")
}

@Test func closedRecordingsKeepTheirOwnLedgerSeparateFromOtherRecordings() {
    let id = UUID()
    let (reconciler, fusion) = shown("今日は晴れ", id: id)
    var closing = ClosingFusions()
    closing.open(prefix: "old", fusion: fusion, reconciler: reconciler)

    #expect(closing.revision(prefix: "new", id: id, outcome: .kept(reason: .dropped)) == nil)
    #expect(closing.revision(prefix: "old", id: UUID(), outcome: .kept(reason: .dropped)) == nil)
}

@Test func sealedRecordingsAcceptNoMoreResults() {
    let id = UUID()
    let (reconciler, fusion) = shown("今日は晴れ", id: id)
    var closing = ClosingFusions()
    closing.open(prefix: "old", fusion: fusion, reconciler: reconciler)
    closing.seal(prefix: "old")

    #expect(!closing.isOpen(prefix: "old"))
    #expect(closing.revision(prefix: "old", id: id, outcome: .fused(text: "今日は晴れだ", basis: .speech)) == nil)
}
