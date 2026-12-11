import Foundation
import NotetakeCore

/// 多層の文字起こしのうち、ライブで出る層。
/// L0は`volatile`（暫定）、L1は`primary`（Sの確定）。`candidatesReady`は合成（L2）の入力で、
/// 各`primary`についてちょうど1回出る。
public enum LiveLayerOutput: Sendable {
    case volatile(text: String)
    case primary(id: UUID, candidate: FusionCandidate)
    case candidatesReady(id: UUID, primary: FusionCandidate, secondaries: [FusionCandidate])
    case log(String)
    case error(String)
}
