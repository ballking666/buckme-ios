import Foundation
import SwiftData
import XCTest
@testable import BuckMeApp

final class BuckMeCoreTests: XCTestCase {
    private func calculator(_ keys: String) -> CalculatorEngine {
        var engine = CalculatorEngine()
        for key in keys {
            switch key {
            case ".": engine.inputDot()
            case "+", "-": engine.inputOperator(key)
            default: engine.inputDigit(String(key))
            }
        }
        return engine
    }

    func testCalculatorEvaluatesAdditionAndSubtractionInCents() {
        for (keys, cents) in [("18.5+6", Int64(2_450)), ("100-23.5", 7_650), ("0.1+0.2", 30), ("1-2", -100)] {
            var engine = calculator(keys)
            XCTAssertEqual(engine.expression, keys)
            XCTAssertEqual(engine.currentCents, cents)
            XCTAssertEqual(engine.evaluateInPlace(), cents)
            XCTAssertEqual(engine.currentCents, cents)
            XCTAssertFalse(engine.expression.dropFirst().contains { $0 == "+" || $0 == "-" })
        }
    }

    func testCalculatorReplacesRepeatedOperatorsAndChainsTerms() {
        var engine = calculator("18+-6++2")
        XCTAssertEqual(engine.expression, "18-6+2")
        XCTAssertEqual(engine.evaluateInPlace(), 1_400)
        engine.inputOperator("-")
        engine.inputDigit("3")
        XCTAssertEqual(engine.currentCents, 1_100)
    }

    func testCalculatorDecimalBackspaceAndClear() {
        var engine = calculator("..099")
        XCTAssertEqual(engine.currentCents, 9)
        engine.backspace()
        XCTAssertEqual(engine.currentCents, 0)
        engine.inputDigit("5")
        XCTAssertEqual(engine.currentCents, 5)
        engine.clear()
        engine.backspace()
        XCTAssertEqual(engine.currentCents, 0)
        XCTAssertEqual(engine.displayText, "0")
    }

    func testCalculatorNeverTurnsOverflowIntoAnotherPayment() {
        XCTAssertEqual(calculator(String(repeating: "9", count: 40)).currentCents, 0)
        XCTAssertEqual(calculator("999999.99+0.01").currentCents, 100_000_000)
        XCTAssertEqual(calculator("0-999999.99-1").currentCents, -100_000_099)
        for cents in [LedgerAmount.maximum - 1, LedgerAmount.maximum] {
            XCTAssertEqual(calculator(LedgerAmount.editableYuan(cents)).currentCents, cents)
        }
        XCTAssertTrue(calculator(LedgerAmount.editableYuan(LedgerAmount.maximum + 1)).isOutOfRange)
        XCTAssertTrue(calculator(LedgerAmount.editableYuan(LedgerAmount.maximum) + "+0.01").isOutOfRange)
    }

    func testWeChatReceiptRecognizesCoffeeAndIgnoresOrderNumber() {
        let receipt = "微信支付\n支付成功\n￥9.90\n收款方：瑞幸咖啡\n交易单号：4200000000000012"
        let result = BuckMeLedgerService.parseQuickLogText(receipt)
        XCTAssertEqual(result.type, .expense)
        XCTAssertEqual(result.amountCents, 990)
        XCTAssertEqual(result.categoryId, "coffee")
        XCTAssertEqual(result.merchant, "瑞幸咖啡")
    }

    func testAlipayReceiptPrefersAmountPaidOverDiscount() {
        let receipt = "支付宝\n交易成功\n优惠 ¥2.00\n实付金额：¥18.50\n商家名称：麦当劳"
        let result = BuckMeLedgerService.parseQuickLogText(receipt)
        XCTAssertEqual(result.amountCents, 1_850)
        XCTAssertEqual(result.categoryId, "food")
        XCTAssertEqual(result.merchant, "麦当劳")
    }

    func testApplePayReceiptDistinguishesMerchantFromCardDigits() {
        let receipt = "Apple Pay\n卡号末四位 1234\n交易金额：CNY 12.50\n商户名称：城市地铁"
        let result = BuckMeLedgerService.parseQuickLogText(receipt)
        XCTAssertEqual(result.amountCents, 1_250)
        XCTAssertEqual(result.categoryId, "transport")
        XCTAssertEqual(result.merchant, "城市地铁")
    }

    func testReceiptWithoutPriceDoesNotTurnDateOrOrderIDIntoAnExpense() {
        let result = BuckMeLedgerService.parseQuickLogText("微信支付\n交易时间：2026-12-03 09:41\n订单号：4200000000000012")
        XCTAssertNil(result.amountCents)
        XCTAssertEqual(result.categoryId, "other_expense")
    }

    func testChengduMetroFareSurvivesMissingOrSplitCurrencySymbol() {
        for price in ["¥ 4.00", "¥\n4.00", "Y 4.00", "4.00"] {
            let receipt = """
            扣费凭证
            通过零钱扣款
            \(price)
            扣费项目 成都地铁免密支付（乘车码）
            乘车路线 4号线成都西站-8号线净居寺
            乘车时间 2026-12-05 07:29:49
            备注 你在成都地铁的账号成都地铁微信代扣扣费成功，你可以点击消息管理你的扣费项目
            """
            let parsed = BuckMeLedgerService.parseQuickLogText(receipt)
            XCTAssertEqual(parsed.amountCents, 400, price)
            XCTAssertEqual(parsed.type, .expense, price)
            XCTAssertEqual(parsed.categoryId, "transport", price)
            XCTAssertEqual(parsed.merchant, "成都地铁免密支付(乘车码)", price)
            XCTAssertFalse(parsed.needsAI, price)
        }
    }

    func testIncomeScreenshotsUseThePurposeOfThePayment() {
        let examples: [(String, Int64, String)] = [
            ("微信红包\n已存入零钱\n+¥88.00", 8_800, "redpacket"),
            ("收到转账\n¥500.00\n兼职结算", 50_000, "tutoring_income"),
            ("支付宝\n退款成功\n原路退回\n¥39.90", 3_990, "refund"),
            ("代发工资\n入账金额 ¥8500.00", 850_000, "salary"),
            ("闲鱼\n收款成功\n¥120.00", 12_000, "secondhand"),
            ("奖学金\n到账通知\n+ 300.00", 30_000, "bonus"),
            ("余额宝\n收益到账\n+¥0.18", 18, "invest"),
            ("+ 120.00", 12_000, "other_income")
        ]
        for (receipt, cents, category) in examples {
            let parsed = BuckMeLedgerService.parseQuickLogText(receipt)
            XCTAssertEqual(parsed.type, .income, receipt)
            XCTAssertEqual(parsed.amountCents, cents, receipt)
            XCTAssertEqual(parsed.categoryId, category, receipt)
            XCTAssertEqual(parsed.needsAI, category == "other_income", receipt)
        }
    }

    func testOnlyThePrimaryAmountSignDeterminesDirectionWithoutAStatus() {
        XCTAssertEqual(BuckMeLedgerService.parseQuickLogText("安安\n+¥50.00").type, .income)
        for label in ["收款方", "收款人", "收款商户"] {
            let raw = "\(label)：瑞幸咖啡\n支付成功 ¥9.90\n余额 +¥80.00"
            let parsed = BuckMeLedgerService.parseQuickLogText(raw)
            XCTAssertEqual(parsed.type, .expense)
            XCTAssertEqual(parsed.categoryId, "coffee")
            XCTAssertEqual(parsed.amountCents, 990)
        }
        XCTAssertEqual(BuckMeLedgerService.parseQuickLogText("支付成功 +¥9.90").type, .expense)
        XCTAssertEqual(BuckMeLedgerService.parseQuickLogText("交易金额 ¥9.90\n余额 +¥80.00").type, .expense)
    }

