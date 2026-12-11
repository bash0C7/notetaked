import Foundation

/// 合成の出力が、候補に無い内容を足していないかの検査。
public enum FabricationGuard {
    private static let gramLength = 3

    /// 出力の3文字n-gramが全て、候補（各textとalternatives）のどれか1つに含まれればtrue。
    /// 用語集の語はこの規則の根拠に使わない（候補に音の無い語だけで出力が埋まる作りすぎを通さないため）。
    /// 通らなくても、どれか1つの候補との文字単位の差分が「用語集の語への置き換え」だけなら通す
    /// （固有名詞の聞き違いを直すため）。用語集の語を無関係な場所に差し込む作りすぎは、
    /// 置き換える相手が無い純粋な挿入になるので通さない。
    public static func accepts(output: String, candidates: [FusionCandidate], glossary: [String]) -> Bool {
        let normalizedOutput = normalize(output)
        guard !normalizedOutput.isEmpty else { return false }

        let candidateTexts = candidates.flatMap { [$0.text] + $0.alternatives }.map(normalize).filter { !$0.isEmpty }
        let glossaryTerms = glossary.map(normalize).filter { !$0.isEmpty }
        let shortestText = candidates.map { normalize($0.text).count }.filter { $0 > 0 }.min() ?? 0
        let keepsEnoughContent = normalizedOutput.count * 100 >= shortestText * minOutputPercent
        if keepsEnoughContent, coveredByNgrams(normalizedOutput, sources: candidateTexts) { return true }
        return candidateTexts.contains { isGlossaryReplacement(of: $0, by: normalizedOutput, glossary: glossaryTerms) }
    }

    private static func coveredByNgrams(_ normalizedOutput: String, sources: [String]) -> Bool {
        let characters = Array(normalizedOutput)
        guard characters.count >= gramLength else {
            return sources.contains { $0.contains(normalizedOutput) }
        }
        return (0...(characters.count - gramLength)).allSatisfy { start in
            let gram = String(characters[start..<(start + gramLength)])
            return sources.contains { $0.contains(gram) }
        }
    }

    // 話した語が消える出力を、3-gramが候補に含まれるだけで通さないための下限（候補のtextのうち最短に対する比）。
    private static let minOutputPercent = 70

    // 置き換えた塊の長さの比と、置き換えずに削った量の上限。
    private static let maxReplacementRatio = 3
    private static let maxPlainDeletionPercent = 20

    private static func isGlossaryReplacement(of candidate: String, by output: String, glossary: [String]) -> Bool {
        let original = Array(candidate)
        let edited = Array(output)
        var plainDeleted = 0
        for hunk in diffHunks(original, edited) {
            if hunk.inserted.isEmpty {
                plainDeleted += hunk.deleted.count
                continue
            }
            guard glossary.contains(String(hunk.inserted)),
                  !hunk.deleted.isEmpty,
                  hunk.deleted.count * maxReplacementRatio >= hunk.inserted.count,
                  hunk.deleted.count <= hunk.inserted.count * maxReplacementRatio
            else { return false }
        }
        return plainDeleted * 100 <= original.count * maxPlainDeletionPercent
    }

    private struct Hunk {
        var deleted: [Character] = []
        var inserted: [Character] = []
    }

    /// 最長共通部分列で揃え、一致の間にある削除側と挿入側の塊の組を返す。
    private static func diffHunks(_ a: [Character], _ b: [Character]) -> [Hunk] {
        var lcs = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                lcs[i][j] = a[i] == b[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        var hunks: [Hunk] = []
        var current = Hunk()
        func flush() {
            if !current.deleted.isEmpty || !current.inserted.isEmpty { hunks.append(current) }
            current = Hunk()
        }
        var i = 0
        var j = 0
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, a[i] == b[j] {
                flush()
                i += 1
                j += 1
            } else if j == b.count || (i < a.count && lcs[i + 1][j] >= lcs[i][j + 1]) {
                current.deleted.append(a[i])
                i += 1
            } else {
                current.inserted.append(b[j])
                j += 1
            }
        }
        flush()
        return hunks
    }

    static func normalize(_ text: String) -> String {
        let dropped = CharacterSet.punctuationCharacters
            .union(.symbols)
            .union(.whitespacesAndNewlines)
        let folded = text.precomposedStringWithCompatibilityMapping.lowercased()
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter { !dropped.contains($0) }))
    }
}
