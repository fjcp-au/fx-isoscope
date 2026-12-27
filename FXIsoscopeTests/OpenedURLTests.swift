import Foundation
import Testing

@testable import FXIsoscope

/// What a URL opening the app does (`OpenedURL`): `fxisoscope://`, FXDictate's way back and
/// open to any app or web page, never acts, routes or reaches the demo; the demo's links act
/// only in demo mode.
struct OpenedURLTests {
  @Test(arguments: [
    "fxisoscope://", "fxisoscope://dictating", "fxisoscope://reset?scenario=1",
    "fxisoscope://notify?session=Rust%20port&delay=1", "fxisoscope:///a/b?c=d#e",
    "fxisoscope://open?window=x&session=y",
  ])
  func theFrontSchemeOnlyBringsTheAppForward(link: String) throws {
    let url = try #require(URL(string: link))
    #expect(OpenedURL(url, isDemo: false) == .nothing)
    #expect(OpenedURL(url, isDemo: true) == .nothing, "not even in the demo")
  }

  @Test func theWayBackIsTheFrontScheme() {
    #expect(OpenedURL.dictationReturn.scheme == "fxisoscope")
    #expect(OpenedURL(OpenedURL.dictationReturn, isDemo: true) == .nothing)
  }

  @Test func theDemosLinksActOnlyInTheDemo() throws {
    let reset = try #require(URL(string: "fxisoscope-demo://reset?scenario=1"))
    let notify = try #require(URL(string: "fxisoscope-demo://notify?session=mover&delay=2"))
    #expect(OpenedURL(reset, isDemo: false) == .nothing)
    #expect(OpenedURL(notify, isDemo: false) == .nothing)
    #expect(OpenedURL(reset, isDemo: true) == .demoReset(DemoScenario(resetURL: reset)!))
    #expect(OpenedURL(notify, isDemo: true) == .demoNotify(DemoNotification(url: notify)!))
    let other = try #require(URL(string: "fxisoscope-demo://elsewhere"))
    #expect(OpenedURL(other, isDemo: true) == .nothing)
  }

  // The Live Activity's tap link (`SpeakLink`): it acts only with this app's key.

  @Test func theLiveActivityLinkActsWithItsKey() {
    let url = SpeakLink.url(key: "K1")
    #expect(url.absoluteString == "fxisoscope://live?key=K1")
    #expect(OpenedURL(url, isDemo: false, liveKey: { $0 == "K1" }) == .liveActivity(dictate: false))
    #expect(OpenedURL(url, isDemo: true, liveKey: { $0 == "K1" }) == .liveActivity(dictate: false))
  }

  /// The mic's link opens the conversation dictating through FXDictate; the rest of the
  /// activity only opens it (arch backlog 20261127100936).
  @Test func theLiveActivityMicLinkDictates() throws {
    let url = SpeakLink.url(key: "K1", dictate: true)
    #expect(url.absoluteString == "fxisoscope://live?key=K1&dictate=1")
    #expect(OpenedURL(url, isDemo: false, liveKey: { $0 == "K1" }) == .liveActivity(dictate: true))
    #expect(OpenedURL(url, isDemo: false, liveKey: { $0 == "K2" }) == .nothing)
    let other = try #require(URL(string: "fxisoscope://live?key=K1&dictate=yes"))
    #expect(OpenedURL(other, isDemo: false, liveKey: { $0 == "K1" }) == .liveActivity(dictate: false))
  }

  @Test(arguments: ["fxisoscope://live?key=other", "fxisoscope://live", "fxisoscope://live?key="])
  func theLiveActivityLinkWithoutTheKeyDoesNothing(link: String) throws {
    let url = try #require(URL(string: link))
    #expect(OpenedURL(url, isDemo: false, liveKey: { $0 == "K1" }) == .nothing)
  }

  @Test func theLiveActivityLinkNeverActsByDefault() {
    #expect(OpenedURL(SpeakLink.url(key: "K1"), isDemo: false) == .nothing)
  }

  @Test func theKeyIsReadOnlyFromTheLiveLink() throws {
    #expect(SpeakLink.key(of: SpeakLink.url(key: "abc")) == "abc")
    #expect(SpeakLink.key(of: try #require(URL(string: "fxisoscope://dictating?key=abc"))) == nil)
    #expect(SpeakLink.key(of: try #require(URL(string: "other://live?key=abc"))) == nil)
  }
}
