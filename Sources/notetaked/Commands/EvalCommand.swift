import ArgumentParser
import Foundation
import NotetakeCore
import NotetakeEngine

#if canImport(Speech)
@preconcurrency import AVFoundation
import Speech
#endif

/// 層（L0暫定 / L1確定 / L2合成 / L3収録後の確定）ごとの文字誤り率（CER）と、結果が届くまでの時間を、同じ音声で測る。
/// 改修の前後で同じコマンドを回して値を比べるための物差し
struct Eval: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "eval",
        abstract: "Measure character error rate and time to first text per layer",
        discussion: """
            出力は1fixtureにつき `live-L1` `live-L2` `batch-L3-stage1` `batch-L3` の4行。
            タブ区切りで `<fixture>\\t<layer>\\t<cer>\\t<firstTextMS>\\t<finalLagMS>`。
            liveは音声を実時間の速さで流し、終わった後も実時間で無音を流し続けて結果を待つ（上限は音声長+15秒。合成の結果が残る間は最大45秒延ばす）。待ち終えた時点までの結果だけを数える。
            `live-L1`: Sの確定（isFinal）をつないだ文のCER。
            firstTextMSは、fixtureの先頭を流し始めてから、最初の（空でない）結果、つまりL0（暫定）が届くまでの壁時計のms。
            音声の最初の発話開始からではない。
            finalLagMSは、音声の終わりから、最後の確定結果（L1）が届くまでのms。音声の終わりより前に届いていれば負。確定が無ければ `-`。
            `live-L2`: ライブの合成の結果（合成できなかった発話はL1の文）をつないだ文のCER。
            firstTextMS / finalLagMSは、合成の最初 / 最後の結果が届くまでのms（それぞれ流し始め / 音声の終わりから）。
            `batch-L3-stage1`: 収録後の2系統の一括認識（合成なし）の文のCER。
            `batch-L3`: そこへ二段目の合成をした文のCER。
            batchの2列は `-`。
            合成は端末上のFoundation Models。使えなければ（Apple Intelligenceが無効）合成せず、L2 / L3はL1相当になる。

            WAVの隣に正解の話者区間`<name>.rttm`があれば、話者分離の`diarize:<設定>`の行を足す。
            タブ区切りで`<fixture>\\t<layer>\\t<der>\\t<推定話者数>/<正解話者数>\\t<実時間の何倍か>`。
            derは正解の区間の境界の前後0.25秒を外した誤り率（FluidAudioの`DiarizationDER`）。
            実時間の何倍かは、modelの準備を含む壁時計で割った値。設定は既定で改修前の既定と今の既定。
            `--diarize-variant`（書式は`kind[:key=value,...]`）で足す。`--diarize-grid`で比較用の全設定を回す。
            """
    )

    @Argument(help: "16kHz mono WAV files. The reference text is read from the same path with the suffix swapped")
    var wavFiles: [String]

    @Option(help: "Suffix of the reference text file next to each WAV")
    var referenceSuffix: String = ".txt"

    @Option(help: "BCP-47 locale to transcribe with")
    var locale: String = "ja-JP"

    @Option(help: "Glossary JSON passed to the fusion model (terms / speakerNames). Defaults to none")
    var glossary: String?

    @Flag(help: "Print a JSON array instead of tab separated lines")
    var json = false

    @Option(
        name: .customLong("diarize-variant"),
        help: "Diarization setting to measure for WAVs with a .rttm, e.g. offline:threshold=0.8,speakers=ref (repeatable)")
    var diarizeVariants: [String] = []

    @Flag(name: .customLong("diarize-grid"), help: "Measure every diarization setting in the comparison grid")
    var diarizeGrid = false

    func run() async throws {
        let transcribed = wavFiles.filter { hasFile($0, suffix: referenceSuffix) }
        let diarized = wavFiles.filter { hasFile($0, suffix: ".rttm") }
        guard !transcribed.isEmpty || !diarized.isEmpty else {
            throw ValidationError("none of the WAV files has a \(referenceSuffix) or .rttm next to it")
        }
        var rows: [EvalRow] = []
        if !transcribed.isEmpty {
            #if canImport(Speech)
            guard #available(macOS 26, iOS 26, *) else {
                throw ValidationError("eval requires macOS 26 or later")
            }
            rows = try await measure(transcribed)
            #else
            throw ValidationError("Speech framework is unavailable on this platform")
            #endif
        }
        let diarizeRows = try await measureDiarization(diarized)
        if json {
            guard rows.isEmpty || diarizeRows.isEmpty else {
                throw ValidationError("--json prints one kind of row at a time. Pass only WAVs with a reference text or only WAVs with a .rttm")
            }
            print(try diarizeRows.isEmpty ? EvalRow.render(rows, json: true) : DiarizeEvalRow.render(diarizeRows, json: true))
        } else {
            let blocks = [try EvalRow.render(rows, json: false), try DiarizeEvalRow.render(diarizeRows, json: false)]
            print(blocks.filter { !$0.isEmpty }.joined(separator: "\n"))
        }
    }

    private func hasFile(_ wav: String, suffix: String) -> Bool {
        FileManager.default.fileExists(atPath: URL(fileURLWithPath: wav).deletingPathExtension().path + suffix)
    }

    private func measureDiarization(_ files: [String]) async throws -> [DiarizeEvalRow] {
        var variants: [DiarizationVariant] = []
        for spec in diarizeVariants {
            guard let variant = DiarizationVariant(spec: spec) else {
                throw ValidationError("invalid --diarize-variant: \(spec)")
            }
            variants.append(variant)
        }
        if diarizeGrid { variants += DiarizationEval.grid }
        if variants.isEmpty { variants = [DiarizationEval.baseline, DiarizationEval.current] }
        var seen: Set<String> = []
        variants = variants.filter { seen.insert($0.label).inserted }

        var rows: [DiarizeEvalRow] = []
        for path in files {
            let url = URL(fileURLWithPath: path)
            let reference = RTTM.parse(
                try String(contentsOfFile: url.deletingPathExtension().path + ".rttm", encoding: .utf8))
            for variant in variants {
                FileHandle.standardError.write(Data("eval: \(url.lastPathComponent) diarize \(variant.label)\n".utf8))
                let result = try await DiarizationEval.evaluate(variant: variant, wav: url, reference: reference)
                rows.append(
                    DiarizeEvalRow(
                        fixture: url.deletingPathExtension().lastPathComponent, layer: "diarize:\(variant.label)",
                        der: result.score.der, speakers: result.score.estimatedSpeakers,
                        referenceSpeakers: result.score.referenceSpeakers, realtimeFactor: result.realtimeFactor,
                        missSeconds: result.score.missSeconds, falseAlarmSeconds: result.score.falseAlarmSeconds,
                        confusionSeconds: result.score.confusionSeconds))
            }
        }
        return rows
    }

    #if canImport(Speech)
    @available(macOS 26, iOS 26, *)
    private func measure(_ files: [String]) async throws -> [EvalRow] {
        let selectedLocale = Locale(identifier: locale)
        try await Transcriber.ensureAssets(locale: selectedLocale)
        try await Transcriber.ensureDictationAssets(locale: selectedLocale)
        let glossaryTerms = try glossary.map { try Glossary.load(from: URL(fileURLWithPath: $0)) } ?? Glossary()
        let model = FoundationModelFuser.makeIfAvailable()
        if model == nil {
            FileHandle.standardError.write(
                Data("eval: 合成のmodelが使えないため、L2 / L3は合成なし（\(FoundationModelFuser.unavailabilityReason() ?? "理由不明")）\n".utf8))
        }
        var rows: [EvalRow] = []
        for path in files {
            let url = URL(fileURLWithPath: path)
            let name = url.deletingPathExtension().lastPathComponent
            let reference = try String(
                contentsOfFile: url.deletingPathExtension().path + referenceSuffix, encoding: .utf8)
            let samples = try EvalAudio.loadSamples(url: url)
            FileHandle.standardError.write(Data("eval: \(name) live\n".utf8))
            let live = try await EvalAudio.runLive(
                samples: samples, locale: selectedLocale, glossary: glossaryTerms, model: model)
            rows.append(
                EvalRow(
                    fixture: name, layer: "live-L1",
                    cer: CharacterErrorRate.compute(reference: reference, hypothesis: live.l1Text),
                    firstTextMS: live.firstTextMS, finalLagMS: live.finalLagMS))
            rows.append(
                EvalRow(
                    fixture: name, layer: "live-L2",
                    cer: CharacterErrorRate.compute(reference: reference, hypothesis: live.l2Text),
                    firstTextMS: live.firstFusedMS, finalLagMS: live.fusedLagMS))
            FileHandle.standardError.write(Data("eval: \(name) batch\n".utf8))
            let batch = try await EvalAudio.runBatch(
                samples: samples, locale: selectedLocale, glossary: glossaryTerms, model: model)
            rows.append(
                EvalRow(
                    fixture: name, layer: "batch-L3-stage1",
                    cer: CharacterErrorRate.compute(reference: reference, hypothesis: batch.stageOneText),
                    firstTextMS: nil, finalLagMS: nil))
            rows.append(
                EvalRow(
                    fixture: name, layer: "batch-L3",
                    cer: CharacterErrorRate.compute(reference: reference, hypothesis: batch.stageTwoText),
                    firstTextMS: nil, finalLagMS: nil))
        }
        return rows
    }
    #endif
}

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

