import ActivityKit
import Foundation

struct ReceiptActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let number: String
    }
    let receiptID: UUID
}
