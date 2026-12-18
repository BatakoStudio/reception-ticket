import CoreImage
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

struct ScannedCode: Identifiable, Sendable {
    let id = UUID()
    let format: String
    let image: Data
}
struct ScanResult: Sendable {
    let candidates: [String]
    let codes: [ScannedCode]
    var unsupportedCodeCount = 0
    var requiresNumberConfirmation = false

    enum FieldCheck: Equatable {
        case ok, missing, multiple, invalid, needsConfirmation

        var text: String {
            switch self {
            case .ok: "OK"
            case .missing: String(localized: "Not Detected")
            case .multiple: String(localized: "Multiple Results")
            case .invalid: String(localized: "Incomplete Scan")
            case .needsConfirmation: String(localized: "Needs Confirmation")
            }
        }
    }

    var numberCheck: FieldCheck {
        guard !candidates.isEmpty else { return .missing }
        guard candidates.count == 1 else { return .multiple }
        let number = candidates[0]
        guard number.utf8.count <= 20, number.utf8.allSatisfy({ (48...57).contains($0) }) else { return .invalid }
        return requiresNumberConfirmation ? .needsConfirmation : .ok
    }

    var barcodeCheck: FieldCheck {
        if unsupportedCodeCount > 0 { return .invalid }
        if codes.isEmpty { return .missing }
        return codes.count == 1 ? .ok : .multiple
    }

    var confirmedBarcode: ScannedCode? {
        barcodeCheck == .ok ? codes.first : nil
    }

    var canAutoRegister: Bool { numberCheck == .ok && confirmedBarcode != nil }

    func canUsePhotoAutomatically(barcodeOnly: Bool) -> Bool {
        barcodeOnly ? confirmedBarcode != nil : canAutoRegister
    }
    enum ReviewAction: Equatable {
        case numberOnly, enterNumber

        var title: String {
            switch self {
            case .numberOnly: String(localized: "Save Number Only")
            case .enterNumber: String(localized: "Enter Number Manually")
            }
        }
    }

    var reviewAction: ReviewAction? {
        if numberCheck != .ok { return .enterNumber }
        return confirmedBarcode == nil ? .numberOnly : nil
    }

    var hasUsableField: Bool {
        !candidates.isEmpty || !codes.isEmpty
    }
}

enum ReceiptScan {
    enum Failure: Error { case invalidImage }

