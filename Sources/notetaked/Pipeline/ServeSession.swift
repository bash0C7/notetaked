#if canImport(Speech)
import Foundation
import NotetakeCore
import NotetakeEngine

/// serveの収録の状態（出力ファイル、Reconciler、ライブの文字起こし、capture-daemonの状態）を持ち、
/// stdinのコマンドと文字起こしの結果が競合しないよう1つのactorへ直列化する
@available(macOS 26, iOS 26, *)
actor ServeSession {
    enum SourceOption: String {
        case mic, system, both

        var sources: [(source: Source, owner: (_ configuredOwner: String) -> String)] {
            switch self {
            case .mic:
                return [(.mic, { $0 })]
            case .system:
                return [(.system, { _ in OwnerLabel.remote })]
            case .both:
                return [(.mic, { $0 }), (.system, { _ in OwnerLabel.remote })]
            }
        }
    }

    /// ライブの文字起こしと合成の設定。serveの起動で決まる
    struct LiveConfig: Sendable {
        /// 認識の系統。Dの資材を用意できなければ`.single`
        var mode: DualLiveTranscriber.Mode = .dual
        /// 端末で1つの合成の入口。serveの寿命で1つなので、区切りの後も直前の発話の文脈が続く。
        /// modelが無ければ（Apple Intelligenceが無効）全ての発話を`.kept(.unavailable)`にする
        var fusion = FusionService(model: { nil })
        /// 合成へ渡す用語集。収録の始めに引く（過去の話者の名前を、次の収録から反映するため）
        var glossary: @Sendable () -> Glossary = { Glossary() }
        /// 収録を閉じる時に、残った合成を待つ上限。応答しないmodelで、停止や区切りが長引かないようにする
        var drainTimeout: Duration = .seconds(5)
    }

    private struct LiveStream {
        let source: Source
        let transcription: LiveTranscription
        let consumer: Task<Void, Never>
    }

    /// 状態を整える前の、始めたばかりのライブの文字起こし
    private struct StartedTranscription {
        let source: Source
        let owner: String
        let transcription: LiveTranscription
        let outputs: AsyncStream<LiveTranscription.Output>
    }

    private let outputDirectory: URL
    private let owner: String
    private let sourceOption: SourceOption
    private let locale: Locale
    private let control: StdioControl
    private let device: DeviceIdentity
    /// micを固定したい入力機器のUID。nilなら既定の入力を使う
    private let inputDeviceUID: String?
    private let liveConfig: LiveConfig

    private let archive: SessionArchive
    private let finalizer: FinalizeQueue
    /// 収録中の収録のprefix。収録していなければnil
    private var currentPrefix: String?
    private var reconciler = Reconciler()
    private var seq = 0
    private var live: [LiveStream] = []
    /// 合成の結果を待っている要求（収録のprefixごと）。結果が届くか、閉じた収録の待ちを締め切ると外す
    private var waitingFusions: [String: Set<UUID>] = [:]
    /// 閉じた収録の、残りの結果が出そろうのを待っている`drainFusion`
    private var fusionDrainWaiters: [String: CheckedContinuation<Void, Never>] = [:]
    /// 閉じた収録の、届いていない合成の結果の受け皿と、その片付けのTask（収録ごと）
    private var closing = ClosingFusions()
    private var closingTasks: [String: Task<Void, Never>] = [:]
    private var fusion = LiveFusion()
    private var liveGlossary = Glossary()
    private var recording = false
    /// 直前に使ったprefix。同じ秒の中で開始と区切りが重なってもprefixが衝突しないよう、開始時刻をずらすのに使う
    private var lastPrefix: String?
    /// serveの寿命で1つ。収録ごとの記憶は`beginRecording`で消す
    private var captureWatcher = CaptureActualWatcher(startedAtMS: ServeSession.ms(Date()))
    /// 望む状態を停止へ書けなかった。書けるまで1秒ごとに書き直す
    private var desiredStopPending = false
    /// 直前に読めなかった実状態の失敗。同じ失敗はlogへ1度だけ出す
    private var lastActualReadError: String?
    private var captureStatuses: [CaptureStatus] = []
    /// capture-daemonが実状態で伝えるmicの入力機器
    private var micInput: InputDevice?
    private var captureWatchTask: Task<Void, Never>?

    /// keyを付けて伝えたエラーと、回復の時に送る`resolved`の判断。keyの対応はCoreの`ServeOperation`が持つ
    private var errors = ServeErrorReporter()

    init(
        outputDirectory: URL, owner: String, sourceOption: SourceOption, locale: Locale,
        control: StdioControl, device: DeviceIdentity, archive: SessionArchive, finalizer: FinalizeQueue,
        inputDeviceUID: String? = nil, liveConfig: LiveConfig = LiveConfig()
    ) {
        self.outputDirectory = outputDirectory
        self.owner = owner
        self.sourceOption = sourceOption
        self.locale = locale
        self.control = control
        self.device = device
        self.archive = archive
        self.finalizer = finalizer
        self.inputDeviceUID = inputDeviceUID
        self.liveConfig = liveConfig
    }

    /// serveが再起動する前から収録が続いていれば、同じ収録を引き継ぐ。収録中かどうかは望む状態のファイルで判断する。
    /// 再起動の間の音声はライブの表示には出ないが、生音声には残る
    func resumeIfRecording() async {
        let desired: CaptureDesiredState?
        do {
            desired = try JSONFile.read(CaptureDesiredState.self, from: CaptureStatePaths.captureDesiredURL)
        } catch {
            await fail(.desiredState, "failed to read capture desired state: \(error)")
            return
        }
        await recovered(.desiredState)
        guard let recording = desired?.recording else { return }
        let records: [Record]
        do {
            // 電源断などで壊れたbyteがあっても、読める行で引き継ぐ
            records = try await archive.readRecords(prefix: recording.prefix, in: outputDirectory)
            try restoreSessionInfoIfMissing(sessionDirectory: URL(fileURLWithPath: recording.directory))
        } catch {
            await fail(.startRecording, "failed to resume \(recording.prefix): \(error)")
            await writeDesiredStopped()
            return
        }
        let restored = Reconciler.restore(from: records, device: device.id)
        await archive.begin(prefix: recording.prefix, in: outputDirectory)
        guard
            await beginLive(
                prefix: recording.prefix, sessionDirectory: URL(fileURLWithPath: recording.directory), startAtEnd: true,
                keepingCapture: false, reconciler: restored.reconciler, seq: restored.lastSeq)
        else {
            await writeDesiredStopped()
            return
        }
        await control.send(.log("resumed \(recording.prefix)"))
    }

    /// 再起動の前に生音声のディレクトリが消えていても、段階2が出力先を辿れるよう`session.json`を書き直す
    private func restoreSessionInfoIfMissing(sessionDirectory: URL) throws {
        let url = CaptureSessionPaths.sessionInfoURL(sessionDirectory: sessionDirectory)
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.createDirectory(at: sessionDirectory, withIntermediateDirectories: true)
        try JSONFile.write(
            CaptureSessionInfo(
                outputDirectory: outputDirectory.path, device: device.id, deviceName: device.name, owner: owner),
            to: url)
    }

    func handle(_ command: Command) async {
        switch command {
        case .start:
            await start()
        case .stop:
            await stop()
        case .renameSpeaker(let prefix, let id, let name):
            await editSpeakers(prefix: prefix) { archive, directory, device in
                try await archive.renameSpeaker(prefix: prefix, in: directory, device: device, id: id, name: name)
            }
        case .mergeSpeakers(let prefix, let from, let into):
            await editSpeakers(prefix: prefix) { archive, directory, device in
                try await archive.mergeSpeakers(prefix: prefix, in: directory, device: device, from: from, into: into)
            }
        case .refinalize(let prefix, let speakers):
            await refinalize(prefix: prefix, speakers: speakers)
        case .rotate:
            await rotate()
        case .quit:
            await quit()
        }
    }

    private func fail(_ operation: ServeOperation, _ message: String) async {
        await control.send(errors.failed(operation, message: message))
    }

    private func recovered(_ operation: ServeOperation) async {
        if let event = errors.succeeded(operation) {
            await control.send(event)
        }
    }

    // MARK: - start

    private func start() async {
        guard !recording else {
            await control.send(.error(ServeMessage.alreadyRecording))
            return
        }
        // 成功した時の`.status`は`beginLive`が送る
        _ = await startNewRecording(keepingCapture: false)
    }

    /// 新しい収録を始める。出力ファイルへ収録とMacの記録を書き、生音声ディレクトリへ`session.json`を書いてから、
    /// 望む状態でcapture-daemonへ書き込み先を伝え、ライブの文字起こしを始める
    /// `keepingCapture`は区切りの時だけtrue。取り込みの状態と入力機器を引き継ぎ、表示が途切れないようにする
    private func startNewRecording(keepingCapture: Bool) async -> Bool {
        var date = Date()
        while SessionStore.prefix(for: date, timeZone: .current) == lastPrefix {
            date.addTimeInterval(1)
        }
        let prefix = SessionStore.prefix(for: date, timeZone: .current)
        let sessionDirectory = CaptureSessionPaths.sessionDirectory(prefix: prefix)
        await archive.begin(prefix: prefix, in: outputDirectory)
        do {
            try await archive.appendLive(
                .session(SessionRecord(id: prefix, started: Self.ms(date), owner: owner)))
            try await archive.appendLive(
                .device(
                    DeviceRecord(
                        device: device.id, deviceName: device.name, owner: owner, platform: .mac, offsetMS: 0)))
            await recovered(.appendLive)
            try JSONFile.write(
                CaptureSessionInfo(
                    outputDirectory: outputDirectory.path, device: device.id, deviceName: device.name,
                    owner: owner),
                to: CaptureSessionPaths.sessionInfoURL(sessionDirectory: sessionDirectory))
            // 停止の書き直しが、ここで書く収録中を上書きしないよう、書く直前に取り下げる
            desiredStopPending = false
            try JSONFile.write(
                desiredState(.init(prefix: prefix, directory: sessionDirectory.path)),
                to: CaptureStatePaths.captureDesiredURL)
            await recovered(.desiredState)
        } catch {
            await archive.abandonCurrent()
            await fail(.startRecording, "failed to start session: \(error)")
            await writeDesiredStopped()
            return false
        }
        guard
            await beginLive(
                prefix: prefix, sessionDirectory: sessionDirectory, startAtEnd: false, keepingCapture: keepingCapture,
                reconciler: Reconciler(), seq: 0)
        else {
            await writeDesiredStopped()
            return false
        }
        return true
    }

    /// sourceごとにライブの文字起こしを始め、収録中の状態へ移る。失敗したら始めた分を止めて`false`を返す。
    /// 先に全sourceの文字起こしを始め、状態を整えて`.status`を送ってから結果の受け取りを始める。
    /// 受け取りが先に動くと、確定した発話を保存先が無いまま落とす
    private func beginLive(
        prefix: String, sessionDirectory: URL, startAtEnd: Bool, keepingCapture: Bool, reconciler: Reconciler,
        seq: Int
    ) async -> Bool {
        var started: [StartedTranscription] = []
        let glossary = liveConfig.glossary()
        for (source, ownerFor) in sourceOption.sources {
            do {
                let transcription = try await LiveTranscription(
                    source: source, sessionDirectory: sessionDirectory, locale: locale, glossary: glossary,
                    mode: liveConfig.mode, startAtEnd: startAtEnd)
                let outputs = try await transcription.start()
                started.append(
                    StartedTranscription(
                        source: source, owner: ownerFor(owner), transcription: transcription, outputs: outputs))
            } catch {
                for item in started {
                    await item.transcription.stop()
                }
                await archive.abandonCurrent()
                await fail(.startRecording, "failed to start live transcription: \(error)")
                return false
            }
        }
        currentPrefix = prefix
        self.reconciler = reconciler
        self.seq = seq
        recording = true
        lastPrefix = prefix
        if !keepingCapture {
            captureStatuses = []
            micInput = nil
        }
        captureWatcher.beginRecording(keepingSnapshot: keepingCapture)
        fusion = LiveFusion()
        liveGlossary = glossary
        // 新しい収録の`.status`を、結果の受け取りより先に送る。後だと、最初の発話の`.utterance`が先に届き、
        // 画面が新しい収録の始まりを知らないまま、その発話を表示から落とす
        await control.send(.status(statusEvent()))
        live = started.map { item in
            let source = item.source
            let streamOwner = item.owner
            let outputs = item.outputs
            let consumer = Task { [weak self] in
                for await output in outputs {
                    await self?.handle(output, source: source, owner: streamOwner)
                }
            }
            return LiveStream(source: source, transcription: item.transcription, consumer: consumer)
        }
        ensureCaptureWatch()
        await recovered(.startRecording)
        for item in started {
            await recovered(.liveTranscription(item.source))
        }
        return true
    }

    // MARK: - live transcription

    private func handle(_ output: LiveTranscription.Output, source: Source, owner: String) async {
        switch output {
        case .volatile(let text):
            await control.send(.volatile(source: source, text: text))
        case .final(let piece):
            await recovered(.liveTranscription(source))
            await handleFinal(piece, source: source, owner: owner)
        case .candidates(let id, let primary, let secondaries):
            await submitFusion(id: id, primary: primary, secondaries: secondaries, source: source)
        case .log(let message):
            await control.send(.log(message))
        case .error(let message):
            await fail(.liveTranscription(source), message)
        }
    }

    private func handleFinal(_ piece: LiveTranscription.Piece, source: Source, owner: String) async {
        guard !piece.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard let currentPrefix else {
            // 本文はlog（serve.log）に残さない
            await control.send(.log("収録していないため発話を保存できません（\(piece.text.count)文字、\(piece.startMS)〜\(piece.endMS)ms）"))
            return
        }
        seq += 1
        let segment = Segment(
            id: piece.id,
            session: currentPrefix,
            seq: seq,
            device: device.id,
            deviceName: device.name,
            owner: owner,
            platform: .mac,
            source: source,
            input: piece.input,
            start: piece.startMS,
            end: piece.endMS,
            text: piece.text,
            confidence: piece.confidence,
            levelDBFS: piece.levelDBFS,
            clockOffsetMS: 0,
            receivedAt: Self.ms(Date()))
        do {
            try await archive.appendLive(.segment(segment))
        } catch {
            await fail(.appendLive, "failed to append segment: \(error)")
            return
        }
        await recovered(.appendLive)
        fusion.register(id: segment.id, l1Text: piece.text)
        for utterance in reconciler.apply(.segment(segment)) {
            await control.send(.utterance(utterance))
        }
    }

    /// micの要求をsystem音声より先に処理する（待ち行列の優先度）
    private func submitFusion(id: UUID, primary: FusionCandidate, secondaries: [FusionCandidate], source: Source) async {
        guard fusion.isWaiting(id: id), let prefix = currentPrefix else { return }
        let request = FusionRequest(primary: primary, secondaries: secondaries, glossary: liveGlossary.all)
        waitingFusions[prefix, default: []].insert(id)
        await liveConfig.fusion.submit(id: id, request: request, priority: source == .mic ? .mic : .watch) {
            [weak self] outcome in
            await self?.handleFusion(id: id, outcome: outcome, prefix: prefix)
        }
    }

    /// 合成の結果を、同じidのsegへのL2の改訂として書き、文が変わったら同じidの発話を送り直す。
    /// 収録を閉じた後に届いた結果は、閉じた収録の`timed.jsonl`へ足す（書き込み先が次の収録に変わっているため、
    /// 収録中の書き込みの入口は使わない）。待ちを締め切った後に届いた結果は、logだけにして捨てる（L3が合成し直す）
    private func handleFusion(id: UUID, outcome: FusionOutcome, prefix: String) async {
        await applyFusion(id: id, outcome: outcome, prefix: prefix)
        // 書き終えてから待ちを外す。先に外すと、閉じた収録の受け皿を書く前に締め切ってしまう
        settleFusion(id: id, prefix: prefix)
    }

    private func applyFusion(id: UUID, outcome: FusionOutcome, prefix: String) async {
        if prefix == currentPrefix {
            guard let revision = fusion.revision(id: id, outcome: outcome) else { return }
            do {
                try await archive.appendLive(.revision(revision))
            } catch {
                await fail(.appendLive, "failed to append revision: \(error)")
                return
            }
            await recovered(.appendLive)
            guard prefix == currentPrefix else { return }
            if let utterance = fusion.applied(revision, to: &reconciler) {
                await control.send(.utterance(utterance))
            }
            return
        }
        guard closing.isOpen(prefix: prefix) else {
            await control.send(.log("\(prefix): 収録を閉じた後に届いた合成の結果を捨てます（L1のまま）"))
            return
        }
        guard let revision = closing.revision(prefix: prefix, id: id, outcome: outcome) else { return }
        do {
            try await archive.applyRevisions([revision], prefix: prefix, in: outputDirectory)
        } catch {
            await control.send(.log("\(prefix): 閉じた収録へ合成の結果を書けません: \(error)"))
            return
        }
        if let utterance = closing.applied(prefix: prefix, revision) {
            await control.send(.utterance(utterance))
        }
    }

    // MARK: - capture-daemon

    private func desiredState(_ recording: CaptureDesiredState.Recording?) -> CaptureDesiredState {
        CaptureDesiredState(
            recording: recording, sources: sourceOption.sources.map(\.source), pinnedInputUID: inputDeviceUID)
    }

    /// capture-daemonへ取り込みを止めるよう伝える
    /// 書けなければ、書けるまで実状態を読む繰り返しで書き直す
    private func writeDesiredStopped() async {
        do {
            try JSONFile.write(desiredState(nil), to: CaptureStatePaths.captureDesiredURL)
            desiredStopPending = false
            await recovered(.desiredState)
        } catch {
            desiredStopPending = true
            ensureCaptureWatch()
            await fail(.desiredState, "failed to write capture desired state: \(error)")
        }
    }

    private func retryDesiredStopped() async {
        do {
            try JSONFile.write(desiredState(nil), to: CaptureStatePaths.captureDesiredURL)
            desiredStopPending = false
            await recovered(.desiredState)
            await control.send(.log("capture desired stateを停止へ書き直しました"))
        } catch {
            // 失敗は書いた時に伝えてある。書けるまで1秒ごとに続ける
        }
    }

    /// 実状態を1秒ごとに読む処理を、まだ動いていなければ始める。
    /// actorの`init`ではselfを捕まえるTaskを作れないため、最初の収録で始める
    private func ensureCaptureWatch() {
        guard captureWatchTask == nil else { return }
        captureWatchTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                await self.pollCaptureActual()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func pollCaptureActual() async {
        guard recording, let prefix = currentPrefix else {
            if desiredStopPending {
                await retryDesiredStopped()
            }
            return
        }
        let actual: CaptureActualState?
        do {
            actual = try JSONFile.read(CaptureActualState.self, from: CaptureStatePaths.captureActualURL)
            lastActualReadError = nil
        } catch {
            // 解釈できない実状態は、capture-daemonが応答していない時と同じに扱う。原因は1度だけlogへ出す
            actual = nil
            let message = "実状態を読めません: \(error)"
            if message != lastActualReadError {
                lastActualReadError = message
                await control.send(.log(message))
            }
        }
        let changes = captureWatcher.observe(
            actual, prefix: prefix, sources: sourceOption.sources.map(\.source), nowMS: Self.ms(Date()))
        if let snapshot = changes.snapshot {
            captureStatuses = snapshot.statuses
            micInput = snapshot.micInput
            await control.send(.status(statusEvent()))
        }
        if changes.inputReset {
            await control.send(.inputReset)
        }
        for notice in changes.notices {
            await control.send(.error(notice))
        }
    }

    private func statusEvent() -> StatusEvent {
        guard recording, let currentPrefix else {
            return StatusEvent(recording: false, sources: [], outputDirectory: outputDirectory.path)
        }
        return StatusEvent(
            recording: true, prefix: currentPrefix, sources: sourceOption.sources.map(\.source),
            inputName: micInput?.name, inputSpatial: micInput?.spatial, outputDirectory: outputDirectory.path,
            capture: captureStatuses.isEmpty ? nil : captureStatuses)
    }

    // MARK: - 確定済みの収録の話者

    private func editSpeakers(
        prefix: String,
        change: (SessionArchive, URL, String) async throws -> FinalizedEvent
    ) async {
        do {
            let event = try await change(archive, outputDirectory, device.id)
            await control.send(.finalized(event))
            await finalizer.reportRecovery(event.prefix)
        } catch let error as SessionArchiveError {
            await control.send(.error(Self.message(for: error)))
        } catch {
            await control.send(.error("\(prefix): 話者を変えられません: \(error)"))
        }
    }

    private static func message(for error: SessionArchiveError) -> String {
        switch error {
        case .recording:
            return "収録中の話者は変えられません"
        case .notFinalized:
            return "確定済みの収録ではありません"
        case .missingTimed(let prefix):
            return "\(prefix)の記録が見つかりません"
        case .unknownSpeaker(let id):
            return "話者\(id)が見つかりません"
        }
    }

    private func refinalize(prefix: String, speakers: Int?) async {
        guard prefix != currentPrefix else {
            await control.send(.error("収録中の収録は確定し直せません"))
            return
        }
        await finalizer.refinalize(prefix: prefix, speakers: speakers)
    }

    /// 起動時に、確定していない収録を確定の順番待ちへ入れる
    func recoverFinalizations() async {
        let scanned = FinalizeRecovery.scan()
        for error in scanned.errors {
            await control.send(.log("確定していない収録を調べられません: \(error)"))
        }
        await finalizer.recover(
            actions: FinalizeRecovery.actions(
                facts: scanned.facts, recordingPrefix: currentPrefix, modelAvailable: await finalizer.fusionAvailable()),
            gaveUp: FinalizeRecovery.gaveUp(facts: scanned.facts, recordingPrefix: currentPrefix))
    }

    // MARK: - stop

    private func stop() async {
        guard recording else {
            await control.send(.error(ServeMessage.notRecording))
            return
        }
        let ended = await finishRecording()
        captureStatuses = []
        micInput = nil
        await writeDesiredStopped()
        await control.send(.status(statusEvent()))
        if let ended {
            await finalizer.enqueue(.init(prefix: ended, speakers: nil))
        }
    }

    /// ライブの文字起こしを打ち切り、`session_end`を足して、ここまでの発話で`final.md`を書いて収録を閉じる。
    /// 合成の残りは待たない（止める・区切るの応答を遅らせないため）。残りは裏で待ち（`drainFusion`）、
    /// 届いた分を閉じた収録へ足す。capture-daemonへの指示は呼び出し側が行う
    @discardableResult
    private func finishRecording() async -> String? {
        guard let prefix = currentPrefix else { return nil }
        for stream in live {
            await stream.transcription.stop()
            await stream.consumer.value
        }
        live = []
        // 閉じた後の状態へ先に移す。`endCurrent`の待ちの間に届く結果が、書けない収録中の入口へ入らないようにする
        closing.open(prefix: prefix, fusion: fusion, reconciler: reconciler)
        closingTasks[prefix] = Task { [weak self] in await self?.drainFusion(prefix: prefix) }
        currentPrefix = nil
        recording = false
        do {
            try await archive.endCurrent(endedMS: Self.ms(Date()))
        } catch {
            await finalizer.reportFailure(prefix, "failed to write final: \(error)")
        }
        // 終えた収録のprocessの失敗は、収録とともに意味を失う。残すと、直す手段の無い表示が続く
        for operation in ServeOperation.clearedWhenRecordingStops(sources: sourceOption.sources.map(\.source)) {
            await recovered(operation)
        }
        return prefix
    }

    /// ライブの文字起こしが出し切った合成の入力の結果を、上限まで待つ。上限を過ぎたら締め切る
    /// （残りはL1のまま。収録後の確定（L3）が合成し直す）。待ち行列は収録をまたいで1つなので閉じず、取り下げるだけにする
    private func drainFusion(prefix: String) async {
        let drained = await waitUpTo(liveConfig.drainTimeout) { await self.awaitFusions(prefix: prefix) }
        if !drained {
            await liveConfig.fusion.forget(waitingFusions.removeValue(forKey: prefix) ?? [])
            fusionDrainWaiters.removeValue(forKey: prefix)?.resume()
        }
        closing.seal(prefix: prefix)
        closingTasks[prefix] = nil
        if !drained {
            await control.send(.log("\(prefix): ライブの合成が間に合わなかったため、残りはL1のまま閉じます"))
        }
    }

    private func awaitFusions(prefix: String) async {
        guard !(waitingFusions[prefix]?.isEmpty ?? true) else { return }
        await withCheckedContinuation { fusionDrainWaiters[prefix] = $0 }
    }

    /// 結果が届いた要求を待ちから外し、その収録の待ちが空になったら`drainFusion`を進める
    private func settleFusion(id: UUID, prefix: String) {
        waitingFusions[prefix]?.remove(id)
        guard waitingFusions[prefix]?.isEmpty ?? false else { return }
        waitingFusions[prefix] = nil
        fusionDrainWaiters.removeValue(forKey: prefix)?.resume()
    }

    // MARK: - rotate

    /// 取り込みを止めずに新しい収録へ切り替える。望む状態の書き換えで、capture-daemonは書き込み先だけを切り替える。
    /// 中間の`recording:false`のstatusは出さない
    private func rotate() async {
        guard recording, let oldPrefix = currentPrefix else {
            await control.send(.error(ServeMessage.notRecording))
            return
        }
        await finishRecording()
        if await startNewRecording(keepingCapture: true), let currentPrefix {
            await control.send(.log("rotated \(oldPrefix) -> \(currentPrefix)"))
        } else {
            captureStatuses = []
            micInput = nil
            await control.send(.status(statusEvent()))
        }
        await finalizer.enqueue(.init(prefix: oldPrefix, speakers: nil))
    }

    // MARK: - quit

    private func quit() async {
        captureWatchTask?.cancel()
        if recording {
            await stop()
        }
        // 閉じた収録の合成の待ちは上限があるので、終わるまで待ってから止める
        for task in Array(closingTasks.values) {
            await task.value
        }
        await finalizer.shutdown()
    }

    private static func ms(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }
}
#endif
