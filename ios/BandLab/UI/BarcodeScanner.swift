import SwiftUI
import VisionKit
import Vision
import AVFoundation

// MARK: - Scanner sheet

/// A full-screen live barcode scanner (VisionKit). Calls `onScan` once, with the first barcode it reads.
struct BarcodeScannerSheet: View {
    let onScan: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var access: Bool?   // nil = still asking

    var body: some View {
        NavigationStack {
            Group {
                switch access {
                case nil:
                    ProgressView("Starting camera…")
                        .task { access = await AVCaptureDevice.requestAccess(for: .video) }
                case .some(false):
                    message("Camera is off",
                            "Turn on Camera for Band Lab in Settings to scan barcodes. You can still type the food or add the numbers by hand.")
                case .some(true):
                    if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                        ScannerView(onScan: onScan).ignoresSafeArea(edges: .bottom)
                    } else {
                        message("Scanning isn't available here",
                                "This needs a recent iPhone with a camera. Type the food or add the numbers by hand instead.")
                    }
                }
            }
            .navigationTitle("Scan barcode")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func message(_ title: String, _ body: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "barcode.viewfinder").font(.largeTitle).foregroundStyle(.secondary)
            Text(title).font(.subheadline.weight(.semibold))
            Text(body).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(30)
    }
}

/// UIKit bridge to DataScannerViewController, limited to the barcode symbologies groceries use.
private struct ScannerView: UIViewControllerRepresentable {
    let onScan: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.ean13, .ean8, .upce])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: true,
            isHighlightingEnabled: true
        )
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {
        try? vc.startScanning()
    }

    static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Coordinator) {
        vc.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onScan: onScan) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onScan: (String) -> Void
        private var fired = false
        init(onScan: @escaping (String) -> Void) { self.onScan = onScan }

        func dataScanner(_ s: DataScannerViewController, didAdd added: [RecognizedItem], allItems: [RecognizedItem]) {
            handle(added, in: s)
        }
        func dataScanner(_ s: DataScannerViewController, didTapOn item: RecognizedItem) {
            handle([item], in: s)
        }

        private func handle(_ items: [RecognizedItem], in s: DataScannerViewController) {
            guard !fired else { return }
            for case let .barcode(b) in items {
                if let code = b.payloadStringValue, !code.isEmpty {
                    fired = true
                    s.stopScanning()
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    onScan(code)
                    return
                }
            }
        }
    }
}

// MARK: - Servings editor

/// After a scan: shows the product, lets you pick how much you ate (servings or grams — tap the stepper or type an
/// amount), and logs the scaled macros.
struct ScannedFoodEditor: View {
    let food: ScannedFood
    let onLog: (String, Int, Int, Int, Int) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var amountText = ""   // servings, or grams in per-100 g mode

    private var byServing: Bool { food.perServing != nil }
    private var base: FoodMacros { food.perServing ?? food.per100g ?? FoodMacros(kcal: 0, protein: 0, carbs: 0, fat: 0) }

    private var range: ClosedRange<Double> { byServing ? 0.25...50 : 0...5000 }
    private var step: Double { byServing ? 0.25 : 5 }

    /// The typed amount, parsed and clamped. 0 when the field is empty or nonsense.
    private var amount: Double {
        let v = Double(amountText.replacingOccurrences(of: ",", with: ".")) ?? 0
        return min(range.upperBound, max(0, v))
    }
    private var factor: Double { byServing ? amount : amount / 100 }

    private var kcal: Int { Int((base.kcal * factor).rounded()) }
    private var protein: Int { Int((base.protein * factor).rounded()) }
    private var carbs: Int { Int((base.carbs * factor).rounded()) }
    private var fat: Int { Int((base.fat * factor).rounded()) }

    /// Drives the +/- stepper while leaving the text field free to type into.
    private var stepperValue: Binding<Double> {
        Binding(get: { max(range.lowerBound, amount) },
                set: { amountText = byServing ? String(format: "%g", $0) : String(Int($0.rounded())) })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    HStack(spacing: 10) {
                        TextField(byServing ? "servings" : "grams", text: $amountText)
                            .keyboardType(.decimalPad)
                            .frame(maxWidth: 90)
                        Text(unitLabel).foregroundStyle(.secondary)
                        Spacer()
                        Stepper("", value: stepperValue, in: range, step: step).labelsHidden()
                    }
                } header: {
                    Text("How much")
                } footer: {
                    Text(footer)
                }

                Section("Macros for this amount") {
                    macroRow("Calories", kcal, "kcal")
                    macroRow("Protein", protein, "g")
                    macroRow("Carbs", carbs, "g")
                    macroRow("Fat", fat, "g")
                }
            }
            .navigationTitle("Add scanned food")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Log it") {
                        onLog(name.isEmpty ? food.name : name, kcal, protein, carbs, fat)
                        dismiss()
                    }
                    .disabled(kcal == 0 && protein == 0 && carbs == 0 && fat == 0)
                }
            }
            .onAppear {
                name = food.name
                amountText = byServing ? "1" : String(Int((food.servingGrams ?? 100).rounded()))
            }
        }
    }

    private var unitLabel: String { byServing ? (amount == 1 ? "serving" : "servings") : "g" }

    private var footer: String {
        if byServing {
            let g = food.servingGrams.map { " (about \(Int($0)) g each)" } ?? ""
            return "From Open Food Facts\(g). Set how many servings — tap ± or type — and the macros scale to match."
        }
        return "From Open Food Facts, which lists this one per 100 g. Set the grams you ate and the macros scale to match."
    }

    private func macroRow(_ label: String, _ value: Int, _ unit: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text("\(value) \(unit)").font(.body.monospacedDigit().weight(.semibold))
        }
    }
}
