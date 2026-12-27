#if DEBUG
import EditorCore
import UIKit

@_spi(Plugins) import STTextView

/// What `EditorGrammarTests` runs, in the app's module so it uses the editor's own
/// `STTextView` and `NeonPlugin` (the unit tests are hosted in the app, which links them; a
/// second copy in the test bundle would be a second set of types).
extension EditorTextController {
  /// Whether the editor colours `language`: Neon's colours, or the editor's own for prose
  /// (Markdown).
  static func hasColours(for language: EditorLanguage) -> Bool {
    language.isProse || colourPlugin(for: language) != nil
  }

  /// `text` in a text view in `window` with the editor's colours for `language`, then a
  /// moment for Neon's background highlighting, an edit at the start (as a refresh makes,
  /// then the colours drawn again) and another moment. A grammar whose query aborts the app
  /// ends the process here. For prose, returns how many spans the second drawing drew.
  @discardableResult
  static func exercise(_ language: EditorLanguage, text: String, in window: UIWindow) async throws
    -> Int?
  {
    let view = STTextView(frame: window.bounds)
    view.font = font
    view.isEditable = false
    window.rootViewController?.view.addSubview(view)
    view.text = text
    defer { view.removeFromSuperview() }
    if language.isProse {
      // The editor's own Markdown colours, drawn as `updateColours` draws them.
      paintMarkdown(view, text: text as NSString, on: true)
      try await Task.sleep(for: .milliseconds(200))
      view.replaceCharacters(in: NSRange(location: 0, length: 0), with: "\n")
      let drawn = paintMarkdown(view, text: ("\n" + text) as NSString, on: true)
      try await Task.sleep(for: .milliseconds(200))
      paintMarkdown(view, text: ("\n" + text) as NSString, on: false)
      return drawn
    }
    guard let plugin = colourPlugin(for: language) else { return nil }
    let id = view.addPlugin(plugin)
    try await Task.sleep(for: .milliseconds(400))
    view.replaceCharacters(in: NSRange(location: 0, length: 0), with: "\n")
    try await Task.sleep(for: .milliseconds(300))
    view.removePlugin(id)
    return nil
  }
}
#endif
