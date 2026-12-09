import Foundation

/// Collects lines from a pipe asynchronously; `next(timeout:)` waits for the next complete line.
final class LineReader: @unchecked Sendable {
    private let lock = NSCondition()
    private var buffer = Data()
    private var lines: [String] = []
    private var closed = false

    init(_ handle: FileHandle) {
        handle.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard let self else { return }
            self.lock.lock()
            if data.isEmpty {
                self.closed = true
                h.readabilityHandler = nil
            } else {
                self.buffer.append(data)
                while let nl = self.buffer.firstIndex(of: 0x0A) {
                    let line = self.buffer[self.buffer.startIndex..<nl]
                    self.lines.append(String(decoding: line, as: UTF8.self))
                    self.buffer.removeSubrange(self.buffer.startIndex...nl)
                }
            }
            self.lock.broadcast()
            self.lock.unlock()
        }
    }

    /// Next line, or nil on timeout / EOF.
    func next(timeout: TimeInterval) -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        lock.lock()
        defer { lock.unlock() }
        while lines.isEmpty && !closed {
            if !lock.wait(until: deadline) { break }
        }
        return lines.isEmpty ? nil : lines.removeFirst()
    }
}
