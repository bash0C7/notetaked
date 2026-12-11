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

    /// 1 chunkの整形を待つ上限。応答しないmodelがgateを握り続けると、iPhoneではライブの合成が止まり続けるため、
    /// 時間切れのchunkは整形前の文のまま残して先へ進む。
    /// 合成の1件（`FusionExecution`の10秒）と同じにはしない: chunkは最大`PolishChunker.defaultMaxCharacters`文字
    /// （約1500 token）を丸ごと生成させるので、正常な整形でも数十秒かかり、10秒だと整形がほぼ全部落ちる。
    /// 生成が遅い端末でも終わる余裕を見て、長めの120秒にしている
    public static let chunkTimeout: Duration = .seconds(120)

    /// `<prefix>.timed.jsonl`を整形して`outputURL`（`<prefix>.polished.md`）へ原子的に書く。
    /// 発話が無ければ空のファイルを書く。chunkの整形に失敗した部分・`chunkTimeout`を過ぎた部分は原文のまま残る（`PolishChunker.merge`）
    /// - Parameter fusion: 渡すと、chunkごとの呼び出しを二段目の合成と同じ規則で`FusionService`に通す（ライブの合成を優先し、
    ///   modelを同時に呼ばない。iPhoneはライブと同じprocess・同じmodelのため）。nilなら（Macの`notetaked polish`）
    ///   譲り合わず、従来と同じに動く
    /// - Parameter progress: 終えたchunk数と全chunk数
    @discardableResult
    public static func polishFile(
        timedURL: URL, outputURL: URL, maxCharacters: Int = PolishChunker.defaultMaxCharacters,
        timeZone: TimeZone = .current, fusion: FusionService? = nil, chunkTimeout: Duration = Polisher.chunkTimeout,
        progress: @Sendable (Int, Int) -> Void = { _, _ in },
        log: @escaping @Sendable (String) -> Void = Polisher.writeToStandardError
    ) async throws -> URL {
        if let reason = availabilityError() { throw PolishError.unavailable(reason) }
        return try await polishFile(
            timedURL: timedURL, outputURL: outputURL, maxCharacters: maxCharacters, timeZone: timeZone, fusion: fusion,
            chunkTimeout: chunkTimeout,
            polishChunk: { chunk, index in await polish(chunk: chunk, index: index, log: log) }, progress: progress,
            log: log)
    }

    /// chunkの整形を差し替えられる版（modelを使えない環境のテスト用）
    static func polishFile(
        timedURL: URL, outputURL: URL, maxCharacters: Int, timeZone: TimeZone, fusion: FusionService?,
        chunkTimeout: Duration = Polisher.chunkTimeout,
        polishChunk: @escaping @Sendable (PolishChunk, Int) async -> [(speaker: String, text: String)]?,
        progress: @Sendable (Int, Int) -> Void, log: @escaping @Sendable (String) -> Void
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
            // 時間切れは譲り合いの中で数える（gateを握ったままにしない）。nilは失敗と同じく、整形前の文のまま残る
            let bounded: @Sendable () async -> [(speaker: String, text: String)]? = {
                let result = await ChunkRace.run(timeout: chunkTimeout) { await polishChunk(chunk, index) }
                if case .timedOut = result {
                    log("polish: chunk \(index) timed out")
                    return nil
                }
                return result.value ?? nil
            }
            if let fusion {
                outputs.append(try await fusion.runStageTwo { await bounded() })
            } else {
                outputs.append(await bounded())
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

/// chunkの整形とtimeoutの先着1つを返す。応答しない整形は取り消しに応じないことがあるので、structured concurrencyで競わせず、
/// 先に決着した方を返して残りは放っておく（taskGroupだと取り消しに応じない側を待ってしまう。`FusionExecution`と同じ考え方）
enum ChunkRace {
    enum Outcome<Value: Sendable>: Sendable {
        case finished(Value)
        case timedOut

        var value: Value? {
            if case .finished(let value) = self { return value }
            return nil
        }
    }

    /// 呼び出しが取り消された時も、整形の完了を待たず`timedOut`を返す
    static func run<Value: Sendable>(
        timeout: Duration, operation: @escaping @Sendable () async -> Value
    ) async -> Outcome<Value> {
        let race = Race<Value>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                race.start(continuation)
                race.add(Task { race.resolve(.finished(await operation())) })
                race.add(
                    Task {
                        try? await Task.sleep(for: timeout)
                        race.resolve(.timedOut)
                    })
            }
        } onCancel: {
            race.resolve(.timedOut)
        }
    }

    private final class Race<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Outcome<Value>, Never>?
        private var early: Outcome<Value>?
        private var tasks: [Task<Void, Never>] = []
        private var resolved = false

        func start(_ continuation: CheckedContinuation<Outcome<Value>, Never>) {
            // 継続を渡す前に取り消されていたら、決着済みの結果をそのまま返す
            let ready = lock.withLock { () -> Outcome<Value>? in
                if let early { return early }
                self.continuation = continuation
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }

        func add(_ task: Task<Void, Never>) {
            let cancelNow = lock.withLock {
                if !resolved { tasks.append(task) }
                return resolved
            }
            if cancelNow { task.cancel() }
        }

        func resolve(_ result: Outcome<Value>) {
            let (continuation, tasks) = lock.withLock { () -> (CheckedContinuation<Outcome<Value>, Never>?, [Task<Void, Never>]) in
                guard !resolved else { return (nil, []) }
                resolved = true
                if continuation == nil { early = result }
                defer { self.continuation = nil; self.tasks = [] }
                return (self.continuation, self.tasks)
            }
            continuation?.resume(returning: result)
            for task in tasks { task.cancel() }
        }
    }
}
#endif
