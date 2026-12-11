import Foundation
import NotetakeCore

/// 受け取り箱から渡す、Watchの小片1件
public struct WatchChunkInput: Sendable {
    /// 結果（`WatchChunkOutcome`）を、受け取り箱の1件へ結びつける印
    public var token: String
    public var chunk: WatchChunkMetadata
    public var audioURL: URL
    public var receivedAtMS: Int64

    public init(token: String, chunk: WatchChunkMetadata, audioURL: URL, receivedAtMS: Int64) {
        self.token = token
        self.chunk = chunk
        self.audioURL = audioURL
        self.receivedAtMS = receivedAtMS
    }
}

/// 小片1件の扱いの結果。受け取り箱は、`processed`と`discarded`で消し、`failed`で試行を数え、`retryLater`は残す
public enum WatchChunkOutcome: Sendable, Hashable {
    /// 生音声へ足し、ライブの層へ流した
    case processed
    /// 流さずに捨てる（重複・収録を閉じた後に届いた小片・空の小片）
    case discarded(String)
    /// 環境の事情（認識の資材が無いなど）で始められなかった。試行に数えず、後で試し直す
    case retryLater(String)
    /// この小片の処理に失敗した。試行に数える
    case failed(String)
}

public enum WatchRecordingCloseReason: String, Codable, Sendable {
    /// 終わりの印の番号まで全部そろった
    case complete
    /// 印が来ないまま、最後の小片から`WatchRecordingAssembly.timeoutMS`がたった
    case timedOut
}

/// Watchの1回の収録（Watch側のsession id）が、iPhoneの1つの収録のどれにあたるか。再起動をまたいで残す
public struct WatchRecordingState: Codable, Sendable, Equatable {
    public var session: String
    public var prefix: String
    public var device: String
    public var deviceName: String
    public var owner: String
    public var assembly: WatchRecordingAssembly
    public var closedAtMS: Int64?
    public var closeReason: WatchRecordingCloseReason?

    public var isClosed: Bool { closedAtMS != nil }
}

