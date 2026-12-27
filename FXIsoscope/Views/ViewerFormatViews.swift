import ImageIO
import MicroProtocol
import PDFKit
import QuickLook
import SwiftUI
import UIKit

// The native viewers of a viewer session's file (fx-agents-arch's viewer sessions
// design), one per format, as FXMacroscope has them: PDFKit, ImageIO in a zoomable scroll
// view, and Quick Look from a temporary copy. SVG and HTML go to the shared web view,
// Markdown to the shared document view (`HarnessViewerScreen.swift`). Each has a
// controller that owns its UIKit view, so a new reading of the file redraws in place: the
// page, the zoom and the scroll position stay.

/// A UIKit view a controller owns, in SwiftUI.
struct OwnedView<V: UIView>: UIViewRepresentable {
  let view: V

  func makeUIView(context: Context) -> V { view }
  func updateUIView(_ view: V, context: Context) {}
}

// MARK: - PDF

/// A PDF in PDFKit's view: scroll and pinch. A new reading keeps the page, the place on
/// it and the zoom.
@MainActor
final class PDFViewerController {
  let pdfView = PDFView()
  private(set) var pageCount = 0

  init() {
    pdfView.autoScales = true
    pdfView.displayMode = .singlePageContinuous
    pdfView.displayDirection = .vertical
  }

  /// The page showing, from 0; nil with no document.
  var pageIndex: Int? {
    guard let document = pdfView.document, let page = pdfView.currentPage else { return nil }
    return document.index(for: page)
  }

  /// Shows a reading of the file; false when it isn't a PDF PDFKit can open (the reading
  /// it had stays up). One after the first keeps the page, the place on it and the zoom.
  @discardableResult
  func show(_ data: Data) -> Bool {
    guard let document = PDFDocument(data: data), document.pageCount > 0 else { return false }
    let hadDocument = pdfView.document != nil
    let index = pageIndex
    let place = pdfView.currentDestination?.point
    let scale = pdfView.scaleFactor
    // Pinched away from the fit: the zoom is the user's, so it's put back.
    let zoomed = !pdfView.autoScales || abs(scale - pdfView.scaleFactorForSizeToFit) > 0.001
    pdfView.document = document
    pageCount = document.pageCount
    if hadDocument {
      if zoomed, scale > 0 { pdfView.scaleFactor = scale }
      if let index, let page = document.page(at: min(index, document.pageCount - 1)) {
        let destination =
          place.map { PDFDestination(page: page, at: $0) }
          ?? PDFDestination(page: page, at: CGPoint(x: 0, y: page.bounds(for: .cropBox).maxY))
        pdfView.go(to: destination)
      }
    }
    return true
  }
}

struct PDFViewerView: View {
  let data: Data
  let seq: Int
  @State private var controller = PDFViewerController()
  @State private var unreadable = false

  var body: some View {
    Group {
      if unreadable {
        ContentUnavailableView(
          "Can't show this PDF", systemImage: "doc.richtext",
          description: Text("PDFKit couldn't read it."))
      } else {
        OwnedView(view: controller.pdfView)
          .ignoresSafeArea(edges: .bottom)
      }
    }
    .onAppear {
      if controller.pdfView.document == nil { unreadable = !controller.show(data) }
    }
    .onChange(of: seq) { unreadable = !controller.show(data) && controller.pageCount == 0 }
  }
}

// MARK: - Images

/// An image file decoded for display.
struct ViewerImage {
  let image: UIImage
  /// The file's own size in pixels, whatever was made of it for display.
  let pixelWidth: Int
  let pixelHeight: Int
  /// It plays (an animated GIF).
  let isAnimated: Bool

  /// The longest side a still is drawn from: a larger one is downsampled.
  static let displayLimit = 8192
  /// The most decoded bytes an animated GIF's frames may take; over it, its first frame
  /// shows, still.
  static let animationLimit = 192 << 20

