import Foundation
import NotetakeCore

/// 合成を残さず確定文のまま（L1）にした理由
public enum KeptReason: Sendable, Equatable {
    /// modelが無い（Apple Intelligenceが無効）
    case unavailable
    /// modelが投げた。guardrail違反も含む
    case failed(String)
    /// 出力が候補に無い内容を足していた（作りすぎ検査で不採用）
    case rejected
    /// 待ち行列が溢れて古いものから諦めた
    case dropped
    /// 候補が空か1文字だけで、modelを呼ばなかった
    case skipped
}

public enum FusionOutcome: Sendable, Equatable {
    case fused(text: String, basis: FusionReply.Basis)
    case kept(reason: KeptReason)
}

/// 合成の直列の待ち行列。端末ごとに1本で、modelへは同時に1件だけ渡す。
/// 未処理が`capacity`を超えたら古いものから諦め（`.kept(.dropped)`）、mic収録の要求をwatchより先に処理する。
/// 文脈は自分が出した直前のoutcomeの文（最大5件）で、`submit`の`request.context`は上書きする。
/// `finish()`の後（`finish()`の実行中を含む）の`submit`は無視する。
public actor FusionWorker {
    private static let contextLimit = 5

    public nonisolated let outcomes: AsyncStream<(id: UUID, outcome: FusionOutcome)>
    private let continuation: AsyncStream<(id: UUID, outcome: FusionOutcome)>.Continuation
    private let model: FusionModel?
    private var policy: FusionQueuePolicy
    private var requests: [UUID: FusionRequest] = [:]
    private var history: [String] = []
    private var drainTask: Task<Void, Never>?
    private var closed = false

    /// - Parameter model: nilなら（Apple Intelligenceが無効）全ての要求を`.kept(.unavailable)`にする
    public init(model: FusionModel?, capacity: Int = 3) {
        self.model = model
        self.policy = FusionQueuePolicy(capacity: capacity)
        (outcomes, continuation) = AsyncStream.makeStream()
    }

    public func submit(id: UUID, request: FusionRequest, priority: FusionQueuePolicy.Priority) {
        guard !closed else { return }
        guard model != nil else {
            emit(id, request: request, .kept(reason: .unavailable))
            return
        }
        requests[id] = request
        for droppedID in policy.enqueue(id, priority: priority) {
            if let dropped = requests.removeValue(forKey: droppedID) {
                emit(droppedID, request: dropped, .kept(reason: .dropped))
            }
        }
        if drainTask == nil {
            drainTask = Task { await self.drain() }
        }
    }

    /// 待ち行列が空になるまで処理して`outcomes`を閉じる
    public func finish() async {
        closed = true
        await drainTask?.value
        continuation.finish()
    }

    private func drain() async {
        while let id = policy.next() {
            guard let request = requests.removeValue(forKey: id) else { continue }
            emit(id, request: request, await process(request))
        }
        drainTask = nil
    }

    private func process(_ original: FusionRequest) async -> FusionOutcome {
        guard let model else { return .kept(reason: .unavailable) }
        var request = original
        request.context = history
        let candidates = [request.primary] + request.secondaries
        // 無音の幻聴（1文字）から用語集の語を作り出した（spike節5）ので、中身が無ければmodelを呼ばない
        guard candidates.contains(where: { Self.hasContent($0.text) }) else { return .kept(reason: .skipped) }
        let reply: FusionReply
        do {
            reply = try await model.fuse(request)
        } catch {
            return .kept(reason: .failed("\(error)"))
        }
        let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard FabricationGuard.accepts(output: text, candidates: candidates, glossary: request.glossary) else {
            return .kept(reason: .rejected)
        }
        return .fused(text: text, basis: reply.basis)
    }

    private static func hasContent(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).count > 1
    }

    private func emit(_ id: UUID, request: FusionRequest, _ outcome: FusionOutcome) {
        let sentence: String
        switch outcome {
        case .fused(let text, _): sentence = text
        case .kept: sentence = request.primary.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !sentence.isEmpty {
            history.append(sentence)
            if history.count > Self.contextLimit { history.removeFirst(history.count - Self.contextLimit) }
        }
        continuation.yield((id: id, outcome: outcome))
    }
}
