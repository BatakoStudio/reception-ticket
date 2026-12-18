import ActivityKit
import Foundation

struct Receipt: Codable {
    let id: UUID
    private(set) var number: String
    let barcodePNG: Data?
    let barcodeVersion: Int?

    init(id: UUID, number: String, barcodePNG: Data?) {
        self.id = id
        self.number = number
        self.barcodePNG = barcodePNG
        barcodeVersion = barcodePNG == nil ? nil : 2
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
