#if DEBUG
import Foundation
import ImageIO
import Vision

struct DebugBarcodeReading: Sendable {
    enum Failure: Error { case invalidImage, notFound, multiple, unreadable }
    enum Verdict: Equatable {
        case identical, textOnly, differentFormat, differentPayload, insufficient
    }

    let format: String
    private let bytes: Data?
    private let text: String?
    private let gs1: Bool
    private let composite: VNBarcodeCompositeType
    private let supplemental: Data?
    private let supplementalText: String?

    struct DisplayValue: Equatable {
        let label: String
        let value: String
    }

    var displayedValues: [DisplayValue] {
        [
            Self.displayValue(text: text, bytes: bytes, label: String(localized: "Scanned Value")),
            Self.displayValue(text: supplementalText, bytes: supplemental, label: String(localized: "Supplemental Data"))
        ].compactMap { $0 }
    }

    static func displayValue(text: String?, bytes: Data?, label: String) -> DisplayValue? {
        if let text, !text.isEmpty {
            // Escape control characters for display. The comparison still uses the original data.
            let visible = text.unicodeScalars.map { scalar in
                CharacterSet.controlCharacters.contains(scalar)
                    ? String(format: "‹%02X›", scalar.value) : String(scalar)
            }.joined()
            return DisplayValue(label: label, value: visible)
        }
        guard let bytes, !bytes.isEmpty else { return nil }
        return DisplayValue(label: String(localized: "\(label) (hex)"),
                            value: bytes.map { String(format: "%02X", $0) }.joined(separator: " "))
    }

    static func read(_ data: Data) throws -> Self {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 4096
              ] as CFDictionary) else { throw Failure.invalidImage }
        let request = VNDetectBarcodesRequest()
        try VNImageRequestHandler(cgImage: image).perform([request])
        guard let observations = request.results, let first = observations.first else { throw Failure.notFound }
        guard observations.count == 1 else { throw Failure.multiple }
        guard first.payloadData != nil || first.payloadStringValue != nil else { throw Failure.unreadable }
        return Self(format: first.symbology.rawValue,
                    bytes: first.payloadData, text: first.payloadStringValue,
                    gs1: first.isGS1DataCarrier, composite: first.supplementalCompositeType,
                    supplemental: first.supplementalPayloadData, supplementalText: first.supplementalPayloadString)
    }

    func compare(with other: Self) -> Verdict {
        guard format == other.format, gs1 == other.gs1, composite == other.composite else {
            return .differentFormat
        }
        if let text, let rhs = other.text, text != rhs { return .differentPayload }
        if let supplementalText, let rhs = other.supplementalText, supplementalText != rhs {
            return .differentPayload
        }
        if let supplemental, let rhs = other.supplemental, supplemental != rhs { return .differentPayload }
        if let bytes, let rhs = other.bytes {
            guard bytes == rhs else { return .differentPayload }
            if composite.rawValue != 0 && (supplemental == nil || other.supplemental == nil) { return .insufficient }
            return .identical
        }
        if let text, let rhs = other.text, text == rhs { return .textOnly }
        return .insufficient
    }
}
#endif
