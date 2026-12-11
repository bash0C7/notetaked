import Foundation

/// 用語集。認識には渡さない（ja-JPでは`contextualStrings`が効かないため）。
/// 合成のpromptへ渡して、用語・話者名の表記ゆれを寄せるために使う。
public struct Glossary: Codable, Sendable, Equatable {
    public var terms: [String]
    public var speakerNames: [String]

    public init(terms: [String] = [], speakerNames: [String] = []) {
        self.terms = terms
        self.speakerNames = speakerNames
    }

    /// 用語と話者名を、重複を除いて元の順に並べたもの
    public var all: [String] {
        var seen = Set<String>()
        return (terms + speakerNames).filter { seen.insert($0).inserted }
    }

    private enum CodingKeys: String, CodingKey {
        case terms
        case speakerNames
    }

    /// 片方のkeyだけのJSONも読めるようにする（手で書き足す想定）
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        terms = try container.decodeIfPresent([String].self, forKey: .terms) ?? []
        speakerNames = try container.decodeIfPresent([String].self, forKey: .speakerNames) ?? []
    }

    public static func load(from url: URL) throws -> Glossary {
        try JSONDecoder().decode(Glossary.self, from: Data(contentsOf: url))
    }

    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
