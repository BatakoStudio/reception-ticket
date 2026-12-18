import PhotosUI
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
    @State private var photo: PhotosPickerItem?
    @State private var barcodePhoto: PhotosPickerItem?
    @State private var selectingBarcodePhoto = false
    @State private var captureRoute: CaptureRoute?
    @State private var postCaptureAction: ScanResult.ReviewAction?

    private enum CaptureRoute: Identifiable {
        case receipt, barcode
        var id: Self { self }
    }
    @State private var editor = false
    @State private var choosingBarcode = false
    @State private var display = false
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
                            checkoutFooter
                                .padding(.top, 8)
                                .padding(.bottom, 18)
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
            .navigationTitle(editor ? "受付票を確認" : "受付番号メモ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if editor {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            numberFocused = false
                            editor = false
                        } label: {
                            Label("戻る", systemImage: "chevron.backward")
                                .labelStyle(.iconOnly)
                        }
                    }
                }
                if receipt != nil && !editor {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: beginEditing) {
                            Label("受付票を編集", systemImage: "pencil")
                        }
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button {
                        numberFocused = false
                    } label: {
                        Label("キーボードを閉じる", systemImage: "keyboard.chevron.compact.down")
                            .labelStyle(.iconOnly)
                    }
                }
            }
            .disabled(busy)
        }
        .task {
            do { receipt = try ReceiptStore.load() }
            catch { alertMessage = "受付票を開けませんでした。iPhoneのロック解除後にもう一度お試しください。" }
        }
        .task(id: activityTarget) {
            guard activityTarget != nil, let receipt else { return }
            let status = await ReceiptLiveActivity.ensureVisible(receipt)
            guard !Task.isCancelled else { return }
            activityStatus = status
        }
        .onOpenURL { url in
            guard url.scheme == "receptionticket", url.host == "receipt",
                  let current = (try? ReceiptStore.load()), url.lastPathComponent == current.id.uuidString else { return }
            receipt = current
            editor = false
            display = current.paymentBarcode != nil
        }
        .onChange(of: phase) { _, value in
            if value == .background {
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
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                defer { photo = nil }
                await scanPhoto(item, barcodeOnly: false)
            }
        }
        .photosPicker(isPresented: $selectingBarcodePhoto, selection: $barcodePhoto, matching: .images)
        .onChange(of: barcodePhoto) { _, item in
            guard let item else { return }
            Task {
                defer { barcodePhoto = nil }
                await scanPhoto(item, barcodeOnly: true)
            }
        }
        .sheet(isPresented: $choosingBarcode) {
            barcodeChoices
        }
        .sheet(isPresented: $display) {
            if let png = receipt?.paymentBarcode {
                PaymentCodeView(storedCode: png)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
                    .presentationCornerRadius(26)
                    .presentationCompactAdaptation(.sheet)
            }
        }
#if DEBUG
        .sheet(isPresented: $showVerification) { BarcodeVerificationView() }
