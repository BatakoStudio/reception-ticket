import Foundation

func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

var tokyo = Calendar(identifier: .gregorian)
tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
let registered = date("2026-12-19T14:50:00Z")
let midnight = date("2026-12-19T15:00:00Z")
let deadline = Receipt.deadline(after: registered, calendar: tokyo)
precondition(deadline == midnight)
let id = UUID()
let receipt = Receipt(id: id, number: "007", barcodePNG: nil, expiresAt: deadline)
precondition(!receipt.isExpired(at: midnight.addingTimeInterval(-1)))
precondition(receipt.isExpired(at: midnight))
precondition(receipt.isExpired(at: midnight.addingTimeInterval(1)))
precondition(Receipt.deadline(after: midnight, calendar: tokyo) == midnight.addingTimeInterval(86_400))

let barcode = receipt.withBarcode(Data([1, 2, 3]))
let edited = barcode.withNumber("008")
precondition(edited.expiresAt == deadline && edited.id == id && edited.number == "008")
precondition(edited.paymentBarcode == Data([1, 2, 3]))
let roundTrip = try JSONDecoder().decode(Receipt.self, from: JSONEncoder().encode(edited))
precondition(roundTrip.expiresAt == deadline && roundTrip.isExpired(at: midnight))

let legacyData = Data(#"{"id":"00000000-0000-0000-0000-000000000001","number":"007"}"#.utf8)
let legacy = try JSONDecoder().decode(Receipt.self, from: legacyData)
precondition(legacy.expiresAt == nil && legacy.number == "007")
let adopted = legacy.assigningDeadlineIfNeeded(at: registered, calendar: tokyo)
precondition(adopted.expiresAt == midnight && adopted.id == legacy.id)
precondition(adopted.assigningDeadlineIfNeeded(at: midnight, calendar: tokyo).expiresAt == midnight)

var daylightSaving = Calendar(identifier: .gregorian)
daylightSaving.timeZone = TimeZone(identifier: "America/New_York")!
let springDay = date("2026-03-08T05:00:00Z")
precondition(Receipt.deadline(after: springDay, calendar: daylightSaving) == springDay.addingTimeInterval(23 * 3_600))
print("Receipt expiry checks passed")
