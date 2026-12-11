import ArgumentParser
import Foundation
import NotetakeCore
import NotetakeEngine

#if canImport(Speech)
@preconcurrency import AVFoundation
import Speech
#endif

/// 層ごとの文字誤り率（CER）と最初の文字が出るまでの時間を、同じ音声で測る。
/// 改修の前後で同じコマンドを回して値を比べるための物差し
struct Eval: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "eval",
        abstract: "Measure character error rate and time to first text per layer",
        discussion: """
            出力は1fixtureにつき `live-L1` と `batch-L3` の2行。
            タブ区切りで `<fixture>\\t<layer>\\t<cer>\\t<firstTextMS>\\t<finalLagMS>`。
            liveは音声を実時間の速さで流し、終わった後も実時間で無音を流し続けて結果を待つ（上限は音声長+15秒）。待ち終えた時点までの結果だけを数える。
            firstTextMSは、fixtureの先頭を流し始めてから、最初の暫定結果が届くまでの壁時計のms。
            音声の最初の発話開始からではない。
            finalLagMSは、音声の終わりから、最後の確定結果が届くまでのms。音声の終わりより前に届いていれば負。確定が無ければ `-`。
            batchの2列は `-`。

            WAVの隣に正解の話者区間 `<name>.rttm` があれば、話者分離の `diarize:<設定>` の行を足す。
            タブ区切りで `<fixture>\\t<layer>\\t<der>\\t<推定話者数>/<正解話者数>\\t<実時間の何倍か>`。
            derは正解の区間の境界の前後0.25秒を外した誤り率（FluidAudioの`DiarizationDER`）。
            実時間の何倍かは、modelの準備を含む壁時計で割った値。設定は既定で改修前の既定と今の既定。
            `--diarize-variant`（書式は `kind[:key=value,...]`）で足す。`--diarize-grid`で比較用の全設定を回す。
            """
    )

    @Argument(help: "16kHz mono WAV files. The reference text is read from the same path with the suffix swapped")
    var wavFiles: [String]

    @Option(help: "Suffix of the reference text file next to each WAV")
    var referenceSuffix: String = ".txt"

    @Option(help: "BCP-47 locale to transcribe with")
    var locale: String = "ja-JP"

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
            let reference = DiarizationScoring.parseRTTM(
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
        var rows: [EvalRow] = []
        for path in files {
            let url = URL(fileURLWithPath: path)
            let name = url.deletingPathExtension().lastPathComponent
            let reference = try String(
                contentsOfFile: url.deletingPathExtension().path + referenceSuffix, encoding: .utf8)
            let samples = try EvalAudio.loadSamples(url: url)
            FileHandle.standardError.write(Data("eval: \(name) live\n".utf8))
            let live = try await EvalAudio.runLive(samples: samples, locale: selectedLocale)
            rows.append(
                EvalRow(
                    fixture: name, layer: "live-L1",
                    cer: CharacterErrorRate.compute(reference: reference, hypothesis: live.text),
                    firstTextMS: live.firstTextMS, finalLagMS: live.finalLagMS))
            FileHandle.standardError.write(Data("eval: \(name) batch\n".utf8))
            let batchText = try await EvalAudio.runBatch(samples: samples, locale: selectedLocale)
            rows.append(
                EvalRow(
                    fixture: name, layer: "batch-L3",
                    cer: CharacterErrorRate.compute(reference: reference, hypothesis: batchText),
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
        var text: String
        var firstTextMS: Int?
        var finalLagMS: Int?
    }

    /// 音声を流している間にcollectorとfeederが共有する、結果の到着の記録
    private final class Arrivals: @unchecked Sendable {
        private let lock = NSLock()
        private var firstText: ContinuousClock.Instant?
        private var lastPiece: ContinuousClock.Instant?
        private var lastFinal: ContinuousClock.Instant?
        private var finals: [String] = []

        func record(_ piece: TranscriptPiece, at now: ContinuousClock.Instant) {
            lock.lock()
            defer { lock.unlock() }
            if firstText == nil, !piece.text.isEmpty { firstText = now }
            lastPiece = now
            if piece.isFinal {
                lastFinal = now
                finals.append(piece.text)
            }
        }

        struct Snapshot {
            var firstText: ContinuousClock.Instant?
            var lastPiece: ContinuousClock.Instant?
            var lastFinal: ContinuousClock.Instant?
            var text: String
        }

        func snapshot() -> Snapshot {
            lock.lock()
            defer { lock.unlock() }
            return Snapshot(firstText: firstText, lastPiece: lastPiece, lastFinal: lastFinal, text: finals.joined())
        }
    }

    /// 音声の終わりの後に無音を流して結果を待つ長さの上限（ms）
    static let liveTailLimitMS = 15_000
    /// 音声の終わり以降に届いた最後の結果から、この間（ms）何も届かなければ待つのをやめる
    static let liveQuietMS = 2_000

    /// 音声を実時間の速さで`Transcriber.feed`する。終わった後も実時間で無音を流して結果を待ち、
    /// 待ち終えた時点の記録だけを計測値（CERの文を含む）にする。その後の`finish()`は片付けのためで、
    /// 強制された確定を数えると、発話中の遅れではなく終了処理の時刻が値になってしまうため
    static func runLive(samples: [Float], locale: Locale) async throws -> LiveResult {
        let transcriber = try await Transcriber(locale: locale, origin: Date())
        let converter = try AudioConverter(from: PCMBuffer.captureFormat(), to: transcriber.inputFormat)
        let pieces = try await transcriber.start()
        let clock = ContinuousClock()
        let started = clock.now
        let arrivals = Arrivals()
        let collector = Task {
            for await piece in pieces { arrivals.record(piece, at: clock.now) }
        }

        let measured: Arrivals.Snapshot
        do {
            let chunkSamples = CapturePCM.sampleRate * liveChunkMS / 1000
            let audioEndMS = samples.count * 1000 / CapturePCM.sampleRate
            let limitMS = audioEndMS + liveTailLimitMS
            var sampleTime: AVAudioFramePosition = 0
            var tick = 0
            while tick * liveChunkMS < limitMS {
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
                // 終わり前の結果だけで打ち切ると、結果が束で遅れて届く間に、後ろの確定を取り逃がす
                if let lastPiece = arrivals.snapshot().lastPiece,
                    milliseconds(of: lastPiece - started) >= audioEndMS,
                    milliseconds(of: clock.now - lastPiece) >= liveQuietMS
                {
                    break
                }
            }
            measured = arrivals.snapshot()
            try await transcriber.finish()
            await collector.value
        } catch {
            collector.cancel()
            await transcriber.cancel()
            throw error
        }

        let audioEnd = started + .milliseconds(samples.count * 1000 / CapturePCM.sampleRate)
        return LiveResult(
            text: measured.text,
            firstTextMS: measured.firstText.map { milliseconds(of: $0 - started) },
            finalLagMS: measured.lastFinal.map { milliseconds(of: $0 - audioEnd) })
    }

    /// 生音声の全sampleを`BatchTranscriber`へ渡し、確定した全phraseをつないだ文を返す
    static func runBatch(samples: [Float], locale: Locale) async throws -> String {
        let rawURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("notetaked-eval-\(UUID().uuidString).f32")
        try CapturePCM.encode(samples).write(to: rawURL)
        defer { try? FileManager.default.removeItem(at: rawURL) }
        let source = try MappedPCMSampleSource(url: rawURL)
        let phrases = try await BatchTranscriber.transcribe(source: source, locale: locale, progress: { _ in })
        return phrases.map { $0.runs.map(\.text).joined() }.joined()
    }

    private static func milliseconds(of duration: Duration) -> Int {
        Int((duration / .milliseconds(1)).rounded())
    }
}
#endif
