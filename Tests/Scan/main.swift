import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Vision

let code = "0000123456"
let filter = CIFilter(name: "CICode128BarcodeGenerator", parameters: [
    "inputMessage": Data(code.utf8), "inputQuietSpace": 12
])!
let ci = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 4, y: 3))
let codeImage = CIContext().createCGImage(ci, from: ci.extent)!
let canvas = CGContext(data: nil, width: 1100, height: 930, bitsPerComponent: 8, bytesPerRow: 0,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
canvas.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
canvas.fill(CGRect(x: 0, y: 0, width: 1100, height: 930))
canvas.draw(codeImage, in: CGRect(x: 90, y: 680, width: codeImage.width, height: codeImage.height))
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(cgContext: canvas, flipped: false)
for (text, x, y, size) in [("患者ID 0001020304", 90, 600, 42), ("受付番号", 490, 410, 50), ("037", 490, 218, 126)] {
    (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [
        .font: NSFont.systemFont(ofSize: CGFloat(size)), .foregroundColor: NSColor.black
    ])
}
NSGraphicsContext.restoreGraphicsState()
let data = NSMutableData()
let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, canvas.makeImage()!, nil)
precondition(CGImageDestinationFinalize(dest))
let result = try ReceiptScan.read(data as Data)
guard result.candidates.first == "037", result.codes.count == 1 else {
    fatalError("Expected 037 and one independently verified barcode: numbers=\(result.candidates), codes=\(result.codes.count)")
}
precondition(result.canAutoRegister)
let barcodeOnly = try ReceiptScan.read(data as Data, includeNumber: false)
precondition(barcodeOnly.candidates.isEmpty && barcodeOnly.codes.count == 1)
let numberOnly = try ReceiptScan.read(data as Data, includeBarcode: false)
precondition(numberOnly.candidates == ["037"] && numberOnly.codes.isEmpty && numberOnly.unsupportedCodeCount == 0)
if let path = CommandLine.arguments.dropFirst().first {
    try (data as Data).write(to: URL(fileURLWithPath: path))
}
func decode(_ bytes: Data) throws -> VNBarcodeObservation {
    let request = VNDetectBarcodesRequest()
    try VNImageRequestHandler(data: bytes).perform([request])
    precondition(request.results?.count == 1)
    return request.results!.first!
}
var liveTracker = ReceiptScan.LiveBarcodeTracker()
let liveFrame = canvas.makeImage()!
precondition(ReceiptScan.liveBarcode(in: liveFrame, tracker: &liveTracker, at: 1) == nil)
precondition(ReceiptScan.liveBarcode(in: liveFrame, tracker: &liveTracker, at: 2) == nil) // stale run starts over
precondition(ReceiptScan.liveBarcode(in: liveFrame, tracker: &liveTracker, at: 2.02) == nil)
precondition(ReceiptScan.liveBarcode(in: liveFrame, tracker: &liveTracker, at: 2.36) == nil)
let liveCode = ReceiptScan.liveBarcode(in: liveFrame, tracker: &liveTracker, at: 2.72)!
let received = try decode(liveCode.image)
precondition(received.symbology == .code128 && received.payloadStringValue == code)
print("Passed live barcode: stable same code and source-preserving validation")
let output = try decode(result.codes[0].image)
precondition(output.symbology == .code128 && output.payloadStringValue == code)
let qrText = "TEST-00037"
let qr = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(qrText.utf8)])!.outputImage!
let qi = qr.transformed(by: CGAffineTransform(scaleX: 8, y: 8)).composited(over: CIImage(color: .white))
    .cropped(to: qr.extent.applying(CGAffineTransform(scaleX: 8, y: 8)).insetBy(dx: -40, dy: -40))
let qrBytes = CIContext().pngRepresentation(of: qi, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())!
let preservedQR = try ReceiptScan.read(qrBytes, includeNumber: false)
precondition(preservedQR.codes.count == 1)
let qrOutput = try decode(preservedQR.codes[0].image)
precondition(qrOutput.symbology == .qr && qrOutput.payloadStringValue == qrText)

