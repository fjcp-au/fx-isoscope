import MacsSharedSwiftUI
import MacsSharedCore
import MicroProtocol
import SwiftUI

// The working line's arc gave way to scopekit's `WorkingCog` (working-cog design,
// 29 Nov 2026), drawn in `HarnessAgentScreen.workingLine`.

/// An ask's text (MICA's question, or an approval's command and detail) in a scroll view
/// of its own: as tall as the text, up to `maxHeight`, then scrolling. Without it a long
/// ask outgrew the bottom inset, pushed its top under the navigation bar and left
/// nothing to scroll (arch backlog 20261103223916). The field and buttons stay below it.
struct AskScroll<Content: View>: View {
  let maxHeight: CGFloat
  @ViewBuilder let content: Content

  /// The text's own height, measured: a ScrollView alone would take all it's offered.
  @State private var contentHeight: CGFloat = 0

  var body: some View {
    ScrollView {
      content
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
    }
    .frame(height: Self.height(content: contentHeight, max: maxHeight))
    .scrollBounceBehavior(.basedOnSize)
    .accessibilityIdentifier("ask")
  }

  /// The text's height while it fits, the cap once it doesn't.
  nonisolated static func height(content: CGFloat, max cap: CGFloat) -> CGFloat {
    min(content, cap)
  }
}
