import XCTest
@testable import Art2SlopFeature

final class TelevisionImportReportTests: XCTestCase {
    func testEmptyImportMenuSummary() {
        XCTAssertEqual(TelevisionImportReport().summary, "No pending shared files")
    }

    func testImportMenuCountsAllOutcomesWithoutShowingFilenames() {
        let report = TelevisionImportReport(imported: ["A", "B"], skipped: ["A"], failures: ["C"])
        XCTAssertEqual(report.summary, "2 added · 1 skipped · 1 failed")
    }
}
