import AppKit
import Foundation
import NotetakeCore
import ServiceManagement

/// メニューバーアプリ全体の状態と、daemonプロセスのsupervision（起動・再起動・設定反映）を担う。
/// 収録中は「自動で区切る」タイマー（`rotationIntervalHours`）も管理し、期限が来ると`rotate`を送る。
@MainActor
@Observable
final class AppModel {
    private let settingsStore = AppSettingsStore()
    /// serveの起動・再起動・見張り。状態（`daemonRunning`など）は読み取り専用で転送する
    private let serve = ServeSupervisor()
    private let rotation = RotationScheduler()

    var outputDirectory: URL? {
        didSet { settingsStore.save(outputDirectory: outputDirectory) }
    }

    var ownerName: String {
        didSet { settingsStore.save(ownerName: ownerName) }
    }

    /// 固定したい入力デバイスのUID。nil=内蔵マイク。daemonの起動引数（`--input-device`）には
    /// 常に乗る（nilなら内蔵マイクのUID）。固定先の切断（`.inputReset`）でもnilへ戻る
    var preferredInputDeviceUID: String? {
        didSet {
            settingsStore.save(preferredInputDeviceUID: preferredInputDeviceUID)
            updateMicMonitor()
        }
    }

    /// ライブwindowが表示されているか。`LivePanelView`の出現・消滅から更新する
    var livePanelVisible = false {
        didSet {
            updateMicMonitor()
            updateEnvironmentRefresh()
        }
    }

    /// 停止中のマイク音量。ライブwindowが開いている間だけ動く
    let micLevelMonitor = MicLevelMonitor()

    var rotationIntervalHours: Double {
        didSet {
            settingsStore.save(rotationIntervalHours: rotationIntervalHours)
            scheduleRotation()
        }
    }

    var daemonRunning: Bool { serve.daemonRunning }
    var isRecording = false
    var prefix: String?
    /// ライブ表示の状態。閉じた収録の遅れた再送は、表示中の収録のprefixと照らして混ぜない（iPhoneと同じ`LiveDisplay`）
    private var display = LiveDisplay()
    var utterances: [Utterance] { display.utterances }
    var volatile: [Source: String] { display.volatile }
    var sources: [Source] = []
    /// 収録中のsourceごとの取り込みの状態（daemonの`status.capture`）。停止中は空
    var captureStatuses: [CaptureStatus] = []
    /// 現在の収録の入力機材（daemonの`status.input_name`）。停止中はnil
    var inputName: String?
    var inputSpatial: Bool?
    /// 原因ごとのエラーの集まり。出し入れの規則はNotetakeCoreの`AppErrorRules`に置き、ここでは
    /// 失敗・成功の地点で`AppErrorKey`のkeyを`set` / `resolve`するだけにする。変わるたびに期限切れの予約を張り直す
    private(set) var errorBook = ErrorBook() {
        didSet {
            if oldValue != errorBook { scheduleErrorExpiry() }
        }
    }
    /// 自動区切りの予定時刻。表示用。自動区切りが無効（間隔0、または未収録）ならnil。
    var nextRotationAt: Date?
    /// daemonから届いた直近の`.log`（話者分離モデルの取得進捗など）。表示用。
    var lastLog: String?
    /// 収録ごとの確定の状態。serveが伝えた収録だけが入る
    var finalizeStates: [String: FinalizeStateEvent] = [:]
    /// 「収録の話者」windowが一覧を読み直す合図
    var speakersRevision = 0
    /// 直前に完了した収録（停止、または区切りで置き換えられた収録）のprefix。「整形」の対象。
    var lastFinishedPrefix: String?
    /// `notetaked polish`の子processが実行中かどうか。多重起動防止。
    var isPolishing = false
    /// 蓋が閉じているか。ライブwindowが開いている間、1秒ごとに更新する
    private(set) var clamshellClosed = false
    /// `capture-actual.json`の`updated`（epoch ms）。ライブwindowが開いている間、1秒ごとに更新する
    private(set) var captureActualUpdatedMS: Int64?

