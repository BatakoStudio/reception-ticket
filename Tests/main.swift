import Foundation
import CoreGraphics

func row(_ text: String, _ y: CGFloat, _ height: CGFloat, x: CGFloat = 0.20, width: CGFloat = 0.50) -> PrintedLine {
    PrintedLine(text: text, rect: CGRect(x: x, y: y, width: width, height: height))
}
precondition(ReceiptRecognition.candidates(in: [
    row("患者ID 0001020304", 0.69, 0.05),
    row("受 付 番 号", 0.52, 0.05),
    row("０３７", 0.31, 0.15),
    row("2026/12/18", 0.06, 0.035),
]) == ["037"])
precondition(ReceiptRecognition.candidates(in: [
    row("受付番号: 0042", 0.68, 0.05), row("１２３４", 0.30, 0.15)
]) == ["0042", "1234"])
precondition(ReceiptRecognition.candidates(in: [
    row("患者ID", 0.73, 0.05, x: 0.22), row("0001020304", 0.65, 0.06, x: 0.22),
    row("098", 0.33, 0.14, x: 0.24), row("010", 0.15, 0.06)
]) == ["098", "010"])
precondition(ReceiptRecognition.candidates(in: [
    row("11月25日 14:03", 0.80, 0.16),
    row("受付番号 037", 0.35, 0.06)
]) == ["037"])
precondition(ReceiptRecognition.candidates(in: [
    row("受付番号：００３７　１１月２５日　１４：０３：２６", 0.44, 0.10),
    row("受付日 2026-12-18 / 会計 1,400円", 0.63, 0.09),
    row("010", 0.15, 0.06)
]) == ["0037", "010"])
precondition(ReceiptRecognition.candidates(in: [
    row("2026年 11月 25日", 0.72, 0.09),
    row("午後 2時 03分", 0.62, 0.09),
    row("14", 0.31, 0.10),
    row("03", 0.15, 0.06),
    row("TEL 03-1234-5678", 0.05, 0.05)
]) == ["14", "03"])
precondition(ReceiptRecognition.candidates(in: [row("11月25日 14:03", 0.5, 0.12)]).isEmpty)
print("Passed recognition checks")

let idOnly = ReceiptRecognition.selection(in: [row("0001020304", 0.65, 0.045)])
precondition(idOnly.candidates.isEmpty)
let uncertain = ReceiptRecognition.selection(in: [row("037", 0.30, 0.16)])
precondition(uncertain.candidates == ["037"] && uncertain.requiresConfirmation)
let patientBesideLabel = ReceiptRecognition.selection(in: [
    row("患 者 ＩＤ", 0.65, 0.045, x: 0.18, width: 0.13),
    row("123456", 0.65, 0.045, x: 0.33, width: 0.19)
])
precondition(patientBesideLabel.candidates.isEmpty)
let merged = ReceiptRecognition.selection(in: [row("患者ID 0001020304 受付番号：037", 0.36, 0.11)])
precondition(merged.candidates == ["037"] && !merged.requiresConfirmation)
let spaced = ReceiptRecognition.selection(in: [
    row("患者 1D", 0.79, 0.04, x: 0.20, width: 0.20),
    row("受付番号", 0.63, 0.04, x: 0.35, width: 0.22),
    row("０ ３ ７", 0.38, 0.17, x: 0.30, width: 0.34),
    row("0001020304", 0.73, 0.04, x: 0.22, width: 0.22)
])
precondition(spaced.candidates == ["037"] && !spaced.requiresConfirmation)
let options = ReceiptRecognition.selection(in: [
    row("11", 0.80, 0.04), row("037", 0.39, 0.19), row("42", 0.08, 0.08)
])
precondition(options.candidates == ["037", "42", "11"])
print("Passed patient ID exclusion, size ranking and uncertain number checks")
