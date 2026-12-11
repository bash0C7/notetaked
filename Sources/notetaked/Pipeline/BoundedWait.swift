import Foundation

/// 仕事の完了を待つが、`limit`を過ぎたら待つのをやめる。仕事は止めない（取り消しに応じない呼び出しを含むため、
/// structured concurrencyで競わせると、間に合わなかった仕事を待ってしまう）。戻り値は、仕事が間に合ったか
func waitUpTo(_ limit: Duration, for work: @escaping @Sendable () async -> Void) async -> Bool {
    let once = OnceResume()
    return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
        once.set(continuation)
        Task {
            await work()
            once.resume(true)
        }
        Task {
            try? await Task.sleep(for: limit)
            once.resume(false)
        }
    }
}

/// 先着の1回だけ継続を再開する
private final class OnceResume: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?

    func set(_ continuation: CheckedContinuation<Bool, Never>) {
        lock.withLock { self.continuation = continuation }
    }

    func resume(_ value: Bool) {
        let taken = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
            defer { continuation = nil }
            return continuation
        }
        taken?.resume(returning: value)
    }
}
