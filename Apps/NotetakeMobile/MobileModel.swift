import Foundation
import NotetakeCore
import NotetakeEngine
import UIKit
import WatchConnectivity

/// `self`（`@MainActor`だがSendable宣言はしていないクラス）を、actor（`Recorder`など）から
/// 呼ばれる`@Sendable`closureの中で弱参照するための薄いbox。
/// `value`への実際のアクセスは常に`Task { @MainActor in }`の中で行うため`@unchecked`は安全
/// （`AudioConverter`が同じ考え方で`@unchecked Sendable`にしているのに倣う）。
private final class WeakBox<T: AnyObject>: @unchecked Sendable {
    weak var value: T?
    init(_ value: T) { self.value = value }
}

/// 確定が「この収録はまだ開いているか」を問い合わせる口。確定の部品（`MobileFinalizer`）は`MobileModel`より先に作るので、
/// 問い合わせ先は後から結ぶ。結ぶまでは「開いていない」と答える
private final class RecordingOpenProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var query: (@Sendable (String) async -> Bool)?

    func bind(_ query: @escaping @Sendable (String) async -> Bool) {
        lock.withLock { self.query = query }
    }

    func isOpen(_ prefix: String) async -> Bool {
        let query = lock.withLock { self.query }
        return await query?(prefix) ?? false
    }
}

/// iPhone appの中心的な状態: 設定・Recorder・Watchの中継をまとめ、UIへ状態を出す
@MainActor
@Observable
final class MobileModel {
    // ContentViewが`$model.settings.ownerName`のようにBindingを辿れるよう`var`にする
    // （実際に再代入することはない）
    var settings = MobileSettings()

    private(set) var isRecording = false
    /// ライブ表示の状態。閉じた収録の遅れた再送は、表示中の収録のprefixと照らして混ぜない
    private var display = LiveDisplay()
    /// ライブ表示の発話。L1で出て、L2で文が変わった発話は同じidで上書きされる（`l1Text`が付く）
    var utterances: [Utterance] { display.utterances }
    /// L0（暫定）の文。確定すると消える
    var volatileText: String { display.volatileText }
    /// `Documents`の収録（新しい順）
    private(set) var recordings: [RecordingEntry] = []
    /// ライブの層で処理中のWatchの収録の数。ContentViewに「Watch: N stream」で出す
    private(set) var watchStreams = 0
    var lastError: String?
    /// 直近の取り込み音量。Recorderからの通知で伸び、取り込みの開始で作り直す
    private(set) var levelHistory = LevelHistory()
    /// 最後に確定した文字が出た時刻（epoch ms）。取り込みの開始で`nil`へ戻る
    private(set) var lastTextAtMS: Int64?
    /// iPhoneが組み立てたWatchの状態。小片の受領・記録・ライブの文字・受け取り箱の件数で更新する
    private(set) var watchStatus: WatchStatusSnapshot?

    /// Watch受信モード（無音再生で背面に生き、Watchの小片を随時受け取る）。入切は`UserDefaults`へ保存する
    private(set) var listeningMode: WatchListeningMode = {
        guard let data = UserDefaults.standard.data(forKey: "watchListeningMode"),
            let mode = try? JSONDecoder().decode(WatchListeningMode.self, from: data)
        else { return WatchListeningMode() }
        return mode
    }()
    private var watchListener: WatchListener?
    /// 無音再生で背面に生き続けるので、12時間の自動offは期限まで待つタスクで見張る
    private var listeningExpiryTask: Task<Void, Never>?
    /// マイクが閉じ終わるまで真（`isRecording`は停止の押下で偽になるが、`recorder.stop()`はその後に終わる）。
    /// 無音再生の判定にはこちらを渡し、`AVCaptureSession`が生きている間にaudio sessionを触らない
    private var isMicBusy = false

