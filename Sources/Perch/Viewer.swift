// Pictures and films, bigger. A click opens one in a window of its own, of a middle size: zoom, move around,
// step through the others. The window, the picture and the film player are all got ready before the click,
// so the click itself only shows what is already there.
import AppKit
import AVFoundation
import SwiftUI

final class ViewerModel: ObservableObject {
  @Published var urls: [String] = []
  @Published var index = 0 { didSet { scale = 1; offset = .zero; held = .zero; for p in players.values { p.pause() } } }
  @Published var scale: CGFloat = 1
  @Published var offset: CGSize = .zero
  var held: CGSize = .zero  // where the picture rested before the drag in hand
  /// True for one change that should glide (a button, a key, a wheel notch) and not jump.
  var glide = false
  /// The small copy the list already holds. It stands in for the first moment, so the window never opens empty.
  var preview: (url: String, image: NSImage)?
  private var players: [String: AVPlayer] = [:]

  /// The picture's size at 100% and the room it has, as last drawn. Zoom and drag keep the picture inside with these.
  var fitted: CGSize = .zero
  var room: CGSize = .zero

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
  }
  func move(by d: CGSize) {
    guard scale > 1 else { return }
    offset = CGSize(width: offset.width + d.width, height: offset.height + d.height)
    settle()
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
  private static var monitor: Any?
  private static var closing: Any?

  /// Builds the window and draws it once, off screen, so the first click finds it made. Called soon after start.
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
    w.contentView = NSHostingView(rootView: ViewerView(model: model))
    if !test { w.setFrameAutosaveName("Viewer") }
    w.contentView?.layoutSubtreeIfNeeded()
    w.displayIfNeeded()
    window = w
    closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
      Task { @MainActor in model.stop() }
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
    if model.urls != urls { model.stop() }
    model.preview = preview.map { (urls[i], $0) }
    model.urls = urls
    model.index = i
    if test { window?.ignoresMouseEvents = true; window?.orderFrontRegardless() }
    else if let w = window {
      // Opened from the quick look, it lies over it, not under it. It opens in the middle of the screen the pointer is on.
      let quick = (NSApp.delegate as? AppDelegate)?.window
      w.level = quick?.showing == true && quick?.level == .floating ? .floating : .normal
      if !w.isVisible { center(w) }
      w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    // The rest of the set comes in after the window is up.
    DispatchQueue.main.async { for u in urls { Pictures.shared.want(u) } }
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
    window?.orderOut(nil)
  }
}

struct ViewerView: View {
  @ObservedObject var model: ViewerModel
  @ObservedObject private var pictures = Pictures.shared

