import Foundation

struct Receipt: Codable {
    let id: UUID
    private(set) var number: String
    let barcodePNG: Data?
    let barcodeVersion: Int?
    private(set) var expiresAt: Date?

    init(id: UUID, number: String, barcodePNG: Data?, expiresAt: Date? = Receipt.deadline(after: Date())) {
        self.id = id
        self.number = number
        self.barcodePNG = barcodePNG
        barcodeVersion = barcodePNG == nil ? nil : 2
        self.expiresAt = expiresAt
    }

    static func deadline(after date: Date, calendar: Calendar = .current) -> Date? {
        calendar.dateInterval(of: .day, for: date)?.end
    }

    func isExpired(at date: Date = Date()) -> Bool {
        expiresAt.map { date >= $0 } ?? false
    }

    func assigningDeadlineIfNeeded(at date: Date = Date(), calendar: Calendar = .current) -> Self {
        guard expiresAt == nil else { return self }
        var copy = self
        copy.expiresAt = Self.deadline(after: date, calendar: calendar)
        return copy
    }

    func withBarcode(_ code: Data) -> Self {
        Self(id: id, number: number, barcodePNG: code, expiresAt: expiresAt)
    }

    func withNumber(_ number: String) -> Self {
        var receipt = self
        receipt.number = number
        return receipt
    }

    // Codes saved by earlier versions must be rescanned from paper, not from our own screen.
    var paymentBarcode: Data? { barcodeVersion == 2 ? barcodePNG : nil }
    var needsBarcodeRescan: Bool { barcodePNG != nil && paymentBarcode == nil }
}
enum ReceiptStore {
    private static func path() throws -> URL {
        var folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        folder.appendPathComponent("CurrentReceipt", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        return folder.appendingPathComponent("receipt.json")
    }
    static func load() throws -> Receipt? {
        let url = try path()
        do { return try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }
    static func save(_ value: Receipt) throws {
        try JSONEncoder().encode(value).write(to: path(), options: [.atomic, .completeFileProtection])
    }
    static func clear() throws {
        do { try FileManager.default.removeItem(at: path()) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { }
    }
}
