import BackgroundTasks
import Foundation
import NotetakeCore
import NotetakeEngine
import UIKit

/// iPhone appの収録後の確定（L3の二段）の順番待ちと、画面へ出す状態。
/// 一段目（話者付きの`final.md`）→ 二段目（端末上のLLMで合成して`final.md`を書き直す）を1件ずつ、収録の順に行う。
/// 実際の処理と回復の判断は`StandaloneFinalizer`（Engine）が持ち、ここは順番待ち・進み具合の表示・
/// 前面を離れた時の継続（`BGContinuedProcessingTask`）・整形（polish）だけを持つ
@MainActor
@Observable
final class MobileFinalizer {
    /// 確定の仕事1件。`fuseOnly`は一段目が済んでいて二段目だけが残っている（回復）
    struct Job: Equatable, Sendable {
        typealias Kind = FinalizeJobKind

        var prefix: String
        var kind: Kind
        /// 話者の人数の目標。人数を指定した確定し直しだけが持つ
        var speakers: Int?
        /// 手動の確定し直し。失敗しても自動の再試行の回数に数えない
        var manual = false
    }

    /// 収録ごとの確定の状態（Macの`FinalizeStateEvent`と同じ型。`running`の`detail`が進み具合の文）
    private(set) var states: [String: FinalizeStateEvent] = [:]
    /// 収録ごとの全体の進み具合（0...1。一段目と二段目をまとめた割合）
    private(set) var progress: [String: Double] = [:]
    /// 収録ごとの、確定の後に残る知らせ（二段目の失敗・中断など。本文を含めない）
    private(set) var messages: [String: String] = [:]
    /// 収録ごとの整形の状態
    private(set) var polishing: [String: String] = [:]
    private(set) var polishErrors: [String: String] = [:]
    /// 確定・整形・話者の名前付けで収録の読み物が変わるたびに増える。画面が読み直す合図
    private(set) var revision = 0

    private let engine: StandaloneFinalizer
    private let gate: FusionGate
    private let documents: URL
    /// 確定し直しの依頼の印を書いている間（順番待ちへ入る前）の収録
    private var requesting: Set<String> = []
    private var queue: [Job] = []
    private var running: Job?
    /// 収録が開いていて見送った仕事。閉じた後に`retryDeferred`が積み直す
    private var deferred = DeferredJobs<Job>()
    private let isRecordingOpen: @Sendable (String) async -> Bool
    private var worker: Task<Void, Never>?
    /// 前面を離れて継続が打ち切られた後、前面に戻るまで新しい仕事を始めない
    private var suspended = false
    private var hadFailure = false
    private let continued = ContinuedProcessingBridge()

    /// - Parameters:
    ///   - gate: ライブの合成と二段目がmodelを同時に呼ばないための、app全体で1つの`FusionGate`
    ///   - isRecordingOpen: 収録がまだ開いているか（マイクで収録中・Watchの小片が届き続ける）。
    ///     開いている収録は、仕事を始める時点で見送る
    init(gate: FusionGate, isRecordingOpen: @escaping @Sendable (String) async -> Bool) {
        let documents = MobileRecordingStore.documentsDirectory()
        self.documents = documents
        self.gate = gate
        self.isRecordingOpen = isRecordingOpen
        engine = StandaloneFinalizer(
            configuration: .init(
                captureRoot: MobileRecordingStore.captureRoot(), outputDirectory: documents,
                engines: { info, glossary, notice in
                    try await FinalizeEngines.device(
                        locale: Locale(identifier: "ja-JP"), glossary: glossary, mode: .dual, owner: info.owner,
                        log: { Diag.log("finalize: \($0)") }, notice: notice)
                },
                fusionModel: { FoundationModelFuser.makeIfAvailable() },
                glossary: { owner in
                    GlossaryBuilder.load(
                        glossaryURL: GlossaryStore.defaultURL, owner: owner, outputDirectory: documents
                    ) { Diag.log("glossary: \($0)") }
                },
                gate: gate, isRecordingOpen: isRecordingOpen))
        continued.owner = self
    }

    // MARK: - 状態

    func state(of prefix: String) -> FinalizeStateEvent? { states[prefix] }

    /// 順番待ちか実行中。確定し直し・整形・名前付けを出さない判断に使う
    func isBusy(_ prefix: String) -> Bool {
        running?.prefix == prefix || queue.contains { $0.prefix == prefix } || requesting.contains(prefix)
    }

