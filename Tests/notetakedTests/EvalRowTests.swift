import Foundation
import Testing

@testable import notetaked

@Suite struct EvalRowTests {
    private let rows = [
        EvalRow(fixture: "plain", layer: "live-L1", cer: 0.25, firstTextMS: 1200, finalLagMS: 800),
        EvalRow(fixture: "plain", layer: "batch-L3", cer: 0, firstTextMS: nil, finalLagMS: nil),
    ]

    @Test func tsvHasFiveTabSeparatedColumnsAndDashForMissingTimes() throws {
        let text = try EvalRow.render(rows, json: false)
        #expect(text == "plain\tlive-L1\t0.2500\t1200\t800\nplain\tbatch-L3\t0.0000\t-\t-")
    }

    @Test func jsonKeepsMissingTimesAsNull() throws {
        let text = try EvalRow.render(rows, json: true)
        let decoded = try #require(
            JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]])
        #expect(decoded.count == 2)
        #expect(decoded[0]["firstTextMS"] as? Int == 1200)
        #expect(decoded[0]["finalLagMS"] as? Int == 800)
        #expect(decoded[1]["layer"] as? String == "batch-L3")
        #expect(decoded[1]["firstTextMS"] is NSNull)
        #expect(decoded[1]["finalLagMS"] is NSNull)
    }

    @Test func negativeLagIsKeptAsIs() throws {
        let early = [EvalRow(fixture: "silence", layer: "live-L1", cer: 1, firstTextMS: 900, finalLagMS: -250)]
        #expect(try EvalRow.render(early, json: false) == "silence\tlive-L1\t1.0000\t900\t-250")
    }
}