/// 話者分離の1設定と1fixtureの組の結果
struct DiarizeEvalRow: Codable, Equatable {
    var fixture: String
    var layer: String
    var der: Double
    var speakers: Int
    var referenceSpeakers: Int
    var realtimeFactor: Double
    var missSeconds: Double
    var falseAlarmSeconds: Double
    var confusionSeconds: Double

    static func render(_ rows: [DiarizeEvalRow], json: Bool) throws -> String {
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            return String(decoding: try encoder.encode(rows), as: UTF8.self)
        }
        return rows.map { row in
            "\(row.fixture)\t\(row.layer)\t\(String(format: "%.4f", row.der))\t\(row.speakers)/\(row.referenceSpeakers)\t\(String(format: "%.1f", row.realtimeFactor))"
        }.joined(separator: "\n")
    }
}

#if canImport(Speech)
@available(macOS 26, iOS 26, *)
enum EvalAudio {
    /// ライブ相当で音声を流す1回の長さ（ms）。実機のマイクの小片に近い値
    static let liveChunkMS = 100

    /// WAVを全部読み、16kHz mono Float32のsampleへ直す
    static func loadSamples(url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard
            let buffer = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        else {
            throw ValidationError("failed to allocate read buffer for \(url.lastPathComponent)")
        }
        try file.read(into: buffer)
        let converter = try AudioConverter(from: file.processingFormat, to: PCMBuffer.captureFormat())
        let converted = try converter.convert(buffer)
        guard let channel = converted.floatChannelData?[0] else {
            throw ValidationError("no float channel data in \(url.lastPathComponent)")
        }
        return Array(UnsafeBufferPointer(start: channel, count: Int(converted.frameLength)))
    }

