import XCTest
@testable import RechnungsponyKit

final class UBLWriterTests: XCTestCase {
    private func ubl(_ invoice: Invoice, attachments: [InvoiceAttachment] = []) throws -> XMLElementNode {
        try XMLTree.parse(Data(UBLWriter().xml(for: invoice, attachments: attachments).utf8))
    }

    private func cii(_ invoice: Invoice) throws -> XMLElementNode {
        try XMLTree.parse(Data(CIIWriter().xml(for: invoice, profile: .zugferdEN16931).utf8))
    }

    /// Die Beispielrechnung mit Peppol-ID des Käufers (die Leitweg-ID, Schema 0204); der Verkäufer nimmt seine USt-IdNr. (9930)
    private func sample() -> Invoice {
        var invoice = SampleInvoice.make()
        invoice.buyer.electronicAddress = invoice.buyerReference
        invoice.buyer.electronicAddressScheme = "0204"
        return invoice
    }

    /// Rechnung mit mehreren Steuerkategorien, Positionszeitraum, Lieferanschrift und Bestellnummern
    private func variedInvoice(german: Bool = false) -> Invoice {
        var invoice = sample()
        if !german {
            invoice.buyer.countryCode = "BE"
            invoice.buyer.vatID = "BE0123456749"
            invoice.buyer.electronicAddress = "0123456749"
            invoice.buyer.electronicAddressScheme = "0208"
        }
        invoice.items.append(LineItem(name: "Fachbuch", quantity: dec("2"), unitCode: "C62", unitLabel: "Stk.", unitPrice: dec("12.50"), vatRate: dec("7"),
                                      details: "Zeile 1\nZeile 2"))
        invoice.items.append(LineItem(name: "Schulung", quantity: dec("1.5"), unitCode: "DAY", unitLabel: "Tg.", unitPrice: dec("800"), vatRate: 0,
                                      taxCategory: .exempt, exemptionReason: "Steuerfrei nach § 4 Nr. 21 UStG",
                                      periodStart: DateFmt.make(2026, 9, 10), periodEnd: DateFmt.make(2026, 9, 11)))
        invoice.items.append(LineItem(name: "Auslage", quantity: dec("1"), unitCode: "C62", unitLabel: "Stk.", unitPrice: dec("3.333"), vatRate: 0,
                                      taxCategory: .zeroRated))
        invoice.shipTo = DeliveryAddress(name: "Lager Nord", street: "Hafenstraße 5", postalCode: "20457", city: "Hamburg")
        invoice.buyerOrderNumber = "PO-4711"
        invoice.sellerOrderNumber = "AB-12"
        invoice.contractNumber = "RV-2026-7"
        invoice.projectID = "PRJ-1"
        invoice.seller.taxNumber = "143/815/08156"
        invoice.seller.legalNote = "Amtsgericht München HRB 12345"
        return invoice
    }

    // MARK: - Aufbau

    func testHeaderIdentifiersAndTotals() throws {
        let invoice = sample()
        let root = try ubl(invoice)
        XCTAssertEqual(root.name, "Invoice")
        XCTAssertEqual(root.string("CustomizationID"), "urn:cen.eu:en16931:2017#compliant#urn:fdc:peppol.eu:2017:poacc:billing:3.0")
        XCTAssertEqual(root.string("ProfileID"), "urn:fdc:peppol.eu:2017:poacc:billing:01:1.0")
        XCTAssertEqual(root.string("ID"), "RE-2026-0001")
        XCTAssertEqual(root.string("IssueDate"), "2026-10-08")
        XCTAssertEqual(root.string("DueDate"), "2026-10-22")
        XCTAssertEqual(root.string("InvoiceTypeCode"), "380")
        XCTAssertEqual(root.string("DocumentCurrencyCode"), "EUR")
        XCTAssertEqual(root.string("BuyerReference"), "04011000-1234512345-06")
        XCTAssertEqual(root.string("InvoicePeriod/StartDate"), "2026-09-01")
        XCTAssertEqual(root.string("InvoicePeriod/EndDate"), "2026-09-30")
        XCTAssertEqual(root.string("Delivery/ActualDeliveryDate"), "2026-09-30")
        XCTAssertEqual(root.string("LegalMonetaryTotal/LineExtensionAmount"), "1600.00")
        XCTAssertEqual(root.string("TaxTotal/TaxAmount"), "304.00")
        XCTAssertEqual(root.string("LegalMonetaryTotal/PayableAmount"), "1904.00")
        XCTAssertEqual(root.node("LegalMonetaryTotal/PayableAmount")?.attributes["currencyID"], "EUR")
        XCTAssertEqual(root.string("PaymentMeans/PaymentMeansCode"), "58")
        XCTAssertEqual(root.string("PaymentMeans/PayeeFinancialAccount/ID"), "DE02120300000000202051")
        XCTAssertEqual(root.string("PaymentMeans/PayeeFinancialAccount/FinancialInstitutionBranch/ID"), "BYLADEM1001")
    }