    static func read(_ data: Data, includeNumber: Bool = true, includeBarcode: Bool = true) throws -> ScanResult {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 4096
              ] as CFDictionary) else { throw Failure.invalidImage }
        let numbers = includeNumber ? readNumbers(in: cg) : .init(candidates: [], requiresConfirmation: false)
        let codes = VNDetectBarcodesRequest()
        if includeBarcode { try? VNImageRequestHandler(cgImage: cg).perform([codes]) }
        let observations = codes.results ?? []
        let found = observations.sorted {
            if abs($0.boundingBox.midY - $1.boundingBox.midY) < 0.02 {
                return $0.boundingBox.midX < $1.boundingBox.midX
            }
            return $0.boundingBox.midY > $1.boundingBox.midY
        }.compactMap { observation -> ScannedCode? in
            guard let bytes = preserveSymbol(in: cg, observation: observation) else { return nil }
            return ScannedCode(format: observation.symbology.rawValue, image: bytes)
        }
        let rejected = observations.count - found.count
        // If there are multiple symbols and one fails validation, do not silently select another.
        return ScanResult(candidates: numbers.candidates, codes: rejected == 0 ? found : [],
                          unsupportedCodeCount: rejected, requiresNumberConfirmation: numbers.requiresConfirmation)
    }

    struct LiveFocusGate {
        static let settlingInterval: TimeInterval = 0.25
        private var stableSince: TimeInterval?

        mutating func allowsSample(isAdjusting: Bool, at time: TimeInterval) -> Bool {
            guard time.isFinite, !isAdjusting else {
                stableSince = nil
                return false
            }
            if let stableSince, time >= stableSince {
                return time - stableSince >= Self.settlingInterval
            }
            stableSince = time
            return false
        }
    }

    struct LiveBarcodeTracker {
        static let minimumInterval: TimeInterval = 0.35
        static let maximumInterval: TimeInterval = 0.85
        static let requiredMatches = 3

        struct Signature: Equatable {
            let format: VNBarcodeSymbology
            let data: Data?
            let text: String?
            let isGS1: Bool
            let supplementalType: VNBarcodeCompositeType
            let supplementalData: Data?
            let supplementalText: String?
        }

        private var last: (signature: Signature, time: TimeInterval, matches: Int)?

        mutating func record(_ signature: Signature?, at time: TimeInterval) -> Bool {
            guard let signature, time.isFinite else { last = nil; return false }
            guard let previous = last, previous.signature == signature,
                  time >= previous.time, time - previous.time <= Self.maximumInterval else {
                last = (signature, time, 1)
                return false
            }
            guard time - previous.time >= Self.minimumInterval else { return false }
            let matches = min(Self.requiredMatches, previous.matches + 1)
            last = (signature, time, matches)
            return matches == Self.requiredMatches
        }
    }

    static func liveBarcode(in buffer: CVPixelBuffer, tracker: inout LiveBarcodeTracker, at time: TimeInterval) -> ScannedCode? {
        let frame = CIImage(cvPixelBuffer: buffer)
        let scale = min(1, 1920 / max(frame.extent.width, frame.extent.height))
        let image = frame.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let raster = context.createCGImage(image, from: image.extent.integral) else {
            _ = tracker.record(nil, at: time)
            return nil
        }
        return liveBarcode(in: raster, tracker: &tracker, at: time)
    }

    static func liveBarcode(in image: CGImage, tracker: inout LiveBarcodeTracker, at time: TimeInterval) -> ScannedCode? {
        let request = VNDetectBarcodesRequest()
        try? VNImageRequestHandler(cgImage: image).perform([request])
        guard let observations = request.results, observations.count == 1, let code = observations.first,
              code.payloadData != nil || code.payloadStringValue != nil else {
            _ = tracker.record(nil, at: time)
            return nil
        }
        let signature = LiveBarcodeTracker.Signature(
            format: code.symbology, data: code.payloadData, text: code.payloadStringValue,
            isGS1: code.isGS1DataCarrier, supplementalType: code.supplementalCompositeType,
            supplementalData: code.supplementalPayloadData, supplementalText: code.supplementalPayloadString
        )
        guard tracker.record(signature, at: time),
              let png = preserveSymbol(in: image, observation: code) else { return nil }
        return ScannedCode(format: code.symbology.rawValue, image: png)
    }

    private static func readNumbers(in image: CGImage) -> ReceiptRecognition.NumberSelection {
        func recognize(_ input: CGImage, languages: [String]) -> [PrintedLine] {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = languages
            request.usesLanguageCorrection = false
            try? VNImageRequestHandler(cgImage: input).perform([request])
            return (request.results ?? []).compactMap { item in
                guard let top = item.topCandidates(1).first else { return nil }
                return PrintedLine(text: top.string, rect: item.boundingBox)
            }
        }

        var lines = recognize(image, languages: ["ja-JP", "en-US"])
        let initial = ReceiptRecognition.selection(in: lines)
        if initial.candidates.count == 1 && !initial.requiresConfirmation { return initial }

        // A very large number can be missed in a full receipt. Retry overlapping top/bottom
        // crops without language correction, excluding text clipped by an internal crop edge.
        let height = image.height
        let sliceHeight = height * 3 / 5
        guard sliceHeight > 0 else { return initial }
        for top in [0, height - sliceHeight] {
            guard let crop = image.cropping(to: CGRect(x: 0, y: top, width: image.width, height: sliceHeight)) else { continue }
            let scaledHeight = CGFloat(sliceHeight) / CGFloat(height)
            let lower = CGFloat(height - top - sliceHeight) / CGFloat(height)
            for line in recognize(crop, languages: ["ja-JP", "en-US"]) {
                if lower > 0 && line.rect.minY < 0.025 { continue }
                if top > 0 && line.rect.maxY > 0.975 { continue }
                let rect = CGRect(x: line.rect.minX, y: lower + line.rect.minY * scaledHeight,
                                  width: line.rect.width, height: line.rect.height * scaledHeight)
                lines.append(PrintedLine(text: line.text, rect: rect))
            }
        }
        return ReceiptRecognition.selection(in: lines)
    }

    private static let context = CIContext()

    private static func preserveSymbol(in image: CGImage, observation original: VNBarcodeObservation) -> Data? {
        guard original.payloadData != nil || original.payloadStringValue != nil else { return nil }
        // Use the printed pattern itself. Re-encoding a string (especially Code 128) can
        // change bar sequences despite a successful decode. No encoder is used here.
        let width = CGFloat(image.width), height = CGFloat(image.height)
        func pixel(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * width, y: point.y * height) }
        let corners = [pixel(original.topLeft), pixel(original.topRight),
                       pixel(original.bottomRight), pixel(original.bottomLeft)]
        // Reject symbols against a photo edge; artificially adding margin cannot recover missing bars.
        guard corners.allSatisfy({ $0.x >= 2 && $0.x <= width - 2 &&
                                   $0.y >= 2 && $0.y <= height - 2 }) else { return nil }
        guard let corrected = CIFilter(name: "CIPerspectiveCorrection", parameters: [
            kCIInputImageKey: CIImage(cgImage: image),
            "inputTopLeft": CIVector(cgPoint: corners[0]),
            "inputTopRight": CIVector(cgPoint: corners[1]),
            "inputBottomRight": CIVector(cgPoint: corners[2]),
            "inputBottomLeft": CIVector(cgPoint: corners[3])
        ])?.outputImage, !corrected.extent.isEmpty,
              let crop = context.createCGImage(corrected, from: corrected.extent.integral) else { return nil }

        let xPad = max(24, crop.width / 6), yPad = max(16, crop.height / 9)
        guard let bitmap = CGContext(data: nil, width: crop.width + 2*xPad, height: crop.height + 2*yPad,
                                     bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                     bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height))
        bitmap.interpolationQuality = .none
        bitmap.draw(crop, in: CGRect(x: xPad, y: yPad, width: crop.width, height: crop.height))
        guard let image = bitmap.makeImage() else { return nil }
        return verifiedMonochrome(image, matching: original)
    }

    // Also enhance already registered, source-preserving codes without changing their stored data.
    static func sharpenStoredBarcode(_ data: Data, tallerLinearCode: Bool = false) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let reference = VNDetectBarcodesRequest()
        do { try VNImageRequestHandler(cgImage: image).perform([reference]) }
        catch { return nil }
        guard let codes = reference.results, codes.count == 1, let original = codes.first,
              original.payloadData != nil || original.payloadStringValue != nil else { return nil }
        return verifiedMonochrome(image, matching: original, tallerLinearCode: tallerLinearCode)
    }

    private static func verifiedMonochrome(
        _ image: CGImage, matching original: VNBarcodeObservation, tallerLinearCode: Bool = false
    ) -> Data? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, w <= 6000, h <= 6000 else { return nil }
        let gray = CGColorSpaceCreateDeviceGray()
        var luminance = [UInt8](repeating: 255, count: w * h)
        let drawn = luminance.withUnsafeMutableBytes { storage -> Bool in
            guard let bitmap = CGContext(data: storage.baseAddress, width: w, height: h,
                                         bitsPerComponent: 8, bytesPerRow: w, space: gray,
                                         bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            bitmap.setFillColor(gray: 1, alpha: 1)
            bitmap.fill(CGRect(x: 0, y: 0, width: w, height: h))
            bitmap.interpolationQuality = .none
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        // Measure the center of the crop rather than the added white margin.
        // The threshold changes luminance without geometrically moving the bars.
        var histogram = [Int](repeating: 0, count: 256)
        for y in (h/4)..<(h - h/4) {
            for x in (w/5)..<(w - w/5) { histogram[Int(luminance[y*w + x])] += 1 }
        }
        guard let threshold = separationThreshold(histogram) else { return nil }
        let candidates = [threshold, threshold - 12, threshold + 12, threshold - 24, threshold + 24]
        let linear = !original.isGS1DataCarrier && isUniformLinear(original.symbology)
        for cutoff in candidates where (1...254).contains(cutoff) {
            if linear {
                // For a one-dimensional symbol the pattern runs horizontally. Sample across
                // several central rows, then extend that measured pattern as straight bars.
                // Do not regenerate the bar sequence from the decoded string.
                let rows = [50, 45, 55, 40, 60, 35, 65].map { y -> [UInt8] in
                    let offset = min(h - 1, h * y / 100) * w
                    return luminance[offset..<(offset + w)].map { Int($0) <= cutoff ? 0 : 255 }
                }
                let consensus: [UInt8] = (0..<w).map { x in
                    let black = rows.reduce(0) { $0 + ($1[x] == 0 ? 1 : 0) }
                    return black * 2 > rows.count ? 0 : 255
                }
                var tested = Set<Data>()
                for row in [consensus] + rows {
                    let stripe = Data(row)
                    guard row.contains(0), tested.insert(stripe).inserted else { continue }
                    // A taller on-screen linear symbol keeps the original x-axis exactly:
                    // extend its bars by repeating the same row, retaining the quiet zones.
                    // Verify the enlarged result independently before offering it for payment.
                    let tallHeight = max(h, w * 42 / 100)
                    let heights = tallerLinearCode && tallHeight > h ? [tallHeight, h] : [h]
                    for height in heights {
                        let margin = min(32, height / 10)
                        let whiteRow = Data(repeating: 255, count: w)
                        var pixels = Data(capacity: w * height)
                        for y in 0..<height {
                            pixels.append(y < margin || y >= height - margin ? whiteRow : stripe)
                        }
                        if let valid = validatedPNG(pixels, width: w, height: height, original: original) {
                            return valid
                        }
                    }
                }
            } else {
                // QR and stacked symbols encode data vertically as well as horizontally.
                let pixels = Data(luminance.map { Int($0) <= cutoff ? UInt8(0) : UInt8(255) })
                if let valid = validatedPNG(pixels, width: w, height: h, original: original) {
                    return valid
                }
            }
        }
        return nil
    }

    private static func isUniformLinear(_ format: VNBarcodeSymbology) -> Bool {
        switch format {
        case .code128, .code39, .code39Checksum, .code39FullASCII, .code39FullASCIIChecksum,
             .code93, .code93i, .codabar, .i2of5, .i2of5Checksum, .itf14, .msiPlessey:
            return true
        default:
            return false
        }
    }

    private static func validatedPNG(_ pixels: Data, width: Int, height: Int, original: VNBarcodeObservation) -> Data? {
        guard let provider = CGDataProvider(data: pixels as CFData),
              let binary = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                                   bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                                   provider: provider, decode: nil, shouldInterpolate: false,
                                   intent: .defaultIntent) else { return nil }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [original.symbology]
        try? VNImageRequestHandler(cgImage: binary).perform([request])
        guard let matches = request.results, matches.count == 1, let candidate = matches.first,
              candidate.symbology == original.symbology,
              candidate.isGS1DataCarrier == original.isGS1DataCarrier,
              candidate.payloadStringValue == original.payloadStringValue,
              candidate.payloadData == original.payloadData,
              candidate.supplementalCompositeType == original.supplementalCompositeType,
              candidate.supplementalPayloadString == original.supplementalPayloadString,
              candidate.supplementalPayloadData == original.supplementalPayloadData else { return nil }
        let buffer = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(output, binary, nil)
        return CGImageDestinationFinalize(output) ? buffer as Data : nil
    }

    private static func separationThreshold(_ histogram: [Int]) -> Int? {
        let total = histogram.reduce(0, +)
        let sum = histogram.enumerated().reduce(0) { $0 + $1.offset * $1.element }
        var lowCount = 0, lowSum = 0
        var best = -1.0, first = 0, last = 0
        for i in 0..<255 {
            lowCount += histogram[i]
            lowSum += i * histogram[i]
            let highCount = total - lowCount
            guard lowCount > 0, highCount > 0 else { continue }
            let difference = Double(lowSum) / Double(lowCount) - Double(sum - lowSum) / Double(highCount)
            let score = Double(lowCount) * Double(highCount) * difference * difference
            if score > best { best = score; first = i; last = i }
            else if score == best { last = i }
        }
        return best > 0 ? max(1, (first + last) / 2) : nil
    }
}