    /// 順番待ちにいて、まだ始まっていない手動の確定し直し（取り消せる）
    func isQueuedRefinalize(_ prefix: String) -> Bool {
        queue.contains { $0.prefix == prefix && $0.manual }
    }

    /// 一覧と詳細に出す、確定の状態の文
    func statusText(prefix: String, entry: RecordingEntry) -> String {
        if let state = states[prefix] {
            switch state.phase {
            case .running, .waiting, .failed, .gaveUp:
                return FinalizeStatusLabel.text(for: state)
            case .finalized:
                break
            }
        }
        return entry.finalizedRun != nil ? "確定済み" : "未確定"
    }

    /// 人数を指定した確定し直しができるか。生音声が残っていて、確定が順番待ちでも実行中でもない
    func canRefinalize(_ entry: RecordingEntry) -> Bool {
        entry.hasRawAudio && !isBusy(entry.prefix)
    }

    // MARK: - 入口

    /// 収録の停止・区切りの後に呼ぶ。合成の残りを待ち終えた収録を、一段目から確定する
    func enqueue(prefix: String) {
        deferred.discard(prefix: prefix)
        add(Job(prefix: prefix, kind: .full))
    }

    /// 収録が閉じた（マイクの停止・区切り、Watchの収録の終わり）後に呼ぶ。開いていて見送った仕事のうち、
    /// もう開いていない収録のものを順番待ちへ積み直す（`enqueue`の仕事が見送られた場合の二重の守り）
    func retryDeferred() {
        let prefixes = deferred.prefixes
        guard !prefixes.isEmpty else { return }
        Task { @MainActor [self] in
            var open: Set<String> = []
            for prefix in prefixes where await isRecordingOpen(prefix) { open.insert(prefix) }
            for job in deferred.release(isOpen: { open.contains($0) }) { add(job) }
        }
    }

    /// 人数を指定した（nilなら指定しない）確定し直し。生音声が残っている収録でだけ行う。
    /// 順番待ちへ入れる前に依頼の印を置く（途中で落ちても、次の起動が続きから行い、7日の削除に当たらないように）
    func refinalize(prefix: String, speakers: Int?) {
        guard StandaloneFinalizer.hasRawAudio(prefix: prefix, captureRoot: MobileRecordingStore.captureRoot()) else {
            messages[prefix] = "生音声が残っていないため、確定し直せません"
            revision += 1
            return
        }
        guard !isBusy(prefix) else { return }
        requesting.insert(prefix)
        Task { @MainActor [self] in
            do {
                try await engine.requestRefinalize(prefix: prefix, speakers: speakers)
            } catch {
                // 印が置けなくても確定し直しは行う（落ちた時に続きから行えないだけ）
                Diag.log("finalize: \(prefix)の確定し直しの依頼を記録できません: \(error)")
            }
            requesting.remove(prefix)
            add(Job(prefix: prefix, kind: .full, speakers: speakers, manual: true))
        }
    }

    /// まだ始まっていない確定し直しを取り消す。依頼の印も消す
    func cancelRefinalize(prefix: String) {
        guard isQueuedRefinalize(prefix) else { return }
        queue.removeAll { $0.prefix == prefix && $0.manual }
        states[prefix] = nil
        Task { @MainActor [self] in
            await engine.cancelRefinalize(prefix: prefix)
            revision += 1
        }
    }

