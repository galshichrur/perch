// Pictures and films, bigger. Pure AppKit + CoreAnimation (CALayer / AVPlayerLayer) window so cold
// first-open paints in a few milliseconds and pinch/wheel/drag zoom runs at locked 120 fps with zero
// SwiftUI view-graph reconciliation.
import AppKit
import AVFoundation
import Combine
import SwiftUI

@MainActor
final class ViewerModel: ObservableObject {
  var urls: [String] = []
  var index = 0 {
    didSet {
      guard !batching else { return }
      scale = 1; offset = .zero; held = .zero
      for p in players.values { p.pause() }
      onChange?()
    }
  }
  private var batching = false
  var scale: CGFloat = 1
  var offset: CGSize = .zero
  var held: CGSize = .zero  // where the picture rested before the drag in hand
  /// True for one change that should glide (a button, a key, a wheel notch) and not jump.
  var glide = false
  /// The small copy the list already holds. It stands in for the first moment, so the window never opens empty.
  var preview: (url: String, image: NSImage)?
  private var players: [String: AVPlayer] = [:]

  /// Sets the full set + index + preview atomically so `refreshContent()` only runs once.
  func set(urls newURLs: [String], index newIndex: Int, preview newPreview: (url: String, image: NSImage)?) {
    batching = true
    if urls != newURLs { stop() }
    else { for p in players.values { p.pause() } }
    urls = newURLs
    index = newIndex
    scale = 1; offset = .zero; held = .zero
    preview = newPreview
    batching = false
    onChange?()
  }

  /// The picture's size at 100% and the room it has, as last drawn. Zoom and drag keep the picture inside with these.
  var fitted: CGSize = .zero
  var room: CGSize = .zero

  /// Direct AppKit hook — bypasses SwiftUI reconciliation completely.
  var onChange: (() -> Void)?
  var onTransform: ((_ glide: Bool) -> Void)?

  func step(_ by: Int) { if urls.count > 1 { index = (index + by + urls.count) % urls.count } }

  /// Zooms by a factor, keeping the spot under `point` where it is. `point` counts from the middle of the picture's
  /// place, to the right and down. Nil zooms on the middle. A factor of 0 goes back to 100%.
  func zoom(_ factor: CGFloat, at point: CGPoint? = nil) {
    let to = factor == 0 ? 1 : min(8, max(1, scale * factor))
    guard to != scale else { return }
    let p = point ?? .zero, k = to / scale
    offset = CGSize(width: p.x - (p.x - offset.width) * k, height: p.y - (p.y - offset.height) * k)
    scale = to
    settle()
    let g = glide; glide = false
    onTransform?(g)
  }
  func move(by d: CGSize) {
    guard scale > 1 else { return }
    offset = CGSize(width: offset.width + d.width, height: offset.height + d.height)
    settle()
    onTransform?(false)
  }
  /// Keeps an edge of the picture from coming further in than the edge of its room.
  func settle() {
    let mx = max(0, (fitted.width * scale - room.width) / 2), my = max(0, (fitted.height * scale - room.height) / 2)
    offset = scale <= 1 ? .zero : CGSize(width: min(max(offset.width, -mx), mx), height: min(max(offset.height, -my), my))
    held = offset
  }

  /// Gets a film ready to play: its player made and the file opened, waiting. Done when the pointer is on its picture.
  func prepare(_ url: String, file: URL) {
    guard players[url] == nil else { return }
    let p = AVPlayer(url: file)
    p.automaticallyWaitsToMinimizeStalling = false  // the file is on this Mac: nothing to wait for
    players[url] = p
  }
  /// The player for a film, started.
  func player(_ url: String, file: URL) -> AVPlayer {
    prepare(url, file: file)
    let p = players[url]!
    if p.rate == 0, !paused { p.play() }
    return p
  }
  private var paused = false
  func toggle() {
    guard urls.indices.contains(index), let p = players[urls[index]] else { return }
    paused.toggle()
    if paused { p.pause() } else { p.play() }
  }
  /// Stops everything. Players are kept only for the set on screen.
  func stop() { for p in players.values { p.pause() }; players = [:]; paused = false }
}

