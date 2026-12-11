import NotetakeCore
import XCTest

@testable import NotetakeEngine

final class FusionRecordTests: XCTestCase {
    private let id = UUID()

    func testFusedOutcomeBecomesL2RevisionWithBasis() {
        let record = FusionOutcome.fused(text: "合成後の文", basis: .mixed).revisionRecord(segment: id, l1Text: "確定文")
        XCTAssertEqual(record, RevisionRecord(segment: id, layer: .L2, text: "合成後の文", basis: "mixed"))
    }

    func testKeptOutcomeKeepsL1TextAndRecordsReason() {
        let cases: [(KeptReason, String)] = [
            (.unavailable, "unavailable"), (.failed("timeout"), "failed: timeout"), (.rejected, "rejected"),
            (.dropped, "dropped"), (.skipped, "skipped"),
        ]
        for (reason, expected) in cases {
            let record = FusionOutcome.kept(reason: reason).revisionRecord(segment: id, l1Text: "確定文")
            XCTAssertEqual(record, RevisionRecord(segment: id, layer: .L2, text: "確定文", kept: expected))
        }
    }
}