    func testEndpoints() throws {
        var invoice = sample()
        var root = try ubl(invoice)
        // Käufer: die angegebene Kennung; Verkäufer ohne Angabe: die deutsche USt-IdNr. als 9930
        XCTAssertEqual(root.string("AccountingCustomerParty/Party/EndpointID"), "04011000-1234512345-06")
        XCTAssertEqual(root.node("AccountingCustomerParty/Party/EndpointID")?.attributes["schemeID"], "0204")
        XCTAssertEqual(root.string("AccountingSupplierParty/Party/EndpointID"), "DE123456789")
        XCTAssertEqual(root.node("AccountingSupplierParty/Party/EndpointID")?.attributes["schemeID"], "9930")

        invoice.seller.electronicAddress = "0123456749"
        invoice.seller.electronicAddressScheme = "0208"
        root = try ubl(invoice)
        XCTAssertEqual(root.string("AccountingSupplierParty/Party/EndpointID"), "0123456749")
        XCTAssertEqual(root.node("AccountingSupplierParty/Party/EndpointID")?.attributes["schemeID"], "0208")
    }

    func testEmailIsNoPeppolEndpoint() {
        // E-Mail ("EM") steht nicht in der Peppol-Codeliste (PEPPOL-EN16931-CL008)
        var invoice = sample()
        invoice.buyer.electronicAddress = "eingang@beispiel-ag.example"
        invoice.buyer.electronicAddressScheme = "EM"
        XCTAssertThrowsError(try UBLWriter().xml(for: invoice)) { XCTAssertTrue("\($0.localizedDescription)".contains("Käufers")) }
        invoice.buyer.electronicAddress = nil
        invoice.buyer.electronicAddressScheme = nil
        XCTAssertThrowsError(try UBLWriter().xml(for: invoice))
    }

    func testForeignSellerNeedsExplicitPeppolID() {
        var invoice = sample()
        invoice.seller.vatID = "ATU12345678"
        XCTAssertThrowsError(try UBLWriter().xml(for: invoice)) { XCTAssertTrue("\($0.localizedDescription)".contains("Verkäufers")) }
        invoice.seller.electronicAddress = "ATU12345678"
        invoice.seller.electronicAddressScheme = "9914"
        XCTAssertNoThrow(try UBLWriter().xml(for: invoice))
    }

    func testSeveralNotesOnlyBetweenGermanParties() throws {
        var german = variedInvoice(german: true)
        german.notes = ["Erster Hinweis", "Zweiter Hinweis"]
        XCTAssertEqual(try ubl(german).all("Note").map(\.text),
                       ["Erster Hinweis", "Zweiter Hinweis", "#REG#Amtsgericht München HRB 12345"])

        var foreign = variedInvoice()
        foreign.notes = ["Erster Hinweis", "Zweiter Hinweis"]
        XCTAssertEqual(try ubl(foreign).all("Note").map(\.text), ["Erster Hinweis\nZweiter Hinweis"])
        // Die Registerangaben stehen dann nur am Verkäufer (BT-33)
        XCTAssertEqual(try ubl(foreign).string("AccountingSupplierParty/Party/PartyLegalEntity/CompanyLegalForm"), "Amtsgericht München HRB 12345")
    }

    func testDocumentTypeID() {
        let writer = UBLWriter()
        XCTAssertEqual(writer.documentTypeID(for: sample()),
                       "urn:oasis:names:specification:ubl:schema:xsd:Invoice-2::Invoice##urn:cen.eu:en16931:2017#compliant#urn:fdc:peppol.eu:2017:poacc:billing:3.0::2.1")
        var credit = sample()
        credit.cancelsNumber = "RE-2026-0000"
        XCTAssertTrue(writer.documentTypeID(for: credit).contains("CreditNote-2::CreditNote##"))
    }