  var sizeText: String { "\(pixelWidth) × \(pixelHeight)" }

  /// Decodes with ImageIO; nil when it isn't an image it reads. A still over `limit`
  /// pixels on a side is downsampled to it; an animated GIF is kept whole, to play.
  static func decode(_ data: Data, limit: Int = displayLimit) -> ViewerImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      CGImageSourceGetCount(source) > 0,
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      var width = properties[kCGImagePropertyPixelWidth] as? Int,
      var height = properties[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0
    else { return nil }
    // Orientations 5 to 8 are turned on their side: drawn, the sides swap.
    if let orientation = properties[kCGImagePropertyOrientation] as? Int,
      (5...8).contains(orientation)
    {
      swap(&width, &height)
    }
    let type = CGImageSourceGetType(source) as String?
    if type == "com.compuserve.gif", let image = animation(source, width: width, height: height) {
      return ViewerImage(image: image, pixelWidth: width, pixelHeight: height, isAnimated: true)
    }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), limit),
    ]
    guard let drawn = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { return nil }
    return ViewerImage(
      image: UIImage(cgImage: drawn, scale: 1, orientation: .up),
      pixelWidth: width, pixelHeight: height, isAnimated: false)
  }

  /// A GIF's frames as one playing image, each frame for the time the file gives it (to
  /// the nearest hundredth of a second); nil for a single frame, or one too large to hold.
  private static func animation(_ source: CGImageSource, width: Int, height: Int) -> UIImage? {
    let count = CGImageSourceGetCount(source)
    guard count > 1, width * height * 4 * count <= animationLimit else { return nil }
    var frames: [UIImage] = []
    var total = 0.0
    for index in 0..<count {
      guard let frame = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
      let gif =
        (CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])?[
          kCGImagePropertyGIFDictionary] as? [CFString: Any]
      var delay =
        (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
        ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
      if delay < 0.011 { delay = 0.1 }  // as browsers play a GIF that gives none
      // `animatedImage` gives every frame the same time: a longer one is repeated.
      let image = UIImage(cgImage: frame, scale: 1, orientation: .up)
      let repeats = min(max(Int((delay * 100).rounded()), 1), 500)
      total += Double(repeats) / 100
      frames.append(contentsOf: repeatElement(image, count: repeats))
    }
    guard frames.count > 1 else { return nil }
    return UIImage.animatedImage(with: frames, duration: total)
  }
}

/// A scroll view that says when it has been laid out at a new size.
final class ViewerScrollView: UIScrollView {
  var onResize: (() -> Void)?
  private var laidOut = CGSize.zero

  override func layoutSubviews() {
    super.layoutSubviews()
    guard bounds.size != laidOut else { return }
    laidOut = bounds.size
    onResize?()
  }
}

/// An image in a zoomable scroll view: fitted to the screen until the user zooms, then at
/// the zoom he chose (a pinch; a double tap goes between the fit and a pixel for a
/// pixel). A new reading keeps the zoom and the place.
@MainActor
final class ImageViewerController: NSObject, UIScrollViewDelegate {
  let scrollView = ViewerScrollView()
  private let imageView = UIImageView()
  private(set) var shown: ViewerImage?
  /// Fitted to the screen (and refitted as it turns), not at a chosen zoom.
  private(set) var fits = true
  /// The image's size in points at zoom 1: a pixel of the file to a pixel of the screen.
  private var natural = CGSize.zero

  override init() {
    super.init()
    scrollView.delegate = self
    scrollView.showsVerticalScrollIndicator = false
    scrollView.showsHorizontalScrollIndicator = false
    scrollView.contentInsetAdjustmentBehavior = .never
    scrollView.bouncesZoom = true
    scrollView.addSubview(imageView)
    scrollView.onResize = { [weak self] in self?.resized() }
    let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
    doubleTap.numberOfTapsRequired = 2
    scrollView.addGestureRecognizer(doubleTap)
  }

  var zoom: CGFloat { scrollView.zoomScale }