let qrImage = CIContext().createCGImage(qi, from: qi.extent)!
let multiCanvas = CGContext(data: nil, width: 1200, height: 850, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
multiCanvas.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
multiCanvas.fill(CGRect(x: 0, y: 0, width: 1200, height: 850))
multiCanvas.draw(codeImage, in: CGRect(x: 80, y: 500, width: codeImage.width, height: codeImage.height))
multiCanvas.draw(qrImage, in: CGRect(x: 775, y: 155, width: qrImage.width, height: qrImage.height))
let multiFrame = multiCanvas.makeImage()!
let multiRequest = VNDetectBarcodesRequest()
try VNImageRequestHandler(cgImage: multiFrame).perform([multiRequest])
precondition(multiRequest.results?.count == 2)
let multiBytes = CIContext().pngRepresentation(of: CIImage(cgImage: multiFrame), format: .RGBA8,
                                               colorSpace: CGColorSpaceCreateDeviceRGB())!
let multiScan = try ReceiptScan.read(multiBytes, includeNumber: false)
precondition(multiScan.barcodeCheck == .multiple && multiScan.confirmedBarcode == nil)
var retryTracker = ReceiptScan.LiveBarcodeTracker()
precondition(ReceiptScan.liveBarcode(in: liveFrame, tracker: &retryTracker, at: 1.00) == nil)
precondition(ReceiptScan.liveBarcode(in: liveFrame, tracker: &retryTracker, at: 1.36) == nil)
precondition(ReceiptScan.liveBarcode(in: multiFrame, tracker: &retryTracker, at: 1.72) == nil)
precondition(ReceiptScan.liveBarcode(in: liveFrame, tracker: &retryTracker, at: 2.08) == nil)
precondition(ReceiptScan.liveBarcode(in: liveFrame, tracker: &retryTracker, at: 2.44) == nil)
precondition(ReceiptScan.liveBarcode(in: liveFrame, tracker: &retryTracker, at: 2.80) != nil)

func signature(_ text: String) -> ReceiptScan.LiveBarcodeTracker.Signature {
    .init(format: .code128, data: Data(text.utf8), text: text, isGS1: false,
          supplementalType: .none, supplementalData: nil, supplementalText: nil)
}
let same = signature("012")
let different = signature("013")
var sequence = ReceiptScan.LiveBarcodeTracker()
precondition(!sequence.record(same, at: 1))
precondition(!sequence.record(same, at: 1.36))
precondition(!sequence.record(different, at: 1.72))
precondition(!sequence.record(different, at: 1.76)) // too close
precondition(!sequence.record(different, at: 2.08))
precondition(!sequence.record(nil, at: 2.44))
precondition(!sequence.record(different, at: 2.80))
precondition(!sequence.record(different, at: 3.16))
precondition(sequence.record(different, at: 3.52))

var focus = ReceiptScan.LiveFocusGate()
precondition(!focus.allowsSample(isAdjusting: false, at: 1.00)) // startup
precondition(!focus.allowsSample(isAdjusting: false, at: 1.24))
precondition(focus.allowsSample(isAdjusting: false, at: 1.25))
precondition(!focus.allowsSample(isAdjusting: true, at: 1.40))
precondition(!focus.allowsSample(isAdjusting: false, at: 1.50))
precondition(!focus.allowsSample(isAdjusting: false, at: 1.74))
precondition(focus.allowsSample(isAdjusting: false, at: 1.76))
focus = ReceiptScan.LiveFocusGate() // tap or camera restart
precondition(!focus.allowsSample(isAdjusting: false, at: 2.00))
precondition(focus.allowsSample(isAdjusting: false, at: 2.26))
print("Passed spaced three-sample barcode verification and focus gate resets")

func runWidths(_ image: CGImage) -> [Int] {
    var pixels = [UInt8](repeating: 255, count: image.width)
    pixels.withUnsafeMutableBytes { buffer in
        let c = CGContext(data: buffer.baseAddress, width: image.width, height: 1, bitsPerComponent: 8,
                          bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
                          bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        c.interpolationQuality = .none
        c.draw(image, in: CGRect(x: 0, y: -image.height / 2, width: image.width, height: image.height))
    }
    let black = pixels.map { $0 < 128 }
    guard let first = black.firstIndex(of: true), let last = black.lastIndex(of: true) else { return [] }
    var runs: [Int] = [1]
    for i in (first+1)...last {
        if black[i] == black[i-1] { runs[runs.count-1] += 1 } else { runs.append(1) }
    }
    return runs
}
let source = CGImageSourceCreateWithData(result.codes[0].image as CFData, nil)!
let displayed = CGImageSourceCreateImageAtIndex(source, 0, nil)!
let paperRuns = runWidths(codeImage)
let displayRuns = runWidths(displayed)
precondition(!paperRuns.isEmpty && paperRuns.count == displayRuns.count)
precondition(zip(paperRuns, displayRuns).allSatisfy { abs($0.0 - $0.1) <= 2 })
let tallPNG = ReceiptScan.sharpenStoredBarcode(result.codes[0].image, tallerLinearCode: true)!
let tallSource = CGImageSourceCreateWithData(tallPNG as CFData, nil)!
let tallImage = CGImageSourceCreateImageAtIndex(tallSource, 0, nil)!
precondition(tallImage.width == displayed.width && tallImage.height > displayed.height)
precondition(tallImage.height == max(displayed.height, displayed.width * 42 / 100))
precondition(runWidths(tallImage) == displayRuns)
let tallCode = try decode(tallPNG)
precondition(tallCode.symbology == output.symbology && tallCode.payloadData == output.payloadData)
let shownQR = ReceiptScan.sharpenStoredBarcode(preservedQR.codes[0].image, tallerLinearCode: true)!
let shownQRImage = CIImage(data: shownQR)!
precondition(shownQRImage.extent == CIImage(data: preservedQR.codes[0].image)!.extent)
let shownQRCode = try decode(shownQR)
precondition(shownQRCode.symbology == .qr && shownQRCode.payloadData == qrOutput.payloadData)
let faded = CIImage(cgImage: displayed).applyingFilter("CIColorMatrix", parameters: [
    "inputRVector": CIVector(x: 0.45, y: 0, z: 0, w: 0),
    "inputGVector": CIVector(x: 0, y: 0.40, z: 0, w: 0),
    "inputBVector": CIVector(x: 0, y: 0, z: 0.33, w: 0),
    "inputBiasVector": CIVector(x: 0.38, y: 0.35, z: 0.27, w: 0)
])
let fadedPNG = CIContext().pngRepresentation(of: faded, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())!
guard let crisp = ReceiptScan.sharpenStoredBarcode(fadedPNG) else { fatalError("Pale symbol was not enhanced") }
let crispCode = try decode(crisp)
precondition(crispCode.payloadStringValue == code && crispCode.symbology == .code128)
let crispSource = CGImageSourceCreateWithData(crisp as CFData, nil)!
let crispImage = CGImageSourceCreateImageAtIndex(crispSource, 0, nil)!
precondition(runWidths(crispImage) == displayRuns)
let pixels = crispImage.dataProvider!.data! as Data
precondition(pixels.allSatisfy { $0 == 0 || $0 == 255 } && pixels.contains(0) && pixels.contains(255))
// Move the rows of a test symbol left and right to produce ragged vertical bars.
let w = crispImage.width, h = crispImage.height
let stride = crispImage.bytesPerRow
let clean = [UInt8](pixels)
var ragged = [UInt8](repeating: 255, count: w * h)
for y in 0..<h {
    let shift = [0, 2, -1, 1, -2, 0, 0, 0][y % 8]
    for x in 3..<(w-3) { ragged[y*w + x] = clean[y*stride + x - shift] }
}
let raggedProvider = CGDataProvider(data: Data(ragged) as CFData)!
let raggedImage = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: raggedProvider,
                         decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
let raggedBytes = NSMutableData()
let raggedDestination = CGImageDestinationCreateWithData(raggedBytes, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(raggedDestination, raggedImage, nil)
precondition(CGImageDestinationFinalize(raggedDestination))
let repaired = ReceiptScan.sharpenStoredBarcode(raggedBytes as Data)!
let repairedCode = try decode(repaired)
precondition(repairedCode.symbology == .code128 && repairedCode.payloadStringValue == code)
let repairedImage = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(repaired as CFData, nil)!, 0, nil)!
let repairedPixels = [UInt8](repairedImage.dataProvider!.data! as Data)
let rowStride = repairedImage.bytesPerRow
let middle = h/2 * rowStride
let centerRow = repairedPixels[middle..<(middle+w)]
for y in 0..<h {
    let row = repairedPixels[(y*rowStride)..<(y*rowStride + w)]
    precondition(row.allSatisfy { $0 == 255 } || row.elementsEqual(centerRow))
}
precondition(runWidths(repairedImage) == displayRuns)
print("Passed OCR, original Code 128/QR, pale image threshold and ragged-bar straightening")

#if DEBUG
let debugValue = try DebugBarcodeReading.read(result.codes[0].image)
precondition(debugValue.displayedValues.first?.value == code)
precondition(DebugBarcodeReading.displayValue(text: nil, bytes: Data([0, 42, 255]), label: "test")?.value == "00 2A FF")
precondition(DebugBarcodeReading.displayValue(text: "0\u{001D}1", bytes: nil, label: "test")?.value == "0‹1D›1")

let paperReading = try DebugBarcodeReading.read(data as Data)
let screenReading = try DebugBarcodeReading.read(repaired)
precondition(paperReading.compare(with: screenReading) == .identical)
let other = CIFilter(name: "CICode128BarcodeGenerator", parameters: [
    "inputMessage": Data("0000123457".utf8), "inputQuietSpace": 14
])!.outputImage!.transformed(by: CGAffineTransform(scaleX: 4, y: 3))
let otherPNG = CIContext().pngRepresentation(of: other, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())!
let differentReading = try DebugBarcodeReading.read(otherPNG)
precondition(paperReading.compare(with: differentReading) == .differentPayload)
let qrReading = try DebugBarcodeReading.read(qrBytes)
precondition(paperReading.compare(with: qrReading) == .differentFormat)
print("Passed independent paper/display comparison: identical, different payload, different format")
#endif
