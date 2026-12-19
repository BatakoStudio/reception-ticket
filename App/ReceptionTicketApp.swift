#if DEBUG
import PhotosUI
#endif
import SwiftUI
import UIKit

@main
struct ReceptionTicketApp: App {
    var body: some Scene { WindowGroup { HomeView() } }
}

/// Centers the body in the page before navigation and footer insets, but keeps
/// it inside the scroll viewport when space is tight (keyboard, large text).
struct ReceiptPageCenter: Layout {
    let viewportHeight: CGFloat
    let pageCenter: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let body = subviews[0].sizeThatFits(.init(width: proposal.width, height: nil))
        return CGSize(width: body.width, height: max(body.height, viewportHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let bodyProposal = ProposedViewSize(width: bounds.width, height: nil)
        let halfHeight = subviews[0].sizeThatFits(bodyProposal).height / 2
        let center = min(max(pageCenter, halfHeight), max(halfHeight, bounds.height - halfHeight))
        subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.minY + center),
                          anchor: .center, proposal: bodyProposal)
    }
}

struct HomeView: View {
    @ScaledMetric(relativeTo: .largeTitle) private var numberSize: CGFloat = 80
    @ScaledMetric(relativeTo: .largeTitle) private var numberRowHeight: CGFloat = 96
    @Environment(\.scenePhase) private var phase
    @State private var receipt: Receipt?
    @State private var draft = ReceiptDraft()
    @State private var captureRoute: CaptureRoute?
    @State private var postCaptureAction: ScanResult.ReviewAction?

    private enum CaptureRoute: Identifiable {
        case receipt, barcode
        var id: Self { self }
    }
    @State private var editor = false
    @State private var manualNumberEntry = false
    @State private var editingNumber = false
    @State private var inlineNumber = ""
    @State private var display = false
    @State private var paymentRetakeRequested = false
    @State private var deleting = false
    @State private var busy = false
    @State private var alertMessage: String?
    @State private var activityStatus: ReceiptLiveActivity.Status?
    @FocusState private var numberFocused: Bool
#if DEBUG
    @State private var showVerification = false
#endif

    var body: some View {
        GeometryReader { page in
            navigationContent(pageCenterY: page.frame(in: .global).midY)
        }
    }

    private func navigationContent(pageCenterY: CGFloat) -> some View {
        NavigationStack {
            Group {
                if let receipt, !editor {
                    centeredBody(pageCenterY: pageCenterY) { receiptSummary(receipt) }
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            if !editingNumber {
                                deleteReceiptFooter
                                    .padding(.top, 8)
                                    .padding(.bottom, 18)
                            }
                        }
                } else if editor {
                    centeredBody(pageCenterY: pageCenterY) { editorView }
                } else {
                    welcomeScreen(pageCenterY: pageCenterY)
                }
            }
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(editor ? (manualNumberEntry ? String(localized: "Enter Queue Number") : String(localized: "Review Ticket")) : String(localized: "Queue Ticket"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if editor {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            numberFocused = false
                            editor = false
                            manualNumberEntry = false
                        } label: {
                            Label(String(localized: "Back"), systemImage: "chevron.backward")
                                .labelStyle(.iconOnly)
                        }
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button {
                        numberFocused = false
                    } label: {
                        Label(String(localized: "Hide Keyboard"), systemImage: "keyboard.chevron.compact.down")
                            .labelStyle(.iconOnly)
                    }
                }
            }
            .disabled(busy)
        }
        .task { refreshStoredReceipt() }
        .task(id: activeDeadline) {
            guard let deadline = activeDeadline else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            } catch { return }
            guard !Task.isCancelled else { return }
            refreshStoredReceipt()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            if phase == .active { refreshStoredReceipt() }
        }
        .task(id: activityTarget) {
            guard activityTarget != nil, let receipt else { return }
            let status = await ReceiptLiveActivity.ensureVisible(receipt)
            guard !Task.isCancelled else { return }
            activityStatus = status
        }
        .onOpenURL { url in
            guard url.scheme == "receptionticket", url.host == "receipt",
                  let current = refreshStoredReceipt(), url.lastPathComponent == current.id.uuidString else { return }
            cancelNumberEdit()
            receipt = current
            editor = false
            manualNumberEntry = false
            display = current.paymentBarcode != nil
        }
        .onChange(of: phase, initial: true) { _, value in
            if value == .active {
                refreshStoredReceipt()
            } else if value == .background {
                paymentRetakeRequested = false
                display = false
                activityStatus = nil
            }
        }
        .fullScreenCover(item: $captureRoute, onDismiss: finishCapturePresentation) { route in
            ReceiptCaptureView(barcodeOnly: route == .barcode) { result, action in
                postCaptureAction = action
                captureRoute = nil
                if let result { applyScan(result, barcodeOnly: route == .barcode, action: action) }
            }
        }
        .sheet(isPresented: $display, onDismiss: presentPaymentRetake) {
            if let png = receipt?.paymentBarcode {
                PaymentCodeView(storedCode: png, retake: dismissPaymentForRetake)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                    .presentationCornerRadius(26)
                    .presentationCompactAdaptation(.sheet)
            }
        }
