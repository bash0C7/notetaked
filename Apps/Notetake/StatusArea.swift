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
