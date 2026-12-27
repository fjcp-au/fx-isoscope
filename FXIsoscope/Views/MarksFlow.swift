import SwiftUI

/// A row of marks that wraps onto more lines when the room is narrower than they are (065743:
/// four marks side by side made a row wider than the screen at the largest text size).
/// Its smallest width is the widest single mark.
struct MarksFlow: Layout {
  var spacing: CGFloat = 4

  private struct Flow {
    var frames: [CGRect] = []
    var width: CGFloat = 0
    var height: CGFloat = 0
  }

  private func flow(_ subviews: Subviews, in width: CGFloat) -> Flow {
    var result = Flow()
    var x: CGFloat = 0
    var y: CGFloat = 0
    var lineHeight: CGFloat = 0
    for view in subviews {
      let size = view.sizeThatFits(.unspecified)
      if x > 0, x + size.width > width {
        x = 0
        y += lineHeight + spacing
        lineHeight = 0
      }
      result.frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
      x += size.width + spacing
      lineHeight = max(lineHeight, size.height)
      result.width = max(result.width, x - spacing)
    }
    result.height = y + lineHeight
    return result
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let room = proposal.width ?? .infinity
    let result = flow(subviews, in: room)
    return CGSize(width: result.width, height: result.height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let result = flow(subviews, in: bounds.width)
    for (view, frame) in zip(subviews, result.frames) {
      view.place(
        at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
        proposal: ProposedViewSize(frame.size))
    }
  }
}
