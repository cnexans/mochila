import Foundation

/// Runs async work from synchronous command code (the CLI and the MCP loop are synchronous).
/// The work runs on the global concurrent executor; the calling thread blocks until it finishes.
/// Never call this from code running on the main actor that the async work depends on.
enum AsyncBridge {
    private final class Box<T>: @unchecked Sendable {
        var result: Result<T, Error>?
    }

    static func run<T>(_ body: @escaping @Sendable () async throws -> T) throws -> T {
        let box = Box<T>()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do { box.result = .success(try await body()) } catch { box.result = .failure(error) }
            done.signal()
        }
        done.wait()
        return try box.result!.get()
    }

    /// Non-throwing variant.
    static func value<T>(_ body: @escaping @Sendable () async -> T) -> T {
        let box = Box<T>()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            box.result = .success(await body())
            done.signal()
        }
        done.wait()
        guard case .success(let value)? = box.result else { preconditionFailure("async work did not complete") }
        return value
    }
}