    struct LiveResult {
        /// Sの確定（L1）をつないだ文
        var l1Text: String
        /// 合成（L2）の文。合成できなかった発話はL1の文
        var l2Text: String
        /// 最初の結果（L0。暫定か確定の早い方）が届くまで
        var firstTextMS: Int?
        var finalLagMS: Int?
        var firstFusedMS: Int?
        var fusedLagMS: Int?
    }

    /// 音声を流している間にcollectorとfeederが共有する、結果の到着の記録
    private final class Arrivals: @unchecked Sendable {
        private let lock = NSLock()
        private var firstText: ContinuousClock.Instant?
        private var lastPiece: ContinuousClock.Instant?
        private var lastFinal: ContinuousClock.Instant?
        private var firstFused: ContinuousClock.Instant?
        private var lastFused: ContinuousClock.Instant?
        /// 確定（L1）の到着順
        private var primaries: [(id: UUID, text: String)] = []
        private var readyCount = 0
        private var outcomes: [UUID: FusionOutcome] = [:]

        func recordText(_ text: String, at now: ContinuousClock.Instant) {
            lock.withLock {
                if firstText == nil, !text.isEmpty { firstText = now }
                lastPiece = now
            }
        }

        func recordPrimary(id: UUID, text: String, at now: ContinuousClock.Instant) {
            lock.withLock {
                if firstText == nil, !text.isEmpty { firstText = now }
                lastPiece = now
                lastFinal = now
                primaries.append((id, text))
            }
        }

        func recordReady() {
            lock.withLock { readyCount += 1 }
        }

        func recordOutcome(id: UUID, _ outcome: FusionOutcome, at now: ContinuousClock.Instant) {
            lock.withLock {
                if firstFused == nil { firstFused = now }
                lastFused = now
                outcomes[id] = outcome
            }
        }

        struct Snapshot {
            var firstText: ContinuousClock.Instant?
            var lastPiece: ContinuousClock.Instant?
            var lastFinal: ContinuousClock.Instant?
            var firstFused: ContinuousClock.Instant?
            var lastFused: ContinuousClock.Instant?
            var l1Text: String
            var l2Text: String
            /// 確定のうち、合成の入力が出ていない / 合成の結果が届いていない数
            var awaitingReady: Int
            var awaitingOutcome: Int
        }