    /// 現在の収録（`prefix`）が開始した時刻。自動区切りの期限計算の起点。
    private var recordingStartedAt: Date?
    /// `.start`を送ってから、daemonが`recording == true`と伝えるまでの間。この間にstatusが届いても
    /// モニターを開き直さない（capture-daemonとマイクを取り合わないため）
    private var isStartPending = false
    private var startPendingTimeoutTask: Task<Void, Never>?
    /// 収録中の音量を生音声ファイルの末尾から読む。収録中だけ持つ
    private var levelReader: RecordingLevelReader?
    /// 蓋とdaemonの更新時刻を1秒ごとに読み直すTask。ライブwindowが開いている間だけ動く
    private var environmentRefreshTask: Task<Void, Never>?
    /// 一時表示のエラーが期限を迎える時刻に`prune`するTask。パネルが閉じていてもアイコンが戻るように、appが持つ
    private var errorExpiryTask: Task<Void, Never>?
    /// `retrying`が続き始めた時刻。10秒続いたかの判定は`AppErrorRules`が持ち、ここは持ち回って予約を張るだけ
    private var retryTracker = CaptureRetryTracker() {
        didSet {
            if oldValue != retryTracker { scheduleRetryingCheck() }
        }
    }
    private var retryingCheckTask: Task<Void, Never>?

    init() {
        let stored = settingsStore.load()
        // didSetはinit中は発火しないため、保存し直しは`load()`が済ませ、ここでは代入だけにする。
        // scheduleRotation()も呼ばない（収録中でない起動直後は呼んでも何もしない）
        outputDirectory = stored.outputDirectory
        ownerName = stored.ownerName
        preferredInputDeviceUID = stored.preferredInputDeviceUID
        rotationIntervalHours = stored.rotationIntervalHours
        serve.delegate = self
    }

    // MARK: - 用語集

    /// 用語集の保存に失敗した理由。成功すれば消える
    private(set) var glossaryError: String?

    /// 設定の用語集（1行1語）。ファイルが無ければ空
    func glossaryText() -> String {
        do {
            glossaryError = nil
            return GlossaryStore.lines(from: try GlossaryStore.readTerms(from: GlossaryStore.defaultURL))
        } catch {
            glossaryError = "用語集を読めません: \(error.localizedDescription)"
            return ""
        }
    }

    /// 1行1語の入力を保存する。serveは用語集を収録の始めと二段目の始めに引き直すので、再起動はせず、次の収録から反映する
    /// （再起動すると、serveが持つ収録後の確定を中断してしまう）。読めない既存のファイルは上書きしない
    func saveGlossary(lines text: String) {
        let terms = GlossaryStore.terms(fromLines: text)
        do {
            guard terms != (try GlossaryStore.readTerms(from: GlossaryStore.defaultURL)) else { return }
            try GlossaryStore.writeTerms(terms, to: GlossaryStore.defaultURL)
            glossaryError = nil
        } catch {
            glossaryError = "用語集を保存できません: \(error.localizedDescription)"
        }
    }

    // MARK: - Daemon lifecycle

    /// serveへ渡す引数。保存先が未設定ならnil
    private func desiredArguments() -> [String]? {
        guard let outputDirectory else { return nil }
        return [
            "serve",
            "--output", outputDirectory.path,
            "--owner", ownerName,
            "--source", "both",
            "--control", "stdio",
            "--input-device", preferredInputDeviceUID ?? InputDeviceResolution.builtInUID,
        ]
    }

    func ensureDaemon() {
        serve.ensureDaemon()
    }

    /// serveが居なくなった時に、serveが持っていた録音状態のUI側の写しをリセットする。
    /// これをしないと、録音中を理由に再起動が永久に延期されてしまう。
    private func resetRecordingUIState() {
        isRecording = false
        clearStartPending()
        updateMicMonitor()
        levelReader?.stop()
        levelReader = nil
        prefix = nil
        captureStatuses = []
        finalizeStates = [:]
        clearRotation()
    }

    /// 手動の起動 / 再起動。復旧用の操作のため確認は出さない
    func restartServe() {
        serve.restart()
    }

    /// serveが動いていない時のUI向け表示。動いていればnil
    var serveIndicator: IndicatorMessage? {
        IndicatorJudge.serveMessage(
            running: serve.daemonRunning, restartInSeconds: serve.restartScheduledInSeconds,
            lastExit: serve.lastServeExit)
    }

    /// アプリ終了時にdaemonを止める（再起動はしない）
    func shutdownDaemon() async {
        clearRotation()
        await serve.shutdown()
    }

    // MARK: - Errors