    private let recorder = Recorder()
    private let livePipeline = MobileLivePipeline()
    /// 収録後の確定（L3の二段）。合成のgateはライブの合成と共有する
    let finalizer: MobileFinalizer
    /// 直前に使った収録のprefix。同じ秒に開始と区切りが重なってもprefixが衝突しないよう、開始時刻をずらすのに使う
    private var lastPrefix: String?
    /// 開いているマイクの収録。開く前に入れ、閉じて合成の残りを待ち終えた時に外す。
    /// `lastPrefix`は次の収録の準備中に先に替わるので、開いているかの判断には使わない
    private var openMicRecordings = OpenRecordingBook()
    /// 収録中の認識の系統。収録の始めに、Dの資材を用意できたかで決める
    private var liveMode = DualLiveTranscriber.Mode.dual
    private var recordingStartedAtMS: Int64?
    /// 開始と停止を1本の列にする。準備中の停止は開始が終わってから`recorder.stop()`へ届き、
    /// 再開は停止の完了を待つ（`Recorder.start`が`await`の間に再入されるのを避ける）
    private var lifecycleTask: Task<Void, Never>?
    private var watchRelay: WatchRelay?
    /// Watchの収録をiPhoneの収録として保存する（小片の変換・並べ替え・ライブの層・収録の終わりの判断）
    private var watchIngest: WatchRecordingIngest?
    /// 終わりの印が来ないままの収録を、appが動いている間に見張る
    private var watchTickTask: Task<Void, Never>?
    // `WCSession.delegate`はweak参照のため、こちらで強参照を保持し続ける必要がある
    private var watchSessionDelegate: WatchSessionDelegate?
    private let inboxStore = WatchInboxStore.standard()
    /// Watchの小片を1本の列で処理する。`connectWatch`で作る
    private var watchIntake: WatchIntakeQueue?

    // 合図で起こされた時のbackground task（1本だけ）
    private var wakeResponder = WatchWakeResponder()
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var wakeMonitorTask: Task<Void, Never>?

    // Watchの状態の組み立て
    private var watchTracker = WatchStatusTracker()
    private var watchDeviceNames: [String: String] = [:]
    private static let retentionDefaultsKey = "watchRetentionLastRunMS"
    private static let retentionIntervalMS: Int64 = 86_400_000

    /// 収録が開いているかの問い合わせ。`finalizer`を`init`の中で先に作るため、問い合わせ先（`self`）は後から結ぶ
    private let openProbe = RecordingOpenProbe()

    init() {
        let probe = openProbe
        finalizer = MobileFinalizer(fusion: livePipeline.fusion, isRecordingOpen: { await probe.isOpen($0) })
        let box = WeakBox(self)
        probe.bind { prefix in await Self.isRecordingOpen(prefix: prefix, in: box) }
        DiagnosticsStore.migrateFromDocuments()
        if let data = try? Data(contentsOf: DiagnosticsStore.watchStatusURL()),
            let json = String(data: data, encoding: .utf8),
            let saved = try? WatchStatusSnapshot.decode(json: json)
        {
            watchTracker = WatchStatusTracker(snapshot: saved)
            watchStatus = saved
        }
        connectWatch()
        didBecomeActive()
        refreshRecordings()
        // 前回の起動で確定し切れなかった収録（落ちた・打ち切られた）を、続きから確定する。
        // まだ小片が届き続けるかもしれないWatchの収録は、途中までを確定しないよう対象から外す
        let ingest = watchIngest
        Task { @MainActor [finalizer] in
            let open = await ingest?.openPrefixes() ?? []
            finalizer.recoverAtLaunch(excluding: open)
        }
    }

