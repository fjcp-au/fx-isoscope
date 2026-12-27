import Foundation
import MacsSharedSwiftUI
import MicroProtocol
import Network
import Testing
import UIKit
import WebKit

@testable import FXIsoscope

/// The viewers' web view on the phone, for real (WebKit, in the app the tests are hosted
/// by): a page comes from the viewer session's content through the private scheme, its
/// script doesn't run, and nothing it names reaches the network or the disk.
@MainActor
@Suite(.serialized)
struct ViewerWebTests {
  let rules = FileManager.default.temporaryDirectory
    .appendingPathComponent("viewer-rules-\(UUID().uuidString)")
  /// The loads the page made, as the scheme handler was asked.
  final class Asked {
    var urls: [URL] = []
  }
  let asked = Asked()

  /// A viewer's document holding `html` as the file at `path`, as its session sent it.
  private func document(_ html: String, path: String, seq: Int = 1, into document: ViewerDocument = ViewerDocument())
    -> ViewerDocument
  {
    let data = Data(html.utf8)
    document.take(.state(.ok))
    document.take(
      .content(
        ViewerContentChunk(seq: seq, path: path, mediaType: "text/html", size: data.count, data: data)))
    return document
  }

  private func page(_ body: String, title: String = "Page") -> String {
    "<!doctype html><html><head><title>\(title)</title></head><body>\(body)</body></html>"
  }

  /// The web view the viewer screen makes, answered as it answers: from the document.
  private func controller(_ document: ViewerDocument, path: String) throws -> (ViewerWebController, UIWindow) {
    try? FileManager.default.createDirectory(at: rules, withIntermediateDirectories: true)
    let asked = self.asked
    let controller = ViewerWebController(rulesDirectory: rules) { url in
      asked.urls.append(url)
      return await WebViewerView.answer(url, from: document, at: path)
    }
    let scene = try HostedScene.scene()
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 400, height: 600)
    controller.webView.frame = window.bounds
    window.addSubview(controller.webView)
    window.isHidden = false
    return (controller, window)
  }

  /// Shows a revision and waits for its load to finish (or ten seconds).
  private func show(_ controller: ViewerWebController, _ path: String, revision: Int = 1) async {
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      var waiting = true
      controller.onLoaded = {
        guard waiting else { return }
        waiting = false
        done.resume()
      }
      controller.show(document: path, revision: revision)
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(10))
        guard waiting else { return }
        waiting = false
        Issue.record("the page didn't finish loading: \(controller.failure ?? "no failure")")
        done.resume()
      }
    }
    controller.onLoaded = {}
  }

  /// The app's own script, which content JavaScript being off doesn't stop.
  private func script(_ controller: ViewerWebController, _ source: String) async -> Any? {
    await withCheckedContinuation { (done: CheckedContinuation<Any?, Never>) in
      controller.webView.evaluateJavaScript(source) { result, _ in
        nonisolated(unsafe) let result = result
        done.resume(returning: result)
      }
    }
  }

  @Test func thePageIsTheSessionsContent() async throws {
    let document = document(page("<p>hello</p>", title: "Notes"), path: "docs/page.html")
    let (controller, window) = try controller(document, path: "docs/page.html")
    defer { window.isHidden = true }
    await show(controller, "docs/page.html")
    #expect(controller.failure == nil)
    #expect(asked.urls.first == ViewerWeb.url(ofDocument: "docs/page.html"))
    #expect(await script(controller, "document.title") as? String == "Notes")

    // A new reading is drawn in place.
    _ = self.document(page("<p>bye</p>", title: "Later"), path: "docs/page.html", seq: 2, into: document)
    await show(controller, "docs/page.html", revision: 2)
    #expect(await script(controller, "document.title") as? String == "Later")
  }

  @Test func aPagesScriptDoesntRun() async throws {
    let document = document(
      page(
        #"<script>document.title = 'Ran';</script><img src="x.png" onerror="document.title = 'Ran'"><p onclick="1">text</p>"#,
        title: "Before"),
      path: "page.html")
    let (controller, window) = try controller(document, path: "page.html")
    defer { window.isHidden = true }
    await show(controller, "page.html")
    try? await Task.sleep(for: .milliseconds(300))
    #expect(await script(controller, "document.title") as? String == "Before")
    #expect(!controller.webView.configuration.defaultWebpagePreferences.allowsContentJavaScript)
  }

  @Test func nothingReachesTheNetworkOrTheDisk() async throws {
    // A listener of this test's own: anything that reaches the network connects to it.
    final class Count: @unchecked Sendable {
      private let lock = NSLock()
      private var value = 0
      func add() { lock.withLock { value += 1 } }
      var total: Int { lock.withLock { value } }
    }
    let count = Count()
    let listener = try NWListener(using: .tcp, on: .any)
    listener.newConnectionHandler = { connection in
      count.add()
      connection.cancel()
    }
    listener.start(queue: .global())
    defer { listener.cancel() }
    for _ in 0..<250 where listener.port == nil || listener.port?.rawValue == 0 {
      try await Task.sleep(for: .milliseconds(20))
    }
    let port = try #require(listener.port?.rawValue)

    // The listener does count a connection: the check below means something.
    let probe = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    probe.start(queue: .global())
    for _ in 0..<100 where count.total == 0 { try await Task.sleep(for: .milliseconds(20)) }
    probe.cancel()
    #expect(count.total == 1)

    // A real image on disk, which a `file:` load would draw.
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let png = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 12), format: format)
      .pngData { $0.fill(CGRect(x: 0, y: 0, width: 24, height: 12)) }
    let onDisk = FileManager.default.temporaryDirectory
      .appendingPathComponent("viewer-\(UUID().uuidString).png")
    try png.write(to: onDisk)
    defer { try? FileManager.default.removeItem(at: onDisk) }

    let web = "http://127.0.0.1:\(port)"
    let document = document(
      page(
        """
        <link rel="stylesheet" href="\(web)/style.css">
        <img src="\(web)/a.png"><img src="\(onDisk.absoluteString)">
        <iframe src="\(web)/frame.html"></iframe>
        <object data="\(web)/object.svg"></object>
        <video src="\(web)/video.mp4" autoplay></video>
        """),
      path: "page.html")
    let (controller, window) = try controller(document, path: "page.html")
    defer { window.isHidden = true }
    await show(controller, "page.html")
    try await Task.sleep(for: .milliseconds(500))

    #expect(count.total == 1, "nothing but the probe reached the network")
    let widths =
      await script(controller, "Array.from(document.images).map(i => i.naturalWidth)") as? [Int]
    #expect(widths == [0, 0], "neither the web's image nor the disk's drew")
    #expect(asked.urls == [ViewerWeb.url(ofDocument: "page.html")], "only the page itself was asked for")

    // The control: with the rules taken away the same page does reach the listener,
    // so it is the rules that kept it out above.
    controller.webView.configuration.userContentController.removeAllContentRuleLists()
    _ = self.document(
      page(#"<img src="\#(web)/a.png"><link rel="stylesheet" href="\#(web)/style.css">"#),
      path: "page.html", seq: 2, into: document)
    await show(controller, "page.html", revision: 2)
    for _ in 0..<150 where count.total == 1 { try await Task.sleep(for: .milliseconds(20)) }
    #expect(count.total > 1, "without the rules the page's loads go out")
  }
}
