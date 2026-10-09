import XCTest
import PhotoWorkflow

final class RenderSchedulerTests: XCTestCase {
    private actor Gate {
        var events: [Int] = []
        var continuation: CheckedContinuation<Void,Never>?
        let started: XCTestExpectation
        init(started: XCTestExpectation) { self.started = started }
        func render(_ value: Int) async -> Int? {
            events.append(value)
            if value == 1 {
                await withCheckedContinuation { continuation in
                    self.continuation = continuation; started.fulfill()
                }
            }
            return value
        }
        func release() { continuation?.resume(); continuation = nil }
    }
    func testBehaviorRapidUpdatesRenderOnlyInFlightAndLatestPendingRequests() async {
        let started = expectation(description:"first render starts")
        let gate = Gate(started:started)
        let scheduler = LatestRenderScheduler<Int,Int> { await gate.render($0) }
        defer { scheduler.stop() }
        let consumer = Task {
            var frames: [Int] = []
            for await frame in scheduler.frames { frames.append(frame); if frame == 100 { break } }
            return frames
        }
        scheduler.submit(1)
        await fulfillment(of:[started],timeout:2)
        for value in 2...100 { scheduler.submit(value) }
        XCTAssertEqual(scheduler.statistics.submitted,100)
        XCTAssertEqual(scheduler.statistics.replaced,98)
        await gate.release()
        let timeout = Task { try? await Task.sleep(for:.seconds(2)); if !Task.isCancelled { scheduler.stop() } }
        defer { timeout.cancel() }
        let frames = await consumer.value
        XCTAssertEqual(frames.last,100)
        XCTAssertTrue(frames.allSatisfy { $0 == 1 || $0 == 100 })
        let events = await gate.events
        XCTAssertEqual(events,[1,100])
        XCTAssertEqual(scheduler.statistics.rendered,2)
    }
    func testBehaviorStopSuppressesLateCompletionsAndRejectsFurtherSubmissions() async {
        let started = expectation(description:"first render starts")
        let gate = Gate(started:started)
        let scheduler = LatestRenderScheduler<Int,Int> { await gate.render($0) }
        let consumer = Task { var frames: [Int] = []; for await frame in scheduler.frames { frames.append(frame) }; return frames }
        scheduler.submit(1)
        await fulfillment(of:[started],timeout:2)
        scheduler.stop()
        scheduler.submit(2)
        await gate.release()
        let frames = await consumer.value
        XCTAssertTrue(frames.isEmpty)
        XCTAssertEqual(scheduler.statistics.submitted,1)
        XCTAssertEqual(scheduler.statistics.rendered,0)
    }
}
