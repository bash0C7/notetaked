import Foundation

/// 出力ディレクトリの、収録ごとのファイルの場所
public enum SessionFiles {
    public static func timedURL(prefix: String, directory: URL) -> URL {
        directory.appendingPathComponent("\(prefix).timed.jsonl")
    }

    public static func finalURL(prefix: String, directory: URL) -> URL {
        directory.appendingPathComponent("\(prefix).final.md")
    }

    /// 収録後の確定（L3）の、2系統の候補と合成の結果
    public static func candidatesURL(prefix: String, directory: URL) -> URL {
        directory.appendingPathComponent("\(prefix).candidates.jsonl")
    }
}