    func testAmountPriorityAndExcludedReceiptFields() {
        let examples: [(String, Int64?)] = [
            ("订单金额 ¥99.90 优惠金额 ¥30.00 实付 ¥69.90", 6_990),
            ("优惠 ¥1.00  ¥4.00", 400),
            ("通过余额扣款 ¥4.00", 400),
            ("小计：4元", 400), ("本次金额：4.00", 400),
            ("支付成功 ¥8.00\n交易金额 ¥4.00", 400),
            ("¥9.99\n收款成功 Y 4.00", 400),
            ("¥3.00\n99.00元", 300),
            ("10.00\n20.00元", 2_000),
            ("-8.5 项目\n4.00", 400),
            ("应收：-8.5\n商品 4.00", 850),
            ("车站-8\n商品 4.00\n-9", 400),
            ("-12", 1_200), ("小计：+15", 1_500),
            ("桌号\n-8\n4.00", 400),
            ("乘车路线 西站-8号线\n流水号 CD-2026.12\n实付 4.00", 400),
            ("¥12.00元/小时\n费率 3.00%\n里程 4.00km\n站-8", nil),
            ("排队号 A-8\n版本 v1.23\n2026.12.05 07:29:49", nil),
            ("¥8.00\n¥9.00", nil)
        ]
        for (input, expected) in examples {
            XCTAssertEqual(BuckMeLedgerService.parseQuickLogText(input).amountCents, expected, input)
        }
        for field in ["余额", "优惠", "优惠金额", "立减", "折扣", "原价", "手续费", "红包抵扣", "积分抵扣",
                      "卡号末四位", "卡号尾号", "订单号", "订单编号", "交易单号", "流水号", "商户单号",
                      "乘车路线", "路线", "车次", "班次", "座位号", "取餐号", "排队号", "桌号"] {
            XCTAssertEqual(BuckMeLedgerService.parseQuickLogText("\(field)：\n¥99.00\n4.00").amountCents, 400, field)
        }
        for unit in ["号", "线", "站", "路", "楼", "层", "栋", "室", "座", "期", "次", "天", "周", "月",
                     "年", "时", "分", "秒", "人", "件", "份", "杯", "个", "折", "%", "％", "公里", "米", "km"] {
            XCTAssertNil(BuckMeLedgerService.parseQuickLogText("实付 ¥18.50\(unit)\n-8\(unit)").amountCents, unit)
        }
        XCTAssertTrue(BuckMeLedgerService.parseQuickLogText("成都地铁").needsAI)
        XCTAssertFalse(BuckMeLedgerService.parseQuickLogText(" \n· ").needsAI)
    }

    func testStructuredShortcutRoundsToCentsAndRejectsInvalidAmounts() {
        XCTAssertEqual(QuickLogExpenseIntent.cents(from: 9.9), 990)
        XCTAssertEqual(QuickLogExpenseIntent.cents(from: 1.005), 101)
        for invalid in [0, -1, 0.001, .nan, .infinity, Double.greatestFiniteMagnitude] {
            XCTAssertNil(QuickLogExpenseIntent.cents(from: invalid))
        }
    }