@MainActor
enum PhotoViewer {
  static let model = ViewerModel()
  private(set) static var window: NSWindow?
  private static var rootView: ViewerRootView?
  private static var monitor: Any?
  private static var closing: Any?
  private static var picSub: AnyCancellable?

  /// Builds the pure AppKit window once. Takes ~2–4 ms cold (no NSHostingView / SwiftUI ViewGraph).
  static func warm(test: Bool = false) {
    guard window == nil else { return }
    let screen = (NSApp.delegate as? AppDelegate)?.window.screen ?? NSScreen.main ?? NSScreen.screens[0]
    let v = screen.visibleFrame
    let size = NSSize(width: min(940, v.width * 0.62), height: min(660, v.height * 0.7))
    let w = NSWindow(contentRect: NSRect(x: v.midX - size.width / 2, y: v.midY - size.height / 2, width: size.width, height: size.height),
                     styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    w.title = "Pictures"
    w.titleVisibility = .hidden
    w.titlebarAppearsTransparent = true
    w.isReleasedWhenClosed = false
    w.backgroundColor = NSColor(white: 0.11, alpha: 1)
    w.appearance = NSAppearance(named: .darkAqua)
    w.minSize = NSSize(width: 420, height: 320)
    w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    w.animationBehavior = .none  // no grow-in: it is simply there
    let rv = ViewerRootView(frame: NSRect(origin: .zero, size: size), model: model)
    w.contentView = rv
    rootView = rv
    if !test { w.setFrameAutosaveName("Viewer") }
    window = w
    model.onChange = { [weak rv] in rv?.refreshContent() }
    model.onTransform = { [weak rv] glide in rv?.applyTransform(glide: glide) }
    picSub = Pictures.shared.onLoaded.sink { [weak rv] url in
      guard let rv, rv.currentURL == url else { return }
      rv.refreshContent()
    }
    closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
      Task { @MainActor in
        model.stop()
        rootView?.stopFilmObserver()
      }
    }
    // Keys only. Pinch, wheel and drag go straight to the picture's own view.
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { e in
      guard let w = window, e.window === w else { return e }
      switch e.keyCode {
      case 53: close()
      case 123: model.step(-1)
      case 124: model.step(1)
      case 49: model.toggle()
      case 24, 69: model.glide = true; model.zoom(1.5)
      case 27, 78: model.glide = true; model.zoom(1 / 1.5)
      case 29, 82: model.glide = true; model.zoom(0)
      default: return e
      }
      return nil
    }
  }

  /// The pointer is on a picture: bring the sharp copy into memory, and get a film ready, before the click.
  static func ready(_ urls: [String], first: Int) {
    guard !urls.isEmpty else { return }
    let u = urls[min(max(first, 0), urls.count - 1)]
    Pictures.shared.want(u)
    // A film is known as one a moment after it is read from disk. Get its player ready as soon as it is.
    Task { @MainActor in
      for _ in 0..<30 {
        if let file = Pictures.shared.videos[u] { model.prepare(u, file: file); return }
        if Pictures.shared.images[u] != nil || Pictures.shared.failed.contains(u) { return }
        try? await Task.sleep(nanoseconds: 40_000_000)
      }
    }
  }