#endif
        .confirmationDialog("この受付票を削除しますか？", isPresented: $deleting, titleVisibility: .visible) {
            Button("受付票を削除", role: .destructive) { Task { await removeReceipt() } }
        } message: {
            Text("支払いが済んでから削除してください。ロック画面の番号も消えます。")
        }
        .alert("受付票", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("OK", role: .cancel) { alertMessage = nil }
        } message: { Text(alertMessage ?? "") }
    }

    private struct ActivityTarget: Equatable {
        let id: UUID
        let number: String
    }

    private var activityTarget: ActivityTarget? {
        guard phase == .active, !editor, !display, let receipt else { return nil }
        return ActivityTarget(id: receipt.id, number: receipt.number)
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
            Label("開発ツール", systemImage: "wrench.and.screwdriver")
                .font(.footnote)
                .padding(.horizontal, 8)
                .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityHint("バーコード照合を開きます")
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
                            Text("カメラで読み取る").font(.headline)
                            Text("受付番号と会計バーコードを読み取る")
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
            VStack(spacing: 0) {
                PhotosPicker(selection: $photo, matching: .images) {
                    welcomeRow("写真から読み取る", icon: "photo")
                }
                Divider().padding(.leading, 54)
                Button { beginEditing(); numberFocused = true } label: {
                    welcomeRow("受付番号を手入力", icon: "keyboard")
                }
            }
            .buttonStyle(.plain)
            .background(.background, in: RoundedRectangle(cornerRadius: 18))

            Label("読み取った内容はこの端末内だけに保存します。", systemImage: "lock.shield")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            if busy { ProgressView("受付票を読み取り中") }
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
            numberCard(number: receipt.number)
            paymentCard(receipt)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var receiptNumberFont: Font {
        .system(size: numberSize, weight: .bold, design: .rounded)
    }

    private func numberCard(number: String, editing: Bool = false) -> some View {
        VStack(spacing: 6) {
            if editing {
                Button {
                    numberFocused = true
                } label: {
                    HStack(spacing: 5) {
                        Text("受付番号を編集")
                        Image(systemName: "pencil")
                            .font(.footnote.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tint)
                    .padding(.horizontal, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Text("受付番号")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Group {
                if editing {
                    TextField("受付番号", text: $draft.number, prompt: Text("—"))
                        .font(receiptNumberFont)
                        .monospacedDigit()
                        .multilineTextAlignment(.center)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.plain)
                            .frame(height: numberRowHeight)
                        .focused($numberFocused)
                        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { event in
                            guard let field = event.object as? UITextField, field.keyboardType == .numberPad,
                                  let original = field.text, !original.isEmpty, original == draft.number else { return }
                            // UIKit finishes placing the caret for the initial tap before selecting the number.
                            DispatchQueue.main.async {
                                guard field.isFirstResponder, field.text == original else { return }
                                field.selectedTextRange = field.textRange(from: field.beginningOfDocument,
                                                                          to: field.endOfDocument)
                            }
                        }
                        .accessibilityLabel("受付番号")
                        .overlay {
                            RoundedRectangle(cornerRadius: 14)
                                .strokeBorder(Color.accentColor.opacity(numberFocused ? 1 : 0.30),
                                              lineWidth: numberFocused ? 2 : 1)
                                .allowsHitTesting(false)
                        }
                    } else {
                    Text(number)
                        .font(receiptNumberFont)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.25)
                        .frame(height: numberRowHeight)
                        .accessibilityLabel("受付番号、\(number)")
                        .accessibilityAddTraits(.isHeader)
                }
            }
            .frame(maxWidth: .infinity)

            // Keep a shared status row so entering edit mode doesn't shift the card's height.
            Label(activityStatus?.message ?? "ロック画面表示：有効",
                  systemImage: activityStatus == nil || activityStatus == .active ? "lock" : "exclamationmark.circle")
                .font(.footnote)
                .foregroundStyle(activityStatus == .unavailable || activityStatus == .disabled ? Color.primary : Color.secondary)
                .multilineTextAlignment(.center)
                .opacity(activityStatus == nil || receipt == nil ? 0 : 1)
                .accessibilityHidden(activityStatus == nil || receipt == nil)
        }
        .frame(maxWidth: .infinity)
        .padding(20)
        .background {
            RoundedRectangle(cornerRadius: 24).fill(.background)
            RoundedRectangle(cornerRadius: 24).fill(Color.accentColor.opacity(0.08))
        }
    }

    private func paymentCard(_ receipt: Receipt) -> some View {
        let hasCode = receipt.paymentBarcode != nil
        return Button {
            if hasCode { display = true }
            else { beginEditing() }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "barcode.viewfinder")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 44, height: 44)
                    .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(hasCode ? "会計バーコード" : "バーコードを追加")
                        .font(.headline)
                    Text(hasCode ? "会計機にかざすコードを表示" :
                            receipt.needsBarcodeRescan ? "紙の受付票から読み直す" : "紙の受付票から読み取る")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: RoundedRectangle(cornerRadius: 18))
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
    }

    private var checkoutFooter: some View {
        Button("支払いが済んだら") { deleting = true }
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

            editorBarcodeCard

            Button {
                numberFocused = false
                saveReceipt()
            } label: {
                Text(receipt != nil ? "変更を保存" : draft.barcode == nil ? "番号だけ登録" : "受付票を登録")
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
                Text("番号候補")
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 8)
            .frame(minHeight: 44)
        }
    }

    private var editorBarcodeCard: some View {
        Menu {
            if draft.codes.count > 1 {
                Button("バーコード候補を選ぶ", systemImage: "list.bullet") {
                    numberFocused = false
                    choosingBarcode = true
                }
            }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button(draft.barcode == nil ? "撮影する" : "撮り直す", systemImage: "camera") {
                    numberFocused = false
                    captureRoute = .barcode
                }
            }
            Button("写真から読み取る", systemImage: "photo") {
                numberFocused = false
                selectingBarcodePhoto = true
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "barcode.viewfinder")
                    .font(.title3.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("会計バーコード").font(.headline)
                        .foregroundStyle(.primary)
                    Text(draft.barcodeStatus)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if let message = draft.barcodeGuidance {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "ellipsis")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.background, in: RoundedRectangle(cornerRadius: 18))
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .tint(.primary)
        .accessibilityHint("撮影、写真、読み取り候補などの操作を開きます")
    }

    private var barcodeChoices: some View {
        NavigationStack {
            List(draft.codes) { code in
                Button {
                    draft.selectBarcode(code)
                    choosingBarcode = false
                } label: {
                    HStack {
                        if let image = UIImage(data: code.image) {
                            Image(uiImage: image).resizable().interpolation(.none).scaledToFit().frame(height: 42)
                                .accessibilityHidden(true)
                        }
                        Spacer()
                        Image(systemName: draft.barcode == code.image ? "checkmark.circle.fill" : "circle")
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityLabel("バーコード \((draft.codes.firstIndex { $0.id == code.id } ?? 0) + 1)")
                .accessibilityAddTraits(draft.barcode == code.image ? .isSelected : [])
            }
            .navigationTitle("会計バーコードの候補")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        choosingBarcode = false
                    } label: {
                        Label("閉じる", systemImage: "xmark").labelStyle(.iconOnly)
                    }
                }
            }
        }
    }

    private func beginEditing() {
        draft = ReceiptDraft(number: receipt?.number ?? "", barcode: receipt?.paymentBarcode)
        editor = true
    }

    private func scanPhoto(_ item: PhotosPickerItem, barcodeOnly: Bool) async {
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { throw ReceiptScan.Failure.invalidImage }
            await scan(data, barcodeOnly: barcodeOnly)
        } catch { alertMessage = "写真を開けませんでした。" }
    }

    private func scan(_ data: Data, barcodeOnly: Bool) async {
        busy = true
        defer { busy = false }
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try ReceiptScan.read(data, includeNumber: !barcodeOnly)
            }.value
            applyScan(result, barcodeOnly: barcodeOnly)
        } catch { self.alertMessage = "受付票を読み取れませんでした。もう一度お試しください。" }
    }

    private func applyScan(_ result: ScanResult, barcodeOnly: Bool, action: ScanResult.ReviewAction? = nil) {
        if barcodeOnly { draft.applyBarcodeScan(result) }
        else { draft = ReceiptDraft(); draft.apply(result) }

        if !barcodeOnly, receipt == nil, result.canAutoRegister || action == .numberOnly {
            saveReceipt()
        } else {
            editor = true
        }
    }

    private func finishCapturePresentation() {
        let action = postCaptureAction
        postCaptureAction = nil
        guard editor else { return }
        if action == .enterNumber { numberFocused = true }
        if action == .chooseBarcode { choosingBarcode = true }
    }

    private func saveReceipt() {
        guard let validNumber = draft.validNumber else { return }
        let value = Receipt(id: receipt?.id ?? UUID(), number: validNumber, barcodePNG: draft.barcode)
        do {
            try ReceiptStore.save(value)
            activityStatus = nil
            receipt = value
            editor = false
            draft.candidates = []
            draft.codes = []
            draft.barcode = nil
        } catch {
            editor = true
            alertMessage = "受付票を保存できませんでした。"
        }
    }

    private func removeReceipt() async {
        busy = true
        defer { busy = false }
        do {
            try ReceiptStore.clear()
            receipt = nil
            draft = ReceiptDraft()
            activityStatus = nil
            await ReceiptLiveActivity.endAll()
        } catch { self.alertMessage = "受付票を削除できませんでした。" }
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
                    ProgressView("バーコードを確認中")
                } else if let image {
                    let limitWidth = min(geometry.size.width - 12, 720)
                    let limitHeight = max(1, geometry.size.height - 112)
                    let scale = min(max(1, limitWidth) / image.size.width, limitHeight / image.size.height)
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.none)
                        .frame(width: image.size.width * scale, height: image.size.height * scale)
                        .accessibilityLabel("会計用バーコード")
                    Text("読み取り口にかざしてください")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text("バーコードを表示できませんでした。")
                    Text("紙の受付票をお使いください。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .padding(.top, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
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
    private enum Slot: String, Identifiable {
        case paper = "紙の受付票", phone = "iPhoneの会計画面"
        var id: Self { self }
        var step: String { self == .paper ? "01" : "02" }
        var icon: String { self == .paper ? "doc.text.viewfinder" : "iphone" }
        var detail: String {
            self == .paper ? "紙に印刷されたバーコード" : "アプリで表示した会計バーコード"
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
                        ProgressView("バーコードを確認中")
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
                    Label("読み取った値には患者IDが含まれる場合があります。アプリは値や画像を保存・送信しません。", systemImage: "lock.shield")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
                .padding(20)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("バーコード照合")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        clear(); dismiss()
                    } label: {
                        Label("閉じる", systemImage: "xmark").labelStyle(.iconOnly)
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
        .alert("読み取りできませんでした", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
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
                Text("開発用")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(.white.opacity(0.14), in: Capsule())
            }
            Text("紙と画面を照合")
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)
            Text("紙の受付票とiPhoneの会計画面を別々に読み取ります。1枚にはバーコードを1つだけ入れてください。")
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
            Text("\(completedCount) / 2 読み取り済み")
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
                Text(slot.rawValue).font(.headline).accessibilityAddTraits(.isHeader)
                Text(slot.detail).font(.footnote).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Image(systemName: reading == nil ? "circle.dotted" : "checkmark.circle.fill")
                    .foregroundStyle(reading == nil ? Color.secondary : Color.teal)
                    .accessibilityHidden(true)
                Text(reading.map { "読取済み · " + $0.format.replacingOccurrences(of: "VNBarcodeSymbology", with: "") } ?? "未読み取り")
                    .foregroundStyle(.secondary)
            }
            .font(.footnote.weight(.medium))
            if let reading {
                decodedValues(reading)
            }
            VStack(spacing: 8) {
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button { camera = slot } label: {
                        Label(reading == nil ? "撮影する" : "撮り直す", systemImage: "camera")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                PhotosPicker(selection: photo, matching: .images) {
                    Label("写真から読み取る", systemImage: "photo")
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
                Text("読み取った値は非表示です")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if reading.displayedValues.isEmpty {
                Text("表示できる値がありません")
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
            Text("照合結果").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(spacing: 9) {
                Image(systemName: outcome.icon)
                    .foregroundStyle(outcome.color)
                    .accessibilityHidden(true)
                Text(outcome.title).accessibilityAddTraits(.isHeader)
            }
            .font(.title2.bold())
            Text(outcome.help).font(.subheadline)
            Divider()
            Label("会計機がiPhone画面から読み取れるかは、別途確認が必要です。", systemImage: "info.circle")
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
                errorText = "写真を開けませんでした。"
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
            errorText = "バーコードが複数見つかりました。比較したいもの１つだけを撮ってください。"
        } catch {
            errorText = "バーコード全体と左右の余白が入るように、もう一度撮ってください。"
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
        case .identical: return ("一致", "checkmark.circle.fill", .green, "規格と中身のバイト列が一致しました。")
        case .textOnly: return ("文字列のみ一致", "exclamationmark.circle", .orange, "バイト列は取得できず、完全一致は確認できません。")
        case .differentFormat: return ("規格が不一致", "xmark.circle.fill", .red, "２つのコードは同じ規格・形式ではありません。")
        case .differentPayload: return ("内容が不一致", "xmark.circle.fill", .red, "２つのコードの中身が異なります。会計には紙の受付票を使ってください。")
        case .insufficient: return ("判定できません", "questionmark.circle", .orange, "比較に必要なデータを取得できませんでした。")
        }
    }
}
#endif