    func testGeminiRequestUsesHeaderAuthenticationAndJSONOutput() throws {
        for model in GeminiModel.allCases {
            let key = "fixture-key"
            let raw = "商户 山间小店\n支付成功 ¥9.90"
            let request = try GeminiClassifier.buildRequest(apiKey: key, model: model, rawText: raw,
                                                           categories: [("coffee", "奶茶咖啡", "expense")])
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.absoluteString, "https://generativelanguage.googleapis.com/v1beta/models/\(model.rawValue):generateContent")
            XCTAssertNil(url.query)
            XCTAssertFalse(url.absoluteString.contains(key))
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), key)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertEqual(request.timeoutInterval, 3)
            let data = try XCTUnwrap(request.httpBody)
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(key))
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let config = try XCTUnwrap(body["generationConfig"] as? [String: Any])
            XCTAssertEqual(config["responseMimeType"] as? String, "application/json")
            XCTAssertEqual(config["temperature"] as? Double, 0.1)
            XCTAssertEqual(config["maxOutputTokens"] as? Int, 512)
            let content = try XCTUnwrap((body["contents"] as? [[String: Any]])?.first)
            XCTAssertEqual((content["parts"] as? [[String: String]])?.first?["text"], raw)
        }
        XCTAssertEqual(try GeminiClassifier.buildRequest(apiKey: "test", model: .flashLite, rawText: "",
                                                         categories: [], timeout: 8).timeoutInterval, 8)
    }

    func testGeminiAcceptsJSONAndFencesAndValidatesReceiptFields() throws {
        func parse(_ text: String) throws -> GeminiReceiptResult? {
            let data = try JSONSerialization.data(withJSONObject: ["candidates": [["content": ["parts": [["text": text]]]]]])
            return GeminiClassifier.parseResponse(data: data, allowedCategories: [("coffee", "expense"), ("salary", "income")])
        }
        let json = #"{"type":"income","amount_cents":850000,"category_id":"salary","merchant":"  工作室  "}"#
        let expected = GeminiReceiptResult(type: .income, amountCents: 850_000, categoryId: "salary", merchant: "工作室")
        for text in [json, " ```json\n\(json)\n``` ", "```\n\(json)\n```"] {
            XCTAssertEqual(try parse(text), expected)
        }
        let withThought = try JSONSerialization.data(withJSONObject: [
            "candidates": [["content": ["parts": [["thought": true, "text": "reasoning..."], ["text": json]]]]]
        ])
        XCTAssertEqual(GeminiClassifier.parseResponse(data: withThought,
                                                      allowedCategories: [("coffee", "expense"), ("salary", "income")]),
                       expected)
        let long = String(repeating: "店", count: 45)
        let unknown = try XCTUnwrap(parse(#"{"type":"expense","amount_cents":null,"category_id":"coffee","merchant":"\#(long)"}"#))
        XCTAssertNil(unknown.amountCents)
        XCTAssertEqual(unknown.merchant, String(long.prefix(40)))
        for cents in ["0", "-1", "100000000", "5.5", "true", "\"100\""] {
            XCTAssertNil(try parse(json.replacingOccurrences(of: "850000", with: cents)), cents)
        }
        for (from, to) in [("salary", "missing"), ("salary", "coffee"), ("income", "vault_in"),
                           ("income", "unknown"), ("\"amount_cents\":850000,", "")] {
            XCTAssertNil(try parse(json.replacingOccurrences(of: from, with: to)), to)
        }
        XCTAssertNil(try parse("识别失败"))
        XCTAssertNil(GeminiClassifier.parseResponse(data: Data(#"{"candidates":[]}"#.utf8), allowedCategories: []))
    }

    func testVisionRequestContainsJPEGAndUsesSelectedModelAndHeader() throws {
        let jpeg = Data([0xff, 0xd8, 0xff, 0xd9])
        let key = "synthetic-vision-key"
        let request = try GeminiClassifier.buildVisionRequest(apiKey: " \(key) ", model: .flashLite, jpegData: jpeg,
                                                              categories: [("fixture_food", "示例分类", "expense")])
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.path, "/v1beta/models/gemini-3.5-flash-lite:generateContent")
        XCTAssertNil(url.query)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), key)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.timeoutInterval, 18)
        let data = try XCTUnwrap(request.httpBody)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(key))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let instruction = try XCTUnwrap(body["systemInstruction"] as? [String: [[String: String]]])
        XCTAssertTrue(try XCTUnwrap(instruction["parts"]?.first?["text"]).contains("fixture_food"))
        let contents = try XCTUnwrap(body["contents"] as? [[String: Any]])
        XCTAssertEqual(contents.count, 1)
        let content = try XCTUnwrap(contents.first)
        XCTAssertEqual(content["role"] as? String, "user")
        let parts = try XCTUnwrap(content["parts"] as? [[String: Any]])
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(parts.first?["text"] as? String, "请识别这张付款/收款/账单截图中的所有有效交易记录。")
        XCTAssertEqual(parts.last?["inlineData"] as? [String: String],
                       ["mimeType": "image/jpeg", "data": jpeg.base64EncodedString()])
        let config = try XCTUnwrap(body["generationConfig"] as? [String: Any])
        XCTAssertEqual(config["responseMimeType"] as? String, "application/json")
        XCTAssertEqual(config["temperature"] as? Double, 0.1)
        XCTAssertEqual(config["maxOutputTokens"] as? Int, 2048)
        let alternate = try GeminiClassifier.buildVisionRequest(apiKey: key, model: .flash, jpegData: jpeg,
                                                                categories: [], timeout: 7)
        XCTAssertEqual(alternate.url?.lastPathComponent, "\(GeminiModel.flash.rawValue):generateContent")
        XCTAssertEqual(alternate.timeoutInterval, 7)
        XCTAssertThrowsError(try GeminiClassifier.buildVisionRequest(apiKey: " ", model: .flashLite,
                                                                     jpegData: jpeg, categories: []))
    }

    private func visionItems(_ text: String, thought: String? = nil,
                             allowed: [(id: String, kind: String)] = [("food", "expense"), ("pay", "income"),
                                                                     ("other_expense", "expense"), ("other_income", "income")])
        throws -> [GeminiVisionItem] {
        var parts: [[String: Any]] = []
        if let thought { parts.append(["thought": true, "text": thought]) }
        parts.append(["text": text])
        let data = try JSONSerialization.data(withJSONObject: ["candidates": [["content": ["parts": parts]]]])
        return GeminiClassifier.parseVisionResponse(data: data, allowedCategories: allowed)
    }

    func testVisionAcceptsSingleReceiptWrappedBillAndFencedArrayAndIgnoresThought() throws {
        let merchant = String(repeating: "店", count: 43)
        let row = #"{"type":"expense","amount_cents":1250,"category_id":"food","merchant":" \#(merchant) ","occurred_date":"2040-02-29"}"#
        let expected = GeminiVisionItem(type: .expense, amountCents: 1250, categoryId: "food",
                                        merchant: String(merchant.prefix(40)), occurredDate: "2040-02-29")
        for payload in [row, "{\"items\":[\(row)]}", " ```json\n[\(row)]\n``` "] {
            XCTAssertEqual(try visionItems(payload, thought: "{\"items\":[]}"), [expected])
        }
        XCTAssertEqual(expected.id, "expense|1250|food|\(expected.merchant)|2040-02-29")
        XCTAssertTrue(try visionItems("", thought: row).isEmpty)
    }

    func testVisionKeepsValidBillRowsAndUsesOnlySameDirectionFallbacks() throws {
        let bill = """
        [
          {"type":"expense","amount_cents":1,"category_id":"pay","merchant":"示例甲","occurred_date":"2040-2-9"},
          {"type":"income","amount_cents":99999999,"category_id":"missing","merchant":"示例乙","occurred_date":"2040-02-30"},
          {"type":"income","amount_cents":250,"category_id":"pay","merchant":"示例丙"},
          {"type":"expense","amount_cents":500,"category_id":"food","merchant":"","occurred_date":null},
          {"type":"income","amount_cents":800,"category_id":"pay","merchant":"","occurred_date":42}
        ]
        """
        let expected = [
            GeminiVisionItem(type: .expense, amountCents: 1, categoryId: "other_expense", merchant: "示例甲"),
            GeminiVisionItem(type: .income, amountCents: 99_999_999, categoryId: "other_income", merchant: "示例乙"),
            GeminiVisionItem(type: .income, amountCents: 250, categoryId: "pay", merchant: "示例丙"),
            GeminiVisionItem(type: .expense, amountCents: 500, categoryId: "food", merchant: ""),
            GeminiVisionItem(type: .income, amountCents: 800, categoryId: "pay", merchant: "")
        ]
        XCTAssertEqual(try visionItems(bill), expected)
        XCTAssertEqual(try visionItems(bill, allowed: [("pay", "income"), ("food", "expense"), ("other_income", "expense")]),
                       Array(expected.suffix(3)))
    }

    func testVisionRejectsMalformedRowsAndCapsTheFirstTwentyValidAmounts() throws {
        func row(_ amount: String, _ type: String = "expense") -> String {
            #"{"type":"\#(type)","amount_cents":\#(amount),"category_id":"food","merchant":""}"#
        }
        var rows = ["null", "{}", row("1", "vault_in"), row("1", "unknown")]
        rows += ["0", "-1", "100000000", "1.5", "true", "\"100\"", "null"].map { row($0) }
        rows += (1...22).map { row(String($0)) }
        let bill = "{\"items\":[\(rows.joined(separator: ","))]}"
        XCTAssertEqual(try visionItems(bill).map(\.amountCents), (1...20).map { Int64($0) })
        XCTAssertTrue(try visionItems("invalid").isEmpty)
        XCTAssertTrue(GeminiClassifier.parseVisionResponse(data: Data("{}".utf8), allowedCategories: []).isEmpty)
    }

    func testEditableAmountsRejectFractionsOfACentAndKeepZeroBudget() {
        XCTAssertEqual(LedgerAmount.cents(".09"), 9)
        XCTAssertEqual(LedgerAmount.cents(" 3000.50 "), 300_050)
        XCTAssertEqual(LedgerAmount.cents("0", allowZero: true), 0)
        for invalid in ["0", ".", "-1", "1.234", "1.2.3", "999999999999999999999"] {
            XCTAssertNil(LedgerAmount.cents(invalid))
        }
        XCTAssertEqual(LedgerAmount.cents(LedgerAmount.editableYuan(LedgerAmount.maximum)), LedgerAmount.maximum)
        XCTAssertNil(LedgerAmount.cents(LedgerAmount.editableYuan(LedgerAmount.maximum + 1)))
        XCTAssertNil(LedgerAmount.cents(LedgerAmount.editableYuan(.max)))
    }

    func testBudgetWarningStartsAtEightyPercentAndCrossesOnTheNextCent() {
        let budget: Int64 = 300_000
        let safe = BuckMeLedgerService.riskProfile(monthExpenseCents: 239_999, budgetCents: budget)
        XCTAssertEqual(safe.title, "手头还宽裕")
        XCTAssertEqual(safe.mood, .hopeful)
        XCTAssertFalse(safe.isOverBudget)
        for spent in [Int64(240_000), budget] {
            let near = BuckMeLedgerService.riskProfile(monthExpenseCents: spent, budgetCents: budget)
            XCTAssertEqual(near.title, "快见底了")
            XCTAssertEqual(near.mood, .glum)
            XCTAssertFalse(near.isOverBudget)
        }
        let over = BuckMeLedgerService.riskProfile(monthExpenseCents: budget + 1, budgetCents: budget)
        XCTAssertEqual(over.title, "本月已爆仓")
        XCTAssertEqual(over.mood, .shocked)
        XCTAssertTrue(over.isOverBudget)
    }

    @MainActor
    func testVaultBalanceCountsOnlyLiveTransfers() {
        let deposit = row(.vaultIn, 50_000)
        let withdrawal = row(.vaultOut, 12_500)
        let deleted = row(.vaultIn, 30_000)
        deleted.deletedAt = .now
        let rows = [deposit, withdrawal, deleted, row(.expense, 1_500), row(.income, 80_000)]
        XCTAssertEqual(BuckMeLedgerService.macFundBalanceCents(from: rows, remoteBaseCents: nil), 37_500)
        XCTAssertEqual(BuckMeLedgerService.milestones().map(\.cents), [100_000, 500_000, 1_500_000, 2_500_000])
    }

    @MainActor
    func testCheckingExcludesAllocatedTutoringAndCountsMirroredIncomeOnce() {
        var rows = [row(.expense, 1_000), row(.income, 5_000), row(.vaultIn, 2_000), row(.vaultOut, 500)]
        func balance() -> Int64 { LedgerBook.checkingBalance(in: rows, tutoringEarned: 20_000, tutoringAllocated: 8_000) }
        XCTAssertEqual(balance(), 14_500)
        let session = row(.income, 20_000, synced: true)
        session.sourceRaw = "vessel_tutoring"
        rows.append(session)
        XCTAssertEqual(balance(), 14_500)
        rows[0].deletedAt = .now
        XCTAssertEqual(balance(), 15_500)
    }

    @MainActor
    func testRemoteVaultAddsOnlyPendingChangesIncludingEditsAndTombstones() {
        let acknowledged = row(.vaultIn, 10_000, synced: true)
        let rows = [acknowledged, row(.vaultIn, 30_000), row(.vaultOut, 2_500)]
        func balance() -> Int64 { BuckMeLedgerService.macFundBalanceCents(from: rows, remoteBaseCents: 100_000) }
        XCTAssertEqual(balance(), 127_500)
        acknowledged.amountCents = 7_000
        acknowledged.needsSync = true
        XCTAssertEqual(balance(), 124_500)
        acknowledged.deletedAt = .now
        XCTAssertEqual(balance(), 117_500)
    }

    @MainActor
    func testOfflineStorePreservesCategoryEditsAndVaultTombstonesAfterRefetch() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let store = try ModelContainer(for: BuckMeCategory.self, BuckMeTransaction.self, configurations: config)
        let context = ModelContext(store)
        BuckMeLedgerService.seedDefaultCategoriesIfNeeded(in: context)
        let seeded = try context.fetch(FetchDescriptor<BuckMeCategory>())
        let coffee = try XCTUnwrap(seeded.first { $0.id == "coffee" })
        coffee.name = "早上的咖啡"
        coffee.isArchived = true
        coffee.updatedAt = .now
        let deposit = row(.vaultIn, 30_000)
        let withdrawal = row(.vaultOut, 10_000)
        withdrawal.deletedAt = .now
        context.insert(deposit)
        context.insert(withdrawal)
        try context.save()

        let reopened = ModelContext(store)
        BuckMeLedgerService.seedDefaultCategoriesIfNeeded(in: reopened)
        let categories = try reopened.fetch(FetchDescriptor<BuckMeCategory>())
        XCTAssertEqual(categories.count, seeded.count)
        let archived = try XCTUnwrap(categories.first { $0.id == "coffee" })
        XCTAssertTrue(archived.isArchived)
        XCTAssertEqual(archived.name, "早上的咖啡")
        let rows = try reopened.fetch(FetchDescriptor<BuckMeTransaction>())
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy(\.needsSync))
        XCTAssertEqual(BuckMeLedgerService.macFundBalanceCents(from: rows, remoteBaseCents: nil), 30_000)
    }

    @MainActor
    func testCSVEscapesQuotesCommasAndNewlinesAndKeepsIntegerCents() {
        let meal = row(.expense, 1_850)
        meal.note = "晚饭,两份\"小辣\"\n打包"
        let category = BuckMeCategory(id: "food", name: "餐饮", icon: "fork.knife", kindRaw: "expense")
        let csv = BuckMeLedgerService.exportCSV(transactions: [meal], categories: [category])
        XCTAssertTrue(csv.hasPrefix("id,type,amount_cents,category_id,category_name,note,"))
        XCTAssertTrue(csv.contains("\"\(meal.id)\",\"expense\",\"1850\",\"food\",\"餐饮\""))
        XCTAssertTrue(csv.contains("\"晚饭,两份\"\"小辣\"\"\n打包\""))
    }

    @MainActor
    func testSeedsCreateEightIncomeCategoriesAndMigrateOnlyUntouchedDefaults() throws {
        let epoch = Date(timeIntervalSince1970: 0)
        let store = try ModelContainer(for: BuckMeCategory.self, BuckMeTransaction.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(store)
        let legacy = BuckMeCategory(id: "tutoring_income", name: "家教收入", icon: "graduationcap.fill",
                                    kindRaw: "income", colorHex: "#1F8A5B", sortOrder: 12, updatedAt: epoch)
        context.insert(legacy)
        BuckMeLedgerService.seedDefaultCategoriesIfNeeded(in: context)
        let rows = try context.fetch(FetchDescriptor<BuckMeCategory>())
        XCTAssertEqual(rows.filter { $0.kindRaw == "expense" }.count, 12)
        XCTAssertEqual(rows.filter { $0.kindRaw == "vault" }.count, 1)
        let income = rows.filter { $0.kindRaw == "income" }.sorted { $0.sortOrder < $1.sortOrder }
        XCTAssertEqual(income.map(\.id), ["salary", "tutoring_income", "bonus", "refund", "invest",
                                         "redpacket", "secondhand", "other_income"])
        XCTAssertEqual(income.map(\.sortOrder), Array(12...19))
        XCTAssertTrue(rows.allSatisfy { $0.updatedAt == epoch })
        XCTAssertEqual(legacy.name, "兼职收入")
        XCTAssertEqual(legacy.icon, "briefcase.fill")
        XCTAssertEqual(legacy.colorHex, "#2B9348")

        // A migrated or synced device can already have every ID and still need the legacy sort orders fixed.
        let other = try XCTUnwrap(income.last)
        let vault = try XCTUnwrap(rows.first { $0.id == "vault_transfer" })
        other.sortOrder = 13
        vault.sortOrder = 14
        legacy.name = "我的私教"
        legacy.icon = "star"
        legacy.colorHex = "#123456"
        legacy.sortOrder = 2
        legacy.isArchived = true
        legacy.updatedAt = Date()
        let editedAt = legacy.updatedAt
        try context.save()
        let reopened = ModelContext(store)
        BuckMeLedgerService.seedDefaultCategoriesIfNeeded(in: reopened)
        BuckMeLedgerService.seedDefaultCategoriesIfNeeded(in: reopened)
        let saved = try reopened.fetch(FetchDescriptor<BuckMeCategory>())
        XCTAssertEqual(saved.count, 21)
        XCTAssertEqual(saved.first { $0.id == other.id }?.sortOrder, 19)
        XCTAssertEqual(saved.first { $0.id == vault.id }?.sortOrder, 20)
        let edited = try XCTUnwrap(saved.first { $0.id == legacy.id })
        XCTAssertEqual(edited.name, "我的私教")
        XCTAssertEqual(edited.icon, "star")
        XCTAssertEqual(edited.colorHex, "#123456")
        XCTAssertEqual(edited.sortOrder, 2)
        XCTAssertTrue(edited.isArchived)
        XCTAssertEqual(edited.updatedAt, editedAt)
    }

    @MainActor
    func testJSONBackupRetainsCategoryBudgetAndDeletionTimestamp() throws {
        let deleted = row(.expense, 990)
        deleted.deletedAt = Date(timeIntervalSince1970: 1_000)
        deleted.note = "晚饭后打包"
        let category = BuckMeCategory(id: "food", name: "餐饮", icon: "fork.knife", kindRaw: "expense", isArchived: true)
        let data = try BuckMeLedgerService.exportJSON(transactions: [deleted], categories: [category], budgetCents: 300_000)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(root["monthly_budget_cents"] as? Int, 300_000)
        let tx = try XCTUnwrap((root["transactions"] as? [[String: Any]])?.first)
        XCTAssertEqual(tx["id"] as? String, deleted.id)
        XCTAssertEqual(tx["amount_cents"] as? Int, 990)
        XCTAssertEqual(tx["category_id"] as? String, "food")
        XCTAssertEqual(tx["note"] as? String, deleted.note)
        XCTAssertNotNil(tx["deleted_at"] as? String)
        let cat = try XCTUnwrap((root["categories"] as? [[String: Any]])?.first)
        XCTAssertEqual(cat["id"] as? String, "food")
        XCTAssertEqual(cat["is_archived"] as? Bool, true)
    }

    func testYuanFormattingRetainsSignAndBothFractionDigits() {
        XCTAssertEqual(CurrencyFormat.yuan(1_850), "¥18.50")
        XCTAssertEqual(CurrencyFormat.yuan(-990, signed: true), "-¥9.90")
        XCTAssertEqual(CurrencyFormat.yuan(30_000, signed: true), "+¥300.00")
        XCTAssertEqual(CurrencyFormat.yuan(0, signed: true), "¥0.00")
        XCTAssertEqual(CurrencyFormat.yuan(1), "¥0.01")
        XCTAssertEqual(CurrencyFormat.yuan(.min), "-¥92233720368547758.08")
    }

    func testGroupedYuanKeepsExactCentsAndGroupsWholeYuan() {
        XCTAssertEqual(CurrencyFormat.groupedYuan(1), "¥0.01")
        XCTAssertEqual(CurrencyFormat.groupedYuan(99_999), "¥999.99")
        XCTAssertEqual(CurrencyFormat.groupedYuan(100_000), "¥1,000.00")
        XCTAssertEqual(CurrencyFormat.groupedYuan(1_180_000), "¥11,800.00")
        XCTAssertEqual(CurrencyFormat.groupedYuan(-168_290), "-¥1,682.90")
        XCTAssertEqual(CurrencyFormat.groupedYuan(30_000, signed: true), "+¥300.00")
        XCTAssertEqual(CurrencyFormat.groupedYuan(-1, signed: true), "-¥0.01")
        XCTAssertEqual(CurrencyFormat.groupedYuan(0, signed: true), "¥0.00")
        XCTAssertEqual(CurrencyFormat.groupedYuan(.min), "-¥92,233,720,368,547,758.08")
        XCTAssertEqual(CurrencyFormat.groupedYuan(.max), "¥92,233,720,368,547,758.07")
    }

    func testSoundPadsHaveDistinctSymbolsAndMatchingMascotMoods() {
        let symbols = BuckMeCue.allCases.map(\.symbolName)
        XCTAssertTrue(symbols.allSatisfy { !$0.isEmpty })
        XCTAssertEqual(Set(symbols).count, BuckMeCue.allCases.count)
        let expected: [BuckMeCue: BuckMeMood] = [
            .keypadTick: .hopeful, .keypadBack: .hopeful, .categoryDetent: .hopeful,
            .expenseConfirm: .hopeful, .incomeConfirm: .proud, .vaultPourStart: .hopeful,
            .vaultLockSnap: .proud, .budgetWall: .shocked, .lockWarnTick: .crying,
            .undoSnap: .glum, .milestoneBurst: .celebrating
        ]
        XCTAssertEqual(expected.count, BuckMeCue.allCases.count)
        for cue in BuckMeCue.allCases { XCTAssertEqual(cue.mascotMood, expected[cue]) }
        XCTAssertEqual(Set(BuckMeCue.allCases.map(\.mascotMood)), Set(BuckMeMood.allCases))
    }

    func testVendingMachinePayLaterAndNewCategoriesClassifyProperly() {
        MerchantCategoryMemory.clear()
        let vending = "微信支付分\n自选式自动售货柜（先购后付）\n扣费金额：¥6.50\n商品名称：东方树叶"
        let r1 = BuckMeLedgerService.parseQuickLogText(vending)
        XCTAssertEqual(r1.amountCents, 650)
        XCTAssertEqual(r1.categoryId, "snacks")

        let sub = "Apple.com/bill\n实付金额：¥21.00\n商品说明：iCloud+ 200GB 订阅"
        let r2 = BuckMeLedgerService.parseQuickLogText(sub)
        XCTAssertEqual(r2.amountCents, 2_100)
        XCTAssertEqual(r2.categoryId, "digital")

        let gift = "微信支付\n收款方：花店鲜花\n实付金额：¥128.00"
        let r3 = BuckMeLedgerService.parseQuickLogText(gift)
        XCTAssertEqual(r3.amountCents, 12_800)
        XCTAssertEqual(r3.categoryId, "social")
    }

    func testMerchantCategoryMemoryOverridesDefaultClassifier() {
        MerchantCategoryMemory.clear()
        defer { MerchantCategoryMemory.clear() }
        MerchantCategoryMemory.learn(merchantOrNote: "写字楼丰e足食货柜", categoryId: "food")
        let receipt = "微信支付\n扣费商户：写字楼丰e足食货柜\n扣费金额：¥12.00"
        let parsed = BuckMeLedgerService.parseQuickLogText(receipt)
        XCTAssertEqual(parsed.amountCents, 1_200)
        XCTAssertEqual(parsed.categoryId, "food")
    }

    func testSameMerchantCanBeRememberedForIncomeAndExpense() {
        MerchantCategoryMemory.clear()
        defer { MerchantCategoryMemory.clear() }
        let shop = "青杉工作室"
        MerchantCategoryMemory.learn(merchantOrNote: shop, categoryId: "study")
        MerchantCategoryMemory.learn(merchantOrNote: shop, categoryId: "tutoring_income")
        for (status, category) in [("收款成功", "tutoring_income"), ("支付成功", "study")] {
            let result = BuckMeLedgerService.parseQuickLogText("\(status) ¥10.00\n商户：\(shop)")
            XCTAssertEqual(result.categoryId, category)
            XCTAssertFalse(result.needsAI)
        }
        XCTAssertEqual(MerchantCategoryMemory.count, 1)
    }

    func testCustomVaultGoalGeneratesOrderedMilestonesEndingAtTarget() {
        let def = BuckMeLedgerService.milestones(goalCents: 2_500_000)
        XCTAssertEqual(def.map(\.cents), [100_000, 500_000, 1_500_000, 2_500_000])

        let custom = BuckMeLedgerService.milestones(goalCents: 1_000_000)
        XCTAssertEqual(custom.last?.cents, 1_000_000)
        XCTAssertTrue(custom.count >= 2 && custom.count <= 4)
        for i in 1..<custom.count { XCTAssertGreaterThan(custom[i].cents, custom[i - 1].cents) }
    }

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0, in calendar: Calendar? = nil) -> Date {
        (calendar ?? utc).date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func rule(_ cadence: RecurringCadence, from start: Date) -> RecurringRule {
        RecurringRule(id: "rent0001", title: "房租", typeRaw: "expense", amountCents: 5400,
                      categoryId: "daily", cadence: cadence, startDate: start)
    }

    func testSafeToSpendCountsTodayAndDividesRemainingWholeCents() {
        let pace = BuckMeLedgerService.safeToSpend(monthExpenseCents: 8_999, budgetCents: 30_000,
                                                  now: date(2040, 4, 10, hour: 18), calendar: utc)
        XCTAssertEqual(pace.totalDaysInCycle, 30)
        XCTAssertEqual(pace.daysElapsed, 10)
        XCTAssertEqual(pace.daysRemaining, 21)
        XCTAssertEqual(pace.remainingBudgetCents, 21_001)
        XCTAssertEqual(pace.dailySafeCents, 1_000)
        XCTAssertEqual(pace.timeProgress, 1.0 / 3.0, accuracy: 0.000001)
        XCTAssertEqual(pace.budgetProgress, 8_999.0 / 30_000.0, accuracy: 0.000001)
        XCTAssertEqual(pace.pacingLabel, "节奏稳健")
        XCTAssertFalse(pace.isAheadOfPace)
    }

    func testSafeToSpendCustomCycleIncludesLeapDayAndResetsOnTheFifteenth() {
        func pace(_ month: Int, _ day: Int) -> SafeToSpendSummary {
            BuckMeLedgerService.safeToSpend(monthExpenseCents: 1_000, budgetCents: 29_000,
                                            now: date(2040, month, day), cycleStartDay: 15, calendar: utc)
        }
        let middle = pace(3, 1)
        XCTAssertEqual(middle.totalDaysInCycle, 29)
        XCTAssertEqual(middle.daysElapsed, 16)
        XCTAssertEqual(middle.daysRemaining, 14)
        XCTAssertEqual(middle.dailySafeCents, 2_000)
        XCTAssertEqual(pace(3, 14).daysRemaining, 1)
        XCTAssertEqual(pace(3, 14).timeProgress, 1)
        XCTAssertEqual(pace(3, 15).daysElapsed, 1)
        XCTAssertEqual(pace(3, 15).daysRemaining, 31)
    }

    func testSafeToSpendDistinguishesFastPaceOverBudgetAndUnsetBudget() {
        func pace(_ spent: Int64, budget: Int64 = 10_000) -> SafeToSpendSummary {
            BuckMeLedgerService.safeToSpend(monthExpenseCents: spent, budgetCents: budget,
                                            now: date(2040, 4, 15), calendar: utc)
        }
        XCTAssertFalse(pace(6_200).isAheadOfPace) // Exactly 12 percentage points ahead.
        let fast = pace(6_201)
        XCTAssertTrue(fast.isAheadOfPace)
        XCTAssertEqual(fast.pacingLabel, "花销偏快")
        let over = pace(10_001)
        XCTAssertEqual(over.remainingBudgetCents, -1)
        XCTAssertEqual(over.dailySafeCents, 0)
        XCTAssertTrue(over.isAheadOfPace)
        XCTAssertEqual(over.pacingLabel, "已超预算")
        for budget: Int64 in [0, -1] {
            let unset = pace(1_000, budget: budget)
            XCTAssertEqual(unset.remainingBudgetCents, 0)
            XCTAssertEqual(unset.dailySafeCents, 0)
            XCTAssertEqual(unset.budgetProgress, 0)
            XCTAssertEqual(unset.daysRemaining, 16)
            XCTAssertEqual(unset.pacingLabel, "未设预算")
            XCTAssertFalse(unset.isAheadOfPace)
        }
    }

    @MainActor
    func testFrequentTemplatesRankByCountThenRecencyAndKeepDirectionsSeparate() {
        let food = BuckMeCategory(id: "food", name: "示例餐饮", icon: "fork.knife", kindRaw: "expense", colorHex: "#778899")
        let ride = BuckMeCategory(id: "ride", name: "示例交通", icon: "tram", kindRaw: "expense")
        let pay = BuckMeCategory(id: "pay", name: "示例收入", icon: "banknote", kindRaw: "income")
        let archived = BuckMeCategory(id: "old", name: "旧分类", icon: "archivebox", kindRaw: "expense", isArchived: true)
        let categories = [food, ride, pay, archived]
        let now = date(2040, 4, 25)
        func entry(_ id: String, _ note: String, _ day: Int, cents: Int64 = 100, type: BuckMeTxType = .expense) -> BuckMeTransaction {
            BuckMeTransaction(typeRaw: type.rawValue, amountCents: cents, categoryId: id,
                              note: note, occurredAt: date(2040, 4, day))
        }
        let deleted = entry("food", "Tea", 24)
        deleted.deletedAt = now
        let rows = [entry("ride", "Tea", 20), entry("food", "tea", 11), entry("food", " TEA\n", 12),
                    entry("food", " Tea ", 13, cents: 375), entry("ride", "Tea", 19), entry("food", "Lunch", 12),
                    entry("food", "Lunch", 18), entry("food", " \n", 23), entry("food", "Snack", 17),
                    entry("old", "已归档", 24), entry("pay", "方向不符", 24), entry("unknown", "缺少分类", 24),
                    entry("pay", "示例收入", 24, type: .income), entry("food", "Tea", 26), deleted]
        let templates = BuckMeLedgerService.frequentTemplates(from: rows, categories: categories, type: .expense, now: now)
        XCTAssertEqual(templates.map(\.categoryId), ["food", "ride", "food", "food"])
        XCTAssertEqual(templates.map(\.note), ["Tea", "Tea", "Lunch", ""])
        XCTAssertEqual(templates.map(\.count), [3, 2, 2, 1])
        XCTAssertEqual(Set(templates.map(\.id)).count, 4)
        XCTAssertEqual(templates.first?.typicalCents, 375)
        XCTAssertEqual(templates.first?.categoryName, food.name)
        XCTAssertEqual(templates.first?.icon, food.icon)
        XCTAssertEqual(templates.first?.colorHex, food.colorHex)
        let income = BuckMeLedgerService.frequentTemplates(from: rows, categories: categories, type: .income, now: now)
        XCTAssertEqual(income.map(\.type), [.income])
        XCTAssertEqual(income.map(\.categoryId), ["pay"])
        XCTAssertEqual(BuckMeLedgerService.frequentTemplates(from: Array(rows.reversed()), categories: categories,
                                                             type: .expense, now: now, limit: 2), Array(templates.prefix(2)))
    }

    @MainActor
    func testFrequentTemplatesFallBackOnlyWhenFewerThanTwoEligibleRecentRowsExist() {
        let category = BuckMeCategory(id: "food", name: "餐饮", icon: "fork.knife", kindRaw: "expense")
        let now = date(2040, 4, 20, hour: 12)
        let cutoff = Calendar.current.date(byAdding: .day, value: -45, to: now)!
        let old = row(.expense, 60)
        old.occurredAt = cutoff.addingTimeInterval(-1)
        let boundary = row(.expense, 70)
        boundary.occurredAt = cutoff
        let today = row(.expense, 80)
        today.occurredAt = now
        today.deletedAt = now
        let rows = [old, boundary, today]
        func templates(limit: Int = 4) -> [QuickLogTemplate] {
            BuckMeLedgerService.frequentTemplates(from: rows, categories: [category], type: .expense, now: now, limit: limit)
        }
        XCTAssertEqual(templates().map(\.count), [2])
        XCTAssertEqual(templates().first?.typicalCents, 70)
        today.deletedAt = nil
        XCTAssertEqual(templates().map(\.count), [2])
        XCTAssertEqual(templates().first?.typicalCents, 80)
        XCTAssertTrue(templates(limit: 0).isEmpty)
    }

    @MainActor
    func testLedgerCSVExportsLiveRowsNewestFirstWithBOMTimeZoneEscapesAndSigns() {
        let base = date(2040, 2, 2, hour: 20)
        let category = BuckMeCategory(id: "food", name: "示例,餐饮", icon: "fork.knife", kindRaw: "expense")
        let expense = row(.expense, 1250)
        expense.occurredAt = base
        expense.note = "含,逗号和\"引号\"\r\n第二行"
        let income = row(.income, 18_000)
        income.occurredAt = base.addingTimeInterval(60)
        let deposit = row(.vaultIn, 105)
        deposit.occurredAt = base.addingTimeInterval(120)
        let withdrawal = row(.vaultOut, 9)
        withdrawal.occurredAt = base.addingTimeInterval(180)
        let deleted = row(.expense, 1)
        deleted.deletedAt = base
        let csv = LedgerCSVExporter.export(transactions: [income, deleted, expense, withdrawal, deposit],
                                           categories: [category], timeZone: TimeZone(secondsFromGMT: 8 * 3600)!)
        XCTAssertEqual(Array(csv.utf8.prefix(3)), [0xEF, 0xBB, 0xBF])
        let expected = ["\u{FEFF}日期,时间,类型,分类,金额(元),备注,来源",
                        "2040-02-03,04:03:00,金库取出,vault_transfer,+0.09,,manual",
                        "2040-02-03,04:02:00,金库存入,vault_transfer,-1.05,,manual",
                        "2040-02-03,04:01:00,收入,other_income,+180.00,,manual",
                        "2040-02-03,04:00:00,支出,\"示例,餐饮\",-12.50,\"含,逗号和\"\"引号\"\"\r\n第二行\",manual"]
        XCTAssertEqual(csv, expected.joined(separator: "\r\n") + "\r\n")
    }

    func testWidgetSafeToSpendUsesTheSameCalendarForRolloverAndReadsLegacySnapshots() throws {
        var east = utc
        east.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let updated = date(2040, 2, 14, hour: 12)
        let check = date(2040, 2, 14, hour: 17)
        let snapshot = BuckMeWidgetSnapshot(todayExpenseCents: 800, monthExpenseCents: 900, budgetCents: 29_000,
                                           macFundCents: 0, cycleStartDay: 15, moodRaw: "hopeful", updatedAt: updated)
        XCTAssertEqual(snapshot.safeToSpend(on: check, calendar: utc).remainingBudgetCents, 28_100)
        let rollover = snapshot.safeToSpend(on: check, calendar: east)
        XCTAssertEqual(rollover.remainingBudgetCents, 29_000)
        XCTAssertEqual(rollover.daysElapsed, 1)
        XCTAssertEqual(rollover.dailySafeCents, 1_000)

        let legacy = try JSONSerialization.data(withJSONObject: [
            "todayExpenseCents": 800, "monthExpenseCents": 900, "budgetCents": 29_000, "macFundCents": 0,
            "moodRaw": "hopeful", "updatedAt": updated.timeIntervalSinceReferenceDate
        ])
        let decoded = try JSONDecoder().decode(BuckMeWidgetSnapshot.self, from: legacy)
        XCTAssertEqual(decoded.cycleStartDay, 1)
        XCTAssertEqual(decoded.safeToSpend(on: check, calendar: east),
                       BuckMeLedgerService.safeToSpend(monthExpenseCents: 900, budgetCents: 29_000, now: check, calendar: east))
    }

    func testNaturalBillingCycleMatchesCalendarMonth() {
        let anchor = date(2026, 12, 15, hour: 16)
        let cycle = BillingCycle.interval(containing: anchor, startDay: 1, calendar: utc)
        XCTAssertEqual(cycle, utc.dateInterval(of: .month, for: anchor))
        XCTAssertEqual(BillingCycle.title(for: cycle, startDay: 1, calendar: utc), "2026年12月")
        XCTAssertEqual(BillingCycle.days(in: cycle, calendar: utc).count, 31)
        XCTAssertEqual(BillingCycle.clampedStartDay(-1), 1)
        XCTAssertEqual(BillingCycle.clampedStartDay(31), 28)
    }

    func testCustomBillingCycleBoundariesAndYearShift() {
        let before = BillingCycle.interval(containing: date(2026, 12, 14, hour: 23), startDay: 15, calendar: utc)
        XCTAssertEqual(before.start, date(2026, 11, 15))
        XCTAssertEqual(before.end, date(2026, 12, 15))
        XCTAssertEqual(BillingCycle.title(for: before, startDay: 15, calendar: utc), "11/15 – 12/14")
        XCTAssertTrue(BillingCycle.contains(before.start, in: before))
        XCTAssertFalse(BillingCycle.contains(before.end, in: before))
        let after = BillingCycle.interval(containing: before.end, startDay: 15, calendar: utc)
        XCTAssertEqual(after.end, date(2027, 1, 15))
        XCTAssertEqual(BillingCycle.interval(containing: date(2027, 1, 1), startDay: 15, calendar: utc), after)
        XCTAssertEqual(BillingCycle.shift(before.end, byCycles: 1, startDay: 15, calendar: utc), after.end)
        XCTAssertEqual(BillingCycle.shift(after.end, byCycles: -1, startDay: 15, calendar: utc), after.start)
    }

    func testCycleDaysIncludeLeapDayAndStayAtLocalMidnightAcrossDST() {
        var local = utc
        local.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        for (year, count) in [(2023, 28), (2024, 29)] {
            let cycle = BillingCycle.interval(containing: date(year, 3, 1, in: local), startDay: 15, calendar: local)
            let days = BillingCycle.days(in: cycle, calendar: local)
            XCTAssertEqual(days.count, count)
            XCTAssertEqual(days.first, date(year, 2, 15, in: local))
            XCTAssertEqual(days.last, date(year, 3, 14, in: local))
            XCTAssertEqual(days, days.sorted())
            XCTAssertTrue(days.allSatisfy { $0 == local.startOfDay(for: $0) })
            if year == 2024 { XCTAssertTrue(days.contains(date(2024, 2, 29, in: local))) }
        }
    }

    func testMonthlyRecurrenceClampsAtShortMonthEnd() {
        for (year, februaryEnd) in [(2023, 28), (2024, 29)] {
            let rent = rule(.monthly(day: 31), from: date(year, 2, 1))
            let due = RecurringEngine.dueOccurrences(for: rent, upTo: date(year, 4, 30), calendar: utc)
            XCTAssertEqual(due.map(\.key), ["\(year)-02-\(februaryEnd)", "\(year)-03-31", "\(year)-04-30"])
            XCTAssertEqual(due.map(\.date), [date(year, 2, februaryEnd), date(year, 3, 31), date(year, 4, 30)])
        }
        XCTAssertEqual(RecurringCadence.monthly(day: 40).clamped, .monthly(day: 31))
        XCTAssertEqual(RecurringCadence.monthly(day: 0).clamped, .monthly(day: 1))
    }

    func testWeeklyRecurrenceUsesLocalWeekdayAndInclusiveStart() {
        var local = utc
        local.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        var weekly = rule(.weekly(weekday: 2), from: date(2026, 11, 30, hour: 18, in: local))
        let now = date(2026, 12, 14, in: local)
        func keys() -> [String] {
            RecurringEngine.dueOccurrences(for: weekly, upTo: now, calendar: local).map(\.key)
        }
        XCTAssertEqual(keys(), ["2026-11-30", "2026-12-07", "2026-12-14"])
        weekly.lastAppliedKey = "2026-12-07"
        XCTAssertEqual(keys(), ["2026-12-14"])
        weekly.isEnabled = false
        XCTAssertTrue(keys().isEmpty)
        XCTAssertEqual(RecurringCadence.weekly(weekday: 0).clamped, .weekly(weekday: 1))
        XCTAssertEqual(RecurringCadence.weekly(weekday: 8).clamped, .weekly(weekday: 7))
    }

    func testRecurrenceOnlyLooksBackNinetyCalendarDaysIncludingToday() {
        let now = date(2026, 12, 31, hour: 12)
        let first = utc.date(byAdding: .day, value: -89, to: utc.startOfDay(for: now))!
        let old = date(2020, 1, 1)
        var dates: [Date] = []
        for weekday in 1...7 {
            let weekly = rule(.weekly(weekday: weekday), from: old)
            dates += RecurringEngine.dueOccurrences(for: weekly, upTo: now, calendar: utc).map(\.date)
        }
        XCTAssertEqual(dates.count, 90)
        XCTAssertEqual(Set(dates).count, 90)
        XCTAssertEqual(dates.min(), first)
        XCTAssertEqual(dates.max(), utc.startOfDay(for: now))
        let future = rule(.monthly(day: 1), from: date(2027, 1, 1))
        XCTAssertTrue(RecurringEngine.dueOccurrences(for: future, upTo: now, calendar: utc).isEmpty)
    }

    @MainActor
    func testRecurringBatchUsesManualSourceAndNeverRevivesTombstones() throws {
        let store = try ModelContainer(for: BuckMeCategory.self, BuckMeTransaction.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(store)
        let start = date(2026, 12, 1)
        let rent = rule(.weekly(weekday: 3), from: start)
        var rules = [rent]
        let firstID = RecurringEngine.transactionID(ruleID: rent.id, dateKey: "2026-12-01")
        XCTAssertEqual(firstID, "rec-rent0001-2026-12-01")
        XCTAssertEqual(RecurringEngine.applyDueRules(rules: &rules, in: context, now: start, calendar: utc), 1)
        let first = try XCTUnwrap(context.fetch(FetchDescriptor<BuckMeTransaction>()).first)
        XCTAssertEqual(first.id, firstID)
        XCTAssertEqual(first.sourceRaw, "manual")
        XCTAssertEqual(first.note, rent.title)
        XCTAssertEqual(first.amountCents, rent.amountCents)
        XCTAssertTrue(first.needsSync)
        first.deletedAt = date(2026, 12, 2)
        first.updatedAt = first.deletedAt!
        try context.save()

        let reopened = ModelContext(store)
        rules = [rent] // Simulate a stale rules checkpoint after the ledger was saved.
        let next = date(2026, 12, 8)
        XCTAssertEqual(RecurringEngine.applyDueRules(rules: &rules, in: reopened, now: next, calendar: utc), 1)
        XCTAssertEqual(rules[0].lastAppliedKey, "2026-12-08")
        XCTAssertEqual(RecurringEngine.applyDueRules(rules: &rules, in: reopened, now: next, calendar: utc), 0)
        let rows = try reopened.fetch(FetchDescriptor<BuckMeTransaction>())
        XCTAssertEqual(rows.count, 2)
        XCTAssertNotNil(rows.first { $0.id == firstID }?.deletedAt)
        let live = try XCTUnwrap(rows.first { $0.deletedAt == nil })
        XCTAssertEqual(live.id, "rec-rent0001-2026-12-08")
        XCTAssertEqual(TransactionDTO(live).source, "manual")
    }

    @MainActor
    func testRecurringStorePersistsEditsTogglesAndDeletion() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecurringStore(defaults: defaults)
        var rent = rule(.monthly(day: 31), from: date(2026, 1, 1))
        rent.lastAppliedKey = "2026-04-30"
        store.add(rent)
        rent.title = "新房租"
        rent.lastAppliedKey = nil
        store.update(rent)
        store.toggle(rent.id)
        let reopened = RecurringStore(defaults: defaults)
        let saved = try XCTUnwrap(reopened.rules.first)
        XCTAssertFalse(saved.isEnabled)
        XCTAssertEqual(saved.title, "新房租")
        XCTAssertEqual(saved.lastAppliedKey, "2026-04-30")
        reopened.delete(rent.id)
        XCTAssertTrue(RecurringStore(defaults: defaults).rules.isEmpty)
    }

    @MainActor
    func testAmountMaskAndLaunchPreferenceAreIndependent() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let privacy = PrivacyManager(defaults: defaults)
        XCTAssertEqual(privacy.mask("-¥1,234.56"), "-¥1,234.56")
        privacy.hideOnLaunch = true
        XCTAssertFalse(privacy.hideAmounts)
        let relaunched = PrivacyManager(defaults: defaults)
        XCTAssertEqual(relaunched.mask("-¥1,234.56"), "¥****")
        relaunched.hideAmounts = false
        XCTAssertEqual(relaunched.mask("¥0.00"), "¥0.00")
        XCTAssertTrue(relaunched.hideOnLaunch)
    }

    @MainActor
    func testCycleFlowsThroughConfigStatsWidgetAndReport() throws {
        XCTAssertEqual(try JSONDecoder().decode(SyncConfig.self, from: Data("{}".utf8)).cycleStartDay, 1)
        let config = SyncConfig(cycleStartDay: 15)
        XCTAssertEqual(try JSONDecoder().decode(SyncConfig.self, from: JSONEncoder().encode(config)).cycleStartDay, 15)
        let now = date(2026, 12, 3, in: .current)
        let start = date(2026, 11, 15, in: .current)
        let end = date(2026, 12, 15, in: .current)
        let rows = [row(.expense, 1900), row(.expense, 1900), row(.expense, 9000), row(.expense, 9000)]
        rows[0].occurredAt = start
        rows[1].occurredAt = now
        rows[2].occurredAt = end
        rows[3].occurredAt = now
        rows[3].deletedAt = now
        let stats = BuckMeStoreStats(transactions: rows, remoteBaseCents: nil, now: now, cycleStartDay: 15)
        XCTAssertEqual(stats.todayExpenseCents, 1900)
        XCTAssertEqual(stats.monthExpenseCents, 3800)
        let report = MonthlyReportData.build(month: now, monthRows: rows, allTransactions: rows,
                                             categories: [], config: config, now: now)
        XCTAssertEqual(report.monthTitle, "11/15 – 12/14")
        XCTAssertEqual(report.txCount, 2)
        XCTAssertEqual(report.expenseCents, 3800)
        XCTAssertEqual(report.dailyAverageCents, 200)
        XCTAssertEqual(report.topSlices.first?.cents, 3800)
        let snapshot = BuckMeWidgetSnapshot(todayExpenseCents: 1900, monthExpenseCents: 3800, budgetCents: 10_000,
                                           macFundCents: 0, cycleStartDay: 15, moodRaw: "hopeful", updatedAt: start)
        XCTAssertEqual(snapshot.monthExpense(on: now), 3800)
        XCTAssertEqual(snapshot.monthExpense(on: end), 0)
    }

    @MainActor
    private func row(_ type: BuckMeTxType, _ cents: Int64, synced: Bool = false) -> BuckMeTransaction {
        BuckMeTransaction(typeRaw: type.rawValue, amountCents: cents,
                          categoryId: type == .expense ? "food" : type == .income ? "other_income" : "vault_transfer",
                          needsSync: !synced)
    }
}