    /// 起動時の回復。7日を過ぎた生音声を消し、確定していない生音声（一段目）・取り込みの済んでいない結果・
    /// 二段目の途中の`candidates.jsonl`を、Macと同じ判断で順番待ちへ入れる
    /// - Parameter excluding: まだ小片が届き続けるかもしれないWatchの収録のprefix。確定の対象から外す
    ///   （途中までの生音声を確定して、後から届く小片を取りこぼさないため）
    func recoverAtLaunch(recordingPrefix: String? = nil, excluding: Set<String> = []) {
        Task { @MainActor [self] in
            let pruned = await engine.pruneRawAudio(recordingPrefix: recordingPrefix) { Diag.log("finalize: \($0)") }
            if !pruned.isEmpty { Diag.log("finalize: \(pruned.count)件の生音声を保持期間（\(RawAudioRetention.days)日）の経過で消しました") }
            var recovery = await engine.recovery(recordingPrefix: recordingPrefix)
            recovery.actions.removeAll { excluding.contains($0.prefix) }
            recovery.refinalizations.removeAll { excluding.contains($0.prefix) }
            recovery.gaveUp.removeAll { excluding.contains($0) }
            for error in recovery.errors { Diag.log("finalize: 生音声を読めません: \(error)") }
            for prefix in recovery.gaveUp {
                states[prefix] = FinalizeStateEvent(
                    prefix: prefix, phase: .gaveUp, detail: "自動の再試行を使い切りました（確定中にアプリが落ち続けたため、自動では続けません）")
            }
            // 確定し直しの途中で落ちた収録は、依頼の人数のまま続きから行う
            for request in recovery.refinalizations {
                add(Job(prefix: request.prefix, kind: .full, speakers: request.speakers, manual: true))
            }
            for action in recovery.actions {
                switch action {
                case .finalize(let prefix): add(Job(prefix: prefix, kind: .full))
                case .importResult(let prefix, _): add(Job(prefix: prefix, kind: .importOnly))
                case .fuse(let prefix): add(Job(prefix: prefix, kind: .fuseOnly))
                case .render(let prefix):
                    do {
                        try await engine.repair(prefix: prefix)
                        revision += 1
                    } catch {
                        Diag.log("finalize: \(prefix)のfinal.mdを書き直せません: \(error)")
                    }
                }
            }
            revision += 1
        }
    }

    /// 前面に戻った時。継続が打ち切られて止まっていた仕事を続きから再開する。
    /// 動いている仕事に継続の要求がまだ無ければ付ける（停止直後や起動時の回復は、前面になる前に始まりうるため）
    func didBecomeActive() {
        retryDeferred()
        if suspended {
            suspended = false
            startWorkerIfNeeded()
        } else if worker != nil {
            continued.begin(summary: "文字起こしの確定")
        }
    }

    private func add(_ job: Job) {
        guard running?.prefix != job.prefix, !queue.contains(where: { $0.prefix == job.prefix }) else { return }
        queue.append(job)
        messages[job.prefix] = nil
        if worker != nil { continued.begin(summary: "文字起こしの確定") }
        states[job.prefix] = FinalizeStateEvent(prefix: job.prefix, phase: .waiting)
        startWorkerIfNeeded()
    }

    // MARK: - 実行

    private func startWorkerIfNeeded() {
        guard worker == nil, !suspended, !queue.isEmpty else { return }
        hadFailure = false
        continued.begin(summary: "文字起こしの確定")
        worker = Task { @MainActor [weak self] in await self?.drain() }
    }

    private func drain() async {
        while !suspended, !queue.isEmpty {
            let job = queue.removeFirst()
            running = job
            let outcome = await process(job)
            running = nil
            switch outcome {
            case .completed: break
            case .failed: hadFailure = true
            case .interrupted(let resume): queue.insert(resume, at: 0)
            case .skipped(let held): deferred.hold(held, prefix: held.prefix)
            }
            revision += 1
        }
        worker = nil
        continued.end(success: !hadFailure && !suspended)
    }

    private enum Outcome {
        case completed
        case failed
        /// 継続が打ち切られた。順番待ちの先頭へ戻す仕事（一段目が済んでいれば二段目だけ）
        case interrupted(Job)
        /// 収録がまだ開いていて確定を見送った。閉じた時に通常の経路で順番待ちへ入る
        case skipped(Job)
    }

    /// 一段目の割合の上限。二段目が残っているかは一段目が済むまで分からないので、全体の6割を一段目に割り当てる
    private static let firstStageShare = 0.6

