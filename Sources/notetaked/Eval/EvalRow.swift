import ArgumentParser
import Foundation
import NotetakeCore
import NotetakeEngine

struct EvalRow: Codable, Equatable {
    var fixture: String
    var layer: String
    var cer: Double
    var firstTextMS: Int?
    var finalLagMS: Int?

    // 値が無い列（batchの時間）も、JSONでキーごと消さずnullで出す。列の有無で形が変わらないようにするため
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(fixture, forKey: .fixture)
        try container.encode(layer, forKey: .layer)
        try container.encode(cer, forKey: .cer)
        try container.encode(firstTextMS, forKey: .firstTextMS)
        try container.encode(finalLagMS, forKey: .finalLagMS)
    }

    static func render(_ rows: [EvalRow], json: Bool) throws -> String {
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            return String(decoding: try encoder.encode(rows), as: UTF8.self)
        }
        return rows.map { row in
            let first = row.firstTextMS.map(String.init) ?? "-"
            let lag = row.finalLagMS.map(String.init) ?? "-"
            return "\(row.fixture)\t\(row.layer)\t\(String(format: "%.4f", row.cer))\t\(first)\t\(lag)"
        }.joined(separator: "\n")
    }
}
