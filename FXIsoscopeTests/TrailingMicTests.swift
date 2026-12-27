import SwiftUI
import Testing
import UIKit

@testable import FXIsoscope

@MainActor
struct TrailingMicTests {
  private struct MicFrame: PreferenceKey {
    static let defaultValue = CGRect.zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
  }

  /// A field `fieldHeight` tall with a 30 pt probe where the mic goes; returns the probe's frame.
  private func micFrame(fieldHeight: CGFloat) throws -> CGRect {
    var found = CGRect.zero
    let root = Color.gray
      .frame(width: 300, height: fieldHeight)
      .trailingMic {
        Color.blue.frame(width: 30, height: 30)
          .background(
            GeometryReader { Color.clear.preference(key: MicFrame.self, value: $0.frame(in: .named("field"))) })
      }
      .coordinateSpace(name: "field")
      .onPreferenceChange(MicFrame.self) { found = $0 }
    let host = UIHostingController(rootView: root)
    host.view.frame = CGRect(x: 0, y: 0, width: 300, height: fieldHeight)
    let scene = try HostedScene.scene()
    let window = UIWindow(windowScene: scene)
    window.frame = host.view.frame
    window.rootViewController = host
    window.isHidden = false
    host.view.layoutIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
    return found
  }

  @Test(arguments: [44.0, 120.0, 200.0])
  func theMicIsCentredOnTheFieldAtAnyHeight(height: Double) throws {
    let frame = try micFrame(fieldHeight: height)
    #expect(frame.width == 30)
    #expect(abs(frame.midY - height / 2) <= 2, "mic centre \(frame.midY) in a field \(height) tall")
  }
}