  /// Shows a reading of the file; false when it isn't an image ImageIO reads (the reading
  /// it had stays up).
  @discardableResult
  func show(_ data: Data) -> Bool {
    guard let image = ViewerImage.decode(data) else { return false }
    shown = image
    let scale = scrollView.window?.screen.scale ?? UITraitCollection.current.displayScale
    let size = CGSize(
      width: CGFloat(image.pixelWidth) / max(scale, 1),
      height: CGFloat(image.pixelHeight) / max(scale, 1))
    if size != natural {
      // A zoomed view's frame isn't its own to set: back to 1, resize, then the zoom again.
      let zoom = scrollView.zoomScale
      let offset = scrollView.contentOffset
      scrollView.zoomScale = 1
      natural = size
      imageView.frame = CGRect(origin: .zero, size: size)
      scrollView.contentSize = size
      setLimits()
      if !fits {
        scrollView.zoomScale = min(max(zoom, scrollView.minimumZoomScale), scrollView.maximumZoomScale)
        scrollView.contentOffset = offset
      }
    }
    imageView.image = image.image
    if image.isAnimated { imageView.startAnimating() }
    refit()
    centre()
    return true
  }

  func zoomToFit() {
    fits = true
    refit()
    centre()
  }

  /// The largest zoom, up to 1:1, at which the whole image shows; nil before a layout.
  private var fitZoom: CGFloat? {
    let pane = scrollView.bounds.size
    guard natural.width > 0, natural.height > 0, pane.width > 0, pane.height > 0 else { return nil }
    return min(pane.width / natural.width, pane.height / natural.height, 1)
  }

  private func setLimits() {
    let fit = fitZoom ?? 1
    scrollView.minimumZoomScale = min(fit, 1)
    scrollView.maximumZoomScale = max(8, 1 / max(fit, 0.001))
  }

  private func refit() {
    guard fits, let fit = fitZoom else { return }
    scrollView.zoomScale = fit
  }

  private func resized() {
    let zoom = scrollView.zoomScale
    setLimits()
    if fits {
      refit()
    } else if zoom < scrollView.minimumZoomScale {
      scrollView.zoomScale = scrollView.minimumZoomScale
    }
    centre()
  }

  /// Keeps an image smaller than the screen in its middle.
  private func centre() {
    let pane = scrollView.bounds.size
    let content = scrollView.contentSize
    let x = max(0, (pane.width - content.width) / 2)
    let y = max(0, (pane.height - content.height) / 2)
    scrollView.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
  }

  @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
    guard let fit = fitZoom else { return }
    if abs(scrollView.zoomScale - fit) > 0.001 {
      fits = true
      scrollView.setZoomScale(fit, animated: true)
    } else {
      // Already a pixel for a pixel at the fit (a small image): twice that.
      let target = fit < 0.999 ? 1 : 2
      fits = false
      let at = tap.location(in: imageView)
      let pane = scrollView.bounds.size
      let size = CGSize(width: pane.width / CGFloat(target), height: pane.height / CGFloat(target))
      scrollView.zoom(
        to: CGRect(x: at.x - size.width / 2, y: at.y - size.height / 2, width: size.width, height: size.height),
        animated: true)
    }
  }

  // MARK: UIScrollViewDelegate

  func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

  func scrollViewDidZoom(_ scrollView: UIScrollView) { centre() }

  func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
    // A pinch: the zoom is his now, unless he pinched back to the fit.
    if let fit = fitZoom { fits = abs(scale - fit) < 0.001 }
  }
}

struct ImageViewerView: View {
  let data: Data
  let seq: Int
  @State private var controller = ImageViewerController()
  @State private var unreadable = false

