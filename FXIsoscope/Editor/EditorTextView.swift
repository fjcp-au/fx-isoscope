import MicroProtocol
import SwiftUI

@_spi(Plugins) import STTextView

/// The editor's text in SwiftUI: the controller's `STTextView` for `document`, the file at
/// `path`. Made once per screen; the controller keeps it in step with the document, so
/// there is nothing to update.
struct EditorTextView: UIViewRepresentable {
  let document: EditorDocument
  let controller: EditorTextController
  let path: String

  func makeUIView(context: Context) -> STTextView {
    controller.makeView(document: document, path: path)
  }

  func updateUIView(_ view: STTextView, context: Context) {}
}
