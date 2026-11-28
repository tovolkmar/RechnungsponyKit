import XCTest
import Foundation
@testable import RechnungsponyKit

final class GrossPricesTests: XCTestCase {
    private func item(_ price: String, quantity: String = "1", rate: String = "19") -> LineItem {
        LineItem(name: "Leistung", quantity: Decimal(string: quantity)!, unitCode: "C62", unitLabel: "Stk.",
                 unitPrice: Decimal(string: price)!, vatRate: Decimal(string: rate)!)
    }

    private func grossInvoice(_ items: [LineItem]) -> Invoice {
        var invoice = SampleInvoice.make()
        invoice.items = items
        invoice.pricesIncludeVAT = true
        return invoice
    }

    func testTaxComesFromGrossSum() {
        // Je Position netto gerechnet wären es 1.134,46 + 215,55 = 1.350,01
        let invoice = grossInvoice([item("1000.00"), item("350.00")])
        XCTAssertEqual(invoice.grossTotal, Decimal(string: "1350.00"))
        XCTAssertEqual(invoice.taxTotal, Decimal(string: "215.55"))
        XCTAssertEqual(invoice.netTotal, Decimal(string: "1134.45"))
    }

    func testGrossTotalIsExactWhereNetCalculationLosesACent() {
        let invoice = grossInvoice([item("44.00")])
        XCTAssertEqual(invoice.grossTotal, Decimal(string: "44.00"))
        XCTAssertEqual(invoice.taxTotal, Decimal(string: "7.03"))
        XCTAssertEqual(invoice.netTotal, Decimal(string: "36.97"))
    }

    func testQuantityTimesGrossPrice() {
        let invoice = grossInvoice([item("7.35", quantity: "16")])
        XCTAssertEqual(invoice.grossTotal, Decimal(string: "117.60"))
        XCTAssertEqual(invoice.taxTotal, Decimal(string: "18.78"))
    }

    func testRatesAreSeparated() {
        let invoice = grossInvoice([item("119.00"), item("107.00", rate: "7")])
        let breakdown = invoice.vatBreakdown
        XCTAssertEqual(breakdown.map(\.rate), [7, 19])
        XCTAssertEqual(breakdown.map(\.tax), [7, 19])
        XCTAssertEqual(breakdown.map(\.basis), [100, 100])
        XCTAssertEqual(invoice.grossTotal, 226)
    }

    func testExemptItemsHaveNoTax() {
        var exempt = item("50.00")
        exempt.taxCategory = .exempt
        exempt.exemptionReason = "Steuerfrei nach § 4 Nr. 14 UStG"
        let invoice = grossInvoice([exempt])
        XCTAssertEqual(invoice.taxTotal, 0)
        XCTAssertEqual(invoice.netTotal, 50)
    }

    func testNetInvoicesAreUnchanged() {
        var invoice = SampleInvoice.make()
        invoice.items = [item("840.34"), item("294.12")]
        XCTAssertEqual(invoice.netTotal, Decimal(string: "1134.46"))
        XCTAssertEqual(invoice.grossTotal, Decimal(string: "1350.01"))
    }

    func testFlagSurvivesCodingAndIsAbsentForNetInvoices() throws {
        let gross = grossInvoice([item("44.00")])
        let decoded = try JSONDecoder().decode(Invoice.self, from: JSONEncoder().encode(gross))
        XCTAssertTrue(decoded.pricesIncludeVAT)

        let net = try JSONEncoder().encode(SampleInvoice.make())
        XCTAssertFalse(String(decoding: net, as: UTF8.self).contains("grossPrices"))
        XCTAssertFalse(try JSONDecoder().decode(Invoice.self, from: net).pricesIncludeVAT)
    }

    func testNoEInvoiceForGrossPrices() {
        XCTAssertThrowsError(try CIIWriter().xml(for: grossInvoice([item("44.00")]), profile: .zugferdEN16931))
    }
}