    func testOutputIsDeterministic() throws {
        let invoice = variedInvoice()
        let attachment = InvoiceAttachment(id: UUID(), fileName: "Zeitnachweis.pdf", mimeType: "application/pdf", data: Data("x".utf8))
        XCTAssertEqual(try UBLWriter().xml(for: invoice, attachments: [attachment]), try UBLWriter().xml(for: invoice, attachments: [attachment]))
    }

    // MARK: - Gleichwertigkeit mit der CII-Fassung

    func testSameValuesAsCII() throws {
        for invoice in [sample(), variedInvoice()] {
            let u = try ubl(invoice)
            let c = try cii(invoice)
            let summation = "SupplyChainTradeTransaction/ApplicableHeaderTradeSettlement/SpecifiedTradeSettlementHeaderMonetarySummation"
            XCTAssertEqual(u.string("LegalMonetaryTotal/LineExtensionAmount"), c.string("\(summation)/LineTotalAmount"))
            XCTAssertEqual(u.string("LegalMonetaryTotal/TaxExclusiveAmount"), c.string("\(summation)/TaxBasisTotalAmount"))
            XCTAssertEqual(u.string("LegalMonetaryTotal/TaxInclusiveAmount"), c.string("\(summation)/GrandTotalAmount"))
            XCTAssertEqual(u.string("LegalMonetaryTotal/PayableAmount"), c.string("\(summation)/DuePayableAmount"))
            XCTAssertEqual(u.string("TaxTotal/TaxAmount"), c.string("\(summation)/TaxTotalAmount"))
            XCTAssertEqual(u.string("ID"), c.string("ExchangedDocument/ID"))

            // Steuerzusammenfassung
            let uSubtotals = u.node("TaxTotal")!.all("TaxSubtotal")
            let cTaxes = c.node("SupplyChainTradeTransaction/ApplicableHeaderTradeSettlement")!.all("ApplicableTradeTax")
            XCTAssertEqual(uSubtotals.count, cTaxes.count)
            for (s, t) in zip(uSubtotals, cTaxes) {
                XCTAssertEqual(s.string("TaxableAmount"), t.string("BasisAmount"))
                XCTAssertEqual(s.string("TaxAmount"), t.string("CalculatedAmount"))
                XCTAssertEqual(s.string("TaxCategory/ID"), t.string("CategoryCode"))
                XCTAssertEqual(s.string("TaxCategory/Percent"), t.string("RateApplicablePercent"))
                XCTAssertEqual(s.string("TaxCategory/TaxExemptionReason"), t.string("ExemptionReason"))
            }

            // Positionen
            let uLines = u.all("InvoiceLine")
            let cLines = c.node("SupplyChainTradeTransaction")!.all("IncludedSupplyChainTradeLineItem")
            XCTAssertEqual(uLines.count, cLines.count)
            for (l, m) in zip(uLines, cLines) {
                XCTAssertEqual(l.string("ID"), m.string("AssociatedDocumentLineDocument/LineID"))
                XCTAssertEqual(l.string("Item/Name"), m.string("SpecifiedTradeProduct/Name"))
                XCTAssertEqual(l.string("Item/Description"), m.string("SpecifiedTradeProduct/Description"))
                XCTAssertEqual(l.string("InvoicedQuantity"), m.string("SpecifiedLineTradeDelivery/BilledQuantity"))
                XCTAssertEqual(l.node("InvoicedQuantity")?.attributes["unitCode"], m.node("SpecifiedLineTradeDelivery/BilledQuantity")?.attributes["unitCode"])
                XCTAssertEqual(l.string("LineExtensionAmount"), m.string("SpecifiedLineTradeSettlement/SpecifiedTradeSettlementLineMonetarySummation/LineTotalAmount"))
                XCTAssertEqual(l.string("Item/ClassifiedTaxCategory/ID"), m.string("SpecifiedLineTradeSettlement/ApplicableTradeTax/CategoryCode"))
                XCTAssertEqual(l.string("Item/ClassifiedTaxCategory/Percent"), m.string("SpecifiedLineTradeSettlement/ApplicableTradeTax/RateApplicablePercent"))
            }
        }
    }

