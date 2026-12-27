import AVFoundation
import MacsRemoteAPI
import SwiftUI
import UIKit
import VisionKit

/// Add a Shared Window: scan the QR code the Mac shows when it shares a window, or paste
/// its link. The link names one window's harness, which lands under its Mac by itself.
/// The token goes to the Keychain; the same window again just takes the new token.
struct PairingSheet: View {
  @Environment(AppState.self) private var state
  @Environment(\.dismiss) private var dismiss

  @State private var pasted = ""
  @State private var problem: String?
  @State private var paired = false
  /// Nil until the camera permission is known (asked on first appearance).
  @State private var canScan: Bool?

  var body: some View {
    NavigationStack {
      Form {
        Section {
          switch canScan {
          case true?:
            QRScanner { code in accept(code) }
              .frame(height: 300)
              .clipShape(RoundedRectangle(cornerRadius: 12))
              .listRowInsets(EdgeInsets())
          case false?:
            Label(
              "The camera isn't available — allow it in Settings › FXIsoscope, or paste "
                + "the link below.", systemImage: "camera"
            )
            .foregroundStyle(.secondary)
          case nil:
            ProgressView()
              .frame(maxWidth: .infinity, minHeight: 300)
          }
        } footer: {
          Text(
            "On the Mac, share a window (the router button under its navigation column) and point "
              + "the camera at the QR code it shows.")
        }
        Section {
          TextField("http://your-mac.local:8787/?t=…", text: $pasted, axis: .vertical)
            .accessibilityIdentifier("pairing-link")
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .font(.callout.monospaced())
          Button("Add") { accept(pasted) }
            .disabled(pasted.isEmpty)
        } header: {
          Text("Or paste the link")
        } footer: {
          if let problem {
            Text(problem).foregroundStyle(.red)
          }
        }
      }
      .navigationTitle("Add a Shared Window")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
      }
      .sensoryFeedback(.success, trigger: paired)
      .task { canScan = await QRScanner.prepare() }
    }
  }

  private func accept(_ code: String) {
    guard !paired else { return }  // the scanner keeps reporting the same code
    guard let link = PairingLink(string: code) else {
      problem = "That isn't an FXMacroscope pairing link (it should end in ?t=…)."
      return
    }
    paired = true
    Task {
      switch await state.pair(link) {
      case .harness:
        dismiss()
        // The first harness paired: the system asks, once, whether it may notify.
        if !state.isDemo { await PushCenter.shared.requestPermission() }
      case .refused(let words):
        problem = words
        paired = false
      }
    }
  }
}

/// The live camera, reporting the first QR code it reads. VisionKit's data scanner:
/// it needs an A12 or later and camera permission, hence `prepare()`.
struct QRScanner: UIViewControllerRepresentable {
  let found: (String) -> Void

  /// Asks for the camera the first time, then says whether scanning can work: the
  /// hardware supports it and the user allowed it.
  @MainActor static func prepare() async -> Bool {
    guard DataScannerViewController.isSupported else { return false }
    if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
      _ = await AVCaptureDevice.requestAccess(for: .video)
    }
    return DataScannerViewController.isAvailable
  }

  func makeUIViewController(context: Context) -> DataScannerViewController {
    let scanner = DataScannerViewController(
      recognizedDataTypes: [.barcode(symbologies: [.qr])],
      qualityLevel: .balanced,
      recognizesMultipleItems: false,
      isHighFrameRateTrackingEnabled: false,
      isHighlightingEnabled: true)
    scanner.delegate = context.coordinator
    return scanner
  }

  /// Starts once the scanner is in the view hierarchy (starting in `make` is too early).
  func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
    if !scanner.isScanning { try? scanner.startScanning() }
  }

  static func dismantleUIViewController(
    _ scanner: DataScannerViewController, coordinator: Coordinator
  ) {
    scanner.stopScanning()
  }

  func makeCoordinator() -> Coordinator { Coordinator(found: found) }

  @MainActor
  final class Coordinator: NSObject, DataScannerViewControllerDelegate {
    let found: (String) -> Void
    init(found: @escaping (String) -> Void) { self.found = found }

    func dataScanner(
      _ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
      allItems: [RecognizedItem]
    ) {
      for item in addedItems {
        if case .barcode(let barcode) = item, let text = barcode.payloadStringValue {
          found(text)
          return
        }
      }
    }
  }
}