  /// Opens the viewer on one picture or film of a set. `test` shows it without taking the keys, for a picture of it.
  static func show(_ urls: [String], at index: Int = 0, preview: NSImage? = nil, test: Bool = false) {
    guard !urls.isEmpty else { return }
    warm(test: test)
    let i = min(max(index, 0), urls.count - 1)
    model.set(urls: urls, index: i, preview: preview.map { (urls[i], $0) })
    if test { window?.ignoresMouseEvents = true; window?.orderFrontRegardless() }
    else if let w = window {
      let quick = (NSApp.delegate as? AppDelegate)?.window
      w.level = quick?.showing == true && quick?.level == .floating ? .floating : .normal
      if !w.isVisible { center(w) }
      w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    // Prefetch only immediate neighbors first (not 20 images at once) to keep memory & CPU light.
    DispatchQueue.main.async {
      Pictures.shared.want(urls[i])
      if urls.count > 1 {
        Pictures.shared.want(urls[(i + 1) % urls.count])
        Pictures.shared.want(urls[(i - 1 + urls.count) % urls.count])
      }
    }
  }

  /// The middle of the screen under the pointer, at the size it had last, never larger than that screen.
  private static func center(_ w: NSWindow) {
    let at = NSEvent.mouseLocation
    guard let v = (NSScreen.screens.first { NSMouseInRect(at, $0.frame, false) } ?? NSScreen.main)?.visibleFrame else { return }
    let size = NSSize(width: min(w.frame.width, v.width - 40), height: min(w.frame.height, v.height - 40))
    w.setFrame(NSRect(x: v.midX - size.width / 2, y: v.midY - size.height / 2, width: size.width, height: size.height), display: false)
  }

  static func close() {
    model.stop()
    rootView?.stopFilmObserver()
    window?.orderOut(nil)
  }
}

/// Pure AppKit Photo & Video Viewer canvas + floating HUD. Zero SwiftUI reconciliation overhead.
@MainActor
private final class ViewerRootView: NSView {
  let model: ViewerModel
  private let contentLayer = CALayer()
  private var filmLayer: AVPlayerLayer?
  private var shownObject: AnyObject?
  private var drawnSize = CGSize.zero
  private var lastLayoutSize = CGSize.zero
  private var dragged = false
  private(set) var currentURL = ""

  // HUD controls — translucent CALayer pill (no cold NSVisualEffectView backdrop) + lazy video/spinner controls.
  private let prevBtn = NSButton()
  private let nextBtn = NSButton()
  private let hudPill = NSView()
  private let countLabel = NSTextField(labelWithString: "")
  private let dividerView = NSView()
  private let zoomOutBtn = NSButton()
  private let zoomLabel = NSTextField(labelWithString: "100%")
  private let zoomInBtn = NSButton()
  private let statusLabel = NSTextField(labelWithString: "")
  private var spinner: NSProgressIndicator?
  private var filmBar: FilmScrubView?

  init(frame: NSRect, model: ViewerModel) {
    self.model = model
    super.init(frame: frame)
    wantsLayer = true
    layer?.backgroundColor = NSColor(white: 0.11, alpha: 1).cgColor

    contentLayer.cornerRadius = 10
    contentLayer.cornerCurve = .continuous
    contentLayer.masksToBounds = true
    contentLayer.contentsGravity = .resize
    contentLayer.minificationFilter = .trilinear
    contentLayer.magnificationFilter = .linear
    layer?.addSublayer(contentLayer)

    setupHUD()
  }

