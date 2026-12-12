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

    func testUntrustedSuggestionsCannotMixFieldsOrTrainMemory() throws {
        let local = BuckMeLedgerService.parseQuickLogText("支付成功 ¥4.00")
        XCTAssertFalse(local.accepts(.init(type: .income, amountCents: 400, categoryId: "salary", merchant: ""), cents: 400))
        XCTAssertFalse(local.accepts(.init(type: .expense, amountCents: 999, categoryId: "food", merchant: ""), cents: 400))
        XCTAssertTrue(local.accepts(.init(type: .expense, amountCents: nil, categoryId: "food", merchant: ""), cents: 400))
        let answer = #"{"type":"expense","amount_cents":400,"category_id":"food","merchant":"shop"}"#
        let candidate: [String: Any] = ["finishReason": "MAX_TOKENS", "content": ["parts": [["text": answer]]]]
        let data = try JSONSerialization.data(withJSONObject: ["candidates": [candidate]])
        XCTAssertNil(GeminiClassifier.parseResponse(data: data, allowedCategories: [("food", "expense")]))
        XCTAssertTrue(GeminiClassifier.parseVisionResponse(data: data, allowedCategories: [("food", "expense")]).isEmpty)
    }

    func testMerchantMemoryKeepsNewestCorrection() {
        MerchantCategoryMemory.clear()
        defer { MerchantCategoryMemory.clear() }
        for i in 0..<300 { MerchantCategoryMemory.learn(merchantOrNote: "z-store-\(i)", categoryId: "coffee") }
        MerchantCategoryMemory.learn(merchantOrNote: "a-latest", categoryId: "study")
        XCTAssertEqual(MerchantCategoryMemory.count, 300)
        XCTAssertEqual(MerchantCategoryMemory.lookup(merchant: "a-latest", rawText: ""), "study")
        XCTAssertNil(MerchantCategoryMemory.lookup(merchant: "a-latest", rawText: "", type: .income))
        XCTAssertEqual(BuckMeLedgerService.parseQuickLogText("商户名称：Steam\n¥39").categoryId, "fun")
    }
}