    private static func currentMS() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000).rounded())
    }

    /// メニューバーのアイコンを警告に替える条件。期限切れの一時表示は含めない
    var hasError: Bool {
        !errorBook.active(nowMS: Self.currentMS()).isEmpty || serveIndicator != nil
    }

    /// 一時表示の期限に`prune`する。`prune`で消えれば`errorBook`の変化で再び呼ばれ、残りがあれば次の期限へ張り直る
    private func scheduleErrorExpiry() {
        errorExpiryTask?.cancel()
        errorExpiryTask = nil
        guard let expiryMS = errorBook.nextExpiryMS else { return }
        errorExpiryTask = Task { @MainActor [weak self] in
            let delayMS = max(0, expiryMS - Self.currentMS())
            try? await Task.sleep(nanoseconds: UInt64(delayMS) * 1_000_000)
            guard !Task.isCancelled, let self else { return }
            self.errorBook.prune(nowMS: Self.currentMS())
            // sleepが早く戻って何も消えなかった時は`errorBook`が変わらずdidSetが走らないので、ここで張り直す
            self.scheduleErrorExpiry()
        }
    }

    /// `retrying`が10秒に届く時刻にエラーへ昇格させる。statusは変化した時にしか届かないので、時刻で見直す
    private func scheduleRetryingCheck() {
        retryingCheckTask?.cancel()
        retryingCheckTask = nil
        guard let deadlineMS = AppErrorRules.nextRetryingDeadlineMS(tracker: retryTracker, nowMS: Self.currentMS())
        else { return }
        retryingCheckTask = Task { @MainActor [weak self] in
            let delayMS = max(0, deadlineMS - Self.currentMS())
            try? await Task.sleep(nanoseconds: UInt64(delayMS) * 1_000_000)
            guard !Task.isCancelled, let self else { return }
            AppErrorRules.promoteRetrying(&self.errorBook, tracker: self.retryTracker, nowMS: Self.currentMS())
            // sleepが早く戻った時や、別のsourceの期限が残る時のために張り直す
            self.scheduleRetryingCheck()
        }
    }

    /// Notetake.app自身をログイン項目に登録する。登録済み、または承認待ちなら登録し直さない。
    /// `register()`は繰り返すとシステムのログイン項目の通知が出るので、試すのは起動時（`register: true`）だけにする。
    /// 5秒ごとの監視（`register: false`）は状態を読むだけで、承認や登録が済んだ時にエラーを消す。新しいエラーは作らない
    func checkLoginItem(register: Bool) {
        let service = SMAppService.mainApp
        switch service.status {
        case .enabled, .requiresApproval:
            errorBook.resolve(key: AppErrorKey.loginItem)
        case .notRegistered, .notFound:
            guard register else { return }
            do {
                try service.register()
                errorBook.resolve(key: AppErrorKey.loginItem)
            } catch {
                errorBook.set(
                    key: AppErrorKey.loginItem,
                    message: "ログイン時自動起動の登録に失敗しました: \(error.localizedDescription)",
                    nowMS: Self.currentMS())
            }
        @unknown default:
            guard register else { return }
            errorBook.set(
                key: AppErrorKey.loginItem, message: "ログイン時自動起動の状態を確認できませんでした",
                nowMS: Self.currentMS())
        }
    }

    // MARK: - Indicator

    /// 現在の収録が開始した時刻（epoch ms）。収録中でなければnil
    var recordingStartedAtMS: Int64? {
        recordingStartedAt.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }
    }

    /// 収録中は生音声から、停止中はモニターから取ったマイクの音量
    var micHistory: LevelHistory {
        isRecording ? (levelReader?.histories[.mic] ?? LevelHistory()) : micLevelMonitor.history
    }

    /// system音声の音量。収録中だけ。停止中は空
    var systemHistory: LevelHistory {
        isRecording ? (levelReader?.histories[.system] ?? LevelHistory()) : LevelHistory()
    }

    /// 1つのsourceの赤・黄・正常の判定。`.system`は停止中は判定しない
    func indicator(for source: Source, nowMS: Int64) -> IndicatorMessage {
        if source == .system, !isRecording {
            return IndicatorMessage(severity: .normal, text: "")
        }
        let status = captureStatuses.first { $0.source == source }
        if source == .mic {
            let micUnavailable = isRecording
                ? status?.state == .retrying
                : micLevelMonitor.unavailableReason != nil
            if let lid = IndicatorJudge.lidClosedMessage(
                clamshellClosed: clamshellClosed, micUnavailable: micUnavailable)
            {
                return lid
            }
        }
        let lidClosedBuiltInMic = source == .mic && clamshellClosed
            && (preferredInputDeviceUID ?? InputDeviceResolution.builtInUID) == InputDeviceResolution.builtInUID
        return IndicatorJudge.judge(SourceIndicatorInput(
            history: source == .mic ? micHistory : systemHistory,
            captureState: status?.state,
            captureReason: status?.reason,
            recording: isRecording,
            recordingStartedAtMS: recordingStartedAtMS,
            lastTextAtMS: lastTextAtMS(for: source),
            nowMS: nowMS,
            lidClosedBuiltInMic: lidClosedBuiltInMic,
            zeroSilenceIsAnomaly: source == .mic))
    }

    /// このMacが取り込んだ発話のうち、指定sourceの最新の終了時刻
    func lastTextAtMS(for source: Source) -> Int64? {
        utterances.filter { $0.source == source }.map(\.end).max()
    }

    /// daemonの更新が止まっていれば赤。daemonが動いていない間は判定しない
    func daemonIndicator(nowMS: Int64) -> IndicatorMessage? {
        guard daemonRunning else { return nil }
        return IndicatorJudge.judgeDaemon(lastUpdatedMS: captureActualUpdatedMS, nowMS: nowMS)
    }

    /// ライブwindowが開いている間だけ、蓋とdaemonの更新時刻を1秒ごとに読み直す
    private func updateEnvironmentRefresh() {
        if livePanelVisible {
            guard environmentRefreshTask == nil else { return }
            environmentRefreshTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    self.clamshellClosed = ClamshellState.isClosed()
                    self.captureActualUpdatedMS =
                        (try? JSONFile.read(CaptureActualState.self, from: CaptureStatePaths.captureActualURL))?.updated
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        } else {
            environmentRefreshTask?.cancel()
            environmentRefreshTask = nil
        }
    }

    /// 収録の開始・区切りで音量の読み取りを張り直し、停止で片付ける
    private func updateLevelReader(status: StatusEvent, isNewRecording: Bool) {
        if !status.recording {
            levelReader?.stop()
            levelReader = nil
        } else if isNewRecording, let prefix = status.prefix {
            levelReader?.stop()
            let reader = RecordingLevelReader(
                prefix: prefix, sources: status.sources.filter { $0 == .mic || $0 == .system })
            reader.start()
            levelReader = reader
        }
    }

    // MARK: - Commands

    func startRecording() {
        // capture-daemonがマイクを開く前に、モニターのAUHALを閉じ終えておく
        isStartPending = true
        micLevelMonitor.stop()
        guard serve.send(.start) else {
            clearStartPending()
            return
        }
        // 収録中と伝わらないまま残らないための安全網
        startPendingTimeoutTask?.cancel()
        startPendingTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.clearStartPending()
        }
    }

    func stopRecording() {
        serve.send(.stop)
    }

    private func clearStartPending() {
        startPendingTimeoutTask?.cancel()
        startPendingTimeoutTask = nil
        guard isStartPending else { return }
        isStartPending = false
        updateMicMonitor()
    }

    /// `livePanelVisible`・`isRecording`・`isStartPending`から、モニターを動かすか止めるかを決める
    private func updateMicMonitor() {
        if MicMonitorPolicy.shouldMonitor(
            windowVisible: livePanelVisible, isRecording: isRecording, isStartPending: isStartPending)
        {
            micLevelMonitor.start(preferredUID: preferredInputDeviceUID)
        } else {
            micLevelMonitor.stop()
        }
    }

    /// メニューとライブパネルの操作ボタンの有効無効
    var recordingControls: RecordingControls {
        RecordingControls(
            isRecording: isRecording, hasOutputDirectory: outputDirectory != nil, isPolishing: isPolishing,
            lastFinishedPrefix: lastFinishedPrefix, finalizeStates: finalizeStates)
    }

    func rotateRecording() {
        serve.send(.rotate)
    }

    func renameSpeaker(prefix: String, id: String, name: String) {
        serve.send(.renameSpeaker(prefix: prefix, id: id, name: name))
    }

    func mergeSpeakers(prefix: String, from: String, into: String) {
        serve.send(.mergeSpeakers(prefix: prefix, from: from, into: into))
    }

    func refinalize(prefix: String, speakers: Int?) {
        serve.send(.refinalize(prefix: prefix, speakers: speakers))
    }

    func copyAllToPasteboard() {
        let markdown = TranscriptRenderer.markdown(utterances, timeZone: .current)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(markdown, forType: .string)
    }

    func openOutputFolder() {
        guard let outputDirectory else { return }
        NSWorkspace.shared.open(outputDirectory)
    }

    /// 直前に完了した収録（`lastFinishedPrefix`）の`timed.jsonl`を`notetaked polish`にかけ、
    /// `<prefix>.polished.md`を生成する。子processなので多重起動は`isPolishing`で防ぐ。
    func polishLastRecording() {
        guard recordingControls.canPolish else { return }
        guard let prefix = lastFinishedPrefix else { return }
        guard let outputDirectory else { return }
        guard let executable = Bundle.main.notetakedExecutableURL else {
            errorBook.set(
                key: AppErrorKey.polish, message: "notetakedの実行ファイルが見つかりません", nowMS: Self.currentMS())
            return
        }
        do {
            try PolishProcessRunner.start(
                executable: executable,
                timedPath: outputDirectory.appendingPathComponent("\(prefix).timed.jsonl").path
            ) { [weak self] outcome in
                guard let self else { return }
                self.isPolishing = false
                switch outcome {
                case .succeeded:
                    self.lastLog = "整形完了: \(prefix).polished.md"
                    self.errorBook.resolve(key: AppErrorKey.polish)
                case .failed(let status, let stderrTail):
                    self.errorBook.set(
                        key: AppErrorKey.polish, message: "整形に失敗しました (code \(status)): \(stderrTail)",
                        nowMS: Self.currentMS())
                }
            }
            isPolishing = true
            lastLog = "整形中: \(prefix)"
        } catch {
            errorBook.set(
                key: AppErrorKey.polish, message: "整形の起動に失敗しました: \(error.localizedDescription)",
                nowMS: Self.currentMS())
        }
    }

    // MARK: - Auto rotation

    /// 収録開始時刻（`recordingStartedAt`）と設定間隔（`rotationIntervalHours`）から次の区切り期限を決め、
    /// 期限に`rotateRecording()`を呼ぶ予約を張り直す（待ちは`RotationScheduler`）。
    /// 設定変更（`rotationIntervalHours`のdidSet）や収録状態の変化のたびに呼ばれる
    private func scheduleRotation() {
        nextRotationAt = rotation.schedule(
            isRecording: isRecording, recordingStartedAt: recordingStartedAt, intervalHours: rotationIntervalHours
        ) { [weak self] in
            guard let self, self.isRecording else { return }
            self.rotateRecording()
        }
    }

    private func clearRotation() {
        rotation.cancel()
        recordingStartedAt = nil
        nextRotationAt = nil
    }

    // MARK: - Event handling

    private func handle(_ event: Event) {
        AppErrorRules.apply(event: event, to: &errorBook, tracker: &retryTracker, nowMS: Self.currentMS())
        switch event {
        case .status(let status):
            let transition = display.apply(status: status, previousPrefix: prefix)
            if let finished = transition.finishedPrefix {
                lastFinishedPrefix = finished
            }
            isRecording = status.recording
            if status.recording {
                clearStartPending()
            }
            updateMicMonitor()
            updateLevelReader(status: status, isNewRecording: transition.isNewRecording)
            prefix = status.prefix
            sources = status.sources
            inputName = status.inputName
            inputSpatial = status.inputSpatial
            captureStatuses = status.capture ?? []
            if transition.isNewRecording {
                recordingStartedAt = Date()
                scheduleRotation()
            }
            if !status.recording {
                clearRotation()
            }
            if !isRecording {
                serve.applyPendingRestart()
            }
        case .utterance(let utterance):
            // 閉じた収録の遅れた再送は、表示にもL0（volatile）にも触れずに捨てる
            display.apply(utterance)
        case .volatile(let source, let text):
            display.setVolatile(text, source: source)
        case .error(let message, _):
            ServeLog.write("error: \(message)")
        case .resolved:
            break
        case .log(let message):
            lastLog = message
            ServeLog.write("log: \(message)")
        case .inputReset:
            preferredInputDeviceUID = nil
        case .finalizeState(let state):
            finalizeStates[state.prefix] = state
        case .finalized:
            speakersRevision += 1
        }
    }
}

extension AppModel: ServeSupervisorDelegate {
    var serveArguments: [String]? { desiredArguments() }

    func serveDidStart() {
        AppErrorRules.serveStarted(&errorBook, nowMS: Self.currentMS())
    }

    func serveDidStop() {
        resetRecordingUIState()
    }

    func serveReportsError(_ message: String) {
        errorBook.set(key: AppErrorKey.daemon, message: message, nowMS: Self.currentMS())
    }

    func serveEmitted(_ event: Event) {
        handle(event)
    }

    func serveWantsLoginItemCheck() {
        checkLoginItem(register: false)
    }
}
