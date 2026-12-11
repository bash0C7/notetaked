import NotetakeCore
import SwiftUI

/// ライブパネルの下部に常時出すステータス領域。
/// 音量グラフ・判定の文言は、すべてAppModelが持つ実データから作る。
struct StatusArea: View {
    let appModel: AppModel
    let statusText: String

    private static let graphWindowMS: Int64 = 90_000

    init(appModel: AppModel, statusText: String) {
        self.appModel = appModel
        self.statusText = statusText
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            content(nowMS: Int64((context.date.timeIntervalSince1970 * 1000).rounded()))
        }
    }

    private func content(nowMS: Int64) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            let banners = AppErrorRules.banners(
                serve: appModel.serveIndicator, entries: appModel.errorBook.active(nowMS: nowMS))
            if let serve = banners.serve {
                ServeBannerRow(banner: serve)
            }
            if let daemon = appModel.daemonIndicator(nowMS: nowMS) {
                DaemonBannerRow(message: daemon)
            }
            ForEach(banners.entries, id: \.key) { entry in
                ErrorEntryRow(entry: entry)
            }
            SourceLevelRow(
                label: "mic",
                history: appModel.micHistory,
                message: appModel.indicator(for: .mic, nowMS: nowMS),
                lastTextAtMS: appModel.lastTextAtMS(for: .mic),
                idleNote: appModel.isRecording ? nil : appModel.micLevelMonitor.unavailableReason,
                isRecording: appModel.isRecording,
                nowMS: nowMS,
                windowMS: Self.graphWindowMS)
            if appModel.isRecording {
                SourceLevelRow(
                    label: "system",
                    history: appModel.systemHistory,
                    message: appModel.indicator(for: .system, nowMS: nowMS),
                    lastTextAtMS: appModel.lastTextAtMS(for: .system),
                    idleNote: nil,
                    isRecording: true,
                    nowMS: nowMS,
                    windowMS: Self.graphWindowMS)
            } else {
                SystemStoppedRow()
            }
            FooterRow(statusText: statusText, clamshellClosed: appModel.clamshellClosed)
        }
        .font(.callout)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

/// daemonの更新が止まった時の赤い帯
private struct DaemonBannerRow: View {
    let message: IndicatorMessage

    var body: some View {
        Text(message.text)
            .fontWeight(.semibold)
            .foregroundStyle(Color.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red, in: RoundedRectangle(cornerRadius: 4))
    }
}

/// serveが動いていない時の赤い帯。daemonの失敗の要約は同じ帯の2行目に畳む
private struct ServeBannerRow: View {
    let banner: ServeBanner

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(banner.text)
                .fontWeight(.semibold)
                .foregroundStyle(Color.white)
            if let reason = banner.reason {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(Color(white: 0.85))
            }
        }
        .textSelection(.enabled)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red, in: RoundedRectangle(cornerRadius: 4))
    }
}

/// ErrorBookの1件の赤い帯。何時から続いているかと、要約から省いた詳細を出す
private struct ErrorEntryRow: View {
    let entry: ErrorEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(entry.summary)（\(StatusClockText.text(atMS: entry.sinceMS))から）")
                .fontWeight(.semibold)
                .foregroundStyle(Color.white)
            if let detail = entry.detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(Color(white: 0.85))
            }
        }
        .textSelection(.enabled)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red, in: RoundedRectangle(cornerRadius: 4))
    }
}

/// micまたはsystemの1行。グラフ・今の値・文字からの秒数・判定の文言
private struct SourceLevelRow: View {
    let label: String
    let history: LevelHistory
    let message: IndicatorMessage
    let lastTextAtMS: Int64?
    let idleNote: String?
    let isRecording: Bool
    let nowMS: Int64
    let windowMS: Int64

    private var valueText: String {
        guard let dbfs = history.latest(nowMS: nowMS)?.dbfs else { return "—" }
        return String(format: "%.0f dB", dbfs)
    }

    private var sinceText: String {
        "文字: \(StatusClockText.text(atMS: lastTextAtMS))"
    }

    /// 判定の文言が空なら、停止中のモニターが使えない理由を出す
    private var noteText: String {
        if !message.text.isEmpty { return message.text }
        return idleNote ?? ""
    }

    private var noteColor: Color {
        message.text.isEmpty ? Color.secondary : message.severity.color
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(label)
                    .foregroundStyle(.secondary)
                    .frame(width: 48, alignment: .leading)
                LevelGraph(samples: history.samples, windowMS: windowMS, nowMS: nowMS, height: 28)
                Text(valueText)
                    .monospacedDigit()
                    .frame(width: 56, alignment: .trailing)
                if isRecording {
                    Text(sinceText)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 96, alignment: .leading)
                }
            }
            Text(noteText)
                .foregroundStyle(noteColor)
                .lineLimit(1)
                .frame(height: 16, alignment: .leading)
                .padding(.leading, 56)
        }
    }
}

/// 停止中のsystem行。グラフは出さない
private struct SystemStoppedRow: View {
    var body: some View {
        HStack(spacing: 8) {
            Text("system")
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .leading)
            Text("停止中（収録中のみ表示します）")
                .foregroundStyle(.secondary)
        }
    }
}

/// 最下行。収録の状態文字列と蓋の状態
private struct FooterRow: View {
    let statusText: String
    let clamshellClosed: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(statusText)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if clamshellClosed {
                Text("蓋: 閉")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
    }
}