    private static func applicationSupportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = base.appendingPathComponent("Notetake", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// 収録がまだ開いているか（確定を見送る判断）。マイクで収録中（停止の処理の途中を含む）か、Watchの収録がまだ閉じていない。
    /// 起動時の回復のscanは、その後に開いた収録を知らないので、確定を始める時点でここで確かめる
    @MainActor
    private static func isRecordingOpen(prefix: String, in box: WeakBox<MobileModel>) async -> Bool {
        guard let model = box.value else { return false }
        if model.openMicRecordings.contains(prefix) { return true }
        return await model.watchIngest?.openPrefixes().contains(prefix) ?? false
    }

    // MARK: - Watch relay

    /// Watchの収録を保存する仕組み（`WatchRecordingIngest`）と受け取り箱の列を作り、`WCSession.isSupported()`なら
    /// delegateを登録してactivateする。Watch非対応（実機がWatch非対応、または未ペアリング）の場合も作っておく
    /// （何も受信しないだけで無害）。
    private func connectWatch() {
        let box = WeakBox(self)
        let store = inboxStore
        let livePipeline = livePipeline
        let outputDirectory = MobileRecordingStore.documentsDirectory()
        let captureRoot = MobileRecordingStore.captureRoot()
        // 受け取り箱の列は`relay`をfeederに作る。`intake`はWatchのライブ処理を始める時に、まとめて届いたか（遅れ）を見る
        let intakeBox = IntakeBox()
        let ingest = WatchRecordingIngest(
            configuration: .init(
                stateURL: Self.applicationSupportDirectory().appendingPathComponent("watch-recordings.json"),
                captureDirectory: { MobileRecordingStore.captureDirectory(prefix: $0) },
                hasPendingChunks: { store.pendingSessions().contains($0) },
                lateChunkAppended: { prefix in
                    await MainActor.run { box.value?.watchLateChunkAppended(prefix: prefix) }
                },
                prefixTaken: { prefix in
                    let manager = FileManager.default
                    return manager.fileExists(atPath: captureRoot.appendingPathComponent(prefix).path)
                        || manager.fileExists(
                            atPath: SessionFiles.timedURL(prefix: prefix, directory: outputDirectory).path)
                },
                openLive: { prefix, chunk in
                    let preparation = try await livePipeline.prepare(locale: Self.locale)
                    // 小片はまとめて届く（実時間より速い）ので、溜まっている時は1系統へ降格して負荷を抑える。
                    // 確定（L3）は2系統のまま
                    let mode: DualLiveTranscriber.Mode =
                        intakeBox.backlog >= Self.watchSingleBacklog ? .single : preparation.mode
                    for notice in preparation.notices { Diag.log("watch live: \(notice)") }
                    let pipeline = try await livePipeline.open(
                        prefix: prefix, source: .watch, platform: .watchos, owner: chunk.owner,
                        deviceID: chunk.device, deviceName: chunk.deviceName,
                        input: InputDevice(name: "Apple Watch", uid: chunk.device, spatial: false),
                        locale: Self.locale, mode: mode, direction: nil)
                    let events = pipeline.events
                    Task { @MainActor in
                        for await event in events { box.value?.handleWatchLive(event) }
                    }
                    return pipeline
                },
                closed: { prefix, pipeline, _ in
                    await MainActor.run { box.value?.watchRecordingClosed(prefix: prefix, pipeline: pipeline) }
                },
                report: { token, outcome in
                    // 受け取り箱の1件は`apply`で消えうるので、計測の記録に使う値を先に読む
                    let meta = store.entry(id: token)?.metadata
                    if WatchRelay.apply(outcome, token: token, store: store) {
                        if let meta {
                            RelayTrace.record(.chunkFed, device: meta.device, session: meta.session, index: meta.index)
                        }
                        Task { @MainActor in box.value?.watchChunkProcessed() }
                    }
                    Task { @MainActor in box.value?.refreshInboxCount() }
                },
                log: { Diag.log("watch: \($0)") },
                liveCountChanged: { count in Task { @MainActor in box.value?.watchStreams = count } }))
        watchIngest = ingest
        let relay = WatchRelay(store: store, ingest: ingest)
        watchRelay = relay
        let intake = WatchIntakeQueue(feeder: relay)
        intakeBox.intake = intake
        watchIntake = intake
        startWatchTick()
        guard WCSession.isSupported() else { return }
        let delegate = WatchSessionDelegate(
            store: inboxStore,
            intake: intake,
            onReceipt: { receipt, deviceName in
                Task { @MainActor in
                    guard let model = box.value else { return }
                    model.wakeResponder.activity(atMS: Self.currentMS())
                    model.watchDeviceNames[receipt.device] = deviceName
                    model.watchTracker.chunkReceived(receipt, deviceName: deviceName)
                    model.refreshInboxCount()
                    model.watchStatusChanged()
                }
            },
            onObs: { records, device in
                Task { @MainActor in
                    box.value?.handleWatchObs(records, device: device)
                }
            },
            onEnd: { end in
                Task { await ingest.receive(end: end) }
            },
            onWake: { wake in
                // `box.value`は合図の時点で生きている。いなければ受領時刻だけ返す
                box.value?.watchWoke(wake) ?? Self.currentMS()
            }
        )
        watchSessionDelegate = delegate
        WCSession.default.delegate = delegate
        WCSession.default.activate()
    }

    /// Watchの小片が溜まっている件数がこれ以上なら、ライブの認識を1系統にする
    private nonisolated static let watchSingleBacklog = 3
    private static let watchTickInterval: Duration = .seconds(60)

    /// 受け取り箱の列を、列より先に作る`WatchRecordingIngest`の設定から参照するための箱
    private final class IntakeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: WatchIntakeQueue?
        var intake: WatchIntakeQueue? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
        var backlog: Int { intake?.backlog ?? 0 }
    }

