import Foundation
import NotetakeCore

/// 端末で1本の合成の待ち行列（`FusionWorker`）を、同時に走る複数の収録（iPhoneのmic収録とWatch収録）で共有する。
/// `FusionWorker`は収録ごとに作って`finish()`で閉じられないので、このactorがappの寿命で1つ持ち、
/// 結果は要求のidで、要求を出した収録へ返す（idはUUIDで収録をまたいで重ならない）。
/// 優先度（mic収録を先に処理する）と、溢れた時に古いものから諦める規則は`FusionWorker`のもの。
/// 収録後の二段目（`StageTwoFusion`）とは`gate`で譲り合う
public actor SharedFusion {
    private let makeModel: @Sendable () -> FusionModel?
    private let gate: FusionGate?
    private let capacity: Int
    private let timeout: Duration

    private var worker: FusionWorker
    private var workerHasModel: Bool
    private var consumer: Task<Void, Never>?
    private var handlers: [UUID: @Sendable (FusionOutcome) async -> Void] = [:]

    /// - Parameter model: 合成のmodelを作る。nilなら（Apple Intelligenceが無効）全ての要求を`.kept(.unavailable)`にする。
    ///   `refreshModel()`で作り直すので、使えるようになった後の収録から合成が効く
    public init(
        model makeModel: @escaping @Sendable () -> FusionModel?, gate: FusionGate? = nil, capacity: Int = 3,
        timeout: Duration = .seconds(10)
    ) {
        self.makeModel = makeModel
        self.gate = gate
        self.capacity = capacity
        self.timeout = timeout
        let model = makeModel()
        worker = FusionWorker(model: model, capacity: capacity, timeout: timeout, gate: gate)
        workerHasModel = model != nil
    }

    /// modelが使えない間に使えるようになっていたら、待ち行列を作り直す。収録の始めに呼ぶ。
    /// 作り直すと文脈（直前の発話）は消えるので、待っている要求が無い時だけ行う
    public func refreshModel() async {
        guard !workerHasModel, handlers.isEmpty, let model = makeModel() else { return }
        let old = worker
        let oldConsumer = consumer
        worker = FusionWorker(model: model, capacity: capacity, timeout: timeout, gate: gate)
        workerHasModel = true
        consumer = nil
        await old.finish()
        await oldConsumer?.value
    }

    public func modelAvailable() -> Bool { workerHasModel }

    /// 要求を待ち行列へ入れる。結果は`deliver`へ1度だけ届く（`forget`で取り下げた要求は届かない）。
    /// `deliver`は結果の順に1件ずつ呼ばれ、このactorの外で動く
    public func submit(
        id: UUID, request: FusionRequest, priority: FusionQueuePolicy.Priority,
        deliver: @escaping @Sendable (FusionOutcome) async -> Void
    ) async {
        ensureConsumer()
        handlers[id] = deliver
        await worker.submit(id: id, request: request, priority: priority)
    }

    /// 結果を待たなくなった要求を取り下げる。以後その結果が届いても捨てる（modelへ渡した呼び出しは止めない）
    public func forget(_ ids: some Sequence<UUID>) {
        for id in ids { handlers[id] = nil }
    }

    /// 結果の受け取りは、`worker`ごとに1つ。作り直した後は新しい`worker`のoutcomesを読む
    private func ensureConsumer() {
        guard consumer == nil else { return }
        let outcomes = worker.outcomes
        consumer = Task { [weak self] in
            for await result in outcomes {
                guard let deliver = await self?.take(result.id) else { continue }
                await deliver(result.outcome)
            }
        }
    }

    private func take(_ id: UUID) -> (@Sendable (FusionOutcome) async -> Void)? {
        handlers.removeValue(forKey: id)
    }
}