    func testVATBreakdownWithSeveralCategories() throws {
        let root = try ubl(variedInvoice())
        let subtotals = root.node("TaxTotal")!.all("TaxSubtotal")
        XCTAssertEqual(subtotals.count, 4)
        let exempt = subtotals.first { $0.string("TaxCategory/ID") == "E" }
        XCTAssertEqual(exempt?.string("TaxCategory/TaxExemptionReason"), "Steuerfrei nach § 4 Nr. 21 UStG")
        XCTAssertEqual(exempt?.string("TaxableAmount"), "1200.00")
        XCTAssertEqual(exempt?.string("TaxCategory/Percent"), "0.00")
        XCTAssertNotNil(subtotals.first { $0.string("TaxCategory/ID") == "Z" })
        XCTAssertEqual(subtotals.first { $0.string("TaxCategory/ID") == "S" && $0.string("TaxCategory/Percent") == "7.00" }?.string("TaxAmount"), "1.75")
    }

    func testLineDetails() throws {
        let root = try ubl(variedInvoice())
        let lines = root.all("InvoiceLine")
        XCTAssertEqual(lines[2].string("Item/Description"), "Zeile 1\nZeile 2")
        XCTAssertEqual(lines[3].string("InvoicePeriod/StartDate"), "2026-09-10")
        XCTAssertEqual(lines[3].string("InvoicePeriod/EndDate"), "2026-09-11")
        XCTAssertEqual(lines[3].string("InvoicedQuantity"), "1.5")
        XCTAssertNil(lines[0].node("InvoicePeriod"))
        // Einzelpreise mit mehr als zwei Nachkommastellen bleiben erhalten
        XCTAssertEqual(lines[4].string("Price/PriceAmount"), "3.333")
        XCTAssertEqual(lines[0].string("Price/PriceAmount"), "95.00")
    }

    func testReferencesDeliveryAndSellerDetails() throws {
        let root = try ubl(variedInvoice(german: true))
        XCTAssertEqual(root.string("OrderReference/ID"), "PO-4711")
        XCTAssertEqual(root.string("OrderReference/SalesOrderID"), "AB-12")
        XCTAssertEqual(root.string("ContractDocumentReference/ID"), "RV-2026-7")
        XCTAssertEqual(root.string("ProjectReference/ID"), "PRJ-1")
        XCTAssertEqual(root.string("Delivery/DeliveryLocation/Address/CityName"), "Hamburg")
        XCTAssertEqual(root.string("Delivery/DeliveryParty/PartyName/Name"), "Lager Nord")
        let seller = root.node("AccountingSupplierParty/Party")!
        XCTAssertEqual(seller.all("PartyTaxScheme").count, 2)
        XCTAssertEqual(seller.string("PartyTaxScheme/CompanyID"), "DE123456789")
        XCTAssertEqual(seller.all("PartyTaxScheme")[1].string("CompanyID"), "143/815/08156")
        XCTAssertEqual(seller.all("PartyTaxScheme")[1].string("TaxScheme/ID"), "FC")
        XCTAssertEqual(seller.string("PartyLegalEntity/CompanyLegalForm"), "Amtsgericht München HRB 12345")
        XCTAssertEqual(seller.string("Contact/Name"), "Max Mustermann")
        XCTAssertTrue(root.all("Note").contains { $0.text == "#REG#Amtsgericht München HRB 12345" })
    }

    func testOnlySellerOrderNumberUsesNAForOrderID() throws {
        var invoice = sample()
        invoice.sellerOrderNumber = "AB-12"
        let root = try ubl(invoice)
        XCTAssertEqual(root.string("OrderReference/ID"), "NA")
        XCTAssertEqual(root.string("OrderReference/SalesOrderID"), "AB-12")
    }

    func testEscapesSpecialCharacters() throws {
        var invoice = sample()
        invoice.items[0].name = "Entwicklung <Q&A> \"Test\""
        let xml = try UBLWriter().xml(for: invoice)
        XCTAssertTrue(xml.contains("Entwicklung &lt;Q&amp;A&gt; &quot;Test&quot;"))
        XCTAssertEqual(try XMLTree.parse(Data(xml.utf8)).all("InvoiceLine").first?.string("Item/Name"), "Entwicklung <Q&A> \"Test\"")
    }

    // MARK: - Lastschrift und Stornorechnung