    /// 終わりの印が来ないままの収録を閉じる確認。受け取り箱の列に小片が残っている間は、まだ届いていないものとして閉じない
    private func startWatchTick() {
        watchTickTask?.cancel()
        let ingest = watchIngest
        let intake = watchIntake
        watchTickTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.watchTickInterval)
                if Task.isCancelled { return }
                if (intake?.backlog ?? 0) == 0 { await ingest?.tick() }
            }
        }
    }

    /// Watchの収録のライブ処理の出来事。発話の本文は画面（Watchの状態の最後の文字）へだけ出し、logへは入れない
    private func handleWatchLive(_ event: LiveRecordingEvent) {
        switch event {
        case .volatile, .recovered:
            break
        case .utterance(let utterance):
            wakeResponder.activity(atMS: Self.currentMS())
            watchTracker.textEmitted(utterance.text, atMS: Self.currentMS())
            watchStatusChanged()
        case .log(let message):
            Diag.log("watch live: \(message)")
        case .error(let failure):
            if failure.operation == .fusionWrite {
                Diag.log("watch live: \(failure.message)")
            } else {
                lastError = failure.message
            }
        }
    }

    /// 閉じたWatch収録の生音声へ、遅れて届いた小片を足した後。小片を含めて確定し直す。
    /// 確定が動いている間は`refinalize`が受け付けないので、終わるのを待ってから頼む
    private func watchLateChunkAppended(prefix: String) {
        refreshRecordings()
        Task { @MainActor in
            while self.finalizer.isBusy(prefix) { try? await Task.sleep(for: .seconds(2)) }
            self.finalizer.refinalize(prefix: prefix, speakers: nil)
        }
    }

    private func watchChunkProcessed() {
        wakeResponder.activity(atMS: Self.currentMS())
    }

    /// Watchの収録が閉じた（終わりの印の番号までそろった、または最後の小片から30分たった）時。
    /// ライブの合成の残りを待ち終えてから、小片をつないだ全体で確定（L3）する
    private func watchRecordingClosed(prefix: String, pipeline: LiveRecordingSession?) {
        refreshRecordings()
        Task { @MainActor in
            await pipeline?.settled()
            self.refreshRecordings()
            self.finalizer.enqueue(prefix: prefix)
            self.finalizer.retryDeferred()
        }
    }

    // MARK: - Watchに起こされた時

    /// Watchの合図（`didReceiveMessage`）で呼ばれる。背面ならbackground taskを取り、起きている約30秒のうちに
    /// 受信→生音声への書き込みとライブの層への流し込みを済ませる。返す受領時刻は合図への返事に載る
    /// （background taskを取った後に返すので、返事の前にsuspendされない）
    func watchWoke(_ wake: WatchWakeMessage) -> Int64 {
        let nowMS = Self.currentMS()
        let application = UIApplication.shared
        let state = application.applicationState
        RelayTrace.record(
            .wakeMessage, appState: Self.appStateName(state), remainingSeconds: Self.remainingSeconds(application),
            device: wake.device, session: wake.session, index: wake.index)
        switch wakeResponder.woke(appIsActive: state == .active, atMS: nowMS) {
        case .beginTask:
            beginWakeTask(application)
        case .keepTask, .foreground:
            break
        }
        recoverInbox()
        return nowMS
    }

    private func beginWakeTask(_ application: UIApplication) {
        backgroundTaskID = application.beginBackgroundTask(withName: "watch-relay") { [weak self] in
            // 期限。重い処理はせず、taskを終えて記録するだけ
            MainActor.assumeIsolated { self?.wakeTaskExpired() }
        }
        RelayTrace.record(
            .taskBegan, appState: Self.appStateName(application.applicationState),
            remainingSeconds: Self.remainingSeconds(application))
        wakeMonitorTask?.cancel()
        wakeMonitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                if self.endWakeTaskIfDone() { return }
            }
        }
    }

    /// 1秒ごと。仕事が済んだか期限が近ければtaskを終える。終えたらtrue
    private func endWakeTaskIfDone() -> Bool {
        guard wakeResponder.holdsTask else { return true }
        guard wakeResponder.shouldEnd(wakeProgress()) else { return false }
        // ライブの認識の末尾がsuspendで失われても、生音声は書き込み済みなので、確定（L3）が補う。ここでは閉じない
        finishWakeTask(event: .taskEnded)
        return true
    }

    private func wakeProgress() -> WatchWakeResponder.Progress {
        WatchWakeResponder.Progress(
            intakeBacklog: watchIntake?.backlog ?? 0,
            remainingSeconds: UIApplication.shared.backgroundTimeRemaining,
            nowMS: Self.currentMS())
    }

    private func wakeTaskExpired() {
        guard wakeResponder.holdsTask else { return }
        finishWakeTask(event: .taskExpired)
    }

    /// taskを終える（取り残すとiOSにappを殺される）。止まった小片は受け取り箱に残り、
    /// 次の合図か前面化の`recover`で続きから処理される
    private func finishWakeTask(event: RelayTraceEvent) {
        wakeMonitorTask?.cancel()
        wakeMonitorTask = nil
        let identifier = backgroundTaskID
        backgroundTaskID = .invalid
        wakeResponder.taskEnded()
        let application = UIApplication.shared
        RelayTrace.record(
            event, appState: Self.appStateName(application.applicationState),
            remainingSeconds: Self.remainingSeconds(application))
        if identifier != .invalid { application.endBackgroundTask(identifier) }
    }

    private static func appStateName(_ state: UIApplication.State) -> String {
        switch state {
        case .active: return "active"
        case .inactive: return "inactive"
        case .background: return "background"
        @unknown default: return "unknown"
        }
    }

    /// 前面の時は残り時間が無限大に近いので記録しない
    private static func remainingSeconds(_ application: UIApplication) -> Double? {
        let remaining = application.backgroundTimeRemaining
        return remaining < 100_000 ? remaining : nil
    }

    // MARK: - 受け取り箱の回収と保持期間

    /// 起動時と前面になった時に呼ぶ。受け取り箱の小片を回収し、保持期間を過ぎたものを消す
    func didBecomeActive() {
        finalizer.didBecomeActive()
        applyListeningDecision()
        recoverInbox()
        applyRetentionIfDue()
    }

    private func recoverInbox() {
        guard let intake = watchIntake else { return }
        let store = inboxStore
        let ingest = watchIngest
        let nowMS = Self.currentMS()
        Task.detached {
            _ = store.recover(into: intake, nowMS: nowMS)
            // 回収した小片を処理し終えてから、時間切れの確認をする（未処理の小片が残る収録を、先に閉じないため）
            await intake.drain()
            await ingest?.tick()
        }
        refreshInboxCount()
    }

    /// 受け取り箱の未処理件数をWatchの状態へ反映する
    private func refreshInboxCount() {
        watchTracker.inboxChanged(pendingCount: inboxStore.pendingCount(), atMS: Self.currentMS())
        watchStatusChanged()
    }

    /// 1日1回まで。`watch-obs`の記録と受領記録・`relay-trace`の計測の記録で30日を、
    /// `watch-inbox/failed`で7日を過ぎたものを消す（置き場所は`DiagnosticsStore`）
    private func applyRetentionIfDue() {
        let nowMS = Self.currentMS()
        let last = Int64(UserDefaults.standard.double(forKey: Self.retentionDefaultsKey))
        guard nowMS - last >= Self.retentionIntervalMS else { return }
        UserDefaults.standard.set(Double(nowMS), forKey: Self.retentionDefaultsKey)
        let store = inboxStore
        Task.detached {
            WatchInboxStore.prune(
                directory: DiagnosticsStore.watchObsDirectory(), days: RetentionPolicy.receiptDays,
                nowMS: nowMS, matching: { $0.hasPrefix("receipts-") })
            WatchInboxStore.prune(
                directory: DiagnosticsStore.watchObsDirectory(), days: RetentionPolicy.obsDays,
                nowMS: nowMS, matching: { !$0.hasPrefix("receipts-") })
            WatchInboxStore.prune(
                directory: RelayTrace.directory(), days: RetentionPolicy.obsDays, nowMS: nowMS)
            store.pruneFailed(nowMS: nowMS)
        }
    }

    // MARK: - Watchの状態

    private func handleWatchObs(_ records: [WatchObsRecord], device: String) {
        // 小片より先に記録が届いても（開始に失敗した時など）、snapshotを作って反映する
        let name = watchDeviceNames[device]
            ?? watchTracker.snapshot.flatMap { $0.device == device ? $0.deviceName : nil } ?? device
        watchTracker.obsReceived(records, device: device, deviceName: name)
        watchStatusChanged()
    }

    /// trackerの結果を画面・ファイルへ反映する
    private func watchStatusChanged() {
        watchStatus = watchTracker.snapshot
        if let snapshot = watchStatus, let json = try? snapshot.encodedJSON() {
            try? Data(json.utf8).write(to: DiagnosticsStore.watchStatusURL(), options: .atomic)
        }
    }

    // MARK: - Indicator

    func indicator(nowMS: Int64) -> IndicatorMessage {
        IndicatorJudge.judge(SourceIndicatorInput(
            history: levelHistory,
            captureState: isRecording ? .recording : .off,
            captureReason: nil,
            recording: isRecording,
            recordingStartedAtMS: recordingStartedAtMS,
            lastTextAtMS: lastTextAtMS,
            nowMS: nowMS
        ))
    }

    /// 停止直後に遅れて届いた通知は、取り込み中ではないので捨てる
    private func handleLevel(atMS: Int64, dbfs: Double) {
        guard isRecording else { return }
        levelHistory.append(atMS: atMS, dbfs: dbfs)
    }

    private static func currentMS() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000).rounded())
    }

    // MARK: - Watch受信モード

    func setListeningMode(enabled: Bool) {
        if enabled {
            listeningMode.enable(atMS: Self.currentMS())
        } else {
            listeningMode.disable()
        }
        applyListeningDecision()
    }

    /// 入切・mic収録の開始と停止・中断の終わり・前面化のたびに呼ぶ。
    /// mic収録中も無音再生を止めない（Watchの小片を受け取り続ける）。audio sessionの扱いは`WatchListener`が持つ
    func applyListeningDecision() {
        let nowMS = Self.currentMS()
        listeningExpiryTask?.cancel()
        listeningExpiryTask = nil
        switch listeningMode.decide(nowMS: nowMS) {
        case .play:
            ensureListener().play(micActive: isMicBusy)
        case .stop:
            watchListener?.stop(micActive: isMicBusy)
        case .stopAndDisable:
            watchListener?.stop(micActive: isMicBusy)
            listeningMode.disable()
        }
        if let remaining = listeningMode.remainingUntilAutoOffMS(nowMS: nowMS) {
            listeningExpiryTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(remaining))
                if Task.isCancelled { return }
                self?.applyListeningDecision()
            }
        }
        if let data = try? JSONEncoder().encode(listeningMode) {
            UserDefaults.standard.set(data, forKey: "watchListeningMode")
        }
    }

    private func ensureListener() -> WatchListener {
        if let watchListener { return watchListener }
        let listener = WatchListener(onInterruptionEnded: { [weak self] in self?.applyListeningDecision() })
        watchListener = listener
        return listener
    }

    // MARK: - Recording

    func startRecording() {
        guard !isRecording else { return }
        lastError = nil
        isRecording = true
        isMicBusy = true
        // 無音再生はそのまま続ける。マイクを開く側が、同じaudio sessionで両立させる（`Recorder.start`の`mixWithOthers`）
        applyListeningDecision()
        let previous = lifecycleTask
        lifecycleTask = Task {
            await previous?.value
            var startingPrefix: String?
            do {
                let preparation = try await self.livePipeline.prepare(locale: Self.locale)
                self.liveMode = preparation.mode
                for notice in preparation.notices { Diag.log("live: \(notice)") }
                // 準備中に停止が押されたら、マイクを開かずに終える
                guard self.isRecording else { return }
                let box = WeakBox(self)
                // 開始前に届く通知は無いので、ここで履歴を作り直す。失敗したらcatchで元へ戻す
                self.levelHistory = LevelHistory()
                self.lastTextAtMS = nil
                let prefix = self.nextPrefix()
                startingPrefix = prefix
                let started = try await self.recorder.start(
                    mixWithOthers: self.watchListener?.isPlaying ?? false,
                    makePipeline: { input, direction in
                        try await self.openPipeline(prefix: prefix, input: input, direction: direction)
                    },
                    onLevel: { atMS, dbfs in
                        Task { @MainActor in
                            box.value?.handleLevel(atMS: atMS, dbfs: dbfs)
                        }
                    }
                )
                // recorder.startが戻ってから数える。開始前に停止が押されていたらマイクを閉じる
                if self.isRecording {
                    self.recordingStartedAtMS = Self.currentMS()
                } else {
                    _ = await self.recorder.stop()
                    self.settleInBackground(started)
                }
            } catch {
                if let startingPrefix { self.openMicRecordings.closed(startingPrefix) }
                self.isRecording = false
                self.levelHistory = LevelHistory()
                self.recordingStartedAtMS = nil
                self.lastError = "録音の開始に失敗しました: \(error.localizedDescription)"
                self.isMicBusy = false
                self.applyListeningDecision()
            }
        }
    }

    func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        recordingStartedAtMS = nil
        // 取り込み中でないことを、無音と区別できる欠測として残す
        levelHistory.appendGap(atMS: Self.currentMS())
        let previous = lifecycleTask
        lifecycleTask = Task {
            await previous?.value
            let closed = await self.recorder.stop()
            // マイクを閉じ終えてから、無音再生を再開する（audio sessionを奪い合わない）
            self.isMicBusy = false
            self.applyListeningDecision()
            self.display.clearVolatile()
            self.refreshRecordings()
            if let closed { self.settleInBackground(closed) }
        }
    }

    /// 閉じた収録の合成の残りの待ちを、開始・区切り・停止の列（`lifecycleTask`）の外で行う。列の中で待つと、
    /// 次の操作が最大で待ちの上限（5秒）塞がれる。遅れて届いた結果は、閉じた収録の記録へ足され、
    /// 表示は収録のprefixが表示中のものと一致する時だけ上書きされる（`LiveDisplay`）
    private func settleInBackground(_ pipeline: LiveRecordingSession) {
        Task { @MainActor in
            await pipeline.settled()
            self.refreshRecordings()
            // ライブの合成が済んでから確定する（閉じた収録の`timed.jsonl`への書き込みが、確定の取り込みと重ならないように）
            self.openMicRecordings.closed(pipeline.prefix)
            self.finalizer.enqueue(prefix: pipeline.prefix)
            self.finalizer.retryDeferred()
        }
    }

    /// マイクを止めずに、収録を区切って新しい収録へ移る。生音声は途切れない
    func rotateRecording() {
        guard isRecording else { return }
        let previous = lifecycleTask
        lifecycleTask = Task {
            await previous?.value
            guard self.isRecording else { return }
            var rotatingPrefix: String?
            do {
                let prefix = self.nextPrefix()
                rotatingPrefix = prefix
                let result = try await self.recorder.rotate { input, direction in
                    try await self.openPipeline(prefix: prefix, input: input, direction: direction)
                }
                self.refreshRecordings()
                self.settleInBackground(result.closed)
            } catch {
                if let rotatingPrefix { self.openMicRecordings.closed(rotatingPrefix) }
                self.lastError = "収録の区切りに失敗しました: \(error.localizedDescription)"
            }
        }
    }

    private func nextPrefix() -> String {
        let prefix = MobileRecordingStore.makePrefix(date: Date(), excluding: lastPrefix)
        lastPrefix = prefix
        return prefix
    }

    /// 新しい収録のライブ処理を始め、表示を新しい収録へ切り替える。切り替えた後は古い収録のL2の再送が
    /// 届いても、prefixが違うので表示へ混ぜない
    private func openPipeline(
        prefix: String, input: InputDevice, direction: @escaping @Sendable (Int64, Int64) async -> Direction?
    ) async throws -> LiveRecordingSession {
        // 開く途中の`session.json`の書き込みも、開いている収録として見せる
        openMicRecordings.opened(prefix)
        let pipeline: LiveRecordingSession
        do {
            pipeline = try await livePipeline.open(
                prefix: prefix, source: .mic, owner: settings.ownerName, deviceID: settings.deviceID,
                deviceName: settings.deviceName, input: input, locale: Self.locale, mode: liveMode,
                direction: direction)
        } catch {
            openMicRecordings.closed(prefix)
            throw error
        }
        display.begin(prefix: prefix)
        let events = pipeline.events
        let box = WeakBox(self)
        Task { @MainActor in
            for await event in events {
                guard let model = box.value else { return }
                model.handle(event, prefix: prefix)
            }
        }
        return pipeline
    }

    private func handle(_ event: LiveRecordingEvent, prefix: String) {
        switch event {
        case .volatile(_, let text):
            display.setVolatile(text, prefix: prefix)
        case .utterance(let utterance):
            if display.apply(utterance) == .added {
                lastTextAtMS = Self.currentMS()
            }
        case .log(let message):
            Diag.log("live: \(message)")
        case .error(let failure):
            // 合成の結果を書けなくても発話はL1で残るので、画面のエラーにせずlogにとどめる
            if failure.operation == .fusionWrite {
                Diag.log("live: \(failure.message)")
            } else {
                lastError = failure.message
            }
        case .recovered:
            break
        }
    }

    func refreshRecordings() {
        recordings = MobileRecordingStore.entries()
    }

    private nonisolated static let locale = Locale(identifier: "ja-JP")
}
