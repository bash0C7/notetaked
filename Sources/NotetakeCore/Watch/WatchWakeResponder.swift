import Foundation

/// Watchの合図で背面に起こされたiPhoneが、background taskをいつ取り、いつ終えるかの判定。
/// background taskは1本だけ持つ（背面の残り時間はappで1つなので、2本目を取っても延びない）
public struct WatchWakeResponder: Sendable, Equatable {
    /// 最後の動き（合図・小片の受信・小片の処理）からこの間は終えない。
    /// WCSessionが続けて小片を渡す間を待つ
    public static let settleMS: Int64 = 3_000
    /// `backgroundTimeRemaining`がこれ以下なら、仕事が残っていても終える
    public static let finishMarginSeconds: Double = 5

    public enum WakeAction: Sendable, Equatable {
        case foreground, beginTask, keepTask
    }

    public struct Progress: Sendable, Equatable {
        public var intakeBacklog: Int
        public var remainingSeconds: Double
        public var nowMS: Int64

        public init(intakeBacklog: Int, remainingSeconds: Double, nowMS: Int64) {
            self.intakeBacklog = intakeBacklog
            self.remainingSeconds = remainingSeconds
            self.nowMS = nowMS
        }
    }

    public private(set) var holdsTask = false
    private var lastActivityAtMS: Int64 = 0

    public init() {}

    public mutating func woke(appIsActive: Bool, atMS: Int64) -> WakeAction {
        lastActivityAtMS = atMS
        if appIsActive { return .foreground }
        if holdsTask { return .keepTask }
        holdsTask = true
        return .beginTask
    }

    public mutating func activity(atMS: Int64) {
        lastActivityAtMS = max(lastActivityAtMS, atMS)
    }

    public func shouldEnd(_ progress: Progress) -> Bool {
        guard holdsTask else { return false }
        if progress.remainingSeconds <= Self.finishMarginSeconds { return true }
        if progress.intakeBacklog > 0 { return false }
        if progress.nowMS - lastActivityAtMS < Self.settleMS { return false }
        return true
    }

    /// 終えた時と期限切れの時
    public mutating func taskEnded() {
        holdsTask = false
    }
}

public enum RelayTraceEvent: String, Codable, Sendable {
    case wakeMessage = "wake_message"
    case fileReceived = "file_received"
    case taskBegan = "task_began"
    case taskEnded = "task_ended"
    case taskExpired = "task_expired"
    case chunkFed = "chunk_fed"
    case listeningStarted = "listening_started"
    case listeningStopped = "listening_stopped"
}

/// 実機gate（R1〜R8）の計測の1行（JSON Lines）。`nil`の項目は出さない
public struct RelayTraceRecord: Codable, Sendable, Equatable {
    public var atMS: Int64
    public var event: RelayTraceEvent
    /// `active` / `inactive` / `background`
    public var appState: String?
    public var remainingSeconds: Double?
    public var device: String?
    public var session: String?
    public var index: Int?
    public var seq: Int?
    public var endAtMS: Int64?
    public var detail: String?

    public init(
        atMS: Int64, event: RelayTraceEvent, appState: String? = nil, remainingSeconds: Double? = nil,
        device: String? = nil, session: String? = nil, index: Int? = nil, seq: Int? = nil,
        endAtMS: Int64? = nil, detail: String? = nil
    ) {
        self.atMS = atMS
        self.event = event
        self.appState = appState
        self.remainingSeconds = remainingSeconds
        self.device = device
        self.session = session
        self.index = index
        self.seq = seq
        self.endAtMS = endAtMS
        self.detail = detail
    }

    private enum CodingKeys: String, CodingKey {
        case atMS = "at_ms"
        case event
        case appState = "app_state"
        case remainingSeconds = "remaining_s"
        case device, session, index, seq
        case endAtMS = "end_at_ms"
        case detail
    }

    public func encodedLine() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }

    /// 空行・壊れた行・未知の`event`の行は飛ばす。`WatchObsRecord.decodeLines`と同じくbyteの`\n`で割る
    public static func decodeLines(_ text: String) -> [RelayTraceRecord] {
        let decoder = JSONDecoder()
        return text.utf8.split(separator: 0x0A).compactMap { line in
            var bytes = Data(Array(line))
            if bytes.last == 0x0D { bytes.removeLast() }
            return try? decoder.decode(RelayTraceRecord.self, from: bytes)
        }
    }
}