#if DEBUG
        .sheet(isPresented: $showVerification) { BarcodeVerificationView() }
#endif
        .confirmationDialog(String(localized: "Delete this ticket?"), isPresented: $deleting, titleVisibility: .visible) {
            Button(String(localized: "Delete"), role: .destructive) { Task { await removeReceipt() } }
        } message: {
            Text(String(localized: "The queue number will also disappear from the Lock Screen."))
        }
        .alert(String(localized: "Ticket"), isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("OK", role: .cancel) { alertMessage = nil }
        } message: { Text(alertMessage ?? "") }
    }

    private struct ActivityTarget: Equatable {
        let id: UUID
        let number: String
    }

    private var activityTarget: ActivityTarget? {
        guard phase == .active, !editor, !display, let receipt, !receipt.isExpired() else { return nil }
        return ActivityTarget(id: receipt.id, number: receipt.number)
    }

    private var activeDeadline: Date? { phase == .active ? receipt?.expiresAt : nil }

    @discardableResult
    private func refreshStoredReceipt() -> Receipt? {
        do {
            guard let stored = try ReceiptStore.load() else { return nil }
            if stored.isExpired() {
                if receipt?.id == stored.id {
                    receipt = nil
                    cancelNumberEdit()
                    display = false
                    paymentRetakeRequested = false
                    captureRoute = nil
                    deleting = false
                    activityStatus = nil
                }
                Task { await ReceiptLiveActivity.end(receiptID: stored.id) }
                do { try ReceiptStore.clear() }
                catch { alertMessage = String(localized: "Couldn’t delete the ticket.") }
                return nil
            }
            // Existing installs did not record a creation date. Start their
            // first known expiry at the next midnight rather than guessing.
            let current = stored.assigningDeadlineIfNeeded()
            if current.expiresAt != stored.expiresAt { try ReceiptStore.save(current) }
            receipt = current
            return current
        } catch {
            if receipt?.isExpired() == true {
                receipt = nil
                display = false
                paymentRetakeRequested = false
                captureRoute = nil
                cancelNumberEdit()
            }
            alertMessage = String(localized: "Couldn’t open the ticket. Unlock your iPhone and try again.")
            return nil
        }
    }

    private func centeredBody<Content: View>(pageCenterY: CGFloat, @ViewBuilder _ content: () -> Content) -> some View {
        let page = content()
        return GeometryReader { viewport in
            ScrollView {
                ReceiptPageCenter(viewportHeight: viewport.size.height,
                                  pageCenter: pageCenterY - viewport.frame(in: .global).minY) {
                    page
                        .padding(24)
                        .frame(maxWidth: .infinity)
                }
            }
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
        }
    }

    private func welcomeScreen(pageCenterY: CGFloat) -> some View {
        centeredBody(pageCenterY: pageCenterY) { welcomeView }
#if DEBUG
            .safeAreaInset(edge: .bottom, spacing: 0) {
                welcomeFooter.padding(.bottom, 14)
            }
#endif
    }

    @ViewBuilder private var welcomeFooter: some View {
#if DEBUG
        Button { showVerification = true } label: {
            Label(String(localized: "Developer Tools"), systemImage: "wrench.and.screwdriver")
                .font(.footnote)
                .padding(.horizontal, 8)
                .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityHint(String(localized: "Opens the barcode comparison tool."))
#endif
    }

    private var welcomeView: some View {
        VStack(alignment: .leading, spacing: 16) {
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { captureRoute = .receipt } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "camera")
                            .font(.title2.weight(.semibold))
                            .frame(width: 46, height: 46)
                            .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 13))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(String(localized: "Scan with Camera")).font(.headline)
                            Text(String(localized: "Read your queue number and payment barcode"))
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.88))
                        }
                        Spacer(minLength: 6)
                        Image(systemName: "chevron.forward")
                            .font(.footnote.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(.white)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        RoundedRectangle(cornerRadius: 18).fill(Color(red: 0.10, green: 0.24, blue: 0.43))
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 18))
                }
                .buttonStyle(.plain)
            }
            Button(action: beginManualNumberEntry) {
                welcomeRow(String(localized: "Enter Queue Number Manually"), icon: "keyboard")
            }
            .buttonStyle(.plain)
            .background(.background, in: RoundedRectangle(cornerRadius: 18))

            Label(String(localized: "Scanned data stays on this device."), systemImage: "lock.shield")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func welcomeRow(_ title: String, icon: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(.tint)
                .frame(width: 26)
                .accessibilityHidden(true)
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
            Spacer(minLength: 4)
            Image(systemName: "chevron.forward")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    private func receiptSummary(_ receipt: Receipt) -> some View {
        VStack(spacing: 14) {
            numberCard(number: receipt.number, editing: editingNumber, savedReceipt: true)
            if !editingNumber {
                paymentButton(receipt)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var receiptNumberFont: Font {
        .system(size: numberSize, weight: .bold, design: .rounded)
    }

    private func numberCard(number: String, editing: Bool = false, savedReceipt: Bool = false) -> some View {
        VStack(spacing: 6) {
            if savedReceipt {
                HStack(spacing: 0) {
                    Text(String(localized: "Queue Number"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .overlay(alignment: .trailing) {
                    if !editing {
                        Button(action: beginNumberEdit) {
                            Image(systemName: "pencil")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.tint)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Edit Queue Number"))
                        .offset(x: 44)
                    }
                }
            } else if manualNumberEntry {
                Text(String(localized: "Queue Number"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            } else {
                Button { numberFocused = true } label: {
                    Label(String(localized: "Edit Queue Number"), systemImage: "pencil")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.tint)
                        .padding(.horizontal, 8)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Group {
                if editing {
                    numberField(savedReceipt ? $inlineNumber : $draft.number, autofocus: savedReceipt || manualNumberEntry)
                } else {
                    Text(number)
                        .font(receiptNumberFont)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.25)
                        .frame(height: numberRowHeight)
                        .accessibilityLabel(String(localized: "Queue number, \(number)"))
                        .accessibilityAddTraits(.isHeader)
                }
            }
            .frame(maxWidth: .infinity)

            if savedReceipt && editing {
                HStack(spacing: 14) {
                    Button(String(localized: "Cancel"), action: cancelNumberEdit)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    Button(String(localized: "Save"), action: saveNumberEdit)
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .frame(minHeight: 44)
                        .disabled(ReceiptDraft(number: inlineNumber).validNumber == nil)
                }
                .font(.subheadline.weight(.semibold))
            } else {
                Label(activityStatus?.message ?? String(localized: "Shown on Lock Screen"),
                      systemImage: activityStatus == nil || activityStatus == .active ? "lock" : "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(activityStatus == .unavailable || activityStatus == .disabled ? Color.primary : Color.secondary)
                    .multilineTextAlignment(.center)
                    .opacity(activityStatus == nil || receipt == nil ? 0 : 1)
                    .accessibilityHidden(activityStatus == nil || receipt == nil)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .background {
            RoundedRectangle(cornerRadius: 24).fill(.background)
            RoundedRectangle(cornerRadius: 24).fill(Color.accentColor.opacity(0.08))
        }
    }

    private func numberField(_ text: Binding<String>, autofocus: Bool) -> some View {
        TextField(String(localized: "Queue Number"), text: text, prompt: Text("—"))
            .font(receiptNumberFont)
            .monospacedDigit()
            .multilineTextAlignment(.center)
            .keyboardType(.numberPad)
            .textFieldStyle(.plain)
            .frame(height: numberRowHeight)
            .focused($numberFocused)
            .task {
                guard autofocus else { return }
                await Task.yield()
                if editingNumber || (editor && manualNumberEntry) { numberFocused = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { event in
                guard let field = event.object as? UITextField, field.keyboardType == .numberPad,
                      let original = field.text, !original.isEmpty, original == text.wrappedValue else { return }
                DispatchQueue.main.async {
                    guard field.isFirstResponder, field.text == original else { return }
                    field.selectedTextRange = field.textRange(from: field.beginningOfDocument, to: field.endOfDocument)
                }
            }
            .accessibilityLabel(String(localized: "Queue Number"))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Color.accentColor.opacity(numberFocused ? 1 : 0.30),
                                  lineWidth: numberFocused ? 2 : 1)
                    .allowsHitTesting(false)
            }
    }

    private func paymentButton(_ receipt: Receipt) -> some View {
        let hasCode = receipt.paymentBarcode != nil
        let status = receipt.needsBarcodeRescan ? String(localized: "Rescan Required") : String(localized: "Not Added")
        return VStack(spacing: 5) {
            Button {
                guard let current = refreshStoredReceipt(), current.id == receipt.id else { return }
                if current.paymentBarcode != nil { display = true }
                else { startPaymentScan() }
            } label: {
                Label(String(localized: "Payment Barcode"), systemImage: "barcode")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 22)
                    .frame(minHeight: 48)
                    .foregroundStyle(.tint)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                    .contentShape(.interaction, Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityValue(hasCode ? "" : status)
            .accessibilityHint(hasCode ? String(localized: "Shows the barcode for the payment machine.") : String(localized: "Scans the payment barcode on your paper ticket."))

            // Reserve the same space so the button doesn't move after scanning.
            Text(status)
                .font(.caption)
                .foregroundStyle(.secondary)
                .opacity(hasCode ? 0 : 1)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
    }

    private func dismissPaymentForRetake() {
        paymentRetakeRequested = true
        display = false
    }

    private func presentPaymentRetake() {
        guard paymentRetakeRequested else { return }
        paymentRetakeRequested = false
        guard phase != .background, receipt != nil else { return }
        startPaymentScan()
    }

    private func startPaymentScan() {
        guard refreshStoredReceipt() != nil else { return }
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            alertMessage = String(localized: "The camera is unavailable on this device.")
            return
        }
        captureRoute = .barcode
    }

    private func beginNumberEdit() {
        guard let receipt else { return }
        inlineNumber = receipt.number
        editingNumber = true
    }

    private func cancelNumberEdit() {
        numberFocused = false
        editingNumber = false
        inlineNumber = ""
    }

    private func saveNumberEdit() {
        guard let receipt = refreshStoredReceipt(), let number = ReceiptDraft(number: inlineNumber).validNumber else { return }
        guard number != receipt.number else { cancelNumberEdit(); return }
        do {
            let updated = receipt.withNumber(number)
            try ReceiptStore.save(updated)
            self.receipt = updated
            cancelNumberEdit()
        } catch {
            alertMessage = String(localized: "Couldn’t save the queue number.")
        }
    }

    private var deleteReceiptFooter: some View {
        Button(String(localized: "Delete Ticket")) { deleting = true }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(minHeight: 44)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var editorView: some View {
        VStack(spacing: 14) {
            numberCard(number: draft.number, editing: true)
            if draft.candidates.count > 1 || (draft.number.isEmpty && !draft.candidates.isEmpty) {
                numberCandidates
            }

            Button {
                numberFocused = false
                saveReceipt()
            } label: {
                Text(manualNumberEntry ? String(localized: "Save Queue Number") : draft.barcode == nil ? String(localized: "Save Number Without Barcode") : String(localized: "Save Ticket"))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(draft.validNumber == nil)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var numberCandidates: some View {
        Menu {
            ForEach(draft.candidates, id: \.self) { candidate in
                Button {
                    draft.number = candidate
                    numberFocused = false
                } label: {
                    if candidate == draft.number {
                        Label(candidate, systemImage: "checkmark")
                    } else {
                        Text(candidate)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(String(localized: "Number Suggestions"))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 8)
            .frame(minHeight: 44)
        }
    }

    private func beginManualNumberEntry() {
        draft = ReceiptDraft()
        manualNumberEntry = true
        editor = true
    }

    private func applyScan(_ result: ScanResult, barcodeOnly: Bool, action: ScanResult.ReviewAction? = nil) {
        if barcodeOnly {
            guard !editor, let receipt = refreshStoredReceipt() else { return }
            if let code = result.confirmedBarcode {
                saveBarcode(code.image, to: receipt)
            } else {
                alertMessage = receipt.paymentBarcode == nil
                    ? String(localized: "Couldn’t read the barcode.")
                    : String(localized: "Couldn’t read the barcode. The original was kept.")
            }
            return
        }
        manualNumberEntry = false
        draft = ReceiptDraft()
        draft.apply(result)

        if receipt == nil, result.canAutoRegister || action == .numberOnly {
            saveReceipt()
        } else {
            editor = true
        }
    }

    private func saveBarcode(_ code: Data, to receipt: Receipt) {
        do {
            let updated = receipt.withBarcode(code)
            try ReceiptStore.save(updated)
            self.receipt = updated
        } catch {
            alertMessage = String(localized: "Couldn’t save the payment barcode.")
        }
    }

    private func finishCapturePresentation() {
        let action = postCaptureAction
        postCaptureAction = nil
        guard editor else { return }
        if action == .enterNumber { numberFocused = true }
    }

    private func saveReceipt() {
        guard let validNumber = draft.validNumber else { return }
        let value = Receipt(id: receipt?.id ?? UUID(), number: validNumber, barcodePNG: draft.barcode)
        do {
            try ReceiptStore.save(value)
            activityStatus = nil
            receipt = value
            editor = false
            manualNumberEntry = false
            draft.candidates = []
            draft.barcode = nil
        } catch {
            editor = true
            alertMessage = String(localized: "Couldn’t save the ticket.")
        }
    }

    private func removeReceipt() async {
        busy = true
        defer { busy = false }
        do {
            try ReceiptStore.clear()
            cancelNumberEdit()
            receipt = nil
            draft = ReceiptDraft()
            activityStatus = nil
            await ReceiptLiveActivity.endAll()
        } catch { self.alertMessage = String(localized: "Couldn’t delete the ticket.") }
    }


}

private struct TicketCamera: UIViewControllerRepresentable {
    let finish: (Data?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(finish) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let controller = UIImagePickerController()
        controller.sourceType = .camera
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let finish: (Data?) -> Void
        init(_ finish: @escaping (Data?) -> Void) { self.finish = finish }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { finish(nil) }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let image = info[.originalImage] as? UIImage
            finish(image?.jpegData(compressionQuality: 0.98))
        }
    }
}

private struct PaymentCodeView: View {
    let storedCode: Data
    let retake: () -> Void
    @State private var image: UIImage?
    @State private var checking = true
    @State private var brightnessScreen: UIScreen?
    @State private var priorBrightness: CGFloat?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 14) {
                if checking {
                    ProgressView(String(localized: "Checking Barcode…"))
                } else if let image {
                    let limitWidth = min(geometry.size.width - 12, 720)
                    let limitHeight = max(1, geometry.size.height - 64)
                    let scale = min(max(1, limitWidth) / image.size.width, limitHeight / image.size.height)
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.none)
                        .frame(width: image.size.width * scale, height: image.size.height * scale)
                        .accessibilityLabel(String(localized: "Barcode for Payment"))
                    Text(String(localized: "Hold the barcode up to the scanner."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text(String(localized: "Couldn’t show the barcode."))
                    Text(String(localized: "Use your paper ticket instead."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .padding(.top, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            retakeControl
                .padding(.bottom, 4)
                .frame(maxWidth: .infinity)
        }
        .background(.white)
        .environment(\.colorScheme, .light)
        .accessibilityAction(.escape) { dismiss() }
        .task {
            let code = storedCode
            let sharpened = await Task.detached(priority: .userInitiated) {
                ReceiptScan.sharpenStoredBarcode(code, tallerLinearCode: true)
            }.value
            guard !Task.isCancelled else { return }
            if let sharpened { image = UIImage(data: sharpened) }
            checking = false
        }
        .onAppear { if phase == .active { increaseBrightness() } }
        .onDisappear { restoreBrightness() }
        .onChange(of: phase) { _, value in
            if value == .active { increaseBrightness() }
            else { restoreBrightness() }
        }
    }

    private var retakeControl: some View {
        Button(action: retake) {
            Text(String(localized: "Scan Barcode Again"))
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
        }
        .font(.footnote.weight(.medium))
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
        .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
    }

    private func increaseBrightness() {
        guard priorBrightness == nil,
              let screen = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })?.screen else { return }
        brightnessScreen = screen
        priorBrightness = screen.brightness
        screen.brightness = 1
    }

    private func restoreBrightness() {
        if let priorBrightness { brightnessScreen?.brightness = priorBrightness }
        priorBrightness = nil
        brightnessScreen = nil
    }
}

#if DEBUG
private struct BarcodeVerificationView: View {
    private enum Slot: Identifiable {
        case paper, phone
        var title: String { self == .paper ? String(localized: "Paper Ticket") : String(localized: "iPhone Payment Screen") }
        var id: Self { self }
        var step: String { self == .paper ? "01" : "02" }
        var icon: String { self == .paper ? "doc.text.viewfinder" : "iphone" }
        var detail: String {
            self == .paper ? String(localized: "Barcode printed on the ticket") : String(localized: "Payment barcode shown in the app")
        }
    }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var paper: DebugBarcodeReading?
    @State private var phone: DebugBarcodeReading?
    @State private var camera: Slot?
    @State private var paperPhoto: PhotosPickerItem?
    @State private var phonePhoto: PhotosPickerItem?
    @State private var errorText: String?
    @State private var loading = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    overview
                    if loading {
                        ProgressView(String(localized: "Checking Barcode…"))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                            .background(.background, in: RoundedRectangle(cornerRadius: 18))
                            .accessibilityAddTraits(.updatesFrequently)
                    } else if let paper, let phone {
                        resultCard(paper.compare(with: phone))
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 16) {
                            slot(.paper, reading: paper, photo: $paperPhoto)
                            slot(.phone, reading: phone, photo: $phonePhoto)
                        }
                        .frame(minWidth: 588)
                        VStack(spacing: 16) {
                            slot(.paper, reading: paper, photo: $paperPhoto)
                            slot(.phone, reading: phone, photo: $phonePhoto)
                        }
                    }
                    .disabled(loading)
                    Label(String(localized: "Scanned values may contain patient IDs. This tool does not save or send values or images."), systemImage: "lock.shield")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
                .padding(20)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(String(localized: "Barcode Comparison"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        clear(); dismiss()
                    } label: {
                        Label(String(localized: "Close"), systemImage: "xmark").labelStyle(.iconOnly)
                    }
                }
            }
        }
        .fullScreenCover(item: $camera) { slot in
            TicketCamera { data in
                camera = nil
                if let data {
                    loading = true
                    Task { await read(data, for: slot) }
                }
            }.ignoresSafeArea()
        }
        .onChange(of: paperPhoto) { _, item in fromPhoto(item, for: .paper) }
        .onChange(of: phonePhoto) { _, item in fromPhoto(item, for: .phone) }
        .alert(String(localized: "Scan Failed"), isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("OK", role: .cancel) { errorText = nil }
        } message: { Text(errorText ?? "") }
    }

    private var completedCount: Int { (paper == nil ? 0 : 1) + (phone == nil ? 0 : 1) }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                Image(systemName: "barcode.viewfinder")
                    .font(.title2.weight(.medium))
                    .padding(11)
                    .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 13))
                    .accessibilityHidden(true)
                Spacer()
                Text(String(localized: "For Development"))
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.14), in: Capsule())
            }
            Text(String(localized: "Compare Paper and Screen"))
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)
            Text(String(localized: "Scan the paper ticket and the iPhone payment screen separately. Include just one barcode per image."))
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.86))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 7) {
                ForEach(0..<2) { index in
                    Capsule()
                        .fill(index < completedCount ? Color(red: 0.42, green: 0.91, blue: 0.79) : .white.opacity(0.22))
                        .frame(height: 4)
                }
            }
            .accessibilityHidden(true)
            Text(String(localized: "\(completedCount) of 2 scanned"))
                .font(.caption.weight(.semibold).monospacedDigit())
        }
        .foregroundStyle(.white)
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 24)
                .fill(LinearGradient(
                    colors: [Color(red: 0.08, green: 0.16, blue: 0.27), Color(red: 0.08, green: 0.31, blue: 0.34)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
        }
    }

    private func slot(_ slot: Slot, reading: DebugBarcodeReading?, photo: Binding<PhotosPickerItem?>) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: slot.icon)
                    .font(.headline)
                    .foregroundStyle(.tint)
                    .frame(width: 42, height: 42)
                    .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                Spacer()
                Text(slot.step)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(slot.title).font(.headline).accessibilityAddTraits(.isHeader)
                Text(slot.detail).font(.footnote).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Image(systemName: reading == nil ? "circle.dotted" : "checkmark.circle.fill")
                    .foregroundStyle(reading == nil ? Color.secondary : Color.teal)
                    .accessibilityHidden(true)
                Text(reading.map { String(localized: "Scanned · \($0.format.replacingOccurrences(of: "VNBarcodeSymbology", with: ""))") } ?? String(localized: "Not Scanned"))
                    .foregroundStyle(.secondary)
            }
            .font(.footnote.weight(.medium))
            if let reading {
                decodedValues(reading)
            }
            VStack(spacing: 8) {
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button { camera = slot } label: {
                        Label(reading == nil ? String(localized: "Capture Image") : String(localized: "Retake Image"), systemImage: "camera")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                PhotosPicker(selection: photo, matching: .images) {
                    Label(String(localized: "Scan from Photo"), systemImage: "photo")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(.background, in: RoundedRectangle(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20).strokeBorder(Color.primary.opacity(0.08))
                .allowsHitTesting(false)
        }
    }

    private func decodedValues(_ reading: DebugBarcodeReading) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if phase != .active {
                Text(String(localized: "Scanned values are hidden"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if reading.displayedValues.isEmpty {
                Text(String(localized: "No values to display"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(reading.displayedValues, id: \.label) { field in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(field.label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(verbatim: field.value)
                            .font(.system(.body, design: .monospaced))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
        .privacySensitive()
    }

    private func resultCard(_ result: DebugBarcodeReading.Verdict) -> some View {
        let outcome = presentation(result)
        return VStack(alignment: .leading, spacing: 10) {
            Text(String(localized: "Comparison Result")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(spacing: 9) {
                Image(systemName: outcome.icon)
                    .foregroundStyle(outcome.color)
                    .accessibilityHidden(true)
                Text(outcome.title).accessibilityAddTraits(.isHeader)
            }
            .font(.title2.bold())
            Text(outcome.help).font(.subheadline)
            Divider()
            Label(String(localized: "Check separately whether the payment machine can scan the iPhone screen."), systemImage: "info.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(.background, in: RoundedRectangle(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20).strokeBorder(outcome.color.opacity(0.35))
                .allowsHitTesting(false)
        }
    }

    private func fromPhoto(_ item: PhotosPickerItem?, for slot: Slot) {
        guard let item else { return }
        loading = true
        Task {
            defer { if slot == .paper { paperPhoto = nil } else { phonePhoto = nil } }
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                set(nil, for: slot)
                errorText = String(localized: "Couldn’t open the photo.")
                loading = false
                return
            }
            await read(data, for: slot)
        }
    }

    private func read(_ data: Data, for slot: Slot) async {
        set(nil, for: slot)
        defer { loading = false }
        do {
            let result = try await Task.detached(priority: .userInitiated) { try DebugBarcodeReading.read(data) }.value
            set(result, for: slot)
        } catch DebugBarcodeReading.Failure.multiple {
            errorText = String(localized: "Multiple barcodes found. Capture only the one you want to compare.")
        } catch {
            errorText = String(localized: "Retake the photo, including the full barcode and its side margins.")
        }
    }
    private func set(_ value: DebugBarcodeReading?, for slot: Slot) {
        if slot == .paper { paper = value } else { phone = value }
    }
    private func clear() {
        paper = nil
        phone = nil
        paperPhoto = nil
        phonePhoto = nil
    }
    private func presentation(_ result: DebugBarcodeReading.Verdict) -> (title: String, icon: String, color: Color, help: String) {
        switch result {
        case .identical: return (String(localized: "Match"), "checkmark.circle.fill", .green, String(localized: "The format and encoded bytes match."))
        case .textOnly: return (String(localized: "Text Match Only"), "exclamationmark.circle", .orange, String(localized: "Encoded bytes were unavailable, so a full match could not be verified."))
        case .differentFormat: return (String(localized: "Different Formats"), "xmark.circle.fill", .red, String(localized: "The barcodes use different formats."))
        case .differentPayload: return (String(localized: "Different Contents"), "xmark.circle.fill", .red, String(localized: "The barcodes encode different values. Use the paper ticket for payment."))
        case .insufficient: return (String(localized: "Unable to Compare"), "questionmark.circle", .orange, String(localized: "The data needed to compare the barcodes was unavailable."))
        }
    }
}
#endif
