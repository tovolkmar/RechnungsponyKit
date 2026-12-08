import Foundation

/// Erzeugt die Rechnung als UBL 2.1 nach Peppol BIS Billing 3.0 (EN 16931).
///
/// Rechnungen werden als `Invoice`, Stornorechnungen als `CreditNote` geschrieben (Peppol kennt für beide eigene
/// Dokumenttypen). Die Reihenfolge der Elemente folgt dem UBL-Schema, sie muss exakt stimmen.
///
/// Anlagen (BG-24) gehören in `attachments`. Soll das Rechnungs-PDF mitgehen, übergibt der Aufrufer es als erste Anlage;
/// dafür eignet sich das einfache gerenderte PDF und nicht das ZUGFeRD-PDF, damit das XML nicht doppelt im PDF steckt.
public struct UBLWriter {
    public init() {}

    /// BT-24 Spezifikationskennung für Peppol BIS Billing 3.0
    public static let customizationID = "urn:cen.eu:en16931:2017#compliant#urn:fdc:peppol.eu:2017:poacc:billing:3.0"
    /// BT-23 Geschäftsprozess für Peppol BIS Billing 3.0
    public static let profileID = "urn:fdc:peppol.eu:2017:poacc:billing:01:1.0"

    /// Dateiname der XML-Datei, wenn sie als Einzeldatei gespeichert wird
    public static let fileName = "peppol-invoice.xml"

    /// Dokumenttyp-Kennung für den Versand über Peppol (Wert für `doctypeId` bzw. die Dokumenttyp-Angabe des Access Points)
    public func documentTypeID(for invoice: Invoice) -> String {
        if invoice.isCancellation {
            return "urn:oasis:names:specification:ubl:schema:xsd:CreditNote-2::CreditNote##\(Self.customizationID)::2.1"
        }
        return "urn:oasis:names:specification:ubl:schema:xsd:Invoice-2::Invoice##\(Self.customizationID)::2.1"
    }

    /// Dateitypen, die Peppol BIS für Anlagen zulässt (BR-CL-24)
    public static let allowedAttachmentMimeTypes: Set<String> = [
        "application/pdf",
        "image/png",
        "image/jpeg",
        "text/csv",
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "application/vnd.oasis.opendocument.spreadsheet"
    ]

