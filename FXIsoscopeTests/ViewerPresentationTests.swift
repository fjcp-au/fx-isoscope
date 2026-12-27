import EditorCore
import Foundation
import MicroProtocol
import PDFKit
import Testing
import UIKit

@testable import FXIsoscope

/// How viewers word their states, what a link in a document opens, the temporary copies
/// Quick Look and the share sheet take, and the PDF and image views keeping their place.
@MainActor
struct ViewerPresentationTests {
  // MARK: The states

  @Test func eachStateSaysWhyInTheProcesssWords() throws {
    func detail(_ json: String) throws -> ViewerDetail {
      let line = #"{"type":"viewer-state","state":"error","detail":\#(json)}"#
      guard case .state(_, let detail, _)? = ViewerEvent(line: line) else {
        throw CocoaError(.coderInvalidValue)
      }
      return detail
    }
    let missing = ViewerPresentation.notice(.missing, detail: try detail(#"{"message":"No such file"}"#))
    #expect(missing.title == "No such file")
    #expect(missing.text == "It shows here when the file is there.")
    #expect(ViewerPresentation.notice(.missing, detail: try detail("{}")).title == "File removed")

    let refused = ViewerPresentation.notice(
      .refused,
      detail: try detail(
        #"{"message":"the sandbox rules refuse this file","rule":"deny read ~/.ssh/**"}"#))
    #expect(refused.title == "Not allowed")
    #expect(refused.text == "the sandbox rules refuse this file")
    #expect(refused.rule == "deny read ~/.ssh/**")
    #expect(ViewerPresentation.notice(.refused, detail: try detail(#"{"rule":""}"#)).rule == nil)

    let large = ViewerPresentation.notice(
      .tooLarge,
      detail: try detail(
        #"{"message":"61.3 MB is over the 50 MiB cap","size":61300000,"cap":52428800}"#))
    #expect(large.title == "Too large to show")
    #expect(large.text.contains(ViewerPresentation.size(61_300_000)))
    #expect(large.text.contains(ViewerPresentation.size(52_428_800)))
    #expect(
      ViewerPresentation.notice(.tooLarge, detail: try detail(#"{"message":"over the cap"}"#)).text
        == "over the cap")

    let error = ViewerPresentation.notice(
      .error, detail: try detail(#"{"message":"the file changed while it was read"}"#))
    #expect(error.title == "Can't Show This File")
    #expect(error.text == "the file changed while it was read")
  }

  @Test func eachFormatHasItsIcon() {
    let formats: [ViewerFormat] = [.pdf, .image, .svg, .html, .markdown, .other]
    #expect(Set(formats.map(ViewerPresentation.symbol)).count == formats.count)
  }

  /// Every file opens in a viewer (harmonise isos-8), so source and config read as plain
  /// text; a file that isn't text still goes to Quick Look, and a format of its own wins.
  @Test func sourceAndConfigShowAsPlainText() {
    #expect(ViewerPresentation.showsPlainText(.other, fileName: "main.swift"))
    #expect(ViewerPresentation.showsPlainText(.other, fileName: "config.toml"))
    #expect(ViewerPresentation.showsPlainText(.other, fileName: "Makefile"))
    #expect(!ViewerPresentation.showsPlainText(.other, fileName: "archive.zip"))
    #expect(!ViewerPresentation.showsPlainText(.markdown, fileName: "README.md"))
  }

  /// Plain text is drawn a line at a time (lazily): the lines, with `\n` or `\r\n` gone, no
  /// empty line after a final newline, and an empty line kept as a space.
  @Test func plainTextSplitsIntoLines() {
    #expect(PlainTextViewerView.lines("a\nb\n") == ["a", "b"])
    #expect(PlainTextViewerView.lines("a\r\n\r\nb") == ["a", " ", "b"])
    #expect(PlainTextViewerView.lines("") == [" "])
    #expect(PlainTextViewerView.lines("\n") == [" "])
  }

  /// The viewer's Edit: not shown where the hub offers no editors; greyed for a file an
  /// editor can't take.
  @Test func editShowsWhereTheHubOffersEditors() {
    #expect(ViewerPresentation.editEnabled(offersEditors: false, fileName: "main.swift") == nil)
    #expect(ViewerPresentation.editEnabled(offersEditors: true, fileName: "main.swift") == true)
    #expect(ViewerPresentation.editEnabled(offersEditors: true, fileName: "README.md") == true)
    #expect(ViewerPresentation.editEnabled(offersEditors: true, fileName: "photo.png") == false)
  }

  // MARK: Links

  @Test func aRelativeLinkOpensAViewerFromTheMacrospacesRoot() {
    func target(_ link: String, in path: String = "docs/technical-design.md") -> ViewerLink.Target? {
      ViewerLink.target(link, document: path, microspace: "scopes/fx-isoscope", anonymous: false)
    }
    #expect(
      target("functional-design.md")
        == .file(location: ".", path: "scopes/fx-isoscope/docs/functional-design.md"))
    #expect(
      target("img/Layout%20one.svg#top")
        == .file(location: ".", path: "scopes/fx-isoscope/docs/img/Layout one.svg"))
    #expect(target("../README.md") == .file(location: ".", path: "scopes/fx-isoscope/README.md"))
    #expect(
      target("../../fx-macroscope/README.md")
        == .file(location: ".", path: "scopes/fx-macroscope/README.md"),
      "another microspace's file: the harness finds which holds it")
    #expect(target("a.md", in: "README.md") == .file(location: ".", path: "scopes/fx-isoscope/a.md"))
    #expect(target("../../../../etc/passwd") == nil, "out of the macrospace")
    #expect(target("/etc/passwd") == nil)
    #expect(target("#section") == nil, "a place in the same document")
  }

  @Test func inANoMacrospaceWindowALinkStaysInItsFolder() {
    func target(_ link: String) -> ViewerLink.Target? {
      ViewerLink.target(
        link, document: "docs/a.md", microspace: "/Users/me/notes", anonymous: true)
    }
    #expect(target("b.md") == .file(location: "/Users/me/notes", path: "docs/b.md"))
    #expect(target("../c.md") == .file(location: "/Users/me/notes", path: "c.md"))
    #expect(target("../../d.md") == nil, "out of the folder")
  }

  @Test func aWebLinkIsTheBrowsers() {
    func target(_ link: String) -> ViewerLink.Target? {
      ViewerLink.target(link, document: "a.md", microspace: "ms", anonymous: false)
    }
    #expect(target("https://example.com/a?b=1") == .web(URL(string: "https://example.com/a?b=1")!))
    #expect(target("mailto:a@example.com") == .web(URL(string: "mailto:a@example.com")!))
    #expect(target("file:///etc/passwd") == nil)
    #expect(target("javascript:alert(1)") == nil)
    #expect(target("tel:000") == nil)
  }

  @Test func pathsAreNormalised() {
    #expect(FileLinks.normalised("a/./b/../c") == "a/c")
    #expect(FileLinks.normalised("a//b/") == "a/b")
    #expect(FileLinks.normalised("a/..") == nil)
    #expect(FileLinks.normalised("../a") == nil)
  }

  // MARK: The temporary copies

  @Test func aCopyIsTheFileUnderItsOwnNameAndGoesWithItsScreen() throws {
    let viewer = "test-\(UUID().uuidString)"
    let url = try #require(ViewerCopies.write(Data("one".utf8), name: "notes.txt", for: viewer))
    #expect(url.lastPathComponent == "notes.txt")
    #expect(try Data(contentsOf: url) == Data("one".utf8))
    let again = try #require(ViewerCopies.write(Data("two".utf8), name: "notes.txt", for: viewer))
    #expect(again == url, "a new reading replaces it")
    #expect(try Data(contentsOf: url) == Data("two".utf8))
    ViewerCopies.remove(for: viewer)
    #expect(!FileManager.default.fileExists(atPath: url.path))
  }

  // MARK: PDF

  private func pdf(pages: Int) -> Data {
    let bounds = CGRect(x: 0, y: 0, width: 200, height: 300)
    return UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
      for page in 1...pages {
        context.beginPage()
        ("Page \(page)" as NSString).draw(at: CGPoint(x: 20, y: 20), withAttributes: nil)
      }
    }
  }

  /// A window of the app's scene holding `view`: PDFKit and a scroll view lay out for real.
  private func window(holding view: UIView) throws -> UIWindow {
    let scene = try HostedScene.scene()
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 400, height: 600)
    view.frame = window.bounds
    window.addSubview(view)
    window.isHidden = false
    window.layoutIfNeeded()
    return window
  }

  @Test func aNewReadingOfAPDFKeepsThePage() async throws {
    let controller = PDFViewerController()
    let window = try window(holding: controller.pdfView)
    defer { window.isHidden = true }
    #expect(controller.show(pdf(pages: 5)))
    #expect(controller.pageCount == 5)
    let document = try #require(controller.pdfView.document)
    controller.pdfView.go(to: try #require(document.page(at: 3)))
    #expect(await eventually { controller.pageIndex == 3 })

    #expect(controller.show(pdf(pages: 6)))
    #expect(controller.pageCount == 6)
    #expect(await eventually { controller.pageIndex == 3 }, "where it was")

    #expect(controller.show(pdf(pages: 2)))
    #expect(
      await eventually { controller.pageIndex == 1 },
      "its last page, when the one it was on has gone")

    #expect(!controller.show(Data("not a pdf".utf8)))
    #expect(controller.pageCount == 2, "what it showed stays")
  }

  // MARK: Images

  private func png(width: Int, height: Int) -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
      .pngData { context in
        UIColor.systemTeal.setFill()
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
      }
  }

  @Test func anImageDecodesWithItsPixelSize() throws {
    let image = try #require(ViewerImage.decode(png(width: 300, height: 120)))
    #expect(image.sizeText == "300 × 120")
    #expect(ViewerImage.decode(Data("not an image".utf8)) == nil)
    let small = try #require(ViewerImage.decode(png(width: 300, height: 120), limit: 100))
    #expect(small.sizeText == "300 × 120", "its own size, though it is drawn smaller")
  }

  @Test func aNewReadingOfAnImageKeepsTheZoom() throws {
    let controller = ImageViewerController()
    let window = try window(holding: controller.scrollView)
    defer { window.isHidden = true }
    // A pixel of the file to a pixel of the screen: 800 points wide, in a 400 point pane.
    let scale = Int(controller.scrollView.window?.screen.scale ?? 1)
    let wide = png(width: 800 * scale, height: 400 * scale)
    #expect(controller.show(wide))
    #expect(controller.fits)
    #expect(abs(controller.zoom - 0.5) < 0.01, "fitted")

    controller.scrollView.setZoomScale(1, animated: false)
    controller.scrollViewDidEndZooming(controller.scrollView, with: nil, atScale: 1)
    #expect(!controller.fits)
    #expect(controller.show(wide))
    #expect(abs(controller.zoom - 1) < 0.01, "the zoom the human chose")
    // A reading of another size keeps it too.
    #expect(controller.show(png(width: 1000 * scale, height: 400 * scale)))
    #expect(abs(controller.zoom - 1) < 0.01)

    controller.zoomToFit()
    #expect(controller.fits)
    #expect(abs(controller.zoom - 0.4) < 0.01)
    #expect(!controller.show(Data("not an image".utf8)))
    #expect(controller.shown?.pixelWidth == 1000 * scale, "what it showed stays")
  }
}