  var body: some View {
    let url = model.urls.isEmpty ? "" : model.urls[model.index]
    let standIn = model.preview?.url == url ? model.preview?.image : nil
    GeometryReader { g in
      ZStack {
        Color(white: 0.11)
        if let img = pictures.images[url] ?? standIn {
          // Fitted into the window, and never drawn larger than it really is. Zoom goes on from there.
          let rep = img.representations.first
          let natural = CGSize(width: CGFloat(rep?.pixelsWide ?? Int(img.size.width)) / 2, height: CGFloat(rep?.pixelsHigh ?? Int(img.size.height)) / 2)
          let sharp = pictures.images[url] != nil
          let fit = min(sharp ? 1 : 10, (g.size.width - 40) / max(natural.width, 1), (g.size.height - 116) / max(natural.height, 1))
          let size = CGSize(width: natural.width * fit, height: natural.height * fit)
          let _ = { model.fitted = size; model.room = CGSize(width: g.size.width, height: g.size.height - 24) }()
          let film = pictures.videos[url].map { model.player(url, file: $0) }
          // One native view takes the pinch, the wheel and the drag, and moves the picture on the graphics card.
          ZoomCanvas(model: model, image: film == nil ? img : nil, player: film, size: size, scale: model.scale, offset: model.offset)
            .id(url)
          if let film, model.scale == 1 {
            FilmBar(player: film).frame(width: size.width, height: size.height, alignment: .bottom).offset(y: -12)
          }
        } else if pictures.failed.contains(url) {
          Text("This could not be read").font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
        } else {
          ProgressView().controlSize(.regular).onAppear { pictures.want(url) }.id(url)
        }
        if model.urls.count > 1 {
          HStack {
            side("chevron.left", "Previous (left arrow)") { model.step(-1) }
            Spacer()
            side("chevron.right", "Next (right arrow)") { model.step(1) }
          }
          .padding(.horizontal, 12)
        }
        VStack {
          Spacer()
          HStack(spacing: 4) {
            if model.urls.count > 1 {
              Text("\(model.index + 1) of \(model.urls.count)").font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white).padding(.horizontal, 10)
              Rectangle().fill(Color.white.opacity(0.18)).frame(width: 1, height: 18).padding(.horizontal, 2)
            }
            tool("minus", "Zoom out") { model.glide = true; model.zoom(1 / 1.5) }
            Text("\(Int(model.scale * 100))%").font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
              .foregroundStyle(.white).frame(width: 46)
            tool("plus", "Zoom in") { model.glide = true; model.zoom(1.5) }
          }
          .padding(5)
          .plate(Capsule(), glass: true)
          .padding(.bottom, 14)
        }
      }
      .frame(width: g.size.width, height: g.size.height)
      .clipped()
    }
    .ignoresSafeArea()
    .environment(\.colorScheme, .dark)
  }

  private func tool(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: icon).font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
        .frame(width: 30, height: 30).contentShape(Circle())
    }
    .buttonStyle(.plain).help(help)
  }

  private func side(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: icon).font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
        .frame(width: 40, height: 40).glass(Circle(), plain: Color.white.opacity(0.14)).contentShape(Circle())
    }
    .buttonStyle(.plain).help(help)
  }
}

/// The picture or film, in a native view. It takes the pinch, the mouse wheel and the drag itself, and moves one
/// layer on the graphics card: no redraw of the picture per frame, so it follows the hand at the screen's own rate.
struct ZoomCanvas: NSViewRepresentable {
  let model: ViewerModel
  let image: NSImage?
  let player: AVPlayer?
  let size: CGSize
  // Passed only so a change (a button, a key, another picture) reaches the view.
  let scale: CGFloat
  let offset: CGSize

  func makeNSView(context: Context) -> Canvas { Canvas() }
  func updateNSView(_ v: Canvas, context: Context) {
    v.model = model
    v.show(image: image, player: player, size: size)
    v.apply(glide: model.glide)
    model.glide = false
  }

  final class Canvas: NSView {
    weak var model: ViewerModel?
    private let content = CALayer()
    private var film: AVPlayerLayer?
    private var shown: AnyObject?
    private var size = CGSize.zero
    private var dragged = false

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      content.cornerRadius = 10
      content.cornerCurve = .continuous
      content.masksToBounds = true
      content.contentsGravity = .resize
      content.minificationFilter = .trilinear
      content.magnificationFilter = .linear
      layer?.addSublayer(content)
    }
    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func show(image: NSImage?, player: AVPlayer?, size: CGSize) {
      self.size = size
      CATransaction.begin(); CATransaction.setDisableActions(true)
      if let player {
        if film?.player !== player {
          film?.removeFromSuperlayer()
          let l = AVPlayerLayer(player: player)
          l.videoGravity = .resizeAspect
          l.backgroundColor = NSColor.black.cgColor
          content.addSublayer(l)
          film = l
          content.contents = nil
          shown = player
        }
      } else if let image, shown !== image {
        film?.removeFromSuperlayer(); film = nil
        content.contents = image
        shown = image
      }
      content.bounds = CGRect(origin: .zero, size: size)
      film?.frame = content.bounds
      CATransaction.commit()
    }

