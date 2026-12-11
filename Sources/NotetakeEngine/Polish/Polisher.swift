#if canImport(FoundationModels)
import Foundation
import FoundationModels
import NotetakeCore

/// Foundation Modelsを使ってPolishChunk単位で文字起こしを整形する。MacのCLI（`notetaked polish`）とiPhoneが共有する
@available(macOS 26, iOS 26, *)
public enum Polisher {
    @Generable
    struct PolishedTurnOutput {
        @Guide(description: "話者ラベル。入力のまま")
        var speaker: String
        @Guide(description: "整形後の本文")
        var text: String
    }

    @Generable
    struct PolishedChunkOutput {
        @Guide(description: "本文turnと同じ件数・同じ順")
        var turns: [PolishedTurnOutput]
    }

    private static let instructions = """
        会議の文字起こしを読みやすく整形する。認識誤りの修正、句読点の整形、言い淀み・繰り返しの除去。\
        意味は変えない、要約しない、話者ラベルは入力のまま。文脈turnは参考情報で出力しない。\
        本文turnと同じ件数・同じ順で返す。時刻や場所の情報は入力に無いので扱わない。
        """

    /// SystemLanguageModelが利用できない場合、理由を文字列で返す（利用可能ならnil）
    public static func availabilityError() -> String? {
        switch SystemLanguageModel.default.availability {
        case .available:
            return nil
        case .unavailable(let reason):
            return String(describing: reason)
        }
    }

    /// 1 chunkをFoundation Modelsで整形する。失敗した場合は`log`へ1行出してnilを返す
    /// （失敗の文言は発話の本文を含めない。chunkの番号とエラーの型・説明だけ）。
    public static func polish(
        chunk: PolishChunk, index: Int, log: @Sendable (String) -> Void = Polisher.writeToStandardError
    ) async -> [(speaker: String, text: String)]? {
        let session = LanguageModelSession(instructions: instructions)
        let prompt = makePrompt(for: chunk)
        do {
            let response = try await session.respond(to: prompt, generating: PolishedChunkOutput.self)
            return response.content.turns.map { (speaker: $0.speaker, text: $0.text) }
        } catch let error as LanguageModelSession.GenerationError {
            log("polish: chunk \(index) failed: \(error)")
            return nil
        } catch {
            log("polish: chunk \(index) failed: \(error)")
            return nil
        }
    }

    public static let writeToStandardError: @Sendable (String) -> Void = { message in
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    public enum PolishError: Error, CustomStringConvertible, Equatable {
        case unavailable(String)
        case noSession(URL)

        public var description: String {
            switch self {
            case .unavailable(let reason): return "Foundation Modelsを使えません: \(reason)"
            case .noSession(let url): return "収録の記録（session）がありません: \(url.lastPathComponent)"
            }
        }
    }

    /// `<prefix>.timed.jsonl`を整形して`outputURL`（`<prefix>.polished.md`）へ原子的に書く。
    /// 発話が無ければ空のファイルを書く。chunkの整形に失敗した部分は原文のまま残る（`PolishChunker.merge`）
    /// - Parameter gate: 渡すと、chunkごとの呼び出しを二段目の合成と同じ規則で`FusionGate`に通す（ライブの合成を優先し、
    ///   modelを同時に呼ばない。iPhoneはライブと同じprocess・同じmodelのため）。nilなら（Macの`notetaked polish`）
    ///   gateを通さず、従来と同じに動く
    /// - Parameter progress: 終えたchunk数と全chunk数
    @discardableResult
    public static func polishFile(
        timedURL: URL, outputURL: URL, maxCharacters: Int = PolishChunker.defaultMaxCharacters,
        timeZone: TimeZone = .current, gate: FusionGate? = nil, progress: @Sendable (Int, Int) -> Void = { _, _ in },
        log: @escaping @Sendable (String) -> Void = Polisher.writeToStandardError
    ) async throws -> URL {
        if let reason = availabilityError() { throw PolishError.unavailable(reason) }
        return try await polishFile(
            timedURL: timedURL, outputURL: outputURL, maxCharacters: maxCharacters, timeZone: timeZone, gate: gate,
            polishChunk: { chunk, index in await polish(chunk: chunk, index: index, log: log) }, progress: progress,
            log: log)
    }

    /// chunkの整形を差し替えられる版（modelを使えない環境のテスト用）
    static func polishFile(
        timedURL: URL, outputURL: URL, maxCharacters: Int, timeZone: TimeZone, gate: FusionGate?,
        polishChunk: @escaping @Sendable (PolishChunk, Int) async -> [(speaker: String, text: String)]?,
        progress: @Sendable (Int, Int) -> Void, log: @Sendable (String) -> Void
    ) async throws -> URL {
        let text = try String(contentsOf: timedURL, encoding: .utf8)
        let records = NDJSON.decodeAll(text)
        guard
            case .session(let sessionRecord)? = records.first(where: {
                if case .session = $0 { return true } else { return false }
            })
        else { throw PolishError.noSession(timedURL) }
        let recordedAt = Date(timeIntervalSince1970: Double(sessionRecord.started) / 1000)
        let turns = PolishChunker.turns(from: SessionTranscript.utterances(timedText: text))
        let chunks = PolishChunker.chunks(turns, maxCharacters: maxCharacters)
        if turns.isEmpty { log("polish: no turns found, writing empty file") }

        var outputs: [[(speaker: String, text: String)]?] = []
        outputs.reserveCapacity(chunks.count)
        progress(0, chunks.count)
        for (offset, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            log("polish: chunk \(offset + 1)/\(chunks.count)")
            let index = offset + 1
            if let gate {
                outputs.append(try await gate.runStageTwo { await polishChunk(chunk, index) })
            } else {
                outputs.append(await polishChunk(chunk, index))
            }
            progress(offset + 1, chunks.count)
        }
        let markdown = PolishRenderer.markdown(
            PolishChunker.merge(outputs: outputs, chunks: chunks), recordedAt: recordedAt, timeZone: timeZone)
        try AtomicFile.write(Data(markdown.utf8), to: outputURL)
        return outputURL
    }

    /// `<prefix>.timed.jsonl`の隣の`<prefix>.polished.md`
    public static func polishedURL(prefix: String, directory: URL) -> URL {
        directory.appendingPathComponent("\(prefix).polished.md")
    }

    private static func makePrompt(for chunk: PolishChunk) -> String {
        var lines: [String] = []
        if !chunk.context.isEmpty {
            lines.append("## 文脈（出力しない）")
            for turn in chunk.context {
                lines.append("\(turn.speaker): \(turn.text)")
            }
        }
        lines.append("## 本文")
        for (offset, turn) in chunk.body.enumerated() {
            lines.append("\(offset + 1). \(turn.speaker): \(turn.text)")
        }
        return lines.joined(separator: "\n")
    }
}
#endif
