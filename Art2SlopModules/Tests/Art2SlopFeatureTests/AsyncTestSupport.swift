import Foundation
import XCTest

/// Wait for an observable milestone rather than assuming one yield drains a
/// chain of tasks/stream deliveries. The deadline prevents a regression hanging
/// the suite; the short suspension lets the main actor run its pending work.
@MainActor
@discardableResult
func waitUntil(
    timeout: TimeInterval = 5,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    while !condition() {
        guard !Task.isCancelled else {
            XCTFail("The wait was canceled before its condition became true", file: file, line: line)
            return false
        }
        guard ProcessInfo.processInfo.systemUptime < deadline else {
            XCTFail("The expected asynchronous condition was not reached", file: file, line: line)
            return false
        }
        do { try await Task.sleep(nanoseconds: 1_000_000) }
        catch {
            XCTFail("The wait was canceled before its condition became true", file: file, line: line)
            return false
        }
    }
    return true
}
