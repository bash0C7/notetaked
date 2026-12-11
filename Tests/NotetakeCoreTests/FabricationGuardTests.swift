import Testing
@testable import NotetakeCore

private func candidate(_ text: String, alternatives: [String] = []) -> FusionCandidate {
    FusionCandidate(engine: .speech, text: text, alternatives: alternatives, startMS: 0, endMS: 1_000)
}

@Test func guardAcceptsPunctuationAndWhitespaceOnlyDifferences() {
    #expect(FabricationGuard.accepts(
        output: "今日は、晴れです。", candidates: [candidate("今日は晴れです")], glossary: []))
    #expect(FabricationGuard.accepts(
        output: "今日は 晴れ です", candidates: [candidate("今日は晴れです")], glossary: []))
}

@Test func guardAcceptsFullWidthAndCaseDifferences() {
    #expect(FabricationGuard.accepts(
        output: "ＡＰＩを使う", candidates: [candidate("apiを使う")], glossary: []))
}

@Test func guardAcceptsDeletionFromCandidate() {
    #expect(FabricationGuard.accepts(
        output: "今日は晴れ", candidates: [candidate("今日は晴れです")], glossary: []))
}

@Test func guardRejectsContentNotInCandidates() {
    #expect(!FabricationGuard.accepts(
        output: "今日は晴れで気温も高い", candidates: [candidate("今日は晴れです")], glossary: []))
}

@Test func guardRejectsTwoCharacterAdditionBecauseItsNgramIsNotInCandidates() {
    #expect(!FabricationGuard.accepts(
        output: "今日は晴れですね", candidates: [candidate("今日は晴れです")], glossary: []))
}

@Test func guardAcceptsContentPresentInAlternatives() {
    #expect(FabricationGuard.accepts(
        output: "今日は晴れですね",
        candidates: [candidate("今日は晴れです", alternatives: ["今日は晴れですね"])],
        glossary: []))
}

@Test func guardAcceptsContentPresentInAnyCandidateEngine() {
    let d = FusionCandidate(engine: .dictation, text: "今日は晴れですね", startMS: 0, endMS: 1_000)
    #expect(FabricationGuard.accepts(
        output: "今日は晴れですね", candidates: [candidate("今日は晴れです"), d], glossary: []))
}

@Test func guardDoesNotJoinNgramsAcrossCandidates() {
    #expect(!FabricationGuard.accepts(
        output: "晴れです曇り", candidates: [candidate("晴れで"), candidate("です曇り")], glossary: []))
}

@Test func guardAcceptsGlossaryTermThatIsWholeOutput() {
    #expect(FabricationGuard.accepts(
        output: "大町", candidates: [candidate("おおまち")], glossary: ["大町"]))
    #expect(FabricationGuard.accepts(
        output: "notetaked", candidates: [candidate("ノートテイクド")], glossary: ["notetaked"]))
}

@Test func guardDoesNotLetGlossaryTermLaunderSurroundingContent() {
    #expect(!FabricationGuard.accepts(
        output: "大町さんは晴れ", candidates: [candidate("おおまち")], glossary: ["大町"]))
}

@Test func guardRejectsGlossaryTermInsertedIntoUnrelatedCandidate() {
    #expect(!FabricationGuard.accepts(
        output: "今日はアクターは晴れです", candidates: [candidate("今日は晴れです")], glossary: ["アクター"]))
}

@Test func guardRejectsEmptyOutput() {
    #expect(!FabricationGuard.accepts(output: "", candidates: [candidate("あ")], glossary: []))
    #expect(!FabricationGuard.accepts(output: "。 、", candidates: [candidate("あ")], glossary: []))
}

@Test func guardChecksShortOutputAsWholeSubstring() {
    #expect(FabricationGuard.accepts(output: "晴れ", candidates: [candidate("晴れ")], glossary: []))
    #expect(!FabricationGuard.accepts(output: "雨", candidates: [candidate("晴れ")], glossary: []))
}

@Test func guardRejectsSilenceHallucinationExpansion() {
    #expect(!FabricationGuard.accepts(
        output: "田中さん、アクター。", candidates: [candidate("あ")], glossary: ["田中", "アクター"]))
}

@Test func guardAcceptsGlossaryTermReplacingMisheardProperNoun() {
    #expect(FabricationGuard.accepts(
        output: "大町さんが来ました", candidates: [candidate("おおまちさんが来ました")], glossary: ["大町"]))
    #expect(FabricationGuard.accepts(
        output: "notetaked", candidates: [candidate("のーとていくど")], glossary: ["notetaked"]))
}

@Test func guardAcceptsGlossaryReplacementFoundOnlyInAlternatives() {
    #expect(FabricationGuard.accepts(
        output: "大町さんが来ました",
        candidates: [candidate("王町さんが来ました", alternatives: ["おおまちさんが来ました"])],
        glossary: ["大町"]))
}

@Test func guardRejectsOutputThatDropsMostOfCandidate() {
    #expect(!FabricationGuard.accepts(
        output: "大町来ました", candidates: [candidate("大町さんが昨日の夜に来ました")], glossary: ["大町"]))
}

@Test func guardRejectsGlossaryTermReplacingExtremelyShortPart() {
    #expect(!FabricationGuard.accepts(output: "アクター", candidates: [candidate("あ")], glossary: ["アクター"]))
}

@Test func guardRejectsReplacementByNonGlossaryText() {
    #expect(!FabricationGuard.accepts(
        output: "佐藤さんが来ました", candidates: [candidate("おおまちさんが来ました")], glossary: ["大町"]))
}

@Test func guardRejectsOutputThatKeepsOnlyAFragmentOfCandidate() {
    #expect(!FabricationGuard.accepts(
        output: "来ました", candidates: [candidate("大町さんが昨日の夜に来ました")], glossary: ["大町"]))
}

@Test func guardAcceptsFillerRemoval() {
    #expect(FabricationGuard.accepts(
        output: "今日は晴れです", candidates: [candidate("えー今日は晴れです")], glossary: []))
}
