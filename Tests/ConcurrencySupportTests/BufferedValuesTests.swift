#if canImport(Combine)
import Combine
import XCTest
@testable import ConcurrencySupport

final class BufferedValuesTests: XCTestCase {
    func testSubscribesBeforeIterationAndRetainsABurstOfEvents() async {
        let subject = PassthroughSubject<Int, Never>()
        let values = subject.bufferedValues()
        for value in 0..<100 { subject.send(value) }
        subject.send(completion: .finished)
        var received: [Int] = []
        for await value in values { received.append(value) }
        XCTAssertEqual(received, Array(0..<100))
    }

    func testLatestStateBufferIsExplicitAndSynchronousCompletionFinishes() async {
        let values = [1, 2, 3].publisher.bufferedValues(bufferingPolicy: .bufferingNewest(1))
        var iterator = values.makeAsyncIterator()
        let latest = await iterator.next()
        let finished = await iterator.next()
        XCTAssertEqual(latest, 3)
        XCTAssertNil(finished)
    }

    func testCancelingTheConsumerCancelsTheUpstreamSubscription() async {
        let subject = PassthroughSubject<Int, Never>()
        let cancelled = expectation(description: "Upstream subscription cancelled")
        cancelled.assertForOverFulfill = true
        let first = expectation(description: "Consumer started")
        let values = subject.handleEvents(receiveCancel: { cancelled.fulfill() }).bufferedValues()
        subject.send(1)
        let task = Task {
            for await _ in values { first.fulfill() }
        }
        await fulfillment(of: [first], timeout: 2)
        task.cancel()
        await task.value
        await fulfillment(of: [cancelled], timeout: 2)
        subject.send(2)
    }
}
#endif
