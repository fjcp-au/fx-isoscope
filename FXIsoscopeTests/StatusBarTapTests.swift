import SwiftUI
import Testing
import UIKit

@testable import FXIsoscope

/// The user, 15 Nov: a tap just missing the back button hit the status bar and threw the
/// transcript to the top. The UI test cannot reproduce a status-bar tap (a synthesized tap
/// never reaches iOS's own handling), so this checks the switch itself.
struct StatusBarTapTests {
  @MainActor private func scrollView(with marked: Bool) throws -> UIScrollView? {
    let content = ScrollView {
      VStack {
        Text("row")
        if marked {
          Color.clear.frame(height: 1).ignoresStatusBarTap()
        } else {
          Color.clear.frame(height: 1)
        }
      }
    }
    let host = UIHostingController(rootView: content)
    let scene = try HostedScene.scene()
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 300, height: 600)
    window.rootViewController = host
    window.makeKeyAndVisible()
    host.view.setNeedsLayout()
    host.view.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    return find(in: host.view)
  }

  @MainActor private func find(in view: UIView) -> UIScrollView? {
    if let scroll = view as? UIScrollView { return scroll }
    for sub in view.subviews { if let found = find(in: sub) { return found } }
    return nil
  }

  @MainActor @Test func aMarkedScrollViewIgnoresStatusBarTaps() throws {
    let scroll = try #require(try scrollView(with: true))
    #expect(scroll.scrollsToTop == false)
  }

  @MainActor @Test func anUnmarkedScrollViewStillScrollsToTop() throws {
    let scroll = try #require(try scrollView(with: false))
    #expect(scroll.scrollsToTop == true)
  }
}
