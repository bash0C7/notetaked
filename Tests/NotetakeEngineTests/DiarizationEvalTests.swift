import FluidAudio
import NotetakeCore
import XCTest

@testable import NotetakeEngine

private final class BundleToken {}

/// 合成音声の会話fixture（`scripts/make-eval-fixtures.sh`）で、既定の話者分離の人数とDERを確かめる。
/// 話者のmodelは初回に取得するので、取得できない環境（offline）ではskipする。
/// 値は`docs/eval/2026-12-11-diarization.md`の計測（Mac）。合成音声での値で、人の声での値ではない
final class DiarizationEvalTests: XCTestCase {
    private struct Recorded {
        var fixture: String
        var speakers: Int
        /// 計測した既定のDER
        var der: Double
    }

    /// 計測に使った4本と、調整に使わなかった検証用の1本（conv-3-holdout）
    private static let tuning: [Recorded] = [
        Recorded(fixture: "conv-2-alternate", speakers: 2, der: 0.0000),
        Recorded(fixture: "conv-2-long", speakers: 2, der: 0.0821),
        Recorded(fixture: "conv-3-backchannel", speakers: 3, der: 0.0876),
        Recorded(fixture: "conv-4-meeting", speakers: 4, der: 0.1589),
    ]
    private static let holdout = Recorded(fixture: "conv-3-holdout", speakers: 3, der: 0.0414)

    /// 計算の揺れ（Neural Engine / CPU、OSの版）に対する余裕
    private static let margin = 0.03

    private func fixtureURL(_ name: String, _ ext: String) throws -> URL {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle(for: BundleToken.self)
        #endif
        return try XCTUnwrap(bundle.url(forResource: name, withExtension: ext, subdirectory: "Fixtures/eval"))
    }

    private func reference(_ name: String) throws -> [SpeakerTurn] {
        DiarizationScoring.parseRTTM(try String(contentsOf: try fixtureURL(name, "rttm"), encoding: .utf8))
    }

    /// modelを取得できない環境ではtestをskipする
    private func evaluate(_ variant: DiarizationVariant, _ name: String) async throws -> DiarizationEval.Result {
        do {
            return try await DiarizationEval.evaluate(
                variant: variant, wav: try fixtureURL(name, "wav"), reference: try reference(name))
        } catch let error as DownloadError {
            throw XCTSkip("話者分離のmodelを取得できない環境: \(error)")
        } catch let error as URLError {
            throw XCTSkip("話者分離のmodelを取得できない環境: \(error)")
        }
    }

    func testDefaultKindIsOfflineAndTuned() {
        XCTAssertEqual(OfflineSpeakerDiarization.defaultKind, .offline)
        XCTAssertEqual(OfflineSpeakerDiarization.defaultTuning(for: .offline), .offlineTuned)
        XCTAssertNotEqual(DiarizerTuning.offlineTuned, .fluidAudioDefault)
    }

    func testDefaultFindsTheSpeakerCountAndStaysWithinRecordedDER() async throws {
        for recorded in Self.tuning + [Self.holdout] {
            let result = try await evaluate(DiarizationEval.current, recorded.fixture)

            XCTAssertEqual(result.score.estimatedSpeakers, recorded.speakers, recorded.fixture)
            XCTAssertLessThanOrEqual(result.score.der, recorded.der + Self.margin, recorded.fixture)
        }
    }

    /// 確定し直しの人数指定でも、同じ方式と調整値が使われる（`run`の既定引数が同じ）
    func testGivingTheSpeakerCountKeepsTheSameDefault() async throws {
        var given = DiarizationEval.current
        given.givesSpeakerCount = true
        for recorded in Self.tuning + [Self.holdout] {
            let result = try await evaluate(given, recorded.fixture)

            XCTAssertEqual(result.score.estimatedSpeakers, recorded.speakers, recorded.fixture)
            XCTAssertLessThanOrEqual(result.score.der, recorded.der + Self.margin, recorded.fixture)
        }
    }

    /// 改修前の既定は、人数を取り違える（過統合）fixtureがある。改修後はDERの合計が下がる
    func testDefaultImprovesOnTheBaselineForTheHoldout() async throws {
        let baseline = try await evaluate(DiarizationEval.baseline, Self.holdout.fixture)
        let current = try await evaluate(DiarizationEval.current, Self.holdout.fixture)

        XCTAssertNotEqual(baseline.score.estimatedSpeakers, Self.holdout.speakers)
        XCTAssertLessThan(current.score.der, baseline.score.der)
    }

    /// 収録が長くても実用になる速さ（実時間の10倍以上）で動く。シミュレーターは実機より遅いので下限を緩める
    func testDefaultRunsFasterThanRealtime() async throws {
        let result = try await evaluate(DiarizationEval.current, "conv-4-meeting")

        XCTAssertGreaterThan(result.realtimeFactor, 5, "\(result.realtimeFactor)倍")
    }
}
