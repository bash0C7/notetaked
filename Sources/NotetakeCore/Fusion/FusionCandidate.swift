import Foundation

/// 合成の入力になる、1系統の認識結果。時刻は`SpeechTranscriber`の`audioTimeRange`に揃えたms。
public struct FusionCandidate: Codable, Sendable, Equatable {
    public enum Engine: String, Codable, Sendable {
        case speech
        case dictation
    }

    public var engine: Engine
    public var text: String
    public var alternatives: [String]
    public var startMS: Int64
    public var endMS: Int64
    public var confidence: Double?

    public init(
        engine: Engine,
        text: String,
        alternatives: [String] = [],
        startMS: Int64,
        endMS: Int64,
        confidence: Double? = nil
    ) {
        self.engine = engine
        self.text = text
        self.alternatives = alternatives
        self.startMS = startMS
        self.endMS = endMS
        self.confidence = confidence
    }

    /// 半開区間`[startMS, endMS)`が1msでも重なるか。
    func overlaps(_ other: FusionCandidate) -> Bool {
        startMS < other.endMS && other.startMS < endMS
    }
}
