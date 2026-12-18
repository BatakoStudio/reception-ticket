import Foundation
import CoreGraphics

struct PrintedLine {
    let text: String
    let rect: CGRect // Vision coordinates, origin at bottom left
}

enum ReceiptRecognition {
    static func normalize(_ value: String) -> String {
        value.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? value
    }

    private static let numberPattern = try! NSRegularExpression(pattern: #"[0-9]+"#)

    // Suppress only the matched numbers, not the whole OCR line. A receipt may
    // print a date and the actual reception number on the same line.
    private static let nonTicketPatterns: [NSRegularExpression] = [
        #"(?<![0-9])(?:[0-9]{2,4}\s*年|(?:0?[1-9]|1[0-2])\s*月|(?:0?[1-9]|[12][0-9]|3[01])\s*日)"#,
        #"(?<![0-9])[0-9]{4}\s*[-/.]\s*(?:0?[1-9]|1[0-2])\s*[-/.]\s*(?:0?[1-9]|[12][0-9]|3[01])(?![0-9])"#,
        #"(?<![0-9])(?:0?[1-9]|1[0-2])\s*/\s*(?:0?[1-9]|[12][0-9]|3[01])(?![0-9])"#,
        #"(?<![0-9])(?:[01]?[0-9]|2[0-4])\s*:\s*[0-5][0-9](?:\s*:\s*[0-5][0-9])?(?![0-9])"#,
        #"(?<![0-9])(?:[01]?[0-9]|2[0-4])\s*時(?:\s*[0-5]?[0-9]\s*分)?(?:\s*[0-5]?[0-9]\s*秒)?"#,
        #"(?<![0-9])(?:[0-5]?[0-9]\s*[分秒])"#,
        #"(?<![0-9])0[0-9]{1,4}\s*[-‐‑−]\s*[0-9]{1,4}\s*[-‐‑−]\s*[0-9]{4}(?![0-9])"#,
        #"〒\s*[0-9]{3}\s*[-‐‑−]\s*[0-9]{4}(?![0-9])"#,
        #"(?:[¥￥]\s*[0-9]+(?:,[0-9]{3})*|(?<![0-9])[0-9]+(?:,[0-9]{3})*\s*円)"#
    ].map { try! NSRegularExpression(pattern: $0) }

    struct NumberSelection {
        let candidates: [String]
        let requiresConfirmation: Bool
    }

    private enum Field { case reception, patient }
    private static let receptionLabel = try! NSRegularExpression(pattern: #"受\s*付\s*番\s*号"#)
    private static let patientLabel = try! NSRegularExpression(
        pattern: #"患\s*者\s*(?:[I1L]\s*D|番\s*号)|診\s*察\s*券(?:\s*番\s*号)?"#,
        options: .caseInsensitive
    )
    private static let spacedDigits = try! NSRegularExpression(pattern: #"^\s*[0-9](?:\s+[0-9]){1,6}\s*$"#)

    static func candidates(in lines: [PrintedLine]) -> [String] { selection(in: lines).candidates }

    static func selection(in lines: [PrintedLine]) -> NumberSelection {
        let prepared = lines.map { line in
            let value = normalize(line.text)
            let range = NSRange(value.startIndex..., in: value)
            let fields = receptionLabel.matches(in: value, range: range).map { ($0.range, Field.reception) }
                + patientLabel.matches(in: value, range: range).map { ($0.range, Field.patient) }
            return (value: value, range: range, rect: line.rect, fields: fields)
        }
        let labels = prepared.flatMap { line in line.fields.map { (field: $0.1, rect: line.rect) } }

        func proximity(of box: CGRect, to label: CGRect) -> CGFloat? {
            let verticalGap = label.minY - box.maxY
            let horizontalOverlap = min(box.maxX, label.maxX) - max(box.minX, label.minX)
            if (-0.025...0.14).contains(verticalGap),
               horizontalOverlap > 0 || abs(box.midX - label.midX) < 0.08 {
                return max(0, verticalGap) + abs(box.midX - label.midX) * 0.15 + 0.02
            }
            let sameRow = abs(box.midY - label.midY) < max(box.height, label.height) * 0.55
            let rightGap = box.minX - label.maxX
            if sameRow && (-0.015...0.18).contains(rightGap) {
                return max(0, rightGap) + abs(box.midY - label.midY) * 0.2
            }
            return nil
        }

        var ranked: [(value: String, score: CGFloat, anchored: Bool)] = []
        for line in prepared {
            let nearby = labels.compactMap { entry -> (Field, CGFloat)? in
                guard entry.rect != line.rect, let distance = proximity(of: line.rect, to: entry.rect) else { return nil }
                // A small patient label must not suppress a much larger ticket number below it.
                if entry.field == .patient && line.rect.height > entry.rect.height * 2.2 { return nil }
                return (entry.field, distance)
            }.min { $0.1 < $1.1 }?.0
            let ignored = nonTicketPatterns.flatMap { $0.matches(in: line.value, range: line.range).map(\.range) }
            let trimmed = line.value.trimmingCharacters(in: .whitespacesAndNewlines)
            let spaced = line.fields.isEmpty && ignored.isEmpty
                && spacedDigits.firstMatch(in: line.value, range: line.range) != nil
            let numbers = spaced ? [line.range] : numberPattern.matches(in: line.value, range: line.range).map(\.range)
            for match in numbers {
                guard !ignored.contains(where: { NSIntersectionRange($0, match).length > 0 }),
                      !line.fields.contains(where: { NSIntersectionRange($0.0, match).length > 0 }),
                      let range = Range(match, in: line.value) else { continue }
                let number = spaced ? trimmed.filter { !$0.isWhitespace } : String(line.value[range])
                let preceding = line.fields.filter { NSMaxRange($0.0) <= match.location }
                    .max { NSMaxRange($0.0) < NSMaxRange($1.0) }?.1
                // If OCR splits a label and value across boxes, use their relative positions.
                // Long, unlabeled digit runs are much more likely to be patient IDs.
                guard preceding != .patient, (preceding == .reception || nearby != .patient),
                      number.utf8.count <= (preceding == .reception ? 20 : 7) else { continue }
                let anchored = preceding == .reception || (nearby == .reception && (spaced || trimmed == number))
                let score = line.rect.height * 1_000
                    + (preceding == .reception ? 1_000 : anchored ? 200 : 0)
                    + ((spaced || trimmed == number) ? 20 : 0)
                ranked.append((number, score, anchored))
            }
        }
        var seen = Set<String>()
        let candidates = ranked.sorted { $0.score > $1.score }.compactMap {
            seen.insert($0.value).inserted ? $0.value : nil
        }
        let needsConfirmation = candidates.count == 1 && !ranked.contains { $0.value == candidates[0] && $0.anchored }
        return NumberSelection(candidates: candidates, requiresConfirmation: needsConfirmation)
    }
}