        func snapshot() -> Snapshot {
            lock.withLock {
                let fused = primaries.map { primary -> String in
                    if case .fused(let text, _)? = outcomes[primary.id] { return text }
                    return primary.text
                }
                return Snapshot(
                    firstText: firstText, lastPiece: lastPiece, lastFinal: lastFinal, firstFused: firstFused,
                    lastFused: lastFused, l1Text: primaries.map(\.text).joined(), l2Text: fused.joined(),
                    awaitingReady: primaries.count - readyCount, awaitingOutcome: readyCount - outcomes.count)
            }
        }
    }

    /// 音声の終わりの後に無音を流して結果を待つ長さの上限（ms）
    static let liveTailLimitMS = 15_000
    /// 合成の結果がまだ残る間に、上限を延ばす長さ（ms）
    static let fusionTailLimitMS = 30_000
    /// 音声の終わり以降に届いた最後の結果から、この間（ms）何も届かなければ待つのをやめる
    static let liveQuietMS = 2_000

    /// 音声を実時間の速さで`DualLiveTranscriber.feed`する。終わった後も実時間で無音を流して結果を待ち、
    /// 待ち終えた時点の記録だけを計測値（CERの文を含む）にする。その後の`finish()`は片付けのためで、
    /// 強制された確定を数えると、発話中の遅れではなく終了処理の時刻が値になってしまうため。
    /// 確定ごとの合成は、serveと同じく`FusionWorker`へ渡す
    static func runLive(samples: [Float], locale: Locale, glossary: Glossary, model: FusionModel?) async throws
        -> LiveResult
    {
        let transcriber = try await DualLiveTranscriber(locale: locale, glossary: glossary, mode: .dual)
        let converter = try AudioConverter(from: PCMBuffer.captureFormat(), to: transcriber.inputFormat)
        let outputs = try await transcriber.start()
        let worker = FusionWorker(model: model)
        let clock = ContinuousClock()
        let started = clock.now
        let arrivals = Arrivals()
        let outcomeCollector = Task {
            for await result in worker.outcomes {
                arrivals.recordOutcome(id: result.id, result.outcome, at: clock.now)
                FileHandle.standardError.write(Data("eval: L2 \(describe(result.outcome))\n".utf8))
            }
        }
        let collector = Task {
            for await output in outputs {
                switch output {
                case .volatile(let text):
                    arrivals.recordText(text, at: clock.now)
                case .primary(let id, let candidate):
                    arrivals.recordPrimary(id: id, text: candidate.text, at: clock.now)
                case .candidatesReady(let id, let primary, let secondaries):
                    arrivals.recordReady()
                    await worker.submit(
                        id: id,
                        request: FusionRequest(primary: primary, secondaries: secondaries, glossary: glossary.all),
                        priority: .mic)
                case .log(let message):
                    FileHandle.standardError.write(Data("eval: \(message)\n".utf8))
                case .error(let message):
                    FileHandle.standardError.write(Data("eval: error: \(message)\n".utf8))
                }
            }
        }

        let measured: Arrivals.Snapshot
        do {
            let chunkSamples = CapturePCM.sampleRate * liveChunkMS / 1000
            let audioEndMS = samples.count * 1000 / CapturePCM.sampleRate
            let limitMS = audioEndMS + liveTailLimitMS
            let fusionLimitMS = limitMS + fusionTailLimitMS
            var sampleTime: AVAudioFramePosition = 0
            var tick = 0
            while tick * liveChunkMS < fusionLimitMS {
                let from = tick * chunkSamples
                let chunk: [Float] =
                    from < samples.count
                    ? Array(samples[from..<Swift.min(from + chunkSamples, samples.count)])
                    : [Float](repeating: 0, count: chunkSamples)
                let buffer = try PCMBuffer.make(samples: chunk, format: PCMBuffer.captureFormat())
                let converted = try converter.convert(buffer)
                let convertedFrames = converted.frameLength
                await transcriber.feed(converted, at: sampleTime)
                sampleTime += AVAudioFramePosition(convertedFrames)
                tick += 1
                // 実時間の速さを保つため、流し始めからの累積で待つ。小片ごとの待ちを足すと遅れが溜まる
                try await clock.sleep(until: started + .milliseconds(tick * liveChunkMS))

                // 音声の終わり以降に結果が届き、その後しばらく何も届かなければ、待つ必要が無い。
                // 終わり前の結果だけで打ち切ると、結果が束で遅れて届く間に、後ろの確定を取り逃がす。
                // 合成の入力・結果が残る間は、延長した上限まで待つ
                let snapshot = arrivals.snapshot()
                guard let lastPiece = snapshot.lastPiece,
                    milliseconds(of: lastPiece - started) >= audioEndMS,
                    milliseconds(of: clock.now - lastPiece) >= liveQuietMS
                else { continue }
                let fusionPending = snapshot.awaitingReady > 0 || snapshot.awaitingOutcome > 0
                if !fusionPending || tick * liveChunkMS >= fusionLimitMS { break }
            }
            measured = arrivals.snapshot()
            try await transcriber.finish()
            await collector.value
            await worker.finish()
            await outcomeCollector.value
        } catch {
            collector.cancel()
            outcomeCollector.cancel()
            await transcriber.cancel()
            throw error
        }

        let audioEnd = started + .milliseconds(samples.count * 1000 / CapturePCM.sampleRate)
        return LiveResult(
            l1Text: measured.l1Text, l2Text: measured.l2Text,
            firstTextMS: measured.firstText.map { milliseconds(of: $0 - started) },
            finalLagMS: measured.lastFinal.map { milliseconds(of: $0 - audioEnd) },
            firstFusedMS: measured.firstFused.map { milliseconds(of: $0 - started) },
            fusedLagMS: measured.lastFused.map { milliseconds(of: $0 - audioEnd) })
    }