/// Watchの小片を、iPhoneの1つの収録として保存する。
/// 小片を16kHz monoへ変換して生音声（`watch.pcm` / `watch.meta.jsonl`）へ足し、同じ音声をライブの層（L1・L2）へ流す。
/// 収録が終わったら（終わりの印の番号までそろう、または最後の小片から30分）ライブの収録を閉じ、`closed`で知らせる
/// （収録後の確定L3は呼び出し側が、閉じた収録の生音声全体に対して行う）。
///
/// 小片の時刻は、各小片の開始時刻（Watchの時計）をそのまま生音声のanchorにする。小片の間に隙間があれば、
/// anchorの飛びとして残り、発話の壁時計は隙間を保つ。
///
/// 並行性: 公開のメソッドは`AsyncGate`で1本ずつ通す（actorは`await`の間に再入するため）
public actor WatchRecordingIngest {
    public struct Configuration: Sendable {
        /// 収録ごとの状態の保存先（JSON）
        public var stateURL: URL
        public var timeZone: TimeZone
        /// prefixが他で使われているか（出力の`<prefix>.*`や生音声のdirectoryがある）。状態に持つprefixとは別に調べる
        public var prefixTaken: @Sendable (String) -> Bool
        /// 収録のライブ処理を始める。`prefix`は決めたprefix、`chunk`はその収録で最初に届いた小片。
        /// 投げたら`retryLater`にする（認識の資材が無い時など）
        public var openLive: @Sendable (_ prefix: String, _ chunk: WatchChunkMetadata) async throws -> LiveSessionPipeline
        /// 収録を閉じた時。`pipeline`は止めた後のライブ処理（再起動で失われていればnil）。
        /// 呼び出し側は、合成の残りを待ち終えてから確定を始める
        public var closed: @Sendable (_ prefix: String, _ pipeline: LiveSessionPipeline?, _ reason: WatchRecordingCloseReason) async -> Void
        public var report: @Sendable (_ token: String, _ outcome: WatchChunkOutcome) -> Void
        /// 本文を含めない診断の文
        public var log: @Sendable (String) -> Void
        /// ライブで動いている収録の数が変わった時
        public var liveCountChanged: @Sendable (Int) -> Void
        public var nowMS: @Sendable () -> Int64
        /// 生音声へ書く単位。小片を1秒ずつに分けて流す
        public var sliceSamples: Int
        /// 飛ばした番号の小片を待つ上限
        public var maxPendingAgeMS: Int64
        /// 閉じた収録の状態を残す期間
        public var closedRetentionMS: Int64

        public init(
            stateURL: URL, timeZone: TimeZone = .current,
            prefixTaken: @escaping @Sendable (String) -> Bool = { _ in false },
            openLive: @escaping @Sendable (String, WatchChunkMetadata) async throws -> LiveSessionPipeline,
            closed: @escaping @Sendable (String, LiveSessionPipeline?, WatchRecordingCloseReason) async -> Void = { _, _, _ in },
            report: @escaping @Sendable (String, WatchChunkOutcome) -> Void = { _, _ in },
            log: @escaping @Sendable (String) -> Void = { _ in },
            liveCountChanged: @escaping @Sendable (Int) -> Void = { _ in },
            nowMS: @escaping @Sendable () -> Int64 = { Int64((Date().timeIntervalSince1970 * 1000).rounded()) },
            sliceSamples: Int = CapturePCM.sampleRate, maxPendingAgeMS: Int64 = 120_000,
            closedRetentionMS: Int64 = 30 * 86_400_000
        ) {
            self.stateURL = stateURL
            self.timeZone = timeZone
            self.prefixTaken = prefixTaken
            self.openLive = openLive
            self.closed = closed
            self.report = report
            self.log = log
            self.liveCountChanged = liveCountChanged
            self.nowMS = nowMS
            self.sliceSamples = sliceSamples
            self.maxPendingAgeMS = maxPendingAgeMS
            self.closedRetentionMS = closedRetentionMS
        }
    }

    /// ライブで動いている1回の収録。actorの外へ出ない
    private final class Live {
        let pipeline: LiveSessionPipeline
        var sequencer: WatchChunkSequencer
        var held: [Int: WatchChunkInput] = [:]

        init(pipeline: LiveSessionPipeline, sequencer: WatchChunkSequencer) {
            self.pipeline = pipeline
            self.sequencer = sequencer
        }
    }

    private let configuration: Configuration
    private let gate = AsyncGate()
    private var book: [String: WatchRecordingState]
    private var live: [String: Live] = [:]

    public init(configuration: Configuration) {
        self.configuration = configuration
        do {
            book = try JSONFile.read([String: WatchRecordingState].self, from: configuration.stateURL) ?? [:]
        } catch {
            configuration.log("Watchの収録の状態を読めません（空から始めます）: \(error)")
            book = [:]
        }
    }

    // MARK: - 問い合わせ

    public func state(session: String) -> WatchRecordingState? { book[session] }

    /// まだ閉じていない（小片が届き続けるかもしれない）収録のprefix。起動時の回復が確定の対象から外すのに使う
    public func openPrefixes() -> Set<String> {
        Set(book.values.filter { !$0.isClosed }.map(\.prefix))
    }

    // MARK: - 入口

    /// 小片1件を処理する。結果は`configuration.report`へ届く
    public func ingest(_ input: WatchChunkInput) async {
        await gate.run { await self.ingestLocked(input) }
    }

    /// 収録の終わりの印を受け取る。番号までそろっていれば、その場で閉じる
    public func receive(end: WatchRecordingEnd) async {
        await gate.run { await self.receiveLocked(end) }
    }

    /// 時間切れの確認と、順序待ちの小片の流し。appが動いている間は一定の間隔で、起動時にも呼ぶ
    public func tick() async {
        await gate.run { await self.tickLocked() }
    }

    // MARK: - 小片

    private func ingestLocked(_ input: WatchChunkInput) async {
        let meta = input.chunk
        var state = book[meta.session] ?? makeState(session: meta.session, first: meta)
        if state.isClosed {
            let reason = state.assembly.contains(index: meta.index) ? "重複" : "収録を閉じた後に届いた小片"
            configuration.report(input.token, .discarded(reason))
            return
        }
        if state.assembly.contains(index: meta.index) || live[meta.session]?.held[meta.index] != nil {
            configuration.report(input.token, .discarded("重複"))
            return
        }
        if state.assembly.orderedIndexes.isEmpty {
            // 終わりの印だけが先に届いて作った状態を、小片の持つ値で埋める
            state.device = meta.device
            state.deviceName = meta.deviceName
            state.owner = meta.owner
        }
        book[meta.session] = state
        save()

        let target: Live
        do {
            target = try await liveFor(session: meta.session, first: meta)
        } catch {
            configuration.log("Watchの収録（\(state.prefix)）のライブ処理を始められません: \(error)")
            configuration.report(input.token, .retryLater("\(error)"))
            return
        }

        if meta.index < target.sequencer.nextIndex {
            // 飛ばした後で届いた小片。順番待ちには戻らないので、そのまま足す
            await process(input, in: target)
        } else {
            target.held[meta.index] = input
            let result = target.sequencer.accept(meta, atMS: input.receivedAtMS)
            if !result.skipped.isEmpty {
                configuration.log("\(state.prefix): 番号\(result.skipped)の小片を待たずに先へ進みます")
            }
            await release(result.ready, in: target)
        }
        await settle(session: meta.session)
    }

    private func release(_ ready: [WatchChunkMetadata], in target: Live) async {
        for chunk in ready {
            guard let input = target.held.removeValue(forKey: chunk.index) else { continue }
            await process(input, in: target)
        }
    }

    /// 小片1件を16kHz monoへ変換し、生音声へ足してライブの層へ流す。
    /// 先頭から1秒ずつに分けるのは、1回のfeedを短く保ち、壁時計の起点を小片の開始時刻から積み上げるため
    private func process(_ input: WatchChunkInput, in target: Live) async {
        let meta = input.chunk
        let samples: [Float]
        do {
            samples = try WatchChunkAudio.samples(from: input.audioURL)
        } catch {
            configuration.log("小片\(meta.session)/\(meta.index)を読めません: \(error)")
            configuration.report(input.token, .failed("\(error)"))
            return
        }
        guard !samples.isEmpty else {
            // 空でも番号は届いたものとして数える（そろったかの判断が、空の小片で止まらないように）
            markReceived(meta, receivedAtMS: input.receivedAtMS)
            configuration.report(input.token, .discarded("空の小片"))
            return
        }
        var offset = 0
        while offset < samples.count {
            let end = min(offset + configuration.sliceSamples, samples.count)
            let startMS = meta.startAtMS + CapturePCM.ms(forSamples: Int64(offset))
            guard await target.pipeline.feed(samples: Array(samples[offset..<end]), bufferStartMS: startMS) != nil
            else {
                configuration.log("小片\(meta.session)/\(meta.index)の生音声を書けません")
                configuration.report(input.token, .failed("生音声を書けません"))
                return
            }
            offset = end
        }
        markReceived(meta, receivedAtMS: input.receivedAtMS)
        configuration.report(input.token, .processed)
    }

    private func markReceived(_ meta: WatchChunkMetadata, receivedAtMS: Int64) {
        guard var state = book[meta.session] else { return }
        state.assembly.accept(index: meta.index, atMS: receivedAtMS)
        book[meta.session] = state
        save()
    }

    // MARK: - 終わりの印・時間切れ

    private func receiveLocked(_ end: WatchRecordingEnd) async {
        var state = book[end.session] ?? makeState(session: end.session, first: nil, device: end.device)
        guard !state.isClosed else { return }
        state.assembly.accept(end: end, atMS: configuration.nowMS())
        book[end.session] = state
        save()
        await settle(session: end.session)
    }

    private func tickLocked() async {
        let nowMS = configuration.nowMS()
        for session in Array(book.keys).sorted() {
            guard let state = book[session], !state.isClosed else { continue }
            if let target = live[session] {
                await release(target.sequencer.tick(atMS: nowMS).ready, in: target)
            }
            await settle(session: session)
        }
        let limit = nowMS - configuration.closedRetentionMS
        let expired = book.filter { ($0.value.closedAtMS ?? Int64.max) < limit }.map(\.key)
        if !expired.isEmpty {
            for session in expired { book[session] = nil }
            save()
        }
    }

    /// そろった・時間切れなら閉じる。時間切れの時は、順番待ちの小片を番号順に流してから閉じる
    private func settle(session: String) async {
        guard let state = book[session], !state.isClosed else { return }
        switch state.assembly.status(nowMS: configuration.nowMS()) {
        case .collecting:
            return
        case .complete:
            await close(session: session, reason: .complete)
        case .timedOut:
            if let target = live[session] { await release(target.sequencer.flush(), in: target) }
            await close(session: session, reason: .timedOut)
        }
    }

    private func close(session: String, reason: WatchRecordingCloseReason) async {
        guard var state = book[session], !state.isClosed else { return }
        let pipeline = live.removeValue(forKey: session)?.pipeline
        await pipeline?.stop()
        state.closedAtMS = configuration.nowMS()
        state.closeReason = reason
        book[session] = state
        save()
        configuration.liveCountChanged(live.count)
        guard !state.assembly.orderedIndexes.isEmpty else {
            configuration.log("\(state.prefix): 小片が1つも届かないまま閉じました（確定はしません）")
            return
        }
        let missing = state.assembly.missingIndexes
        configuration.log(
            "\(state.prefix): Watchの収録を閉じました（\(reason.rawValue)、\(state.assembly.orderedIndexes.count)小片"
                + (missing.isEmpty ? "" : "、欠番\(missing)") + "）")
        await configuration.closed(state.prefix, pipeline, reason)
    }

    // MARK: - 状態

    private func liveFor(session: String, first: WatchChunkMetadata) async throws -> Live {
        if let existing = live[session] { return existing }
        guard let state = book[session] else { throw WatchRecordingIngestError.unknownSession(session) }
        let pipeline = try await configuration.openLive(state.prefix, first)
        let next = (state.assembly.orderedIndexes.last ?? -1) + 1
        let created = Live(
            pipeline: pipeline,
            sequencer: WatchChunkSequencer(
                maxPending: 3, maxPendingAgeMS: configuration.maxPendingAgeMS, startingAt: next))
        live[session] = created
        configuration.liveCountChanged(live.count)
        return created
    }

    private func makeState(session: String, first: WatchChunkMetadata?, device: String? = nil) -> WatchRecordingState {
        let startMS = Int64(session) ?? first?.startAtMS ?? configuration.nowMS()
        let used = Set(book.values.map(\.prefix))
        let prefix = WatchRecordingPrefix.make(startMS: startMS, timeZone: configuration.timeZone) {
            used.contains($0) || configuration.prefixTaken($0)
        }
        let state = WatchRecordingState(
            session: session, prefix: prefix, device: first?.device ?? device ?? "", deviceName: first?.deviceName ?? "Apple Watch",
            owner: first?.owner ?? "", assembly: WatchRecordingAssembly())
        book[session] = state
        return state
    }

    private func save() {
        do {
            try JSONFile.write(book, to: configuration.stateURL)
        } catch {
            configuration.log("Watchの収録の状態を保存できません: \(error)")
        }
    }
}

public enum WatchRecordingIngestError: Error, Equatable {
    case unknownSession(String)
}