  var body: some View {
    Group {
      if unreadable {
        ContentUnavailableView(
          "Can't show this image", systemImage: "photo",
          description: Text("ImageIO couldn't read it."))
      } else {
        OwnedView(view: controller.scrollView)
          .ignoresSafeArea(edges: .bottom)
          .accessibilityLabel(controller.shown.map { "Image, \($0.sizeText) pixels" } ?? "Image")
      }
    }
    .onAppear {
      if controller.shown == nil { unreadable = !controller.show(data) }
    }
    .onChange(of: seq) { unreadable = !controller.show(data) && controller.shown == nil }
  }
}

// MARK: - Plain text

/// A text file with no viewer format of its own (`.swift`, `.toml`), as plain monospaced
/// text, scrolling both ways so long lines keep their shape (harmonise isos-8;
/// `ViewerPresentation.showsPlainText`). A new reading redraws it in place.
///
/// One `Text` per line in a `LazyVStack`, so a source file of thousands of lines lays out
/// only the lines on screen (isos/reviewer, 20261206083606); each line is selectable.
struct PlainTextViewerView: View {
  let lines: [String]

  init(text: String) {
    lines = Self.lines(text)
  }

  /// The file's lines, without their newlines (`\n` or `\r\n`, one `Character` to Swift); a
  /// final newline adds no empty last line, and an empty line keeps its height as a space.
  nonisolated static func lines(_ text: String) -> [String] {
    var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
      .map(String.init)
    if lines.count > 1, lines.last == "" { lines.removeLast() }
    return lines.map { $0.isEmpty ? " " : $0 }
  }

  var body: some View {
    ScrollView([.vertical, .horizontal]) {
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(lines.indices, id: \.self) { index in
          Text(verbatim: lines[index])
            .fixedSize(horizontal: true, vertical: false)
        }
      }
      .font(.system(.footnote, design: .monospaced))
      .textSelection(.enabled)
      .padding()
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("viewer-plain-text")
    }
  }
}

// MARK: - Quick Look

/// Any other file, as Files previews it: Quick Look, from a temporary copy
/// (`ViewerCopies`). A new reading rewrites the copy and reloads the preview.
struct QuickLookViewerView: View {
  /// The viewer's key for its temporary copy.
  let viewer: String
  let name: String
  let data: Data
  let seq: Int
  @State private var copy: URL?
  @State private var failed = false

  var body: some View {
    Group {
      if let copy {
        QuickLookPreview(url: copy, revision: seq)
          .ignoresSafeArea(edges: .bottom)
      } else if failed {
        ContentUnavailableView(
          "Can't preview this file", systemImage: "doc",
          description: Text("Its temporary copy for Quick Look couldn't be made."))
      } else {
        Color.clear
      }
    }
    .onAppear { if copy == nil { write() } }
    .onChange(of: seq) { write() }
  }

  private func write() {
    copy = ViewerCopies.write(data, name: name, for: viewer)
    failed = copy == nil
  }
}

/// `QLPreviewController` showing one file; a new `revision` reloads it.
struct QuickLookPreview: UIViewControllerRepresentable {
  let url: URL
  let revision: Int

  func makeCoordinator() -> Coordinator { Coordinator(url: url, revision: revision) }

  func makeUIViewController(context: Context) -> QLPreviewController {
    let controller = QLPreviewController()
    controller.dataSource = context.coordinator
    return controller
  }

  func updateUIViewController(_ controller: QLPreviewController, context: Context) {
    guard context.coordinator.url != url || context.coordinator.revision != revision else { return }
    context.coordinator.url = url
    context.coordinator.revision = revision
    controller.reloadData()
  }

  final class Coordinator: NSObject, QLPreviewControllerDataSource {
    var url: URL
    var revision: Int

    init(url: URL, revision: Int) {
      self.url = url
      self.revision = revision
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int)
      -> any QLPreviewItem
    {
      url as NSURL
    }
  }
}

// MARK: - Sharing

/// The share sheet for a file's temporary copy: Open In…, Save to Files, AirDrop.
struct ShareSheet: UIViewControllerRepresentable {
  let url: URL

  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: [url], applicationActivities: nil)
  }

  func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