    func testDirectDebit() throws {
        var invoice = sample()
        invoice.directDebit = DirectDebit(debtorIBAN: "DE89 3704 0044 0532 0130 00", mandateID: "MANDAT-1", creditorID: "DE98ZZZ09999999999")
        let root = try ubl(invoice)
        XCTAssertEqual(root.string("PaymentMeans/PaymentMeansCode"), "59")
        XCTAssertEqual(root.string("PaymentMeans/PaymentMandate/ID"), "MANDAT-1")
        XCTAssertEqual(root.string("PaymentMeans/PaymentMandate/PayerFinancialAccount/ID"), "DE89370400440532013000")
        XCTAssertNil(root.node("PaymentMeans/PayeeFinancialAccount"))
        let creditor = root.node("AccountingSupplierParty/Party/PartyIdentification/ID")
        XCTAssertEqual(creditor?.text, "DE98ZZZ09999999999")
        XCTAssertEqual(creditor?.attributes["schemeID"], "SEPA")
    }

    func testCancellationIsACreditNote() throws {
        var invoice = sample()
        invoice.cancelsNumber = "RE-2026-0000"
        invoice.cancelsDate = DateFmt.make(2026, 9, 15)
        let xml = try UBLWriter().xml(for: invoice)
        XCTAssertTrue(xml.contains("xmlns=\"urn:oasis:names:specification:ubl:schema:xsd:CreditNote-2\""))
        let root = try XMLTree.parse(Data(xml.utf8))
        XCTAssertEqual(root.name, "CreditNote")
        XCTAssertEqual(root.string("CreditNoteTypeCode"), "381")
        XCTAssertNil(root.node("DueDate"))
        XCTAssertEqual(root.string("PaymentMeans/PaymentDueDate"), "2026-10-22")
        XCTAssertEqual(root.string("BillingReference/InvoiceDocumentReference/ID"), "RE-2026-0000")
        XCTAssertEqual(root.string("BillingReference/InvoiceDocumentReference/IssueDate"), "2026-09-15")
        XCTAssertEqual(root.all("CreditNoteLine").count, 2)
        XCTAssertEqual(root.all("CreditNoteLine").first?.string("CreditedQuantity"), "16")
        XCTAssertTrue(xml.contains("<cac:CreditNoteLine>"))
        XCTAssertFalse(xml.contains("InvoiceLine"))
        // UBL 2.1 hat an der Gutschrift keine Projektreferenz (BT-11)
        invoice.projectID = "PRJ-1"
        XCTAssertNil(try ubl(invoice).node("ProjectReference"))
    }

    // MARK: - Anlagen

    func testAttachmentsAreEmbedded() throws {
        let pdf = InvoiceAttachment(fileName: "Rechnung.pdf", mimeType: "application/pdf", data: Data("hallo".utf8))
        let csv = InvoiceAttachment(fileName: "Zeit \"Q3\".csv", mimeType: "text/csv", data: Data("a;b".utf8))
        let xml = try UBLWriter().xml(for: sample(), attachments: [pdf, csv])
        XCTAssertTrue(xml.contains("mimeCode=\"application/pdf\" filename=\"Rechnung.pdf\">aGFsbG8=<"))
        XCTAssertTrue(xml.contains("filename=\"Zeit &quot;Q3&quot;.csv\""))
        let docs = try XMLTree.parse(Data(xml.utf8)).all("AdditionalDocumentReference")
        XCTAssertEqual(docs.count, 2)
        XCTAssertEqual(docs[0].string("ID"), "Anlage-1")
        XCTAssertEqual(docs[1].string("ID"), "Anlage-2")
        XCTAssertEqual(docs[0].string("DocumentDescription"), "Rechnung.pdf")
        XCTAssertEqual(docs[0].node("Attachment/EmbeddedDocumentBinaryObject")?.attributes["mimeCode"], "application/pdf")
    }

    func testAttachmentWithUnsupportedTypeIsRejected() {
        let word = InvoiceAttachment(fileName: "Nachweis.docx",
                                     mimeType: "application/vnd.openxmlformats-officedocument.wordprocessingml.document", data: Data())
        XCTAssertThrowsError(try UBLWriter().xml(for: sample(), attachments: [word])) { error in
            XCTAssertTrue("\(error.localizedDescription)".contains("Nachweis.docx"))
        }
    }

    // MARK: - Voraussetzungen

    func testNeedsBuyerReferenceOrOrderNumber() throws {
        var invoice = sample()
        invoice.buyerReference = nil
        XCTAssertThrowsError(try UBLWriter().xml(for: invoice))
        invoice.buyerOrderNumber = "PO-1"
        XCTAssertNoThrow(try UBLWriter().xml(for: invoice))
    }

    func testRejectsGrossPriceInvoices() {
        var invoice = sample()
        invoice.pricesIncludeVAT = true
        XCTAssertThrowsError(try UBLWriter().xml(for: invoice))
    }
}
