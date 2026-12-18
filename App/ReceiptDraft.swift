import Foundation

struct ReceiptDraft {
    var number = ""
    var candidates: [String] = []
    var codes: [ScannedCode] = []
    var barcode: Data?
    private(set) var barcodeReadIssue: ScanResult.FieldCheck? = nil

    var validNumber: String? {
        let value = ReceiptRecognition.normalize(number).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.range(of: "^[0-9]{1,20}$", options: .regularExpression) == nil ? nil : value
    }

    mutating func apply(_ result: ScanResult) {
        candidates = result.candidates
        if number.isEmpty, !result.requiresNumberConfirmation, let first = candidates.first { number = first }
        applyBarcodeScan(result, replacing: false)
    }

    var barcodeStatus: String {
        if barcodeReadIssue != nil, barcode != nil { return String(localized: "Original Code Kept") }
        if codes.count > 1 && !codes.contains(where: { $0.image == barcode }) { return String(localized: "Multiple Barcodes Found") }
        return barcode == nil ? String(localized: "Not Added") : String(localized: "Scanned")
    }

    var barcodeGuidance: String? {
        guard let barcodeReadIssue else { return nil }
        if barcode != nil { return String(localized: "Couldn’t read the barcode in this image.") }
        return barcodeReadIssue == .invalid
            ? String(localized: "Include the full barcode and the margins on both sides.")
            : String(localized: "No barcode found.")
    }

    mutating func applyBarcodeScan(_ result: ScanResult, replacing: Bool = true) {
        let check = result.barcodeCheck
        switch check {
        case .missing, .invalid, .needsConfirmation:
            barcodeReadIssue = check
            codes = []
        case .ok, .multiple:
            barcodeReadIssue = nil
            let previous = barcode
            applyBarcodes(result.codes)
            if replacing && barcode == nil { barcode = previous }
        }
    }

    mutating func selectBarcode(_ code: ScannedCode) {
        barcode = code.image
        barcodeReadIssue = nil
    }

    mutating func applyBarcodes(_ scannedCodes: [ScannedCode]) {
        guard !scannedCodes.isEmpty else { return }
        barcodeReadIssue = nil
        codes = scannedCodes
        barcode = codes.count == 1 ? codes.first?.image : nil
    }
}

// A capture session keeps the accepted field and retries only the other field.
struct ReceiptCaptureProgress {
    enum Target: Equatable {
        case both, number, barcode

        var readsNumber: Bool { self != .barcode }
        var readsBarcode: Bool { self != .number }

        var instruction: String {
            switch self {
            case .both: String(localized: "Frame the queue number and barcode.")
            case .number: String(localized: "Frame just the queue number on the same ticket.")
            case .barcode: String(localized: "Frame the full barcode, including the side margins.")
            }
        }

        var retryLabel: String {
            switch self {
            case .both: String(localized: "Retake Photo")
            case .number: String(localized: "Rescan Queue Number")
            case .barcode: String(localized: "Rescan Barcode")
            }
        }
    }

    private(set) var result = ScanResult(candidates: [], codes: [])

    var missingTarget: Target {
        if result.barcodeCheck == .ok { return .number }
        if !result.candidates.isEmpty { return .barcode }
        return .both
    }

    mutating func accept(_ scan: ScanResult, for target: Target) {
        let replaceNumber = target.readsNumber && result.numberCheck != .ok && !scan.candidates.isEmpty
        let candidates = replaceNumber ? scan.candidates : result.candidates
        let replaceBarcode = target.readsBarcode && result.barcodeCheck != .ok
        result = ScanResult(
            candidates: candidates,
            codes: replaceBarcode ? scan.codes : result.codes,
            unsupportedCodeCount: replaceBarcode ? scan.unsupportedCodeCount : result.unsupportedCodeCount,
            requiresNumberConfirmation: replaceNumber ? scan.requiresNumberConfirmation : result.requiresNumberConfirmation
        )
    }

    mutating func reopenNumber() {
        result = ScanResult(candidates: [], codes: result.codes,
                            unsupportedCodeCount: result.unsupportedCodeCount)
    }

    mutating func selectNumber(_ candidate: String) {
        guard result.candidates.contains(candidate),
              ScanResult(candidates: [candidate], codes: []).numberCheck == .ok else { return }
        result = ScanResult(candidates: [candidate], codes: result.codes,
                            unsupportedCodeCount: result.unsupportedCodeCount)
    }
}
