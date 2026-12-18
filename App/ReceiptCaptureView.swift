import AVFoundation
import SwiftUI
import UIKit

struct ReceiptCaptureView: View {
    let barcodeOnly: Bool
    let finish: (ScanResult?, ScanResult.ReviewAction?) -> Void
    @Environment(\.scenePhase) private var phase
    @StateObject private var camera = ReceiptPhotoCamera()
    @State private var progress = ReceiptCaptureProgress()
    @State private var nextTarget: ReceiptCaptureProgress.Target = .both
    @State private var reviewing = false
    @State private var preview: UIImage?
    @State private var checking = false
    @State private var error: String?
    @State private var scanTask: Task<Void, Never>?
    @State private var completionTask: Task<Void, Never>?

    private var target: ReceiptCaptureProgress.Target { barcodeOnly ? .barcode : nextTarget }
    private var retryTarget: ReceiptCaptureProgress.Target {
        if barcodeOnly { return .barcode }
        if target == .number && progress.result.numberCheck != .ok { return .number }
        return progress.missingTarget
    }

    private var canRetakeAcceptedNumber: Bool {
        !barcodeOnly && target == .barcode && progress.result.numberCheck == .ok
    }

    var body: some View {
        GeometryReader { page in
            navigationContent(pageCenterY: page.frame(in: .global).midY)
        }
    }

    private func navigationContent(pageCenterY: CGFloat) -> some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    ReceiptPageCenter(viewportHeight: geometry.size.height,
                                      pageCenter: pageCenterY - geometry.frame(in: .global).minY) {
                        VStack(spacing: 14) {
                            Group {
                                if let preview {
                                    Image(uiImage: preview)
                                        .resizable()
                                        .scaledToFit()
                                        .accessibilityHidden(true)
                                } else {
                                    ReceiptCameraPreview(camera: camera)
                                        .accessibilityHidden(true)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: geometry.size.height * (reviewing ? 0.43 : 0.58))
                            .background(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .overlay {
                                if target == .barcode && preview == nil && !checking && camera.error == nil && error == nil {
                                    BarcodeAlignmentGuide()
                                        .allowsHitTesting(false)
                                        .accessibilityHidden(true)
                                }
                            }

                            if checking {
                                ProgressView(String(localized: "Checking Scan…"))
                            } else if reviewing {
                                verdict(progress.result)
                            } else if let error = error ?? camera.error {
                                Text(error).font(.subheadline)
                                if self.error != nil {
                                    retakeButton
                                }
                            } else {
                                if canRetakeAcceptedNumber { confirmedNumberWithRetake }
                                Text(target == .barcode && camera.liveBarcodeAvailable
                                     ? String(localized: "Line up the entire barcode inside the frame. It scans automatically.")
                                     : target.instruction)
                                    .font(.footnote).foregroundStyle(.secondary)
                                if target == .barcode && camera.liveBarcodeAvailable {
                                    Button(String(localized: "Take Photo Manually"), action: capturePhoto)
                                        .font(.footnote)
                                        .frame(minHeight: 44)
                                        .disabled(!camera.ready || camera.capturing)
                                } else {
                                    shutterButton
                                }
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .frame(maxWidth: 650)
                        .frame(maxWidth: .infinity)
                    }
                }
                .scrollBounceBehavior(.basedOnSize, axes: .vertical)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(target == .number ? String(localized: "Scan Queue Number") : target == .barcode ? String(localized: "Scan Barcode") : String(localized: "Scan Ticket"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        finish(nil, nil)
                    } label: {
                        Label(String(localized: "Close"), systemImage: "xmark").labelStyle(.iconOnly)
                    }
                }
            }
        }
        .onAppear { runCamera(for: target) }
        .onDisappear {
            scanTask?.cancel()
            completionTask?.cancel()
            camera.stop()
        }
        .onChange(of: phase) { _, phase in
            if phase == .background { finish(nil, nil) }
        }
    }

