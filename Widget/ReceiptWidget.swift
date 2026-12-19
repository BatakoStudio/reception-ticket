import ActivityKit
import SwiftUI
import WidgetKit

@main
struct ReceiptWidgetBundle: WidgetBundle {
    var body: some Widget { widgetForOS() }

    private func widgetForOS() -> some Widget {
        if #available(iOS 18.0, *) {
            return WidgetBundleBuilder.buildOptional(WidgetBundleBuilder.buildLimitedAvailability(ReceiptWatchWidget()))
        }
        return WidgetBundleBuilder.buildOptional(WidgetBundleBuilder.buildLimitedAvailability(ReceiptWidget()))
    }
}

@available(iOS 18.0, *)
private struct ReceiptWatchWidget: Widget {
    var body: some WidgetConfiguration {
        ReceiptWidget().body.supplementalActivityFamilies([.small])
    }
}

struct ReceiptWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ReceiptActivity.self) { context in
            if context.isStale {
                Text("Queue Ticket")
            } else if #available(iOS 18.0, *) {
                ReceiptActivityContent(number: context.state.number, receiptID: context.attributes.receiptID)
            } else {
                ReceiptLockScreenView(number: context.state.number, receiptID: context.attributes.receiptID)
            }
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Text("Queue Number") }
                DynamicIslandExpandedRegion(.trailing) {
                    if !context.isStale { Text(context.state.number).monospacedDigit() }
                }
            } compactLeading: {
                Image(systemName: "ticket")
            } compactTrailing: {
                if !context.isStale { Text(context.state.number).monospacedDigit().lineLimit(1) }
            } minimal: {
                Image(systemName: "ticket")
            }
            .widgetURL(URL(string: "receptionticket://receipt/\(context.attributes.receiptID.uuidString)"))
        }
    }
}

@available(iOS 18.0, *)
private struct ReceiptActivityContent: View {
    @Environment(\.activityFamily) private var family
    let number: String
    let receiptID: UUID

    var body: some View {
        if family == .small {
            VStack(spacing: 0) {
                Text("Queue Number").font(.caption.weight(.semibold))
                GeometryReader { available in
                    // Size the visible digits to the remaining height, not the full font line box.
                    let fontSize = min(68, max(1, available.size.height * 1.24))
                    Text(number)
                        .font(.system(size: fontSize, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.12)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: available.size.width, height: available.size.height)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
        } else {
            ReceiptLockScreenView(number: number, receiptID: receiptID)
        }
    }
}

private struct ReceiptLockScreenView: View {
    let number: String
    let receiptID: UUID

    var body: some View {
        VStack(spacing: 2) {
            Text("Queue Number").font(.caption.weight(.semibold))
            Text(number)
                .font(.system(size: 64, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.2)
        }
        // Balance the space held for the icon so the number stays at the true center.
        .padding(.horizontal, 48)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .trailing) {
            Image(systemName: "barcode.viewfinder")
                .font(.title2)
                .accessibilityLabel("Open Ticket")
                .padding(.trailing, 16)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .widgetURL(URL(string: "receptionticket://receipt/\(receiptID.uuidString)"))
    }
}