    public func xml(for invoice: Invoice, attachments: [InvoiceAttachment] = []) throws -> String {
        try validate(invoice, attachments: attachments)

        let credit = invoice.isCancellation
        let root = credit ? "CreditNote" : "Invoice"
        let currency = invoice.currency
        let currencyAttr = "currencyID=\"\(XML.escape(currency))\""

        let x = XMLBuilder()
        x.raw("<?xml version=\"1.0\" encoding=\"UTF-8\"?>")
        x.open(root, attrs: [
            "xmlns=\"urn:oasis:names:specification:ubl:schema:xsd:\(root)-2\"",
            "xmlns:cac=\"urn:oasis:names:specification:ubl:schema:xsd:CommonAggregateComponents-2\"",
            "xmlns:cbc=\"urn:oasis:names:specification:ubl:schema:xsd:CommonBasicComponents-2\""
        ])

        x.leaf("cbc:CustomizationID", Self.customizationID)
        x.leaf("cbc:ProfileID", Self.profileID)
        x.leaf("cbc:ID", invoice.number)
        x.leaf("cbc:IssueDate", Self.date(invoice.issueDate))
        // BT-9 Fälligkeit: bei der Rechnung im Kopf, bei der Gutschrift gibt es dort kein Feld (siehe Zahlungsart)
        if !credit { x.leaf("cbc:DueDate", Self.date(invoice.dueDate)) }
        x.leaf(credit ? "cbc:CreditNoteTypeCode" : "cbc:InvoiceTypeCode", credit ? "381" : "380")

        // PEPPOL-EN16931-R002: mehr als ein Hinweis nur, wenn Verkäufer und Käufer deutsch sind. Sonst gehen die Hinweise
        // in einem zusammen, und die Registerangaben stehen nur als BT-33 am Verkäufer.
        let notes = invoice.notes.filter { !$0.isEmpty }
        if allowsSeveralNotes(invoice) {
            for note in notes { x.leaf("cbc:Note", note) }
            // Register- und Rechtsangaben des Verkäufers zusätzlich als Hinweis mit Betreffcode REG (BT-21), wie in der CII-Fassung
            if let legal = nonEmpty(invoice.seller.legalNote) { x.leaf("cbc:Note", "#REG#\(legal)") }
        } else if !notes.isEmpty {
            x.leaf("cbc:Note", notes.joined(separator: "\n"))
        }

        x.leaf("cbc:DocumentCurrencyCode", currency)
        if let reference = nonEmpty(invoice.buyerReference) {
            x.leaf("cbc:BuyerReference", reference)
        }

        // BG-14 Rechnungszeitraum
        x.open("cac:InvoicePeriod")
        x.leaf("cbc:StartDate", Self.date(invoice.serviceStart))
        x.leaf("cbc:EndDate", Self.date(invoice.serviceEnd))
        x.close("cac:InvoicePeriod")

        // BT-13 / BT-14: die Bestellnummer ist in UBL Pflicht, sobald die Referenz da ist ("NA" = nur Auftragsnummer des Verkäufers)
        if nonEmpty(invoice.buyerOrderNumber) != nil || nonEmpty(invoice.sellerOrderNumber) != nil {
            x.open("cac:OrderReference")
            x.leaf("cbc:ID", nonEmpty(invoice.buyerOrderNumber) ?? "NA")
            if let seller = nonEmpty(invoice.sellerOrderNumber) { x.leaf("cbc:SalesOrderID", seller) }
            x.close("cac:OrderReference")
        }

        // BT-25 / BT-26: stornierte Rechnung
        if let cancelled = nonEmpty(invoice.cancelsNumber) {
            x.open("cac:BillingReference")
            x.open("cac:InvoiceDocumentReference")
            x.leaf("cbc:ID", cancelled)
            if let date = invoice.cancelsDate { x.leaf("cbc:IssueDate", Self.date(date)) }
            x.close("cac:InvoiceDocumentReference")
            x.close("cac:BillingReference")
        }

        if let contract = nonEmpty(invoice.contractNumber) {
            x.open("cac:ContractDocumentReference")
            x.leaf("cbc:ID", contract)
            x.close("cac:ContractDocumentReference")
        }

        // BG-24 Anlagen
        for (index, attachment) in attachments.enumerated() {
            x.open("cac:AdditionalDocumentReference")
            x.leaf("cbc:ID", "Anlage-\(index + 1)")
            x.leaf("cbc:DocumentDescription", attachment.fileName)
            x.open("cac:Attachment")
            x.leaf("cbc:EmbeddedDocumentBinaryObject", attachment.data.base64EncodedString(),
                   attrs: ["mimeCode=\"\(XML.escape(attachment.mimeType))\"", "filename=\"\(XML.escape(attachment.fileName))\""])
            x.close("cac:Attachment")
            x.close("cac:AdditionalDocumentReference")
        }

        // BT-11: UBL 2.1 kennt die Projektreferenz nur an der Rechnung, nicht an der Gutschrift
        if !credit, let project = nonEmpty(invoice.projectID) {
            x.open("cac:ProjectReference")
            x.leaf("cbc:ID", project)
            x.close("cac:ProjectReference")
        }

        writeParty(x, tag: "cac:AccountingSupplierParty", party: invoice.seller, isSeller: true, creditorID: invoice.directDebit?.creditorID)
        writeParty(x, tag: "cac:AccountingCustomerParty", party: invoice.buyer, isSeller: false, creditorID: nil)

        // BG-13 Lieferinformation; BT-72 Leistungsdatum ist das Ende des Leistungszeitraums
        x.open("cac:Delivery")
        x.leaf("cbc:ActualDeliveryDate", Self.date(invoice.serviceEnd))
        if let ship = invoice.shipTo?.orNil {
            x.open("cac:DeliveryLocation")
            x.open("cac:Address")
            x.leaf("cbc:StreetName", ship.street)
            x.leaf("cbc:CityName", ship.city)
            x.leaf("cbc:PostalZone", ship.postalCode)
            x.open("cac:Country")
            x.leaf("cbc:IdentificationCode", ship.countryCode)
            x.close("cac:Country")
            x.close("cac:Address")
            x.close("cac:DeliveryLocation")
            if let name = nonEmpty(ship.name) {
                x.open("cac:DeliveryParty")
                x.open("cac:PartyName")
                x.leaf("cbc:Name", name)
                x.close("cac:PartyName")
                x.close("cac:DeliveryParty")
            }
        }
        x.close("cac:Delivery")

        // BG-16 Zahlungsanweisung
        x.open("cac:PaymentMeans")
        if let debit = invoice.directDebit {
            // 59 = SEPA-Lastschrift: gezahlt wird vom Konto des Käufers (BG-19), nicht auf ein Konto des Verkäufers (BG-17)
            x.leaf("cbc:PaymentMeansCode", "59")
            if credit { x.leaf("cbc:PaymentDueDate", Self.date(invoice.dueDate)) }
            x.leaf("cbc:PaymentID", invoice.number)
            x.open("cac:PaymentMandate")
            x.leaf("cbc:ID", debit.mandateID)
            x.open("cac:PayerFinancialAccount")
            x.leaf("cbc:ID", IBANFormat.normalize(debit.debtorIBAN))
            x.close("cac:PayerFinancialAccount")
            x.close("cac:PaymentMandate")
        } else {
            // 58 = SEPA-Überweisung, siehe CIIWriter
            x.leaf("cbc:PaymentMeansCode", "58")
            if credit { x.leaf("cbc:PaymentDueDate", Self.date(invoice.dueDate)) }
            x.leaf("cbc:PaymentID", invoice.number)
            x.open("cac:PayeeFinancialAccount")
            x.leaf("cbc:ID", invoice.iban.replacing(" ", with: ""))
            if let name = nonEmpty(invoice.accountName) { x.leaf("cbc:Name", name) }
            if let bic = nonEmpty(invoice.bic) {
                x.open("cac:FinancialInstitutionBranch")
                x.leaf("cbc:ID", bic)
                x.close("cac:FinancialInstitutionBranch")
            }
            x.close("cac:PayeeFinancialAccount")
        }
        x.close("cac:PaymentMeans")

        x.open("cac:PaymentTerms")
        x.leaf("cbc:Note", invoice.paymentTerms)
        x.close("cac:PaymentTerms")

        // BG-22 Summen und BG-23 Steuerzusammenfassung
        x.open("cac:TaxTotal")
        x.leaf("cbc:TaxAmount", Format.xmlAmount(invoice.taxTotal), attrs: [currencyAttr])
        for line in invoice.vatBreakdown {
            x.open("cac:TaxSubtotal")
            x.leaf("cbc:TaxableAmount", Format.xmlAmount(line.basis), attrs: [currencyAttr])
            x.leaf("cbc:TaxAmount", Format.xmlAmount(line.tax), attrs: [currencyAttr])
            x.open("cac:TaxCategory")
            x.leaf("cbc:ID", line.category.rawValue)
            x.leaf("cbc:Percent", Format.xmlPercent(line.rate))
            if let reason = line.exemptionReason { x.leaf("cbc:TaxExemptionReason", reason) }
            x.open("cac:TaxScheme")
            x.leaf("cbc:ID", "VAT")
            x.close("cac:TaxScheme")
            x.close("cac:TaxCategory")
            x.close("cac:TaxSubtotal")
        }
        x.close("cac:TaxTotal")

        x.open("cac:LegalMonetaryTotal")
        x.leaf("cbc:LineExtensionAmount", Format.xmlAmount(invoice.netTotal), attrs: [currencyAttr])
        x.leaf("cbc:TaxExclusiveAmount", Format.xmlAmount(invoice.netTotal), attrs: [currencyAttr])
        x.leaf("cbc:TaxInclusiveAmount", Format.xmlAmount(invoice.grossTotal), attrs: [currencyAttr])
        x.leaf("cbc:PayableAmount", Format.xmlAmount(invoice.grossTotal), attrs: [currencyAttr])
        x.close("cac:LegalMonetaryTotal")

        // BG-25 Positionen
        let lineTag = credit ? "cac:CreditNoteLine" : "cac:InvoiceLine"
        let quantityTag = credit ? "cbc:CreditedQuantity" : "cbc:InvoicedQuantity"
        for (index, item) in invoice.items.enumerated() {
            x.open(lineTag)
            x.leaf("cbc:ID", String(index + 1))
            x.leaf(quantityTag, Format.xmlQuantity(item.quantity), attrs: ["unitCode=\"\(XML.escape(item.unitCode))\""])
            x.leaf("cbc:LineExtensionAmount", Format.xmlAmount(item.lineTotal), attrs: [currencyAttr])
            if let period = item.period {
                // BG-26: Leistungszeitraum der Position
                x.open("cac:InvoicePeriod")
                x.leaf("cbc:StartDate", Self.date(period.start))
                x.leaf("cbc:EndDate", Self.date(period.end))
                x.close("cac:InvoicePeriod")
            }
            x.open("cac:Item")
            if let details = nonEmpty(item.details) { x.leaf("cbc:Description", details) }
            x.leaf("cbc:Name", item.name)
            x.open("cac:ClassifiedTaxCategory")
            x.leaf("cbc:ID", item.taxCategory.rawValue)
            x.leaf("cbc:Percent", Format.xmlPercent(item.effectiveVATRate))
            x.open("cac:TaxScheme")
            x.leaf("cbc:ID", "VAT")
            x.close("cac:TaxScheme")
            x.close("cac:ClassifiedTaxCategory")
            x.close("cac:Item")
            x.open("cac:Price")
            x.leaf("cbc:PriceAmount", Format.xmlPrice(item.unitPrice), attrs: [currencyAttr])
            x.close("cac:Price")
            x.close(lineTag)
        }

        x.close(root)
        return x.output + "\n"
    }