    /// Puts the layer where the model says. A glide starts from where the layer is on screen right now.
    func apply(glide: Bool = false) {
      guard let m = model else { return }
      let to = CGPoint(x: bounds.midX + m.offset.width, y: bounds.midY + 12 - m.offset.height)
      let t = CATransform3DMakeScale(m.scale, m.scale, 1)
      CATransaction.begin(); CATransaction.setDisableActions(true)
      if glide, let now = content.presentation() {
        for (key, from, end) in [("position", NSValue(point: now.position), NSValue(point: to)),
                                 ("transform", NSValue(caTransform3D: now.transform), NSValue(caTransform3D: t))] {
          let a = CABasicAnimation(keyPath: key)
          a.fromValue = from; a.toValue = end
          a.duration = 0.16
          a.timingFunction = CAMediaTimingFunction(name: .easeOut)
          content.add(a, forKey: key)
        }
      } else {
        content.removeAllAnimations()
      }
      content.position = to
      content.transform = t
      CATransaction.commit()
      window?.invalidateCursorRects(for: self)
    }
    override func layout() { super.layout(); apply() }

    /// Where the pointer is, from the middle of the picture's place, to the right and down.
    private func point(_ e: NSEvent) -> CGPoint {
      let p = convert(e.locationInWindow, from: nil)
      return CGPoint(x: p.x - bounds.midX, y: bounds.midY + 12 - p.y)
    }

    override func magnify(with e: NSEvent) {
      model?.zoom(1 + e.magnification, at: point(e)); apply()
    }
    /// A two-finger double tap: in on the spot, or back out.
    override func smartMagnify(with e: NSEvent) { flip(at: point(e)) }
    /// Scrolling zooms on the pointer, with a wheel, a Magic Mouse or two fingers, and no key held.
    /// Moving the picture is the drag. The glide a trackpad adds after the fingers lift is left out:
    /// a zoom that keeps going by itself overshoots.
    override func scrollWheel(with e: NSEvent) {
      guard let m = model, e.momentumPhase == [] else { return }
      let fine = e.hasPreciseScrollingDeltas
      let d = fine ? e.scrollingDeltaY * 0.01 : max(-6, min(6, e.scrollingDeltaY)) * 0.14
      guard d != 0 else { return }
      m.zoom(exp(d), at: point(e)); apply(glide: !fine)
    }

    override func mouseDown(with e: NSEvent) {
      dragged = false
      if (model?.scale ?? 1) > 1 { NSCursor.closedHand.push() }
    }
    override func mouseDragged(with e: NSEvent) {
      guard let m = model, m.scale > 1 else { return }
      dragged = true
      m.move(by: CGSize(width: e.deltaX, height: e.deltaY)); apply()
    }
    override func mouseUp(with e: NSEvent) {
      if (model?.scale ?? 1) > 1 || dragged { NSCursor.pop() }
      guard !dragged, let m = model else { return }
      let p = point(e), s = m.scale
      let inside = abs(p.x - m.offset.width) <= size.width * s / 2 && abs(p.y - m.offset.height) <= size.height * s / 2
      if film != nil { if inside { m.toggle() } }
      else if e.clickCount == 2, inside { flip(at: p) }
    }
    private func flip(at p: CGPoint) {
      guard let m = model else { return }
      m.zoom(m.scale > 1 ? 0 : 2.5, at: p); apply(glide: true)
    }
    override func resetCursorRects() {
      if (model?.scale ?? 1) > 1 { addCursorRect(bounds, cursor: .openHand) }
    }
  }
}

/// The line under a film: how far it is, and a drag on it moves through the film.
struct FilmBar: View {
  let player: AVPlayer

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 30)) { _ in
      let total = player.currentItem?.duration.seconds ?? 0
      let at = total.isFinite && total > 0 ? min(1, max(0, player.currentTime().seconds / total)) : 0
      GeometryReader { g in
        ZStack(alignment: .leading) {
          Color.white.opacity(0.22)
          Color.white.frame(width: g.size.width * at)
        }
        .contentShape(Rectangle().inset(by: -8))
        .gesture(DragGesture(minimumDistance: 0).onChanged { d in
          guard total.isFinite, total > 0 else { return }
          let to = min(1, max(0, d.location.x / max(g.size.width, 1))) * total
          player.seek(to: CMTime(seconds: to, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        })
      }
      .frame(height: 4)
    }
  }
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
