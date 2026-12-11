import Foundation
import NotetakeCore

/// iPhone appの収録の置き場所と、収録の一覧。
/// 読み物・記録は`Documents/<prefix>.*`（「ファイル」appから見える。Macと同じ形式）、
/// 生音声は`Library/Application Support/Notetake/capture/<prefix>/`（L3の入力。利用者には見せない）
enum MobileRecordingStore {
    /// prefixに付けるiPhoneの印。Macの収録と区別し、日付の並びは保つ
    static let deviceMark = "iphone"

    static func documentsDirectory() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// `Application Support/Notetake`。用語集（`glossary.json`）と生音声（`capture/`）を置く
    static func supportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Notetake", isDirectory: true)
    }

    static func captureRoot() -> URL {
        supportDirectory().appendingPathComponent("capture", isDirectory: true)
    }

    static func captureDirectory(prefix: String) -> URL {
        captureRoot().appendingPathComponent(prefix, isDirectory: true)
    }

    /// `2026-12-11_153045-iphone`。`excluding`と同じ秒に当たったら、開始時刻を1秒ずつ送って重ならないようにする
    /// （開始と区切りが同じ秒に重なっても、prefixが衝突しない）
    static func makePrefix(date: Date, excluding last: String?) -> String {
        var date = date
        while SessionStore.prefix(for: date, timeZone: .current, mark: deviceMark) == last {
            date.addTimeInterval(1)
        }
        return SessionStore.prefix(for: date, timeZone: .current, mark: deviceMark)
    }

    /// `Documents`の収録を新しい順に。生音声の有無は`capture/<prefix>/`で判断する
    static func entries(documents: URL = documentsDirectory(), captureRoot: URL = captureRoot()) -> [RecordingEntry] {
        RecordingCatalog.scan(outputDirectory: documents).map { entry in
            var entry = entry
            entry.hasRawAudio = FileManager.default.fileExists(
                atPath: captureRoot.appendingPathComponent(entry.prefix).path)
            return entry
        }
    }

    /// 収録の`live.txt`。まだ無い（発話が無かった）収録は空文字
    static func liveText(prefix: String, documents: URL = documentsDirectory()) -> String {
        let url = documents.appendingPathComponent("\(prefix).live.txt")
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }
}