  required init?(coder: NSCoder) { nil }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  private func setupHUD() {
    func styleRoundBtn(_ b: NSButton, symbol: String, size: CGFloat, tip: String, action: Selector) {
      b.bezelStyle = .regularSquare
      b.isBordered = false
      b.wantsLayer = true
      b.layer?.cornerRadius = size / 2
      b.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
      b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
        .withSymbolConfiguration(.init(pointSize: 13, weight: .bold))
      b.contentTintColor = .white
      b.toolTip = tip
      b.target = self
      b.action = action
      addSubview(b)
    }

    styleRoundBtn(prevBtn, symbol: "chevron.left", size: 40, tip: "Previous (left arrow)", action: #selector(goPrev))
    styleRoundBtn(nextBtn, symbol: "chevron.right", size: 40, tip: "Next (right arrow)", action: #selector(goNext))

    hudPill.wantsLayer = true
    hudPill.layer?.backgroundColor = NSColor(white: 0.16, alpha: 0.88).cgColor
    hudPill.layer?.cornerRadius = 20
    hudPill.layer?.masksToBounds = true
    hudPill.layer?.borderWidth = 1
    hudPill.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
    addSubview(hudPill)

    countLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
    countLabel.textColor = .white
    countLabel.alignment = .center
    hudPill.addSubview(countLabel)

    dividerView.wantsLayer = true
    dividerView.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.18).cgColor
    hudPill.addSubview(dividerView)

    func styleTool(_ b: NSButton, symbol: String, tip: String, action: Selector) {
      b.isBordered = false
      b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
        .withSymbolConfiguration(.init(pointSize: 12, weight: .bold))
      b.contentTintColor = .white
      b.toolTip = tip
      b.target = self
      b.action = action
      hudPill.addSubview(b)
    }
    styleTool(zoomOutBtn, symbol: "minus", tip: "Zoom out", action: #selector(doZoomOut))
    styleTool(zoomInBtn, symbol: "plus", tip: "Zoom in", action: #selector(doZoomIn))

    zoomLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
    zoomLabel.textColor = .white
    zoomLabel.alignment = .center
    hudPill.addSubview(zoomLabel)

    statusLabel.font = .systemFont(ofSize: 13)
    statusLabel.textColor = NSColor.white.withAlphaComponent(0.7)
    statusLabel.alignment = .center
    statusLabel.isHidden = true
    addSubview(statusLabel)
  }

  private func ensureSpinner() -> NSProgressIndicator {
    if let spinner { return spinner }
    let sp = NSProgressIndicator()
    sp.style = .spinning
    sp.controlSize = .regular
    sp.isHidden = true
    addSubview(sp)
    spinner = sp
    return sp
  }

  private func ensureFilmBar() -> FilmScrubView {
    if let filmBar { return filmBar }
    let fb = FilmScrubView()
    fb.isHidden = true
    addSubview(fb)
    filmBar = fb
    return fb
  }

  @objc private func goPrev() { model.step(-1) }
  @objc private func goNext() { model.step(1) }
  @objc private func doZoomOut() { model.glide = true; model.zoom(1 / 1.5) }
  @objc private func doZoomIn() { model.glide = true; model.zoom(1.5) }

  func stopFilmObserver() { filmBar?.bind(nil) }

  func refreshContent() {
    let url = model.urls.indices.contains(model.index) ? model.urls[model.index] : ""
    currentURL = url
    let pictures = Pictures.shared
    let standIn = model.preview?.url == url ? model.preview?.image : nil
    let multi = model.urls.count > 1

    prevBtn.isHidden = !multi
    nextBtn.isHidden = !multi
    countLabel.isHidden = !multi
    dividerView.isHidden = !multi
    if multi { countLabel.stringValue = "\(model.index + 1) of \(model.urls.count)" }

    if let img = pictures.images[url] ?? standIn {
      statusLabel.isHidden = true
      spinner?.stopAnimation(nil)
      spinner?.isHidden = true

      let rep = img.representations.first
      let natural = CGSize(width: CGFloat(rep?.pixelsWide ?? Int(img.size.width)) / 2,
                           height: CGFloat(rep?.pixelsHigh ?? Int(img.size.height)) / 2)
      let sharp = pictures.images[url] != nil
      let fit = min(sharp ? 1 : 10, (bounds.width - 40) / max(natural.width, 1), (bounds.height - 116) / max(natural.height, 1))
      let size = CGSize(width: max(1, natural.width * fit), height: max(1, natural.height * fit))
      model.fitted = size
      model.room = CGSize(width: bounds.width, height: bounds.height - 24)
      drawnSize = size

      let film = pictures.videos[url].map { model.player(url, file: $0) }
      CATransaction.begin(); CATransaction.setDisableActions(true)
      contentLayer.isHidden = false
      if let player = film {
        if filmLayer?.player !== player {
          filmLayer?.removeFromSuperlayer()
          let l = AVPlayerLayer(player: player)
          l.videoGravity = .resizeAspect
          l.backgroundColor = NSColor.black.cgColor
          contentLayer.addSublayer(l)
          filmLayer = l
          contentLayer.contents = nil
          shownObject = player
        }
        let fb = ensureFilmBar()
        fb.isHidden = model.scale > 1
        fb.bind(player)
      } else {
        filmBar?.isHidden = true
        filmBar?.bind(nil)
        if shownObject !== img {
          filmLayer?.removeFromSuperlayer(); filmLayer = nil
          // Prefer backing CGImage directly to avoid AppKit NSImage rep resolution during draw.
          contentLayer.contents = img.cgImage(forProposedRect: nil, context: nil, hints: nil) ?? img
          shownObject = img
        }
      }
      contentLayer.bounds = CGRect(origin: .zero, size: size)
      filmLayer?.frame = contentLayer.bounds
      CATransaction.commit()
    } else if pictures.failed.contains(url) {
      contentLayer.isHidden = true
      filmBar?.isHidden = true
      filmBar?.bind(nil)
      spinner?.stopAnimation(nil)
      spinner?.isHidden = true
      statusLabel.stringValue = "This could not be read"
      statusLabel.isHidden = false
    } else {
      contentLayer.isHidden = true
      filmBar?.isHidden = true
      filmBar?.bind(nil)
      statusLabel.isHidden = true
      let sp = ensureSpinner()
      sp.isHidden = false
      sp.startAnimation(nil)
      if !url.isEmpty { pictures.want(url) }
    }

    layoutHUD()
    applyTransform(glide: false)
  }

  private func layoutHUD() {
    let w = bounds.width, h = bounds.height
    prevBtn.frame = NSRect(x: 12, y: (h - 40) / 2, width: 40, height: 40)
    nextBtn.frame = NSRect(x: w - 52, y: (h - 40) / 2, width: 40, height: 40)

    let multi = model.urls.count > 1
    var x: CGFloat = 5
    if multi {
      let cw = max(58, countLabel.fittingSize.width + 20)
      countLabel.frame = NSRect(x: x, y: 12, width: cw, height: 16)
      x += cw + 2
      dividerView.frame = NSRect(x: x, y: 11, width: 1, height: 18)
      x += 5
    }
    zoomOutBtn.frame = NSRect(x: x, y: 5, width: 30, height: 30); x += 34
    zoomLabel.frame = NSRect(x: x, y: 12, width: 46, height: 16); x += 50
    zoomInBtn.frame = NSRect(x: x, y: 5, width: 30, height: 30); x += 35
    let pillW = x
    hudPill.frame = NSRect(x: (w - pillW) / 2, y: 14, width: pillW, height: 40)

    statusLabel.frame = NSRect(x: 20, y: (h - 20) / 2, width: w - 40, height: 20)
    spinner?.frame = NSRect(x: (w - 32) / 2, y: (h - 32) / 2, width: 32, height: 32)
    if let fb = filmBar, !fb.isHidden {
      fb.frame = NSRect(x: (w - drawnSize.width) / 2, y: (h - drawnSize.height) / 2 + 12, width: drawnSize.width, height: 20)
    }
  }

  func applyTransform(glide: Bool = false) {
    let to = CGPoint(x: bounds.midX + model.offset.width, y: bounds.midY + 12 - model.offset.height)
    let t = CATransform3DMakeScale(model.scale, model.scale, 1)
    zoomLabel.stringValue = "\(Int(model.scale * 100))%"
    if filmLayer != nil { filmBar?.isHidden = model.scale > 1 }
    CATransaction.begin(); CATransaction.setDisableActions(true)
    if glide, let now = contentLayer.presentation() {
      for (key, from, end) in [("position", NSValue(point: now.position), NSValue(point: to)),
                               ("transform", NSValue(caTransform3D: now.transform), NSValue(caTransform3D: t))] {
        let a = CABasicAnimation(keyPath: key)
        a.fromValue = from; a.toValue = end
        a.duration = 0.16
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        contentLayer.add(a, forKey: key)
      }
    } else {
      contentLayer.removeAllAnimations()
    }
    contentLayer.position = to
    contentLayer.transform = t
    CATransaction.commit()
  }

  override func layout() {
    super.layout()
    guard bounds.size != lastLayoutSize else { return }
    lastLayoutSize = bounds.size
    refreshContent()
  }

  private func point(_ e: NSEvent) -> CGPoint {
    let p = convert(e.locationInWindow, from: nil)
    return CGPoint(x: p.x - bounds.midX, y: bounds.midY + 12 - p.y)
  }

  override func magnify(with e: NSEvent) { model.zoom(1 + e.magnification, at: point(e)) }
  override func smartMagnify(with e: NSEvent) { flip(at: point(e)) }
  override func scrollWheel(with e: NSEvent) {
    guard e.momentumPhase == [] else { return }
    let fine = e.hasPreciseScrollingDeltas
    let d = fine ? e.scrollingDeltaY * 0.01 : max(-6, min(6, e.scrollingDeltaY)) * 0.14
    guard d != 0 else { return }
    model.glide = !fine
    model.zoom(exp(d), at: point(e))
  }
  override func mouseDown(with e: NSEvent) {
    dragged = false
    if model.scale > 1 { NSCursor.closedHand.push() }
  }
  override func mouseDragged(with e: NSEvent) {
    guard model.scale > 1 else { return }
    dragged = true
    model.move(by: CGSize(width: e.deltaX, height: e.deltaY))
  }
  override func mouseUp(with e: NSEvent) {
    if model.scale > 1 || dragged { NSCursor.pop() }
    guard !dragged else { return }
    let p = point(e), s = model.scale
    let inside = abs(p.x - model.offset.width) <= drawnSize.width * s / 2 && abs(p.y - model.offset.height) <= drawnSize.height * s / 2
    if filmLayer != nil { if inside { model.toggle() } }
    else if e.clickCount == 2, inside { flip(at: p) }
  }
  private func flip(at p: CGPoint) {
    model.glide = true
    model.zoom(model.scale > 1 ? 0 : 2.5, at: p)
  }
  override func resetCursorRects() {
    if model.scale > 1 { addCursorRect(bounds, cursor: .openHand) }
  }
}

/// Pure AppKit video progress bar driven by AVPlayer periodic observer (0 CPU when paused).
@MainActor
private final class FilmScrubView: NSView {
  private weak var player: AVPlayer?
  private var observer: Any?
  private let track = CALayer()
  private let fill = CALayer()
  private var progress: CGFloat = 0

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    track.backgroundColor = NSColor.white.withAlphaComponent(0.22).cgColor
    fill.backgroundColor = NSColor.white.cgColor
    layer?.addSublayer(track)
    layer?.addSublayer(fill)
  }
  required init?(coder: NSCoder) { nil }

  func bind(_ p: AVPlayer?) {
    if let o = observer, let old = player { old.removeTimeObserver(o); observer = nil }
    player = p
    guard let p else { return }
    observer = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600), queue: .main) { [weak self, weak p] time in
      MainActor.assumeIsolated {
        guard let self, let p else { return }
        let total = p.currentItem?.duration.seconds ?? 0
        self.progress = total.isFinite && total > 0 ? min(1, max(0, CGFloat(time.seconds / total))) : 0
        self.updateFill()
      }
    }
  }

