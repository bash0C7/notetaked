import Foundation
import NotetakeEngine

/// ライブの合成と収録後の二段目が使うmodelを、serveで1つにする。
/// 使えない間（Apple Intelligenceが無効）は呼ぶたびに作り直しを試し、使えるようになったら以後はそれを返す
@available(macOS 26, iOS 26, *)
final class SharedFusionModel: @unchecked Sendable {
    private let lock = NSLock()
    private var model: FusionModel?
    private let make: @Sendable () -> FusionModel?

    init(make: @escaping @Sendable () -> FusionModel? = { FoundationModelFuser.makeIfAvailable() }) {
        self.make = make
    }

    func current() -> FusionModel? {
        lock.withLock {
            if model == nil { model = make() }
            return model
        }
    }
}