    // MARK: - Teile

    private func writeParty(_ x: XMLBuilder, tag: String, party: Party, isSeller: Bool, creditorID: String?) {
        x.open(tag)
        x.open("cac:Party")

        // BT-34 / BT-49 elektronische Adresse: die Peppol-Teilnehmerkennung (validate stellt sicher, dass es eine gibt)
        if let endpoint = Self.endpoint(of: party, isSeller: isSeller) {
            x.leaf("cbc:EndpointID", endpoint.value, attrs: ["schemeID=\"\(XML.escape(endpoint.scheme))\""])
        }

        // BT-90 Gläubiger-Identifikationsnummer bei SEPA-Lastschrift
        if isSeller, let creditor = nonEmpty(creditorID) {
            x.open("cac:PartyIdentification")
            x.leaf("cbc:ID", creditor, attrs: ["schemeID=\"SEPA\""])
            x.close("cac:PartyIdentification")
        }

        x.open("cac:PartyName")
        x.leaf("cbc:Name", party.name)
        x.close("cac:PartyName")

        x.open("cac:PostalAddress")
        x.leaf("cbc:StreetName", party.street)
        x.leaf("cbc:CityName", party.city)
        x.leaf("cbc:PostalZone", party.postalCode)
        x.open("cac:Country")
        x.leaf("cbc:IdentificationCode", party.countryCode)
        x.close("cac:Country")
        x.close("cac:PostalAddress")

        if let vatID = nonEmpty(party.vatID) {
            x.open("cac:PartyTaxScheme")
            x.leaf("cbc:CompanyID", vatID)
            x.open("cac:TaxScheme")
            x.leaf("cbc:ID", "VAT")
            x.close("cac:TaxScheme")
            x.close("cac:PartyTaxScheme")
        }
        // BT-32 Steuernummer des Verkäufers, Schema "FC" wie in der CII-Fassung (so schreibt es auch Mustangs Umwandlung)
        if isSeller, let taxNumber = nonEmpty(party.taxNumber) {
            x.open("cac:PartyTaxScheme")
            x.leaf("cbc:CompanyID", taxNumber)
            x.open("cac:TaxScheme")
            x.leaf("cbc:ID", "FC")
            x.close("cac:TaxScheme")
            x.close("cac:PartyTaxScheme")
        }

        x.open("cac:PartyLegalEntity")
        x.leaf("cbc:RegistrationName", party.name)
        // BT-33 Register- und Rechtsangaben
        if isSeller, let legal = nonEmpty(party.legalNote) { x.leaf("cbc:CompanyLegalForm", legal) }
        x.close("cac:PartyLegalEntity")

        if isSeller, let contact = nonEmpty(party.contactName) {
            x.open("cac:Contact")
            x.leaf("cbc:Name", contact)
            if let phone = nonEmpty(party.contactPhone) { x.leaf("cbc:Telephone", phone) }
            x.leaf("cbc:ElectronicMail", party.email)
            x.close("cac:Contact")
        }

        x.close("cac:Party")
        x.close(tag)
    }

