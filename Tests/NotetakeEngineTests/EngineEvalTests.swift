import FluidAudio
import NotetakeCore
import XCTest

@testable import NotetakeEngine

private final class EvalBundleToken {}

/// 話者分離を、全fixtureで測った値を`EVAL`の行に出す（既定の調整値。Speechは使わないのでiOSシミュレーターでも回る）。
/// 値の判定は`DiarizationEvalTests`が持つ。ここは`docs/eval/2026-12-11-after.md`に書く値を出すだけ
final class EngineDiarizationEvalTests: XCTestCase {
    private static let fixtures = [
        "conv-2-alternate", "conv-2-long", "conv-3-backchannel", "conv-4-meeting", "conv-3-holdout", "mono-long", "mono-varied",
    ]

    func testPrintsTheDefaultDiarizationOfEveryFixture() async throws {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle(for: EvalBundleToken.self)
        #endif
        for name in Self.fixtures {
            let wav = try XCTUnwrap(bundle.url(forResource: name, withExtension: "wav", subdirectory: "Fixtures/eval"))
            let rttm = try XCTUnwrap(bundle.url(forResource: name, withExtension: "rttm", subdirectory: "Fixtures/eval"))
            let reference = DiarizationScoring.parseRTTM(try String(contentsOf: rttm, encoding: .utf8))
            let result: DiarizationEval.Result
            do {
                result = try await DiarizationEval.evaluate(variant: DiarizationEval.current, wav: wav, reference: reference)
            } catch let error as DownloadError {
                throw XCTSkip("話者分離のmodelを取得できない環境: \(error)")
            } catch let error as URLError {
                throw XCTSkip("話者分離のmodelを取得できない環境: \(error)")
            }
            print(
                "EVAL diarize fixture=\(name) der=\(String(format: "%.4f", result.score.der)) "
                    + "speakers=\(result.score.estimatedSpeakers)/\(result.score.referenceSpeakers) "
                    + "audio_s=\(String(format: "%.1f", result.audioSeconds)) elapsed_s=\(String(format: "%.2f", result.elapsedSeconds)) "
                    + "x_realtime=\(String(format: "%.1f", result.realtimeFactor))")
        }
    }
}

#if canImport(FoundationModels)

/// 合成を、Speechを使わずに固定の候補で測る（Speechが使えないiOSシミュレーターでも回せる）。
/// 値は`docs/eval/2026-12-11-after.md`に書く。出力はLLMの実行ごとに変わるので、値では落とさず、
/// 「失敗・使用不可にならない」「候補に無い語を足さない」だけを確かめ、結果は`EVAL`の行に出す
final class EngineEvalTests: XCTestCase {
    private struct Case {
        var name: String
        var request: FusionRequest
        /// 正解の文。`EVAL`の行のCERに使う。Speechの結果の代わりに固定の候補を使うので、候補のどちらかが正解に近い
        var reference: String
    }

    private static let glossary = ["Omarchy", "notetaked", "FluidAudio", "カルタホールディングス", "Swift"]

    private static func candidate(_ engine: FusionCandidate.Engine, _ text: String) -> FusionCandidate {
        FusionCandidate(engine: engine, text: text, startMS: 0, endMS: 4_000)
    }

    private static let cases: [Case] = [
        Case(
            name: "filler",
            request: FusionRequest(
                primary: candidate(.speech, "えっと今日は晴れですね"),
                secondaries: [candidate(.dictation, "えっと、今日は晴れですね")]),
            reference: "今日は晴れですね"),
        Case(
            name: "glossary-term-in-the-other-candidate",
            request: FusionRequest(
                primary: candidate(.speech, "ふるーいどおーでぃおで話者を分けます"),
                secondaries: [candidate(.dictation, "FluidAudioで話者を分けます")],
                glossary: glossary),
            reference: "FluidAudioで話者を分けます"),
        Case(
            name: "same-text",
            request: FusionRequest(
                primary: candidate(.speech, "明日の会議は十時からです"),
                secondaries: [candidate(.dictation, "明日の会議は十時からです")],
                glossary: glossary),
            reference: "明日の会議は十時からです"),
        Case(
            name: "no-term-in-candidates",
            request: FusionRequest(
                primary: candidate(.speech, "はいそうですね"),
                secondaries: [candidate(.dictation, "はい、そうですね")],
                glossary: glossary),
            reference: "はいそうですね"),
    ]

    private func fuse(_ request: FusionRequest, model: FusionModel) async -> FusionOutcome? {
        let worker = FusionWorker(model: model)
        let collected = Task {
            var outcomes: [FusionOutcome] = []
            for await item in worker.outcomes { outcomes.append(item.outcome) }
            return outcomes
        }
        await worker.submit(id: UUID(), request: request, priority: .mic)
        await worker.finish()
        return await collected.value.first
    }

    func testFixedCandidatesAreFusedOrRejectedWithoutAddingWordsTheyDoNotHave() async throws {
        guard let model = FoundationModelFuser.makeIfAvailable() else {
            throw XCTSkip("Apple Intelligenceが使えない: \(FoundationModelFuser.unavailabilityReason() ?? "理由不明")")
        }
        for item in Self.cases {
            let outcome = await fuse(item.request, model: model)
            let primary = item.request.primary.text
            switch outcome {
            case .fused(let text, let basis):
                print(
                    "EVAL fusion case=\(item.name) outcome=fused basis=\(basis) text=\(text) "
                        + "cer_primary=\(CharacterErrorRate.compute(reference: item.reference, hypothesis: primary)) "
                        + "cer_fused=\(CharacterErrorRate.compute(reference: item.reference, hypothesis: text))")
                XCTAssertFalse(text.isEmpty, item.name)
                let candidates = [item.request.primary] + item.request.secondaries
                for term in Self.glossary where !candidates.contains(where: { $0.text.contains(term) }) {
                    XCTAssertFalse(text.contains(term), "候補に無い用語集の語を足さない: \(item.name) \(text)")
                }
            case .kept(.rejected):
                print(
                    "EVAL fusion case=\(item.name) outcome=kept(rejected) "
                        + "cer_primary=\(CharacterErrorRate.compute(reference: item.reference, hypothesis: primary))")
            default:
                XCTFail("fusedかrejectedのはず: \(item.name) \(String(describing: outcome))")
            }
        }
    }

    func testCandidatesOfOneCharacterOrLessSkipTheModel() async throws {
        guard let model = FoundationModelFuser.makeIfAvailable() else {
            throw XCTSkip("Apple Intelligenceが使えない: \(FoundationModelFuser.unavailabilityReason() ?? "理由不明")")
        }
        let request = FusionRequest(
            primary: Self.candidate(.speech, "あ"), secondaries: [Self.candidate(.dictation, "")],
            glossary: Self.glossary)

        let outcome = await fuse(request, model: model)

        XCTAssertEqual(outcome, .kept(reason: .skipped))
    }
}

#endif
