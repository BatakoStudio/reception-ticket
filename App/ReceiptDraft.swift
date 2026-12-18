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
        if barcodeReadIssue != nil, barcode != nil { return "元のコードを保持" }
        if codes.count > 1 && !codes.contains(where: { $0.image == barcode }) { return "候補あり" }
        return barcode == nil ? "未登録" : "読み取り済み"
    }

    var barcodeGuidance: String? {
        guard let barcodeReadIssue else { return nil }
        if barcode != nil { return "今回の画像からは読み取れませんでした。" }
        return barcodeReadIssue == .invalid
            ? "バーコード全体と左右の余白を入れてください。"
            : "バーコードが見つかりませんでした。"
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
            case .both: "受付番号とバーコードが入るように撮影"
            case .number: "同じ受付票の受付番号だけを撮影"
            case .barcode: "バーコード全体と左右の余白を入れて撮影"
            }
        }

        var retryLabel: String {
            switch self {
            case .both: "再撮影"
            case .number: "受付番号だけ撮り直す"
            case .barcode: "バーコードだけ撮り直す"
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