    private static func date(_ d: Date) -> String { DateFmt.format(d, "yyyy-MM-dd") }

    /// Peppol-Teilnehmerkennung einer Partei (BT-34 / BT-49). E-Mail ("EM") ist bei Peppol kein zulässiges Schema
    /// (PEPPOL-EN16931-CL008). Ohne Angabe gilt für einen deutschen Verkäufer seine USt-IdNr. (Schema 9930).
    static func endpoint(of party: Party, isSeller: Bool) -> (scheme: String, value: String)? {
        if let scheme = EInvoicePreconditions.nonEmpty(party.electronicAddressScheme), scheme != "EM",
           let value = EInvoicePreconditions.nonEmpty(party.electronicAddress) {
            return (scheme, value)
        }
        if isSeller, let vatID = EInvoicePreconditions.nonEmpty(party.vatID), vatID.hasPrefix("DE") {
            return ("9930", vatID)
        }
        return nil
    }

    private func allowsSeveralNotes(_ invoice: Invoice) -> Bool {
        invoice.seller.countryCode == "DE" && invoice.buyer.countryCode == "DE"
    }

    private func nonEmpty(_ s: String?) -> String? { EInvoicePreconditions.nonEmpty(s) }

    private func validate(_ invoice: Invoice, attachments: [InvoiceAttachment]) throws {
        try EInvoicePreconditions.validate(invoice)
        if Self.endpoint(of: invoice.seller, isSeller: true) == nil {
            throw InvoiceError.missingField("Peppol-ID des Verkäufers (BT-34, Schema und Kennung)")
        }
        if Self.endpoint(of: invoice.buyer, isSeller: false) == nil {
            throw InvoiceError.missingField("Peppol-ID des Käufers (BT-49, Schema und Kennung, z. B. 0204 für eine Leitweg-ID)")
        }
        // PEPPOL-EN16931-R003: Käuferreferenz oder Bestellnummer des Käufers
        if nonEmpty(invoice.buyerReference) == nil && nonEmpty(invoice.buyerOrderNumber) == nil {
            throw InvoiceError.missingField("Käuferreferenz (BT-10) oder Bestellnummer des Käufers (BT-13) für Peppol")
        }
        for attachment in attachments {
            if nonEmpty(attachment.fileName) == nil { throw InvoiceError.missingField("Dateiname einer Anlage") }
            if !Self.allowedAttachmentMimeTypes.contains(attachment.mimeType) {
                throw InvoiceError.unsupported("Dateityp „\(attachment.mimeType)“ der Anlage „\(attachment.fileName)“ bei Peppol (erlaubt: PDF, PNG, JPEG, CSV, XLSX, ODS)")
            }
        }
    }
}