    struct BatchResult {
        /// 2系統の一括認識（合成なし）の文
        var stageOneText: String
        /// 二段目の合成をした文
        var stageTwoText: String
    }

    /// 生音声の全sampleを2系統で一括認識し（一段目）、確定ごとの合成（二段目）をして、それぞれの文を返す。
    /// 合成は収録後の確定と同じ`StageTwoFusion`
    static func runBatch(samples: [Float], locale: Locale, glossary: Glossary, model: FusionModel?) async throws
        -> BatchResult
    {
        let rawURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("notetaked-eval-\(UUID().uuidString).f32")
        try CapturePCM.encode(samples).write(to: rawURL)
        let candidatesURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("notetaked-eval-\(UUID().uuidString).candidates.jsonl")
        defer {
            try? FileManager.default.removeItem(at: rawURL)
            try? FileManager.default.removeItem(at: candidatesURL)
        }
        let source = try MappedPCMSampleSource(url: rawURL)
        let items = try await DualBatchTranscriber.transcribe(
            source: source, locale: locale, glossary: glossary, mode: .dual,
            log: { FileHandle.standardError.write(Data("eval: \($0)\n".utf8)) }, progress: { _ in })
        let stageOne = items.map { $0.phrase.runs.map(\.text).joined() }
        let lines = items.map { item in
            CandidatesLine(
                utterance: UUID(), primary: item.candidates[0], secondaries: Array(item.candidates.dropFirst()))
        }
        try CandidatesFile.write(lines, to: candidatesURL)
        let outcomes = try await StageTwoFusion.run(
            candidatesURL: candidatesURL, fusion: FusionService(model: { model }), glossary: glossary, progress: { _ in })
        for line in lines {
            if let outcome = outcomes[line.utterance] {
                FileHandle.standardError.write(
                    Data("eval: L3 \(describe(outcome)) <- S: \(line.primary.text) / D: \(line.secondaries.map(\.text))\n".utf8))
            }
        }
        let stageTwo = zip(lines, stageOne).map { line, text -> String in
            if case .fused(let fused, _)? = outcomes[line.utterance] { return fused }
            return text
        }
        return BatchResult(stageOneText: stageOne.joined(), stageTwoText: stageTwo.joined())
    }

    /// 合成の結果を、採否と理由が分かる1行にする（L2 / L3が変わらない時の原因の切り分け用）
    private static func describe(_ outcome: FusionOutcome) -> String {
        switch outcome {
        case .fused(let text, let basis): "fused(\(basis.rawValue)) \(text)"
        case .kept(let reason): "kept(\(reason.recordValue)\(reason.recordDetail.map { ": \($0)" } ?? ""))"
        }
    }

    private static func milliseconds(of duration: Duration) -> Int {
        Int((duration / .milliseconds(1)).rounded())
    }
}
#endif
