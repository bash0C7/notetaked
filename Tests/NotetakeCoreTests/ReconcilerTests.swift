import Foundation
import Testing
@testable import NotetakeCore

private func seg(
    id: UUID = UUID(),
    device: String,
    owner: String = "小芝",
    source: Source = .mic,
    platform: Platform = .mac,
    start: Int64,
    end: Int64,
    text: String,
    confidence: Double? = nil,
    offset: Int64 = 0,
    global: String? = nil,
    input: InputDevice = .test,
    direction: Direction? = nil,
    levelDBFS: Double? = nil
) -> Record {
    .segment(Segment(
        id: id,
        session: "s1",
        seq: 0,
        device: device,
        deviceName: device,
        owner: owner,
        platform: platform,
        source: source,
        input: input,
        start: start,
        end: end,
        text: text,
        confidence: confidence,
        levelDBFS: levelDBFS,
        speaker: global.map { SpeakerTag(global: $0) },
        direction: direction,
        clockOffsetMS: offset,
        receivedAt: nil
    ))
}

@Test func singleSegmentBecomesUtterance() {
    let id = UUID()
    var r = Reconciler()
    let result = r.apply(seg(id: id, device: "mac1", owner: "小芝", start: 0, end: 1000, text: "こんにちは"))
    #expect(result.count == 1)
    #expect(result[0].speaker == "小芝")
    #expect(result[0].sources == [id])
    #expect(result[0].id == id)
}

@Test func sameDeviceNeverMerges() {
    var r = Reconciler()
    r.apply(seg(device: "mac1", start: 0, end: 3000, text: "こんにちは"))
    r.apply(seg(device: "mac1", start: 0, end: 3000, text: "こんにちは"))
    #expect(r.utterances.count == 2)
}

@Test func segmentsOfDifferentDevicesAtTheSameTimeStaySeparateUtterances() {
    var r = Reconciler()
    let macID = UUID()
    let iphoneID = UUID()
    let first = r.apply(seg(id: macID, device: "mac1", start: 0, end: 3000, text: "明日の会議は十時からです", confidence: 0.8))
    let second = r.apply(seg(id: iphoneID, device: "iphone1", start: 200, end: 3100, text: "明日の会議は10時からです", confidence: 0.9))
    #expect(first.map(\.id) == [macID])
    #expect(second.map(\.id) == [iphoneID])
    #expect(r.utterances.count == 2)
    #expect(r.utterances.map(\.text) == ["明日の会議は十時からです", "明日の会議は10時からです"])
    #expect(r.utterances.allSatisfy { $0.sources.count == 1 && $0.devices.count == 1 })
}

@Test func sessionRecordWrittenWithPeerFieldsStillFolds() throws {
    let line = #"{"t":"session","id":"p-watch","started":5,"owner":"山田","origin":"peer","peer_device":"watch1","peer_session":"123"}"#
    let record = try JSONDecoder().decode(Record.self, from: Data(line.utf8))
    guard case .session(let session) = record else { Issue.record("not a session record"); return }
    #expect(session.peerDevice == "watch1")
    #expect(session.peerSession == "123")

    let utterances = Reconciler.fold([
        record,
        seg(device: "watch1", source: .watch, platform: .watchos, start: 0, end: 1000, text: "こんにちは"),
    ])
    #expect(utterances.count == 1)
}

@Test func clockOffsetApplied() {
    var r = Reconciler()
    let result = r.apply(seg(device: "mac1", start: 1000, end: 2000, text: "こんにちは", offset: -1000))
    #expect(result[0].start == 0)
    #expect(r.utterances[0].start == 0)
}

@Test func speakerNameRenamesLabel() {
    var r = Reconciler()
    let resultA = r.apply(seg(device: "mac1", start: 0, end: 1000, text: "こんにちは", global: "話者1"))
    #expect(resultA[0].speaker == "話者1")

    let renameResult = r.apply(.speakerName(SpeakerNameRecord(speaker: "話者1", name: "田中")))
    #expect(renameResult.count == 1)
    #expect(renameResult[0].speaker == "田中")

    let resultB = r.apply(seg(device: "mac2", start: 5000, end: 6000, text: "さようなら", global: "話者1"))
    #expect(resultB[0].speaker == "田中")
}

@Test func duplicateIdIgnored() {
    var r = Reconciler()
    let record = seg(device: "mac1", start: 0, end: 1000, text: "こんにちは")
    r.apply(record)
    let second = r.apply(record)
    #expect(second == [])
    #expect(r.utterances.count == 1)
}

@Test func emptyTextIgnored() {
    var r = Reconciler()
    let result = r.apply(seg(device: "mac1", start: 0, end: 1000, text: "  "))
    #expect(result == [])
}

@Test func insertKeepsStartOrder() {
    var r = Reconciler()
    r.apply(seg(device: "mac1", start: 5000, end: 6000, text: "明日の会議は十時からです"))
    r.apply(seg(device: "iphone1", start: 1000, end: 2000, text: "資料を送っておきますね"))
    #expect(r.utterances[0].start == 1000)
}

@Test func foldEqualsSequentialApply() {
    let macID = UUID()
    let records: [Record] = [
        seg(id: macID, device: "mac1", source: .mic, start: 0, end: 3000, text: "明日の会議は十時からです", confidence: 0.7, global: "話者1"),
        .speakerName(SpeakerNameRecord(speaker: "話者1", name: "田中")),
        seg(device: "iphone1", source: .mic, start: 200, end: 3100, text: "明日の会議は10時からです", confidence: 0.95),
        seg(device: "watch1", source: .watch, start: 5000, end: 6000, text: "資料を送っておきますね"),
    ]

    let folded = Reconciler.fold(records)

    var manual = Reconciler()
    for record in records {
        manual.apply(record)
    }

    #expect(folded == manual.utterances)
}

@Test func utteranceCarriesInputPlatformAndDirectionOfSegment() {
    var r = Reconciler()
    let d = Direction(azimuthDeg: 90, confidence: 0.9)
    let out = r.apply(seg(device: "ip", platform: .ios, start: 0, end: 1000, text: "こんにちは",
                          input: InputDevice(name: "iPhone マイク", uid: "m", spatial: true), direction: d))
    #expect(out[0].input == "iPhone マイク")
    #expect(out[0].platform == .ios)
    #expect(out[0].direction == d)
}

@Test func speakerlessSegmentShowsTheOwnerEvenAfterASpeakerOnTheSameDevice() {
    var r = Reconciler()
    r.apply(seg(device: "mac1", owner: "山田", start: 0, end: 1000, text: "うん", global: "g2"))
    let out = r.apply(seg(device: "mac1", owner: "山田", start: 1500, end: 2500, text: "連絡きたの"))
    #expect(out[0].speakerID == nil)
    #expect(out[0].speaker == "山田")
}

@Test func restoreFoldsRecordsAndFindsTheLastSeqOfTheDevice() {
    func segment(device: String, seq: Int, start: Int64, text: String) -> Record {
        .segment(
            Segment(
                id: UUID(), session: "s1", seq: seq, device: device, deviceName: device, owner: "山田",
                platform: .mac, source: .mic, input: .test, start: start, end: start + 1000, text: text))
    }

    let restored = Reconciler.restore(
        from: [
            segment(device: "mac1", seq: 7, start: 0, text: "こんにちは"),
            segment(device: "iphone1", seq: 40, start: 5000, text: "資料を送っておきますね"),
        ],
        device: "mac1")

    #expect(restored.lastSeq == 7)
    #expect(restored.reconciler.utterances.count == 2)
}