    private func verdict(_ result: ScanResult) -> some View {
        VStack(spacing: 10) {
            if !barcodeOnly {
                if canRetakeAcceptedNumber {
                    confirmedNumberWithRetake
                } else if result.numberCheck == .multiple || result.numberCheck == .needsConfirmation {
                    numberChoices(result.candidates)
                } else {
                    let title = result.numberCheck == .ok ? String(localized: "Queue number: \(result.candidates[0])") : String(localized: "Queue Number")
                    indicator(title, check: result.numberCheck)
                }
            }
            let multipleBarcodes = result.barcodeCheck == .multiple
            indicator(String(localized: "Barcode"), check: result.barcodeCheck,
                      status: multipleBarcodes ? String(localized: "Multiple Barcodes Detected") : nil)
            if result.canUsePhotoAutomatically(barcodeOnly: barcodeOnly) {
                Text(barcodeOnly ? String(localized: "Adding Barcode…") : String(localized: "Saving Ticket…"))
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                if multipleBarcodes {
                    Text(String(localized: "Frame only the payment barcode."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                retakeButton
                if !barcodeOnly, let action = result.reviewAction {
                    Button(action.title) { finish(result, action) }
                        .font(.subheadline)
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
                        .frame(minHeight: 44)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var confirmedNumberWithRetake: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                confirmedNumber
                Spacer(minLength: 4)
                retakeAcceptedNumberButton
            }
            VStack(alignment: .leading, spacing: 0) {
                confirmedNumber
                retakeAcceptedNumberButton
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
    }

    private var confirmedNumber: some View {
        Label(String(localized: "Queue number: \(progress.result.candidates.first ?? "")"), systemImage: "checkmark.circle.fill")
            .font(.subheadline.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(Color.teal)
            .fixedSize(horizontal: true, vertical: false)
    }

    private var retakeAcceptedNumberButton: some View {
        Button {
            progress.reopenNumber()
            startPreview(for: .number)
        } label: {
            Label(String(localized: "Retake Number Photo"), systemImage: "camera")
                .font(.footnote.weight(.medium))
                .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
        .disabled(camera.capturing)
    }

    private func numberChoices(_ candidates: [String]) -> some View {
        Menu {
            ForEach(candidates, id: \.self) { candidate in
                Button(candidate) {
                    progress.selectNumber(candidate)
                    completeIfReady()
                }
            }
        } label: {
            HStack {
                Text(String(localized: "Queue Number")).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Spacer()
                Label(candidates.count == 1 ? String(localized: "Confirm Number") : String(localized: "Choose a Number"), systemImage: "chevron.up.chevron.down")
                    .font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(.background, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var shutterButton: some View {
        let available = camera.ready && !camera.capturing
        return Button(action: capturePhoto) {
            ZStack {
                Circle()
                    .fill(Color(white: available ? 0.56 : 0.49))
                Circle()
                    .strokeBorder(Color(white: available ? 0.76 : 0.61), lineWidth: 1)
                Circle()
                    .fill(Color(white: available ? 1 : 0.72))
                    .padding(6)
            }
            .frame(width: 78, height: 78)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Take Photo"))
        .disabled(!available)
    }

    private var retakeButton: some View {
        Button(action: retake) {
            Label(retryTarget.retryLabel, systemImage: "camera")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 28)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.roundedRectangle(radius: 14))
        .controlSize(.large)
    }

    private func indicator(_ title: String, check: ScanResult.FieldCheck, status: String? = nil) -> some View {
        HStack {
            Text(title).font(.subheadline.weight(.semibold))
            Spacer()
            Label(status ?? check.text, systemImage: check == .ok ? "checkmark.circle.fill" : "exclamationmark.circle")
                .font(.subheadline)
                .foregroundStyle(check == .ok ? Color.teal : Color.primary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private func capturePhoto() {
        camera.capture { response in
            switch response {
            case .success(let data): inspect(data)
            case .failure: error = String(localized: "Couldn’t take the photo. Try again.")
            }
        }
    }

    private func runCamera(for target: ReceiptCaptureProgress.Target) {
        guard target == .barcode else { camera.start(); return }
        camera.start { code in
            camera.stop()
            preview = UIImage(data: code.image)
            progress.accept(ScanResult(candidates: [], codes: [code]), for: .barcode)
            reviewing = true
            completeIfReady()
        }
    }

    private func inspect(_ data: Data) {
        checking = true
        camera.stop()
        preview = UIImage(data: data)
        let target = self.target
        scanTask = Task {
            defer { checking = false }
            do {
                let scan = try await Task.detached(priority: .userInitiated) {
                    try ReceiptScan.read(data, includeNumber: target.readsNumber, includeBarcode: target.readsBarcode)
                }.value
                guard !Task.isCancelled else { return }
                progress.accept(scan, for: target)
                reviewing = true
                checking = false
                completeIfReady()
            } catch is CancellationError {
                return
            } catch {
                self.error = String(localized: "Couldn’t read the photo.")
            }
        }
    }

    private func completeIfReady() {
        let result = progress.result
        guard result.canUsePhotoAutomatically(barcodeOnly: barcodeOnly) else { return }
        completionTask?.cancel()
        completionTask = Task {
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            finish(result, nil)
        }
    }

    private func retake() {
        startPreview(for: retryTarget)
    }

    private func startPreview(for target: ReceiptCaptureProgress.Target) {
        completionTask?.cancel()
        nextTarget = target
        reviewing = false
        preview = nil
        error = nil
        runCamera(for: target)
    }
}

// Decorative only: neither the camera output nor the Vision input includes this view.
private struct BarcodeAlignmentGuide: View {
    var body: some View {
        GeometryReader { geometry in
            let width = min(geometry.size.width * 0.83, 440)
            let height = min(width * 0.27, geometry.size.height * 0.38)
            Canvas { context, size in
                let x = size.width - 3
                let y = size.height - 3
                let length = min(20, size.height * 0.28)
                var corners = Path()
                for (point, dx, dy) in [
                    (CGPoint(x: 3, y: 3), CGFloat(1), CGFloat(1)),
                    (CGPoint(x: x, y: 3), -1, 1),
                    (CGPoint(x: 3, y: y), 1, -1),
                    (CGPoint(x: x, y: y), -1, -1)
                ] {
                    corners.move(to: CGPoint(x: point.x, y: point.y + dy * length))
                    corners.addLine(to: point)
                    corners.addLine(to: CGPoint(x: point.x + dx * length, y: point.y))
                }
                context.stroke(corners, with: .color(.black.opacity(0.37)),
                               style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                context.stroke(corners, with: .color(.white.opacity(0.90)),
                               style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

                // Irregular decorative stripes, not a barcode encoding.
                let stripeWidths: [CGFloat] = [2, 1, 3, 1, 2, 4, 1, 2, 1, 3, 2, 1, 4, 2, 1, 3, 1]
                let units = stripeWidths.reduce(0, +) + CGFloat(stripeWidths.count - 1) * 2
                let unit = size.width * 0.70 / units
                var offset = size.width * 0.15
                var bars = Path()
                for stripe in stripeWidths {
                    bars.addRect(CGRect(x: offset, y: size.height * 0.22,
                                        width: unit * stripe, height: size.height * 0.56))
                    offset += unit * (stripe + 2)
                }
                context.fill(bars, with: .color(.white.opacity(0.23)))
                context.stroke(bars, with: .color(.black.opacity(0.22)), lineWidth: 0.5)
            }
            .frame(width: width, height: height)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private final class ReceiptPhotoCamera: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate, AVCaptureVideoDataOutputSampleBufferDelegate {
    enum Failure: Error { case capture }

    let session = AVCaptureSession()
    let device = ReceiptPhotoCamera.preferredRearCamera()

    private static func preferredRearCamera() -> AVCaptureDevice? {
        // Pick a virtual camera only when it can fall back to a focus-capable ultra-wide lens.
        for type in [AVCaptureDevice.DeviceType.builtInTripleCamera, .builtInDualWideCamera] {
            if let candidate = AVCaptureDevice.default(type, for: .video, position: .back),
               candidate.supportedFallbackPrimaryConstituentDevices.contains(where: {
                   $0.deviceType == .builtInUltraWideCamera &&
                       ($0.isFocusModeSupported(.continuousAutoFocus) || $0.isFocusModeSupported(.autoFocus))
               }) {
                return candidate
            }
        }
        return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
    }
    private let output = AVCapturePhotoOutput()
    private let frames = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "receipt.photo.camera")
    private var wantsRunning = false // main queue only
    private var configured = false // camera queue only
    private var rotation: CGFloat = 90 // camera queue only
    private var completion: ((Result<Data, Error>) -> Void)? // main queue only
    private var previewID = UUID() // main queue only
    private var focusRequestID = UUID() // main queue only
    private var onBarcode: ((ScannedCode) -> Void)? // main queue only
    private var liveID: UUID? // camera queue only
    private var focusRevision = 0 // camera queue only
    private var liveFocusRequestID = UUID() // camera queue only
    private var liveFocusGate = ReceiptScan.LiveFocusGate() // camera queue only
    private var tracker = ReceiptScan.LiveBarcodeTracker() // camera queue only
    private var lastFrameTime: TimeInterval = -.infinity // camera queue only

    @Published private(set) var ready = false
    @Published private(set) var liveBarcodeAvailable = false
    @Published private(set) var capturing = false
    @Published private(set) var error: String?

    func start(onBarcode: ((ScannedCode) -> Void)? = nil) {
        wantsRunning = true
        self.onBarcode = onBarcode
        previewID = UUID()
        let id = previewID
        liveBarcodeAvailable = false
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: startSession()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self, self.wantsRunning, self.previewID == id else { return }
                    if granted { self.startSession() }
                    else { self.error = String(localized: "Allow camera access in Settings.") }
                }
            }
        default:
            error = String(localized: "Allow camera access in Settings.")
        }
    }

    private func startSession() {
        error = nil
        let id = previewID
        let currentFocus = focusRequestID
        let live = onBarcode != nil
        queue.async {
            self.liveID = nil
            self.focusRevision += 1
            self.liveFocusRequestID = currentFocus
            self.resetLiveVerification()
            let firstStart = !self.configured
            if firstStart {
                guard let device = self.device, let input = try? AVCaptureDeviceInput(device: device) else {
                    DispatchQueue.main.async { self.error = String(localized: "Couldn’t start the camera.") }
                    return
                }
                self.session.beginConfiguration()
                self.session.sessionPreset = .photo
                guard self.session.canAddInput(input), self.session.canAddOutput(self.output) else {
                    self.session.commitConfiguration()
                    DispatchQueue.main.async { self.error = String(localized: "Couldn’t start the camera.") }
                    return
                }
                self.session.addInput(input)
                self.session.addOutput(self.output)
                self.session.commitConfiguration()
                self.configured = true
            }
            if live && !self.session.outputs.contains(where: { $0 === self.frames }) {
                self.session.beginConfiguration()
                if self.session.canAddOutput(self.frames) {
                    self.frames.alwaysDiscardsLateVideoFrames = true
                    self.frames.setSampleBufferDelegate(self, queue: self.queue)
                    self.session.addOutput(self.frames)
                }
                self.session.commitConfiguration()
            } else if !live && self.session.outputs.contains(where: { $0 === self.frames }) {
                self.session.beginConfiguration()
                self.session.removeOutput(self.frames)
                self.session.commitConfiguration()
            }
            let scanning = live && self.session.outputs.contains(where: { $0 === self.frames })
            if scanning {
                self.liveID = id
                self.rotateVideoOutput()
            }
            self.configureAutomaticFocus(initialSetup: firstStart)
            if !self.session.isRunning { self.session.startRunning() }
            let running = self.session.isRunning
            DispatchQueue.main.async {
                guard self.wantsRunning, self.previewID == id else { return }
                self.ready = running
                self.liveBarcodeAvailable = running && scanning
                if !running { self.error = String(localized: "Couldn’t start the camera.") }
            }
        }
    }

    private func configureAutomaticFocus(initialSetup: Bool) {
        guard let device else { return }
        do {
            try device.lockForConfiguration()
        } catch {
            return // Keep the device's default focus behavior if configuration is unavailable.
        }
        defer { device.unlockForConfiguration() }

        if initialSetup && device.isVirtualDevice {
            if device.primaryConstituentDeviceSwitchingBehavior != .unsupported {
                device.setPrimaryConstituentDeviceSwitchingBehavior(.auto, restrictedSwitchingBehaviorConditions: [])
            }
            // Start with the usual wide-angle framing; the system can still use the closer lens.
            if let wide = device.constituentDevices.firstIndex(where: { $0.deviceType == .builtInWideAngleCamera }),
               wide > 0, device.virtualDeviceSwitchOverVideoZoomFactors.indices.contains(wide - 1) {
                let wideZoom = CGFloat(device.virtualDeviceSwitchOverVideoZoomFactors[wide - 1].doubleValue)
                device.videoZoomFactor = max(device.minAvailableVideoZoomFactor,
                                             min(device.maxAvailableVideoZoomFactor, wideZoom))
            }
        }
        if device.isFocusPointOfInterestSupported {
            device.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5)
        }
        if device.isFocusModeSupported(.continuousAutoFocus) {
            device.focusMode = .continuousAutoFocus
        } else if device.isFocusModeSupported(.autoFocus) {
            device.focusMode = .autoFocus
        }
    }

    func stop() {
        wantsRunning = false
        previewID = UUID()
        onBarcode = nil
        ready = false
        liveBarcodeAvailable = false
        queue.async {
            self.liveID = nil
            self.focusRevision += 1
            self.resetLiveVerification()
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    func focus(at point: CGPoint, didRequest: @escaping () -> Void) {
        guard ready, !capturing, wantsRunning else { return }
        let id = previewID
        let requestID = UUID()
        focusRequestID = requestID
        queue.async {
            self.liveFocusRequestID = requestID
            self.resetLiveVerification()
            guard self.session.isRunning, let device = self.device,
                  device.isFocusPointOfInterestSupported else { return }
            let oneShot = device.isFocusModeSupported(.autoFocus)
            let continuous = device.isFocusModeSupported(.continuousAutoFocus)
            guard oneShot || continuous else { return }

            do { try device.lockForConfiguration() }
            catch { return }
            self.focusRevision += 1
            let revision = self.focusRevision
            device.focusPointOfInterest = point
            device.focusMode = oneShot ? .autoFocus : .continuousAutoFocus
            device.unlockForConfiguration()

            DispatchQueue.main.async {
                guard self.wantsRunning, self.previewID == id else { return }
                didRequest()
            }
            if oneShot && continuous {
                self.resumeContinuousFocus(device, revision: revision, remainingChecks: 12)
            }
        }
    }

    // Stay on the tapped point, and wait for the one-shot focus before resuming continuous focus.
    private func resumeContinuousFocus(_ device: AVCaptureDevice, revision: Int,
                                       remainingChecks: Int, sawAdjustment: Bool = false) {
        queue.asyncAfter(deadline: .now() + .milliseconds(120)) { [weak self] in
            guard let self, self.focusRevision == revision, self.session.isRunning,
                  device.isFocusModeSupported(.continuousAutoFocus) else { return }
            let adjusting = device.isAdjustingFocus
            if remainingChecks > 1 && (adjusting || !sawAdjustment) {
                self.resumeContinuousFocus(device, revision: revision, remainingChecks: remainingChecks - 1,
                                           sawAdjustment: sawAdjustment || adjusting)
                return
            }
            do { try device.lockForConfiguration() }
            catch { return }
            defer { device.unlockForConfiguration() }
            if device.focusMode == .autoFocus { device.focusMode = .continuousAutoFocus }
        }
    }

    func updateRotation(_ angle: CGFloat) {
        queue.async {
            self.rotation = angle
            self.rotateVideoOutput()
        }
    }

    private func rotateVideoOutput() {
        if let connection = frames.connection(with: .video), connection.isVideoRotationAngleSupported(rotation),
           connection.videoRotationAngle != rotation {
            connection.videoRotationAngle = rotation
        }
    }

    // This is called only on the camera queue.
    private func resetLiveVerification() {
        tracker = ReceiptScan.LiveBarcodeTracker()
        liveFocusGate = ReceiptScan.LiveFocusGate()
        lastFrameTime = -.infinity
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let id = liveID else { return }
        let time = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        // Observe every delivered frame for autofocus, even between recognition samples.
        guard liveFocusGate.allowsSample(isAdjusting: device?.isAdjustingFocus == true, at: time) else {
            tracker = ReceiptScan.LiveBarcodeTracker()
            lastFrameTime = -.infinity
            return
        }
        guard time - lastFrameTime >= ReceiptScan.LiveBarcodeTracker.minimumInterval else { return }
        lastFrameTime = time
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            _ = tracker.record(nil, at: time)
            return
        }
        let code = ReceiptScan.liveBarcode(in: buffer, tracker: &tracker, at: time)
        if device?.isAdjustingFocus == true {
            resetLiveVerification()
            return
        }
        guard let code else { return }
        let requestID = liveFocusRequestID
        DispatchQueue.main.async {
            guard self.wantsRunning, self.previewID == id, self.focusRequestID == requestID,
                  !self.capturing else { return }
            self.onBarcode?(code)
        }
    }

    func capture(_ finish: @escaping (Result<Data, Error>) -> Void) {
        guard ready, !capturing else { return }
        capturing = true
        completion = finish
        queue.async {
            if let connection = self.output.connection(with: .video),
               connection.isVideoRotationAngleSupported(self.rotation) {
                connection.videoRotationAngle = self.rotation
            }
            let settings = AVCapturePhotoSettings()
            settings.flashMode = .off
            self.output.capturePhoto(with: settings, delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        DispatchQueue.main.async {
            self.capturing = false
            let finish = self.completion
            self.completion = nil
            guard self.wantsRunning else { return }
            if let data { finish?(.success(data)) }
            else { finish?(.failure(error ?? Failure.capture)) }
        }
    }
}

private struct ReceiptCameraPreview: UIViewRepresentable {
    let camera: ReceiptPhotoCamera

    func makeUIView(context: Context) -> Preview {
        let preview = Preview()
        preview.connect(camera)
        return preview
    }

    func updateUIView(_ view: Preview, context: Context) {
        view.updatePreviewAngle()
    }

    final class Preview: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        private var videoLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        private var rotation: AVCaptureDevice.RotationCoordinator?
        private var observation: NSKeyValueObservation?
        private weak var camera: ReceiptPhotoCamera?
        private let focusIndicator = UIView()

        func connect(_ camera: ReceiptPhotoCamera) {
            self.camera = camera
            videoLayer.session = camera.session
            videoLayer.videoGravity = .resizeAspect
            let tap = UITapGestureRecognizer(target: self, action: #selector(refocus(_:)))
            tap.cancelsTouchesInView = false
            addGestureRecognizer(tap)

            focusIndicator.bounds = CGRect(x: 0, y: 0, width: 54, height: 54)
            focusIndicator.layer.cornerRadius = 8
            focusIndicator.layer.borderWidth = 2
            focusIndicator.layer.borderColor = UIColor.systemYellow.cgColor
            focusIndicator.layer.shadowColor = UIColor.black.cgColor
            focusIndicator.layer.shadowOpacity = 0.6
            focusIndicator.layer.shadowRadius = 2
            focusIndicator.layer.shadowOffset = .zero
            focusIndicator.isUserInteractionEnabled = false
            focusIndicator.alpha = 0
            addSubview(focusIndicator)

            if let device = camera.device {
                let rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: videoLayer)
                self.rotation = rotation
                observation = rotation.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] _, _ in
                    DispatchQueue.main.async { self?.updatePreviewAngle() }
                }
            }
        }

        @objc private func refocus(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended else { return }
            let location = gesture.location(in: self)
            let unitRect = CGRect(x: 0, y: 0, width: 1, height: 1)
            let visibleVideo = videoLayer.layerRectConverted(fromMetadataOutputRect: unitRect).intersection(bounds)
            guard !visibleVideo.isEmpty, visibleVideo.contains(location) else { return }
            let point = videoLayer.captureDevicePointConverted(fromLayerPoint: location)
            guard (0...1).contains(point.x), (0...1).contains(point.y) else { return }
            camera?.focus(at: point) { [weak self] in self?.showFocusIndicator(at: location) }
        }

        private func showFocusIndicator(at location: CGPoint) {
            focusIndicator.layer.removeAllAnimations()
            focusIndicator.center = location
            focusIndicator.alpha = 1
            UIView.animate(withDuration: 0.25, delay: 0.55, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.focusIndicator.alpha = 0
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            updatePreviewAngle()
        }

        func updatePreviewAngle() {
            guard let rotation else { return }
            let angle = rotation.videoRotationAngleForHorizonLevelPreview
            if let connection = videoLayer.connection, connection.isVideoRotationAngleSupported(angle) {
                if connection.videoRotationAngle != angle { connection.videoRotationAngle = angle }
            }
            camera?.updateRotation(rotation.videoRotationAngleForHorizonLevelCapture)
        }
    }
}
