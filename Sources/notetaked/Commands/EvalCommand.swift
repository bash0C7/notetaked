import ArgumentParser
import Foundation
import NotetakeCore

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
            タブ区切りで `<fixture>\\t<layer>\\t<cer>\\t<firstTextMS>`。
            firstTextMSは、fixtureの先頭を実時間の速さで流し始めてから、最初の暫定結果が届くまでの壁時計のms。
            音声の最初の発話開始からではない。batchは `-`。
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

    func run() async throws {
        #if canImport(Speech)
        guard #available(macOS 26, iOS 26, *) else {
            throw ValidationError("eval requires macOS 26 or later")
        }
        let rows = try await measure()
        print(EvalRow.render(rows, json: json))
        #else
        throw ValidationError("Speech framework is unavailable on this platform")
        #endif
    }

    #if canImport(Speech)
    @available(macOS 26, iOS 26, *)
    private func measure() async throws -> [EvalRow] {
        let selectedLocale = Locale(identifier: locale)
        try await Transcriber.ensureAssets(locale: selectedLocale)
        var rows: [EvalRow] = []
        for path in wavFiles {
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
                    firstTextMS: live.firstTextMS))
            FileHandle.standardError.write(Data("eval: \(name) batch\n".utf8))
            let batchText = try await EvalAudio.runBatch(samples: samples, locale: selectedLocale)
            rows.append(
                EvalRow(
                    fixture: name, layer: "batch-L3",
                    cer: CharacterErrorRate.compute(reference: reference, hypothesis: batchText),
                    firstTextMS: nil))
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

    static func render(_ rows: [EvalRow], json: Bool) -> String {
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = (try? encoder.encode(rows)) ?? Data("[]".utf8)
            return String(decoding: data, as: UTF8.self)
        }
        return rows.map { row in
            let first = row.firstTextMS.map(String.init) ?? "-"
            return "\(row.fixture)\t\(row.layer)\t\(String(format: "%.4f", row.cer))\t\(first)"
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
    }

    /// 音声を実時間の速さで`Transcriber.feed`し、確定した結果をつないだ文と、最初の結果が届くまでの時間を返す
    static func runLive(samples: [Float], locale: Locale) async throws -> LiveResult {
        let transcriber = try await Transcriber(locale: locale, origin: Date())
        let converter = try AudioConverter(from: PCMBuffer.captureFormat(), to: transcriber.inputFormat)
        let pieces = try await transcriber.start()
        let clock = ContinuousClock()
        let started = clock.now
        let collector = Task { () -> LiveResult in
            var finals: [String] = []
            var first: Int?
            for await piece in pieces {
                if first == nil, !piece.text.isEmpty {
                    first = milliseconds(of: clock.now - started)
                }
                if piece.isFinal { finals.append(piece.text) }
            }
            return LiveResult(text: finals.joined(), firstTextMS: first)
        }

        let chunkSamples = CapturePCM.sampleRate * liveChunkMS / 1000
        var position = 0
        var sampleTime: AVAudioFramePosition = 0
        var tick = 0
        while position < samples.count {
            let end = Swift.min(position + chunkSamples, samples.count)
            let buffer = try PCMBuffer.make(
                samples: Array(samples[position..<end]), format: PCMBuffer.captureFormat())
            let converted = try converter.convert(buffer)
            let convertedFrames = converted.frameLength
            await transcriber.feed(converted, at: sampleTime)
            sampleTime += AVAudioFramePosition(convertedFrames)
            position = end
            tick += 1
            // 実時間の速さを保つため、流し始めからの累積で待つ。小片ごとの待ちを足すと遅れが溜まる
            try await clock.sleep(until: started + .milliseconds(tick * liveChunkMS))
        }
        try await transcriber.finish()
        return await collector.value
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
        let parts = duration.components
        return Int(parts.seconds) * 1000 + Int(parts.attoseconds / 1_000_000_000_000_000)
    }
}
#endif