  override func layout() {
    super.layout()
    CATransaction.begin(); CATransaction.setDisableActions(true)
    track.frame = CGRect(x: 0, y: 8, width: bounds.width, height: 4)
    updateFill()
    CATransaction.commit()
  }

  private func updateFill() {
    CATransaction.begin(); CATransaction.setDisableActions(true)
    fill.frame = CGRect(x: 0, y: 8, width: bounds.width * progress, height: 4)
    CATransaction.commit()
  }

  private func seek(with e: NSEvent) {
    guard let p = player, let total = p.currentItem?.duration.seconds, total.isFinite, total > 0 else { return }
    let x = convert(e.locationInWindow, from: nil).x
    let frac = min(1, max(0, x / max(bounds.width, 1)))
    progress = frac
    updateFill()
    p.seek(to: CMTime(seconds: Double(frac) * total, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
  }
  override func mouseDown(with e: NSEvent) { seek(with: e) }
  override func mouseDragged(with e: NSEvent) { seek(with: e) }
}

/// The pictures of the page a picture belongs to, so the viewer can step through them.
private struct PictureSetKey: EnvironmentKey { static let defaultValue: [String] = [] }
extension EnvironmentValues {
  var pictureSet: [String] {
    get { self[PictureSetKey.self] }
    set { self[PictureSetKey.self] = newValue }
  }
}

/// Makes the scroll bar of the list it sits in thin, over the content, and gone when nothing scrolls,
/// whatever the Mac's own setting says.
struct QuietScroller: NSViewRepresentable {
  final class Probe: NSView {
    private var observer: NSObjectProtocol?
    private var applied = false
    static func scrolls(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(scrolls) }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window != nil else { return }
      if observer == nil {
        observer = NotificationCenter.default.addObserver(forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.apply(force: true) }
        }
      }
      apply(force: false)
    }
    deinit {
      if let o = observer { NotificationCenter.default.removeObserver(o) }
    }
    func apply(force: Bool = false) {
      guard force || !applied else { return }
      applied = true
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        let found = self.enclosingScrollView.map { [$0] } ?? self.superview?.superview.map(Self.scrolls) ?? []
        for s in found {
          s.scrollerStyle = .overlay
          s.autohidesScrollers = true
          s.verticalScroller?.controlSize = .mini
          WheelGlide.add(s)
        }
      }
    }
  }
  func makeNSView(context: Context) -> Probe { Probe() }
  func updateNSView(_ v: Probe, context: Context) {}
}

