import Foundation
import SwiftData
import XCTest
@testable import BuckMeApp

final class BuckMeAuditTests: XCTestCase {
    private struct Receipt: Decodable {
        let id: String
        let scenario: String
        let raw: String
        let type: String
        let cents: Int64?
        let category: String?
    }

    func testReceiptContract() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Receipts", withExtension: "json"))
        let samples = try JSONDecoder().decode([Receipt].self, from: Data(contentsOf: url))
        XCTAssertGreaterThanOrEqual(samples.count, 40)
        for sample in samples {
            let result = BuckMeLedgerService.parseQuickLogText(sample.raw)
            let label = sample.id + " " + sample.scenario
            XCTAssertEqual(result.amountCents, sample.cents, label)
            guard sample.type != "review" else { continue }
            XCTAssertEqual(result.type.rawValue, sample.type, label)
            if let category = sample.category { XCTAssertEqual(result.categoryId, category, label) }
        }
    }
}
