import XCTest
@testable import RechnungsponyKit

final class InvoiceCheckTests: XCTestCase {
    private let today = DateFmt.make(2026, 10, 9)

    private func errors(_ invoice: Invoice, credit: Bool = false) -> [String] {
        InvoiceCheck.issues(for: invoice, isReceivedCredit: credit, today: today).filter { $0.severity == .error }.map(\.message)
    }

    private func warnings(_ invoice: Invoice) -> [String] {
        InvoiceCheck.issues(for: invoice, today: today).filter { $0.severity == .warning }.map(\.message)
    }

    func testSampleInvoiceIsClean() {
        // Die erfundene USt-IdNr. des Beispielverkäufers hat keine gültige Prüfziffer; sonst darf nichts auffallen.
        let issues = InvoiceCheck.issues(for: SampleInvoice.make(), today: today).filter { !$0.message.contains("Prüfziffer der USt-IdNr.") }
        XCTAssertEqual(issues, [])
    }

    func testIBANValidation() {
        XCTAssertTrue(InvoiceCheck.isValidIBAN("DE02 1203 0000 0000 2020 51"))
        XCTAssertTrue(InvoiceCheck.isValidIBAN("GB82WEST12345698765432"))
        XCTAssertFalse(InvoiceCheck.isValidIBAN("DE02120300000000202052"))
        XCTAssertFalse(InvoiceCheck.isValidIBAN("DE0212030000000020205"))
        XCTAssertFalse(InvoiceCheck.isValidIBAN(""))
    }

    func testMissingMasterDataIsError() {
        var inv = SampleInvoice.make()
        inv.seller.vatID = nil
        inv.seller.email = ""
        inv.buyer.street = ""
        inv.iban = "DE00"
        let e = errors(inv)
        XCTAssertTrue(e.contains { $0.contains("USt-IdNr") })
        XCTAssertTrue(e.contains { $0.contains("Absender") && $0.contains("E-Mail") })
        XCTAssertTrue(e.contains { $0.contains("Kunde") && $0.contains("Anschrift") })
        XCTAssertTrue(e.contains { $0.contains("IBAN") })
    }

    func testPeppolAddressReplacesEmail() {
        var inv = SampleInvoice.make()
        inv.buyer.email = ""
        inv.buyer.electronicAddress = "DE123456789"
        inv.buyer.electronicAddressScheme = "9930"
        XCTAssertFalse(errors(inv).contains { $0.contains("Kunde") && $0.contains("E-Mail") })
        inv.buyer.electronicAddressScheme = nil
        XCTAssertTrue(errors(inv).contains { $0.contains("Kunde") && $0.contains("E-Mail") })
    }

    func testPeppolNeedsSellerContactForGermanSeller() {
        var inv = SampleInvoice.make()
        inv.buyerReference = nil
        inv.buyer.electronicAddress = "DE123456788"
        inv.buyer.electronicAddressScheme = "9930"
        inv.seller.contactName = nil
        inv.seller.contactPhone = nil
        let e = errors(inv)
        XCTAssertTrue(e.contains { $0.contains("DE-R-002") && $0.contains("Ansprechpartner") })
        XCTAssertTrue(e.contains { $0.contains("DE-R-002") && $0.contains("Telefon") })
        // Ohne Peppol-Adresse beim Käufer kein Fehler
        inv.buyer.electronicAddressScheme = "EM"
        XCTAssertFalse(errors(inv).contains { $0.contains("DE-R-002") })
    }

    func testTaxNumberReplacesVatID() {
        var inv = SampleInvoice.make()
        inv.seller.vatID = nil
        inv.seller.taxNumber = "123/456/78901"
        XCTAssertEqual(errors(inv), [])
    }

    func testZeroVatRateIsError() {
        var inv = SampleInvoice.make()
        inv.items[0].vatRate = 0
        XCTAssertTrue(errors(inv).contains { $0.contains("0 %") })
    }

    func testItemProblems() {
        var inv = SampleInvoice.make()
        inv.items[0].name = " "
        inv.items[1].quantity = 0
        let e = errors(inv)
        XCTAssertTrue(e.contains { $0.hasPrefix("Position 1") })
        XCTAssertTrue(e.contains { $0.hasPrefix("Position 2") })
        inv.items = []
        XCTAssertTrue(errors(inv).contains("Es gibt keine Positionen."))
    }

    func testDateChecks() {
        var inv = SampleInvoice.make()
        inv.serviceEnd = DateFmt.make(2026, 8, 1)
        XCTAssertTrue(errors(inv).contains { $0.contains("Leistungszeitraum") })

        inv = SampleInvoice.make()
        inv.dueDate = DateFmt.make(2026, 10, 1)
        inv.issueDate = DateFmt.make(2026, 10, 20)
        let w = warnings(inv)
        XCTAssertTrue(w.contains { $0.contains("Zahlungsziel") })
        XCTAssertTrue(w.contains { $0.contains("Zukunft") })
    }

    func testReceivedCreditSkipsSellerAndBankChecks() {
        var inv = SampleInvoice.make()
        inv.seller.vatID = nil
        inv.iban = ""
        inv.buyer.street = ""
        XCTAssertEqual(errors(inv, credit: true), [])
    }
}
