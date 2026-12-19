import ActivityKit
import Foundation

@MainActor
enum ReceiptLiveActivity {
    enum Status: Equatable {
        case active, disabled, unavailable

        var message: String {
            switch self {
            case .active: String(localized: "Shown on Lock Screen")
            case .disabled: String(localized: "Turn on Live Activities in Settings.")
            case .unavailable: String(localized: "Couldn’t show the number on the Lock Screen.")
            }
        }
    }

    private static var generation = 0

    static func ensureVisible(_ receipt: Receipt) async -> Status {
        guard !receipt.isExpired() else { return .unavailable }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return .disabled }
        let revision = generation
        let activities = Activity<ReceiptActivity>.activities
        let current = activities.first {
            $0.attributes.receiptID == receipt.id &&
                ($0.activityState == .active || $0.activityState == .stale)
        }
        let content = ActivityContent(state: ReceiptActivity.ContentState(number: receipt.number),
                                      staleDate: receipt.expiresAt)

        for activity in activities where activity.id != current?.id {
            guard !Task.isCancelled, generation == revision else { return .unavailable }
            await activity.end(nil, dismissalPolicy: .immediate)
        }

        guard !Task.isCancelled, generation == revision, !receipt.isExpired() else { return .unavailable }
        if let current, current.activityState == .active || current.activityState == .stale {
            if current.content.state.number != receipt.number || current.content.staleDate != receipt.expiresAt {
                await current.update(content)
            }
            guard !Task.isCancelled, generation == revision, !receipt.isExpired() else { return .unavailable }
            if current.activityState == .active { return .active }
        }

        do {
            _ = try Activity.request(attributes: ReceiptActivity(receiptID: receipt.id), content: content)
            return .active
        } catch {
            return ActivityAuthorizationInfo().areActivitiesEnabled ? .unavailable : .disabled
        }
    }

    static func end(receiptID: UUID) async {
        for activity in Activity<ReceiptActivity>.activities where activity.attributes.receiptID == receiptID {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    static func endAll() async {
        generation &+= 1
        for activity in Activity<ReceiptActivity>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
