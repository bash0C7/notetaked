import Foundation
import NotetakeCore
import NotetakeEngine

/// `notetaked finalize`の本体。一段目（2系統の一括認識と話者分離。合成はしない）を走らせ、
/// 2系統の候補を`<prefix>.candidates.jsonl`へ、確定版の発話を`finalize.json`へ書く。
/// 候補を先に書く: 先に`finalize.json`があると、取り込みの後に候補が無く、二段目が合成する行を持てない
enum FinalizeJob {
    static func run(
        sessionDirectory: URL, run: Int, speakers: Int?, engines: FinalizeEngines, reporter: FinalizeProgressReporter
    ) async throws -> FinalizeResult {
        let output = try await FinalizeRunner.run(
            sessionDirectory: sessionDirectory, run: run, speakers: speakers, engines: engines
        ) { source, stage, fraction in
            reporter.report(source: source, stage: stage, fraction: fraction)
        }
        try CandidatesFile.write(output.candidates, to: try candidatesURL(sessionDirectory: sessionDirectory))
        try JSONFile.write(output.result, to: CaptureSessionPaths.finalizeResultURL(sessionDirectory: sessionDirectory))
        return output.result
    }

    /// 出力ディレクトリの`<prefix>.candidates.jsonl`。`session.json`が無ければ（serveを通さない検証）生音声の隣
    static func candidatesURL(sessionDirectory: URL) throws -> URL {
        let prefix = sessionDirectory.lastPathComponent
        guard
            let info = try JSONFile.read(
                CaptureSessionInfo.self, from: CaptureSessionPaths.sessionInfoURL(sessionDirectory: sessionDirectory))
        else {
            return SessionFiles.candidatesURL(prefix: prefix, directory: sessionDirectory)
        }
        return SessionFiles.candidatesURL(prefix: prefix, directory: URL(fileURLWithPath: info.outputDirectory))
    }
}
