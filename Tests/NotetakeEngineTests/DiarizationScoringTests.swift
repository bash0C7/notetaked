import NotetakeCore
import XCTest

@testable import NotetakeEngine

final class DiarizationScoringTests: XCTestCase {
    private let rttm = """
        SPEAKER conv 1 0.400 2.000 <NA> <NA> A <NA> <NA>
        SPEAKER conv 1 3.000 1.500 <NA> <NA> B <NA> <NA>
        """

    func testParseRTTMReadsSpeakerLinesAsMilliseconds() {
        XCTAssertEqual(
            DiarizationScoring.parseRTTM(rttm),
            [SpeakerTurn(speaker: "A", startMS: 400, endMS: 2400), SpeakerTurn(speaker: "B", startMS: 3000, endMS: 4500)])
    }

    func testParseRTTMSkipsOtherLines() {
        XCTAssertEqual(DiarizationScoring.parseRTTM("# comment\nSPEAKER x 1 0.0\n\nSPEAKER x 1 1.0 1.0 <NA> <NA> A <NA> <NA>").count, 1)
    }

    func testRelabeledIdenticalTurnsScoreZeroDER() {
        let reference = DiarizationScoring.parseRTTM(rttm)
        let hypothesis = reference.map { SpeakerTurn(speaker: "S" + $0.speaker, startMS: $0.startMS, endMS: $0.endMS) }

        let score = DiarizationScoring.score(reference: reference, hypothesis: hypothesis)

        XCTAssertEqual(score.der, 0, accuracy: 1e-9)
        XCTAssertEqual(score.estimatedSpeakers, 2)
        XCTAssertEqual(score.referenceSpeakers, 2)
    }

    func testMergingTwoSpeakersCountsTheSmallerOneAsConfusion() {
        let reference = [
            SpeakerTurn(speaker: "A", startMS: 0, endMS: 4000), SpeakerTurn(speaker: "B", startMS: 5000, endMS: 7000),
        ]
        let hypothesis = reference.map { SpeakerTurn(speaker: "S1", startMS: $0.startMS, endMS: $0.endMS) }

        let score = DiarizationScoring.score(reference: reference, hypothesis: hypothesis, collar: 0)

        XCTAssertEqual(score.confusionSeconds, 2, accuracy: 0.05)
        XCTAssertEqual(score.der, 2.0 / 6.0, accuracy: 0.01)
        XCTAssertEqual(score.estimatedSpeakers, 1)
    }

    func testCollarIgnoresErrorsNearReferenceBoundaries() {
        let reference = [SpeakerTurn(speaker: "A", startMS: 1000, endMS: 5000)]
        let late = [SpeakerTurn(speaker: "S1", startMS: 1200, endMS: 5000)]

        XCTAssertGreaterThan(DiarizationScoring.score(reference: reference, hypothesis: late, collar: 0).der, 0.04)
        XCTAssertEqual(DiarizationScoring.score(reference: reference, hypothesis: late).der, 0, accuracy: 1e-9)
    }

    func testVariantSpecRoundTripsThroughLabel() throws {
        let variant = try XCTUnwrap(DiarizationVariant(spec: "offline:threshold=0.8,fa=0.3,speakers=ref"))

        XCTAssertEqual(variant.kind, .offline)
        XCTAssertEqual(variant.tuning.clusteringThreshold, 0.8)
        XCTAssertEqual(variant.tuning.vbxFa, 0.3)
        XCTAssertTrue(variant.givesSpeakerCount)
        XCTAssertEqual(DiarizationVariant(spec: variant.label), variant)
    }

    func testVariantSpecRejectsUnknownKindAndKey() {
        XCTAssertNil(DiarizationVariant(spec: "nope"))
        XCTAssertNil(DiarizationVariant(spec: "offline:unknown=1"))
        XCTAssertNil(DiarizationVariant(spec: "offline:threshold"))
    }

    func testDefaultSpecStartsFromTheCurrentDefaultAndBaselineFromTheOldOne() throws {
        XCTAssertEqual(try XCTUnwrap(DiarizationVariant(spec: "default")), DiarizationEval.current)
        XCTAssertEqual(try XCTUnwrap(DiarizationVariant(spec: "baseline")), DiarizationEval.baseline)
        XCTAssertEqual(try XCTUnwrap(DiarizationVariant(spec: "offline")).tuning, .fluidAudioDefault)
    }
}