    private func process(_ job: Job) async -> Outcome {
        let prefix = job.prefix
        var firstStageDone = job.kind == .fuseOnly
        states[prefix] = FinalizeStateEvent(prefix: prefix, phase: .running, detail: "準備中")
        progress[prefix] = job.kind == .fuseOnly ? Self.firstStageShare : 0
        do {
            if job.kind != .fuseOnly {
                try await engine.finalize(
                    prefix: prefix, speakers: job.speakers, manual: job.manual, importOnly: job.kind == .importOnly
                ) { [weak self] update in
                    Task { @MainActor in self?.note(update, job: job) }
                }
                firstStageDone = true
                revision += 1
            }
            try await engine.fuse(prefix: prefix) { [weak self] update in
                Task { @MainActor in self?.note(update, job: job) }
            }
            progress[prefix] = 1
            states[prefix] = FinalizeStateEvent(prefix: prefix, phase: .finalized)
            continued.update(fraction: overallFraction(for: job), subtitle: "完了")
            return .completed
        } catch let error as StandaloneFinalizerError where error == .recordingOpen(prefix) {
            Diag.log("finalize: \(prefix): 収録が開いているため見送ります（閉じた時に確定します）")
            states[prefix] = nil
            progress[prefix] = nil
            return .skipped(job)
        } catch where CancellationJudge.isCancellation(error) {
            states[prefix] = FinalizeStateEvent(prefix: prefix, phase: .waiting)
            messages[prefix] = "確定を中断しました。アプリを開くと続きから行います"
            var resume = job
            resume.kind = job.kind.afterInterruption(firstStageDone: firstStageDone)
            // 二段目だけになった仕事は、人数の指定も手動の扱いも使わない（一段目の失敗の数え方にだけ効く）
            if resume.kind == .fuseOnly {
                resume.speakers = nil
                resume.manual = false
            }
            return .interrupted(resume)
        } catch {
            Diag.log("finalize: \(prefix): \(error)")
            if firstStageDone {
                states[prefix] = FinalizeStateEvent(prefix: prefix, phase: .finalized)
                messages[prefix] = "合成に失敗しました。確定済みの文のまま残し、次の起動で続きから合成します"
            } else {
                states[prefix] = FinalizeStateEvent(prefix: prefix, phase: .failed, detail: "\(error)")
            }
            return .failed
        }
    }

    private func note(_ update: FinalizeUpdate, job: Job) {
        // 終わった仕事の遅れた通知で、次の仕事の表示を上書きしない
        guard running == job else { return }
        let share = Self.firstStageShare
        let overall: Double
        switch update.stage {
        case .recognition: overall = update.fraction * (job.kind == .fuseOnly ? 0 : share)
        case .fusion: overall = share + update.fraction * (1 - share)
        }
        progress[job.prefix] = max(progress[job.prefix] ?? 0, overall)
        let label = update.stage == .recognition ? "一段目 \(update.detail)" : "二段目 \(update.detail)"
        states[job.prefix] = FinalizeStateEvent(prefix: job.prefix, phase: .running, detail: label)
        continued.update(fraction: progress[job.prefix] ?? overall, subtitle: label)
    }

    private func overallFraction(for job: Job) -> Double { progress[job.prefix] ?? 0 }

    /// 継続が打ち切られた（時間切れ・資源不足）。進めている仕事を取り消して、前面に戻るまで新しい仕事を始めない。
    /// 取り消した仕事は順番待ちの先頭へ戻り、一段目なら最初から、一段目が済んでいれば二段目だけを`candidates.jsonl`の続きから行う
    fileprivate func continuedProcessingExpired() {
        suspended = true
        worker?.cancel()
    }

    // MARK: - 話者

    func speakersFile(prefix: String) async -> SpeakersFile? {
        try? await engine.speakers(prefix: prefix)
    }

    func rename(prefix: String, id: String, name: String) async throws {
        try await engine.renameSpeaker(prefix: prefix, id: id, name: name)
        revision += 1
    }

    /// 一段目が話者分離を行えなかった理由など
    func notices(prefix: String) async -> [String] {
        await engine.notices(prefix: prefix)
    }

    // MARK: - 整形

    func isPolishing(_ prefix: String) -> Bool { polishing[prefix] != nil }

    /// `<prefix>.polished.md`を作る（端末上のFoundation Models）。確定が順番待ちか実行中の収録では行わない
    func polish(prefix: String) {
        guard polishing[prefix] == nil, !isBusy(prefix) else { return }
        polishing[prefix] = "準備中"
        polishErrors[prefix] = nil
        let documents = documents
        let gate = gate
        Task { @MainActor [self] in
            do {
                try await Polisher.polishFile(
                    timedURL: SessionFiles.timedURL(prefix: prefix, directory: documents),
                    outputURL: Polisher.polishedURL(prefix: prefix, directory: documents),
                    // 二段目と同じ規則でライブの合成を優先し、modelを同時に呼ばない
                    gate: gate,
                    progress: { done, total in
                        Task { @MainActor in
                            if self.polishing[prefix] != nil { self.polishing[prefix] = "\(done)/\(total)" }
                        }
                    },
                    log: { Diag.log("\(prefix): \($0)") })
            } catch {
                Diag.log("polish: \(prefix): \(error)")
                polishErrors[prefix] = "整形に失敗しました: \(error)"
            }
            polishing[prefix] = nil
            revision += 1
        }
    }
}

