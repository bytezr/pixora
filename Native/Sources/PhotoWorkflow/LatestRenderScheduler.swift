import Foundation

/// One in-flight render and at most one pending request. submit is synchronous,
/// so event order is retained without spawning one Task per slider update.
public final class LatestRenderScheduler<Request: Sendable, Frame: Sendable>: @unchecked Sendable {
    public struct Statistics: Sendable {
        public let submitted: Int
        public let replaced: Int
        public let rendered: Int
    }
    private final class Counters: @unchecked Sendable {
        let lock = NSLock()
        var submitted = 0, replaced = 0, rendered = 0
        func recordFrame() { lock.lock(); defer { lock.unlock() }; rendered += 1 }
    }
    public let frames: AsyncStream<Frame>
    private let input: AsyncStream<Request>.Continuation
    private let output: AsyncStream<Frame>.Continuation
    private let worker: Task<Void,Never>
    private let counters = Counters()
    public init(render: @escaping @Sendable (Request) async -> Frame?) {
        let (requests, input) = AsyncStream<Request>.makeStream(bufferingPolicy:.bufferingNewest(1))
        let (frames, output) = AsyncStream<Frame>.makeStream(bufferingPolicy:.bufferingNewest(1))
        self.input = input; self.frames = frames; self.output = output
        let counters = counters
        worker = Task {
            defer { output.finish() }
            for await request in requests {
                guard !Task.isCancelled else { break }
                guard let frame = await render(request), !Task.isCancelled else { continue }
                counters.recordFrame()
                output.yield(frame)
            }
        }
    }
    /// Completed frames may show during a same-photo drag; the UI still checks
    /// source revision before presenting them. stop suppresses late completions.
    public func submit(_ request: Request) {
        counters.lock.lock(); defer { counters.lock.unlock() }
        switch input.yield(request) {
        case .enqueued: counters.submitted += 1
        case .dropped: counters.submitted += 1; counters.replaced += 1
        case .terminated: break
        @unknown default: break
        }
    }
    public var statistics: Statistics {
        counters.lock.lock(); defer { counters.lock.unlock() }
        return Statistics(submitted:counters.submitted,replaced:counters.replaced,rendered:counters.rendered)
    }
    public func stop() { input.finish(); worker.cancel(); output.finish() }
    deinit { input.finish(); worker.cancel(); output.finish() }
}
