import Foundation
import NotetakeCore
import NotetakeEngine

/// iPhoneの収録ごとのライブ処理（`LiveSessionPipeline`）を作り、app全体で1本の合成の待ち行列（`SharedFusion`）を持つ。
/// mic収録の要求は`.mic`、Watch収録の要求は`.watch`の優先度で同じ待ち行列へ入る。
/// Watch収録は別の`LiveSessionPipeline`をここから同時に作って動かす（`WatchRecordingIngest`が呼ぶ）。
/// `gate`は収録後の二段目（L3）と、modelの呼び出しを譲り合うためのもの
@available(iOS 26, *)
final class MobileLivePipeline: Sendable {
    /// 2系統の認識の資材を用意できなかった時などに、収録を始める前に利用者へ伝える文
    struct Preparation: Sendable {
        var mode: DualLiveTranscriber.Mode
        var notices: [String]
    }

    let gate = FusionGate()
    let fusion: SharedFusion

    init() {
        let gate = gate
        fusion = SharedFusion(model: { FoundationModelFuser.makeIfAvailable() }, gate: gate)
    }

    /// 認識の資材を用意し、系統の数を決める。Sの資材が用意できなければ投げる。
    /// Dの資材が用意できなければ`.single`で始める。合成のmodelが使えなければ、合成なし（L1のまま）で動く
    func prepare(locale: Locale) async throws -> Preparation {
        try await Transcriber.ensureAssets(locale: locale)
        var mode = DualLiveTranscriber.Mode.dual
        var notices: [String] = []
        do {
            try await Transcriber.ensureDictationAssets(locale: locale)
        } catch {
            mode = .single
            notices.append("Dの資材を用意できないため、Sだけでライブの文字起こしをする: \(error)")
        }
        await fusion.refreshModel()
        if !(await fusion.modelAvailable()) {
            notices.append(
                "合成のmodelが使えないため、合成なしで動かす（全ての発話をL1のまま残す）: "
                    + (FoundationModelFuser.unavailabilityReason() ?? "理由不明"))
        }
        return Preparation(mode: mode, notices: notices)
    }

    /// 1回の収録のライブ処理を作って始める。用語集は収録ごとに読み直す
    /// （設定の`glossary.json` + ownerの名前 + 過去の収録の`speakers.json`の話者名）。読めない用語集は空として続ける
    func open(
        prefix: String, source: Source, platform: Platform = .ios, owner: String, deviceID: String, deviceName: String, input: InputDevice,
        locale: Locale, mode: DualLiveTranscriber.Mode,
        direction: (@Sendable (Int64, Int64) async -> Direction?)?
    ) async throws -> LiveSessionPipeline {
        let glossary = GlossaryBuilder.load(
            glossaryURL: GlossaryStore.defaultURL, owner: owner, outputDirectory: MobileRecordingStore.documentsDirectory()
        ) { Diag.log("glossary: \($0)") }
        let transcriber = try await DualLiveTranscriber(locale: locale, glossary: glossary, mode: mode)
        let pipeline = try LiveSessionPipeline(
            configuration: .init(
                prefix: prefix, outputDirectory: MobileRecordingStore.documentsDirectory(),
                captureDirectory: MobileRecordingStore.captureDirectory(prefix: prefix), source: source,
                platform: platform, deviceID: deviceID, deviceName: deviceName, owner: owner, glossary: glossary,
                priority: source == .mic ? .mic : .watch, input: input, direction: direction),
            transcriber: transcriber, fusion: fusion)
        try await pipeline.begin()
        return pipeline
    }
}