/// `BGContinuedProcessingTask`（iOS 26）。前面で始めた確定が、前面を離れても続くようにし、進み具合をtaskの進み具合へ出す。
/// 継続を得られなくても（拒否・ simulator・設定で無効）確定は前面で続く。
///
/// 識別子: SDKのヘッダは「識別子の接頭辞にbundle IDを含め、末尾を`.*`にする」と書くため、
/// bundle ID（`io.github.bash0c7.notetake.ios`）に続けた`...ios.finalize.*`を許可・登録して提出する。
/// ワイルドカードの登録が受け付けられなければ、固定の`...ios.finalize`で提出する
/// （どちらがこの環境で通るかは実機でしか分からないため、両方を許可・登録している）
@MainActor
final class ContinuedProcessingBridge {
    static let wildcardIdentifier = "io.github.bash0c7.notetake.ios.finalize.*"
    static let fixedIdentifier = "io.github.bash0c7.notetake.ios.finalize"

    /// 登録は一度だけ（同じ識別子を2度登録するとappが落とされる）。登録した識別子はprocessで共通
    private static var registered: Registration?

    private enum Registration {
        case wildcard
        case fixed
        case rejected
    }

    weak var owner: MobileFinalizer?
    private var task: BGContinuedProcessingTask?
    private var requested = false

    func begin(summary: String) {
        guard UIApplication.shared.applicationState == .active, !requested else { return }
        guard let registration = Self.register(for: self) else { return }
        requested = true
        let identifier =
            registration == .wildcard
            ? Self.fixedIdentifier + "." + UUID().uuidString.prefix(8) : Self.fixedIdentifier
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: summary, subtitle: "準備中")
        request.strategy = .queue
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            requested = false
            Diag.log("finalize: 継続の要求を出せません（前面でだけ続けます）: \(error)")
        }
    }

    func update(fraction: Double, subtitle: String) {
        guard let task else { return }
        task.progress.totalUnitCount = 1_000
        task.progress.completedUnitCount = Int64((min(1, max(0, fraction)) * 1_000).rounded())
        task.updateTitle("文字起こしの確定", subtitle: subtitle)
    }

    func end(success: Bool) {
        requested = false
        guard let task else { return }
        self.task = nil
        task.setTaskCompleted(success: success)
    }

    fileprivate func attach(_ newTask: BGContinuedProcessingTask) {
        guard requested else {
            newTask.setTaskCompleted(success: true)
            return
        }
        task = newTask
        newTask.progress.totalUnitCount = 1_000
        let box = WeakBridge(self)
        newTask.expirationHandler = {
            Task { @MainActor in box.value?.expired() }
        }
    }

    private func expired() {
        let expiredTask = task
        task = nil
        requested = false
        owner?.continuedProcessingExpired()
        expiredTask?.setTaskCompleted(success: false)
    }

    private static func register(for bridge: ContinuedProcessingBridge) -> Registration? {
        if let registered {
            return registered == .rejected ? nil : registered
        }
        let box = WeakBridge(bridge)
        let handler: @Sendable (BGTask) -> Void = { task in
            let wrapped = UncheckedTaskBox(task)
            Task { @MainActor in
                guard let continued = wrapped.task as? BGContinuedProcessingTask, let bridge = box.value else {
                    wrapped.task.setTaskCompleted(success: false)
                    return
                }
                bridge.attach(continued)
            }
        }
        // 許可した識別子には全て登録する（登録の無い許可済みの識別子を残さない）。提出にはワイルドカードを優先する
        let wildcard = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: wildcardIdentifier, using: nil, launchHandler: handler)
        let fixed = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: fixedIdentifier, using: nil, launchHandler: handler)
        registered = wildcard ? .wildcard : (fixed ? .fixed : .rejected)
        if registered == .rejected { Diag.log("finalize: 継続の登録が受け付けられません（前面でだけ続けます）") }
        return registered == .rejected ? nil : registered
    }
}

private final class WeakBridge: @unchecked Sendable {
    weak var value: ContinuedProcessingBridge?
    init(_ value: ContinuedProcessingBridge) { self.value = value }
}

private final class UncheckedTaskBox: @unchecked Sendable {
    let task: BGTask
    init(_ task: BGTask) { self.task = task }
}

extension RecoveryAction {
    var prefix: String {
        switch self {
        case .finalize(let prefix), .importResult(let prefix, _), .render(let prefix), .fuse(let prefix): return prefix
        }
    }
}