/// A mouse wheel moves in notches, and a scroll view jumps a block of lines at each one. In the scroll views
/// of the window, a notch glides there instead, and notches that come quickly add up into one smooth move.
/// A trackpad and a Magic Mouse keep the system's own scrolling.
@MainActor
enum WheelGlide {
  private final class Weak { weak var view: NSScrollView?; init(_ v: NSScrollView) { view = v } }
  private static var views: [Weak] = []
  private static var monitor: Any?
  private static var target: [ObjectIdentifier: CGFloat] = [:]
  private static var round: [ObjectIdentifier: Int] = [:]

  static func add(_ s: NSScrollView) {
    views.removeAll { $0.view == nil }
    if !views.contains(where: { $0.view === s }) { views.append(Weak(s)) }
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in glide(e) ? nil : e }
  }

  /// True when the wheel was taken here.
  private static func glide(_ e: NSEvent) -> Bool {
    guard !e.hasPreciseScrollingDeltas, e.scrollingDeltaY != 0, abs(e.scrollingDeltaY) >= abs(e.scrollingDeltaX),
          let w = e.window, let hit = w.contentView?.hitTest(e.locationInWindow) else { return false }
    // The nearest of our scroll views around the pointer.
    var v: NSView? = hit
    var found: NSScrollView?
    while let x = v { if let s = x as? NSScrollView, views.contains(where: { $0.view === s }) { found = s; break }; v = x.superview }
    guard let s = found, let doc = s.documentView else { return false }
    let clip = s.contentView
    let room = max(0, doc.frame.height - clip.bounds.height)
    let key = ObjectIdentifier(s)
    let from = target[key] ?? clip.bounds.origin.y
    let step = e.scrollingDeltaY * z(46)
    let to = min(max(doc.isFlipped ? from - step : from + step, 0), room)
    target[key] = to
    let mine = (round[key] ?? 0) + 1
    round[key] = mine
    NSAnimationContext.runAnimationGroup { c in
      c.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.2
      c.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.3, 1)
      clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: to))
    } completionHandler: {
      MainActor.assumeIsolated { if round[key] == mine { target[key] = nil } }
    }
    s.reflectScrolledClipView(clip)
    return true
  }
}
