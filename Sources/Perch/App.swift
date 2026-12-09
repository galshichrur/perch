import AppKit
import Carbon.HIToolbox
import AVFoundation
import SwiftUI
import Combine

/// The app's own window: everything side by side on one solid sheet, the same design at every size.
struct DeskRoot: View {
  let runs: RunStore
  let prs: PRStore
  @ObservedObject var nav: Nav

  var body: some View {
    ZStack {
      VStack(spacing: 0) {
        Desk(runs: runs, prs: prs, nav: nav, crews: prs.crews)
      }
    }
    // The page is the window's size, whatever it is. A smallest size here, bigger than a window that was zoomed,
    // restored or put on a smaller screen, pushed the page past both edges and cut off the sidebar.
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    // Solid: the app fills much of the screen, and a see-through sheet that large is slow to draw and busy to read.
    .background(deskColor)
    .ignoresSafeArea()
  }
}

let deskColor = Color(nsColor: Tone.desk)

/// What the shortcut and the dots in the menu bar bring up: a small glass panel with the pull requests and
/// nothing else. It is for a look and a merge. Picking a pull request opens it in the app.
struct PeekRoot: View {
  let prs: PRStore
  @ObservedObject var nav: Nav
  @StateObject private var review: Box<Bool>

  init(prs: PRStore, nav: Nav) {
    self.prs = prs; self.nav = nav
    _review = StateObject(wrappedValue: Box(nav.side == .review))
  }

  var body: some View {
    let home = nav.opened == nil && nav.clash == nil
    VStack(spacing: 0) {
      ZStack {
        PeekBar(store: prs, review: review).opacity(home ? 1 : 0).allowsHitTesting(home)
        if !home {
          // A pull request read in the panel: the way back, its own buttons, and the way to the app.
          HStack(spacing: z(8)) {
            if let c = nav.clash { ClashBar(store: prs, id: c) } else if let o = nav.opened { DetailBar(store: prs, pages: prs.pages, opened: o) }
            IconButton(icon: "arrow.up.left.and.arrow.down.right", help: "Open in Perch") { NotificationCenter.default.post(name: .openApp, object: nil) }
          }
          .padding(.horizontal, z(12)).frame(maxWidth: .infinity).frame(height: z(48))
          .background(WindowDragArea())
        }
      }
      .frame(height: z(48))
      // The list stays alive under an open pull request, so going back is instant and lands where you were.
      // A single reused DetailView shell (mounted lazily after startup or on first open) avoids NSScrollView churn.
      ZStack(alignment: .top) {
        PRList(store: prs, nav: nav, review: review.v, fits: true).opacity(home ? 1 : 0).allowsHitTesting(home)
        if let c = nav.clash { ClashPage(store: prs, clashes: prs.clashPage, id: c).id(c) }
        else if let o = nav.opened { DetailView(store: prs, opened: o).id(o.id) }
      }
      PRFooter(store: prs, review: review.v, focus: Repos.many ? nav.focus : nil, quiet: true)
    }
    // No smallest height here: the window keeps its own. A smallest height on the page made a short window
    // center the page in itself and cut off its top, the bar with the two lists, so the way back was gone.
    .frame(minWidth: minWindow.width, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(PeekGlass())
    // Each time the shortcut brings it up, it opens on your own pull requests: that is what the look is for.
    // Only when you have none and others wait for your review does it open on those.
    .onReceive(NotificationCenter.default.publisher(for: .peekSummoned)) { _ in
      guard nav.opened == nil, nav.clash == nil else { return }
      let mineEmpty = prs.prs.isEmpty, theirs = prs.asks.contains { $0.ask?.yours == true }
      review.v = mineEmpty && theirs
    }
    .ignoresSafeArea()
  }
}

/// The top of the panel: the two lists, and the way into the app. The rest of it drags the panel.
struct PeekBar: View {
  @ObservedObject var store: PRStore
  @ObservedObject var review: Box<Bool>
  var bare = false  // under the menu bar: the two lists, and the sheet's few commands at the right
  @Namespace private var tabs

  var body: some View {
    let waiting = store.asks.filter { $0.ask?.yours == true }.count
    HStack(spacing: z(2)) {
      part(false, "My PRs", store.prs.count, nil)
      part(true, "To review", waiting, waiting > 0 ? Ask.new.color : nil)
      Spacer(minLength: z(8))
      if !bare {
      // The one hint that this is a look and not a window: the key that sends it away.
      Text("esc").font(.system(size: Zoom.s * 10.5, weight: .medium, design: .rounded)).foregroundStyle(.tertiary)
        .padding(.horizontal, z(6)).frame(height: z(20))
        .background(RoundedRectangle(cornerRadius: z(5), style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
        .help("Esc closes the quick look")
        .padding(.trailing, z(6))
      IconButton(icon: "arrow.up.left.and.arrow.down.right", help: "Open Perch") { NotificationCenter.default.post(name: .openApp, object: nil) }
      } else {
        DropTools()
      }
    }
    .padding(.horizontal, z(12)).frame(height: z(48))
    .background { if !bare { WindowDragArea() } }
  }

  private func part(_ side: Bool, _ title: String, _ count: Int, _ mark: Color?) -> some View {
    let on = review.v == side
    return Button {
      if !on { Feel.play(.step) }
      review.v = side
    } label: {
      HStack(spacing: z(6)) {
        Text(title).font(.system(size: Zoom.s * 13, weight: .semibold)).foregroundStyle(on ? Color.primary : Color.secondary)
        if count > 0 {
          Text("\(count)").font(.system(size: Zoom.s * 12, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(mark ?? Color.secondary)
        }
      }
      .padding(.horizontal, z(12)).frame(height: z(28))
      .background { if on { Capsule().fill(Color.primary.opacity(0.12)).matchedGeometryEffect(id: "on", in: tabs) } }
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
  }
}

extension Notification.Name {
  static let openApp = Notification.Name("perch.openApp")
  /// The shortcut brought the quick look up.
  static let peekSummoned = Notification.Name("perch.peekSummoned")
}

/// The first page: what runs, and the pull requests. In the window they stack, and the servers never take
/// more than about four tenths of the height: past that they scroll in place, so the pull requests stay in view.
/// In a wide window, such as full screen, the servers stand in a column at the side and the pull requests
/// keep a width that reads well, the two centered together. Nothing is stretched from edge to edge.
struct Home: View {
  let runs: RunStore
  let prs: PRStore
  @ObservedObject var nav: Nav

  var body: some View {
    GeometryReader { g in
      let wide = g.size.width >= z(1040)
      // The Agents page has three columns in a window this wide, which mostly means full screen, and one below it.
      let roomy = g.size.width >= z(1300)
      let agents = nav.side == .agents
      // One layout value that changes shape keeps the list alive across the change: its scroll place and open sections stay.
      let shape = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
      shape {
        ServerShelf(store: runs, wide: wide, room: g.size.height)
        VStack(spacing: 0) {
          SideSwitch(store: prs, nav: nav)
          // The list stays alive under the Agents page, so it is where it was on the way back.
          ZStack(alignment: .top) {
            PRList(store: prs, nav: nav, review: nav.side == .review).opacity(agents ? 0 : 1).allowsHitTesting(!agents)
            if agents { AgentsPage(store: prs, crews: prs.crews, pages: prs.pages, roomy: roomy) }
          }
        }
        .frame(maxWidth: agents && roomy ? .infinity : wide ? z(980) : .infinity)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
  }
}

/// The run panel in its place: whole when it fits, scrolling in place when it does not.
struct ServerShelf: View {
  @ObservedObject var store: RunStore
  let wide: Bool
  let room: CGFloat
  var width: CGFloat = z(350)

  var body: some View {
    if !store.projects.isEmpty || !store.others.isEmpty {
      if wide {
        ScrollView(showsIndicators: true) { RunPanel(store: store, columns: 1).padding(.top, z(2)) }
          .background(QuietScroller())
          .frame(width: width)
      } else {
        ViewThatFits(in: .vertical) {
          RunPanel(store: store)
          // The last rows thin out at the bottom edge: the sign that the panel goes on and scrolls.
          ScrollView(showsIndicators: true) { RunPanel(store: store).padding(.bottom, z(14)) }.background(QuietScroller())
            .mask(VStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: z(26)) })
        }
        .frame(maxHeight: max(z(150), room * 0.42))
        .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

final class MainWindow: NSWindow {
  /// macOS uses a click on a window that is not in front only to bring it forward, and throws the click
  /// away. This app is clicked from other apps all day, so that click is held, the window takes focus,
  /// and the click is then played back: the first click counts.
  private var held: [NSEvent] = []

  override func sendEvent(_ event: NSEvent) {
    switch event.type {
    case .leftMouseDown where !isKeyWindow && event.locationInWindow.y < frame.height - titleBarHeight:
      held = [event]
      NSApp.activate(ignoringOtherApps: true)
      makeKeyAndOrderFront(nil)
    case .leftMouseUp where !held.isEmpty, .leftMouseDragged where !held.isEmpty:
      held.append(event)
      guard event.type == .leftMouseUp else { break }
      // Focus normally arrives before the button is up. If it has not, give it a moment, then play
      // the click anyway so it is never lost.
      if isKeyWindow { replay() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in self?.replay() } }
    default:
      super.sendEvent(event)
    }
  }

  /// Away, but still drawn. A window that is ordered out throws its picture away and takes 50 to 100 ms to
  /// draw again. Veiled, it only turns clear and lets clicks through, so the shortcut shows it at once.
  private(set) var veiled = false
  private var keptBehavior: NSWindow.CollectionBehavior = []
  var showing: Bool { isVisible && !veiled }

  func veil() {
    guard isVisible, !veiled else { return }
    veiled = true
    Hover.clear()
    keptBehavior = collectionBehavior
    leave()
    ignoresMouseEvents = true
    // Out of Mission Control and the window cycle while it is clear.
    collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
    policy()
  }

  /// After this turn, so the window is on screen first and the shortcut stays instant.
  private func policy() { DispatchQueue.main.async { (NSApp.delegate as? AppDelegate)?.syncPolicy() } }

  private func unveil() {
    guard veiled else { return }
    veiled = false
    collectionBehavior = keptBehavior
    ignoresMouseEvents = false
    // On another desktop it has to come over the normal way.
    if !isOnActiveSpace { super.orderOut(nil) }
    // A leaving that is still on its way stops here: the window is wanted again.
    frameLayer?.removeAnimation(forKey: "leave")
    alphaValue = 1
  }

  override func makeKeyAndOrderFront(_ sender: Any?) { let was = showing; unveil(); super.makeKeyAndOrderFront(sender); if !was { land() }; policy() }
  /// A floating look, not a document window: switchers that list windows through accessibility pass it by.
  override func accessibilitySubrole() -> NSAccessibility.Subrole? { level == .floating ? .floatingWindow : super.accessibilitySubrole() }
  override func orderFront(_ sender: Any?) { let was = showing; unveil(); super.orderFront(sender); if !was { land() }; policy() }
  override func orderFrontRegardless() { let was = showing; unveil(); super.orderFrontRegardless(); if !was { land() }; policy() }

  /// The window lands. It is on screen on the very first frame, smaller and clear, and it grows out from its
  /// middle to full size in about a quarter of a second, fastest at the start, so most of the way is done in
  /// the first few frames and the rest is a smooth settle.
  /// It runs on the graphics card, on the layer that holds the whole window, so nothing is laid out again.
  /// With "Reduce motion" on, the window is simply there, as before.
  static var landing = true
  private var frameLayer: CALayer? { (contentView?.superview ?? contentView)?.layer }
  /// The layer, scaled around its middle.
  private func scaled(_ layer: CALayer, _ k: CGFloat) -> CATransform3D {
    let b = layer.bounds, a = layer.anchorPoint
    let cx = (0.5 - a.x) * b.width, cy = (0.5 - a.y) * b.height
    return CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(cx, cy, 0), k, k, 1), -cx, -cy, 0)
  }

  /// The window leaves the way it came, shorter: it thins out and draws in a little over a few frames, then is clear.
  /// Clicks pass through it from the first moment, so the app behind is usable at once.
  private func leave() {
    guard Self.landing, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = frameLayer else { alphaValue = 0; return }
    let shrink = CABasicAnimation(keyPath: "transform")
    shrink.toValue = NSValue(caTransform3D: scaled(layer, 0.93))
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.toValue = 0
    let both = CAAnimationGroup()
    both.animations = [shrink, fade]
    both.duration = 0.1
    both.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.4, 1)  // moves at once: a leaving that waits feels like lag
    // Held at its end until the window itself is made clear, so there is no frame of the full window in between.
    both.fillMode = .forwards
    both.isRemovedOnCompletion = false
    CATransaction.begin()
    CATransaction.setCompletionBlock { [weak self] in
      guard let self else { return }
      if self.veiled { self.alphaValue = 0 }
      layer.removeAnimation(forKey: "leave")
    }
    layer.add(both, forKey: "leave")
    CATransaction.commit()
  }

  private func land() {
    guard Self.landing, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = frameLayer else { return }
    func scaled(_ k: CGFloat) -> CATransform3D { self.scaled(layer, k) }
    // A curve that moves most in its first frames and then eases to rest. A spring starts from standing still,
    // which reads as a small wait: measured, it had covered a twentieth of the way after 25 ms.
    let grow = CABasicAnimation(keyPath: "transform")
    grow.fromValue = NSValue(caTransform3D: scaled(0.86))
    grow.toValue = NSValue(caTransform3D: CATransform3DIdentity)
    grow.duration = 0.24
    grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 0
    fade.toValue = 1
    fade.duration = 0.11
    fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
    layer.add(grow, forKey: "land")
    layer.add(fade, forKey: "landFade")
    // A light tap on a trackpad that can give one.
    Feel.play(.step)
  }
  override func orderOut(_ sender: Any?) { super.orderOut(sender); Hover.clear(); unveil(); policy() }
  override func close() { super.close(); policy() }

  // Glass has a dimmer look for a window that is not in front. This window often is not, and at start it
  // shows before the app is active, so its panes changed their look a moment later. It always draws as the
  // window in front. These are the questions AppKit asks itself before it draws; they are not in its headers.
  @objc func _hasActiveAppearance() -> Bool { true }
  @objc func _hasKeyAppearance() -> Bool { true }
  @objc func _hasMainAppearance() -> Bool { true }
  @objc func hasKeyAppearance() -> Bool { true }
  @objc func hasMainAppearance() -> Bool { true }

  override func becomeKey() {
    super.becomeKey()
    // Play the click back only once the button is up, so the down and the up arrive in order.
    if held.contains(where: { $0.type == .leftMouseUp }) { replay() }
  }

  private func replay() {
    let events = held
    held = []
    guard let down = events.first else { return }
    if isKeyWindow { for e in events { super.sendEvent(e) }; return }
    // Focus did not come (macOS may refuse it). Hand the click straight to the view under it,
    // because the window would still throw it away.
    guard let view = contentView?.hitTest(down.locationInWindow) else { return }
    for e in events {
      switch e.type {
      case .leftMouseDown: view.mouseDown(with: e)
      case .leftMouseDragged: view.mouseDragged(with: e)
      default: view.mouseUp(with: e)
      }
    }
  }
}

/// The strip at the top that holds the window buttons and drags the window. It grows with the zoom, but
/// never gets shorter than the window buttons need.
var titleBarHeight: CGFloat { max(38, z(38)) }

/// The smallest the window goes. The rows fold what they show to fit, so it can be narrow.
var minWindow: NSSize { NSSize(width: z(470), height: z(320)) }

/// The app window's smallest size: large, so the sidebar, a list and a pull request always have room. Larger
/// with a bigger text size, and never past the screen it is on.
var minDesk: NSSize { deskFloor(on: nil) }
/// The smallest size on one screen: the screen the window is on, or the main one before it is on any.
func deskFloor(on screen: NSScreen?) -> NSSize {
  let room = (screen ?? NSScreen.main)?.visibleFrame.size ?? NSSize(width: 10_000, height: 10_000)
  return NSSize(width: min(max(z(Zoom.desk.width), 1200), room.width), height: min(max(z(Zoom.desk.height), 740), room.height))
}

/// The app's window. While it is open Perch is a normal app, in the Dock and in Command-Tab.
final class DeskWindow: NSWindow {
  private func policy() { DispatchQueue.main.async { (NSApp.delegate as? AppDelegate)?.syncPolicy() } }
  override func makeKeyAndOrderFront(_ sender: Any?) { super.makeKeyAndOrderFront(sender); policy() }
  override func orderFrontRegardless() { super.orderFrontRegardless(); policy() }
  override func orderOut(_ sender: Any?) { super.orderOut(sender); policy() }
  override func close() { super.close(); policy() }
  override func miniaturize(_ sender: Any?) { super.miniaturize(sender); policy() }
}

/// Confetti over the whole screen for a few seconds. Clicks pass through it.
@MainActor
enum Confetti {
  static var window: NSWindow?
  static func fire() {
    guard let screen = NSScreen.main else { return }
    window?.close()
    let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
    w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false
    w.ignoresMouseEvents = true; w.level = .statusBar; w.isReleasedWhenClosed = false
    w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    let view = NSView(frame: screen.frame); view.wantsLayer = true
    w.contentView = view
    let e = CAEmitterLayer()
    e.emitterPosition = CGPoint(x: screen.frame.width / 2, y: screen.frame.height + 20)
    e.emitterSize = CGSize(width: screen.frame.width, height: 1)
    e.emitterShape = .line
    e.beginTime = CACurrentMediaTime()
    let colors: [NSColor] = [.systemGreen, .systemYellow, .systemPink, .systemBlue, .systemOrange, .systemPurple, .systemTeal]
    e.emitterCells = colors.enumerated().map { i, c in
      let cell = CAEmitterCell()
      let size = i % 2 == 0 ? CGSize(width: 12, height: 7) : CGSize(width: 8, height: 8)
      let img = NSImage(size: size, flipped: false) { r in
        c.setFill()
        (i % 2 == 0 ? NSBezierPath(roundedRect: r, xRadius: 1.5, yRadius: 1.5) : NSBezierPath(ovalIn: r)).fill()
        return true
      }
      cell.contents = img.cgImage(forProposedRect: nil, context: nil, hints: nil)
      cell.birthRate = 26
      cell.lifetime = 7
      cell.velocity = 260; cell.velocityRange = 140
      cell.emissionLongitude = -.pi / 2; cell.emissionRange = .pi / 5
      cell.yAcceleration = -220
      cell.xAcceleration = CGFloat(i % 3 - 1) * 18
      cell.spin = 3; cell.spinRange = 6
      cell.scale = 1; cell.scaleRange = 0.5
      cell.alphaSpeed = -0.12
      return cell
    }
    view.layer?.addSublayer(e)
    w.orderFrontRegardless()
    window = w
    // Stop new pieces after a short burst, then let the last ones fall off the screen.
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { e.birthRate = 0 }
    DispatchQueue.main.asyncAfter(deadline: .now() + 7) { if window === w { w.close(); window = nil } }
  }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
  /// The small panel the shortcut and the dots bring up.
  var window: MainWindow!
  /// The app's own window.
  var app: DeskWindow!
  private var watching: [AnyCancellable] = []
  /// True while the window is up because of the shortcut. Then Esc closes it. Another app in front ends it.
  var summoned = false
  var before: NSRunningApplication?
  var settings: NSWindow?
  var onboard: Onboard?
  var statusItem: NSStatusItem?
  /// The sheet under the menu bar, made at the first click on the dots, and how tall its list last was.
  var drop: DropWindow?
  var dropList: CGFloat = 0
  var onboardDone: (() -> Void)?
  let prs = PRStore()
  /// A change of GitHub account empties what is shown and reads it again as the new one.
  private lazy var accountWatch: NSObjectProtocol = NotificationCenter.default.addObserver(forName: .accountChanged, object: nil, queue: .main) { [weak self] _ in
    Task { @MainActor in self?.prs.settingsChanged() }
  }
  let runs = RunStore()
  private var visible: Bool?


  func applicationDidFinishLaunching(_ n: Notification) {
    _ = accountWatch
    NSApp.mainMenu = buildMenu()
    if CommandLine.arguments.count == 1 { installStatusItem(); installHotKey() }
    if demo { runs.loadDemo() }
    let args = CommandLine.arguments
    let testing = args.count > 1

    let screen = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
    // The size is held to what this screen can show, before any window takes its smallest size from it.
    if !args.contains("--zoom") { Zoom.fit(screen.size) }
    var size = NSSize(width: 680, height: args.contains("--snapshot") ? 1500 : min(screen.height - 24, 980))
    if let i = args.firstIndex(of: "--size"), args.count > i + 2, let w = Double(args[i + 1]), let h = Double(args[i + 2]) { size = NSSize(width: w, height: h) }
    // The panel is a quick look: one small size that it picks itself. It cannot be dragged bigger, zoomed or
    // made full screen. A picture or a test of the app's design draws in this window, so then it can.
    let panel = !args.contains("--app")
    window = MainWindow(contentRect: NSRect(origin: NSPoint(x: screen.minX + 12, y: screen.maxY - size.height - 12), size: size),
                        styleMask: panel ? [.titled, .fullSizeContentView] : [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                        backing: .buffered, defer: false)
    window.title = "Perch"
    if lightTest { NSApp.appearance = NSAppearance(named: .aqua) } else if plainMode || args.contains("--dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
    else if args.count == 1 { Look.apply() }
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.minSize = minWindow
    window.animationBehavior = .none  // no grow-in: it is simply there
    // It opens on the desktop in view, and next to a full screen app, without throwing the user to another desktop.
    // The quick look is a look, not a window to switch to: out of the window cycle, Mission Control and the Windows menu.
    window.collectionBehavior = panel ? [.moveToActiveSpace, .fullScreenAuxiliary, .fullScreenNone, .ignoresCycle, .transient] : [.moveToActiveSpace, .fullScreenAuxiliary]
    if panel { window.isExcludedFromWindowsMenu = true }
    window.tabbingMode = .disallowed
    // The quick look lies over whatever is on screen, like a search panel.
    if panel, args.count == 1 { window.level = .floating }
    window.delegate = self
    fill()
    // The panel has no window buttons: Esc, the shortcut or the dots send it away.
    if !args.contains("--app") { for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window.standardWindowButton(b)?.isHidden = true } }

    let deskSize = NSSize(width: max(minDesk.width, min(1440, screen.width - 80)), height: max(minDesk.height, min(900, screen.height - 60)))
    app = DeskWindow(contentRect: NSRect(x: screen.midX - deskSize.width / 2, y: screen.midY - deskSize.height / 2, width: deskSize.width, height: deskSize.height),
                     styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
    app.title = "Perch"
    app.titleVisibility = .hidden
    app.titlebarAppearsTransparent = true
    app.isReleasedWhenClosed = false
    app.backgroundColor = Tone.desk
    app.minSize = minDesk
    app.collectionBehavior = [.fullScreenPrimary]
    app.tabbingMode = .disallowed
    app.delegate = self
    if !testing {
      // Only build the window that is actually shown first; the other fills lazily on first open.
      let startHidden = ProcessInfo.processInfo.environment["PERCH_START"] == "hidden"
      if !startHidden, Settings.isSetUp {
        ensureAppContent()
      }
      watching = [prs.nav.$opened.sink { [weak self] o in DispatchQueue.main.async { self?.picked(o != nil) } },
                  prs.nav.$clash.sink { [weak self] c in DispatchQueue.main.async { self?.picked(c != nil) } }]
      NotificationCenter.default.addObserver(forName: .openApp, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.raise() }
      }
    }
    NotificationCenter.default.addObserver(forName: .zoomChanged, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.zoomChanged() }
    }

    if let i = args.firstIndex(of: "--setupshot"), args.count > i + 1 {
      let v = args.contains("--caps")
        ? NSHostingView(rootView: AnyView(HStack { Text("Open Perch from any app"); Spacer(); KeyCaps(keys: ["⌥", "Space"]) }
            .padding(14).frame(width: 420).background(Color(white: 0.16)).environment(\.colorScheme, .dark)))
        : NSHostingView(rootView: AnyView(SetupView(first: args.contains("--first"), done: {}).background(Color(white: 0.16))))
      v.frame = NSRect(origin: .zero, size: v.fittingSize)
      let w = NSWindow(contentRect: v.frame, styleMask: [.titled], backing: .buffered, defer: false)
      w.contentView = v
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
        let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 1]))
        exit(0)
      }
      return
    }
    if let i = args.firstIndex(of: "--snapshot"), args.count > i + 1 { return snapshot(to: args[i + 1]) }
    if args.contains("--selftest") { return selfTest() }
    if let i = args.firstIndex(of: "--runtest"), args.count > i + 2 { return runTest(args[i + 1], args[i + 2]) }
    if let i = args.firstIndex(of: "--windowtest"), args.count > i + 1 { return windowTest(args[i + 1]) }
    if let i = args.firstIndex(of: "--detailtest"), args.count > i + 1 { return detailTest(args[i + 1]) }
    if let i = args.firstIndex(of: "--heraldtest"), args.count > i + 1 {
      // Shows the on-screen news for a demo pull request and saves a picture of it.
      prs.loadDemo()
      let status = Status(rawValue: args.count > i + 2 ? args[i + 2] : "approved") ?? .approved
      if args.count > i + 2, args[i + 2] == "merged" { if let p = prs.prs.first(where: { $0.id == 412 }) ?? prs.prs.first { prs.cheer([p]) } }
      else { Herald.post(.init(id: 412, status: status, image: prs.thumbs[412])) }
      Task { @MainActor in
        try? await Task.sleep(nanoseconds: 900_000_000)
        typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"), let w = Herald.panel,
           let shot = unsafeBitCast(sym, to: Fn.self)(.null, 1 << 3, UInt32(w.windowNumber), 1 << 0)?.takeRetainedValue(),
           let png = NSBitmapImageRep(cgImage: shot).representation(using: .png, properties: [:]) {
          try? png.write(to: URL(fileURLWithPath: args[i + 1]))
        }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        exit(0)
      }
      return
    }
    if let i = args.firstIndex(of: "--missionshot"), args.count > i + 1 {
      // Pops the sample Slack missions in the real stack at the bottom right and saves a picture of it.
      Task { @MainActor in
        for m in Mission.samples { MissionBoard.shared.post(m, sound: false); try? await Task.sleep(nanoseconds: 250_000_000) }
        try? await Task.sleep(nanoseconds: 1_400_000_000)
        typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"), let w = MissionBoard.shared.panel,
           let shot = unsafeBitCast(sym, to: Fn.self)(.null, 1 << 3, UInt32(w.windowNumber), 1 << 0)?.takeRetainedValue(),
           let png = NSBitmapImageRep(cgImage: shot).representation(using: .png, properties: [:]) {
          try? png.write(to: URL(fileURLWithPath: args[i + 1]))
          print("panel \(w.frame)")
        } else if let v = MissionBoard.shared.panel?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
          // No screen recording permission: draw the panel's own view instead.
          v.cacheDisplay(in: v.bounds, to: rep)
          try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 1]))
          print("drawn \(v.bounds)")
        } else {
          print("no panel \(String(describing: MissionBoard.shared.panel?.frame)) shown \(MissionBoard.shared.shown.count)")
        }
        exit(0)
      }
      return
    }
    if let i = args.firstIndex(of: "--onboardshot"), args.count > i + 1 {
      // A picture of each step of the welcome, drawn off screen. Nothing is saved and nothing sounds.
      Task { @MainActor in
        for step in 0..<Onboard.titles.count {
          let m = Onboard(step: step, still: true)
          let v = NSHostingView(rootView: OnboardView(m: m, done: {}))
          let w = NSWindow(contentRect: NSRect(x: 30, y: 60, width: 580, height: 680), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
          w.titleVisibility = .hidden; w.titlebarAppearsTransparent = true
          w.isOpaque = false; w.backgroundColor = .clear; w.isReleasedWhenClosed = false
          w.ignoresMouseEvents = true
          w.contentView = v
          w.orderFrontRegardless()
          if step >= 1 { await m.check(); m.loadRepos() }
          try? await Task.sleep(nanoseconds: step >= 2 ? 6_000_000_000 : 1_500_000_000)
          typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
          if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
             let shot = unsafeBitCast(sym, to: Fn.self)(.null, 1 << 3, UInt32(w.windowNumber), 1 << 0)?.takeRetainedValue(),
             let png = NSBitmapImageRep(cgImage: shot).representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: args[i + 1] + "/step\(step).png"))
          }
          w.close()
        }
        exit(0)
      }
      return
    }
    if let i = args.firstIndex(of: "--onboardtest"), args.count > i + 1 {
      // Walks the real welcome window the way a new user does: real clicks on its buttons, the real sign-in
      // command, the real save. Links are logged, not opened. It waits for a file named "go" in the folder
      // before it expects the sign-in to be done, so whoever runs the test can finish it by hand or by copy.
      let dir = args[i + 1]
      selfTestLog = []
      if Settings.isSetUp { window.makeKeyAndOrderFront(nil) }
      updateVisibility()
      openWelcome()
      Task { @MainActor in
        var report: [String] = ["set up at start: \(Settings.isSetUp), projects \(Projects.load().count), main window showing during the welcome: \(window.isVisible)"]
        guard let w = settings, let m = onboard else { exit(2) }
        typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let grab = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage").map { unsafeBitCast($0, to: Fn.self) }
        @MainActor func shot(_ win: NSWindow, _ name: String) {
          if let s = grab?(.null, 1 << 3, UInt32(win.windowNumber), 1 << 0)?.takeRetainedValue(),
             let png = NSBitmapImageRep(cgImage: s).representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
        }
        @MainActor func click(_ pt: NSPoint) async {
          // The same code the bottom right button runs.
          m.next(done: { self.onboardDone?() })
          try? await Task.sleep(nanoseconds: 900_000_000)
        }
        let next = NSPoint(x: 495, y: 37)
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        shot(w, "1-welcome")
        await click(next)
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        report.append("after Get started: step \(m.step), tool found \(m.hasCLI), signed in \(!m.login.isEmpty)")
        shot(w, "2-github")
        if !m.hasCLI {
          let t = Date()
          m.install()
          for _ in 0..<240 where !m.hasCLI && !m.installFailed { try? await Task.sleep(nanoseconds: 500_000_000) }
          report.append("installed the tool itself: \(m.hasCLI) in \(Int(Date().timeIntervalSince(t)))s, at \(Config.gh.replacingOccurrences(of: NSHomeDirectory(), with: "~"))")
          shot(w, "2b-tool")
        }
        await click(next)
        report.append("Continue while signed out moved on: \(m.step != 1)")
        m.signIn()
        for _ in 0..<60 where m.code.isEmpty { try? await Task.sleep(nanoseconds: 500_000_000) }
        report.append("sign-in gave a code: \(!m.code.isEmpty), page it would open: \(selfTestLog ?? [])")
        shot(w, "3-code")
        for _ in 0..<600 where !FileManager.default.fileExists(atPath: dir + "/go") { try? await Task.sleep(nanoseconds: 500_000_000) }
        for _ in 0..<40 where m.login.isEmpty { try? await Task.sleep(nanoseconds: 500_000_000) }
        report.append("signed in after the sign-in step: \(!m.login.isEmpty)")
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        shot(w, "4-signed-in")
        await click(next)
        for _ in 0..<40 where m.repos.isEmpty { try? await Task.sleep(nanoseconds: 500_000_000) }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        report.append("step \(m.step), repositories listed \(m.repos.count), picked \(m.picked.count)")
        shot(w, "5-repository")
        // On through the rest of the steps, whatever their number, to the last one.
        var k = 6
        while m.step < Onboard.titles.count - 1 {
          await click(next)
          report.append("step \(m.step): \(Onboard.titles[m.step]), AI picked \(m.assistant?.name ?? "none")")
          shot(w, "\(k)-step\(m.step)")
          k += 1
        }
        await click(next)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        report.append("after Start using Perch: set up \(Settings.isSetUp), welcome closed \(!w.isVisible), main window shown \(window.isVisible)")
        for _ in 0..<60 where prs.updated == nil { try? await Task.sleep(nanoseconds: 500_000_000) }
        try? await Task.sleep(nanoseconds: 6_000_000_000)
        report.append("list read: \(prs.updated != nil), open PRs \(prs.prs.count), error \(prs.error ?? "none"), login item written \(LoginItem.isOn)")
        shot(window, "8-app")
        if let first = prs.prs.first {
          prs.open(first.id)
          for _ in 0..<40 where prs.details[first.id] == nil { try? await Task.sleep(nanoseconds: 500_000_000) }
          try? await Task.sleep(nanoseconds: 1_500_000_000)
          report.append("a pull request opened with its page: \(prs.details[first.id] != nil)")
          shot(window, "9-pr")
        }
        try? report.joined(separator: "\n").write(toFile: dir + "/report.txt", atomically: true, encoding: .utf8)
        exit(0)
      }
      return
    }
    if let i = args.firstIndex(of: "--landtest"), args.count > i + 1 {
      // Hides the window, shows it again, and writes down the size and ink of its landing, moment by moment.
      let dir = args[i + 1]
      window.makeKeyAndOrderFront(nil)
      Task { @MainActor in
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        let layer0 = (window.contentView?.superview ?? window.contentView)?.layer
        let tv = ProcessInfo.processInfo.systemUptime
        window.veil()
        var leaving: [String] = []
        for _ in 0..<22 {
          let p = layer0?.presentation()
          leaving.append("leave \(String(format: "%3.0f", (ProcessInfo.processInfo.systemUptime - tv) * 1000)) ms: size \(String(format: "%.4f", p?.transform.m11 ?? -1)), ink \(String(format: "%.2f", p?.opacity ?? -1)), window \(window.alphaValue)")
          try? await Task.sleep(nanoseconds: 7_000_000)
        }
        try? await Task.sleep(nanoseconds: 350_000_000)
        let t0 = ProcessInfo.processInfo.systemUptime
        window.makeKeyAndOrderFront(nil)
        var log = leaving + ["shown after \(String(format: "%.1f", (ProcessInfo.processInfo.systemUptime - t0) * 1000)) ms"]
        // A picture of the screen takes 100 ms, far too slow to see this. Read where the layer is on screen instead.
        let layer = (window.contentView?.superview ?? window.contentView)?.layer
        for _ in 0..<40 {
          let p = layer?.presentation()
          log.append("\(String(format: "%3.0f", (ProcessInfo.processInfo.systemUptime - t0) * 1000)) ms: size \(String(format: "%.4f", p?.transform.m11 ?? -1)), ink \(String(format: "%.2f", p?.opacity ?? -1))")
          try? await Task.sleep(nanoseconds: 7_000_000)
        }
        try? log.joined(separator: "\n").write(toFile: dir + "/log.txt", atomically: true, encoding: .utf8)
        exit(0)
      }
      return
    }
    if let i = args.firstIndex(of: "--mergetest"), args.count > i + 1 {
      // Presses Merge on a demo pull request and takes a picture of the row as it merges, says Merged, and folds away.
      let dir = args[i + 1]
      window.makeKeyAndOrderFront(nil)
      Task { @MainActor in
        prs.nav.side = .mine
        await prs.refresh()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        // With the stack tool, pull requests in a stack merge as a stack, from its header.
        let stack = Dictionary(grouping: prs.prs.filter(\.inStack), by: { $0.stackNumber ?? 0 }).values.map { $0.sorted { $0.order < $1.order } }.first { !prs.readyPart(of: $0).isEmpty }
        guard let pr = prs.prs.first(where: \.canMerge) ?? stack.flatMap({ prs.readyPart(of: $0).first }) else { exit(1) }
        typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        let grab = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage").map { unsafeBitCast($0, to: Fn.self) }
        var log: [String] = []
        if pr.canMerge { prs.merge(pr) } else if let stack { prs.mergeStack(stack) }
        // The merge counts down first, so a press can still keep it open; then it merges and says so.
        let start = ProcessInfo.processInfo.systemUptime
        for (t, name) in [(1.3, "1-undo"), (5.6, "2-merging"), (6.9, "3-merged"), (9.0, "4-after")] {
          let wait = t - (ProcessInfo.processInfo.systemUptime - start)
          if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
          if let s = grab?(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)?.takeRetainedValue(),
             let png = NSBitmapImageRep(cgImage: s).representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: dir + "/" + name + ".png")) }
          log.append("\(name): merging \(prs.merging[pr.id] ?? "-"), merged \(prs.merged.contains(pr.id)), in list \(prs.prs.contains { $0.id == pr.id })")
        }
        print(log.joined(separator: "\n"))
        exit(0)
      }
      return
    }
    if let i = args.firstIndex(of: "--askshot"), args.count > i + 1 {
      // Shows the card Perch asks with, over the window, and takes a picture of it.
      window.makeKeyAndOrderFront(nil)
      Task { @MainActor in
        try? await Task.sleep(nanoseconds: 800_000_000)
        if args.count > i + 2, args[i + 2] == "close", let pr = prs.prs.first(where: { $0.ask == nil && !(prs.chats[$0.id] ?? []).isEmpty }) {
          prs.close(pr)
        } else if args.count > i + 2, args[i + 2] == "merge", let pr = prs.find(413) ?? prs.prs.first(where: { $0.ask == nil }) {
          // The card a merge asks with when a revert may not undo it, as the merge itself words it.
          Task { _ = await Asking.confirm(AccessTile(icon: "lock.fill", tint: Status.waiting.color, size: 40), title: "Merge #\(pr.number)?",
                                          body: "It changes the database. A revert may not undo that, so a look at the files first is worth it.", action: "Merge") }
        } else if args.count > i + 2, args[i + 2] == "uninstall" {
          Task { _ = await Asking.confirm(Uninstall.tile, title: "Uninstall Perch?",
                                          body: "Perch turns off open at login, deletes its settings and notes, and moves itself to the Trash. Your code and your GitHub sign-in stay.",
                                          action: "Uninstall") }
        } else {
        Task { _ = await Asking.ask(.login, title: "Open Perch when you log in?",
                                    body: "It waits in the menu bar from the moment your Mac starts.", once: false) }
        }
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        if let w = Asking.panel, let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
           let shot = unsafeBitCast(sym, to: Fn.self)(.null, 1 << 3, UInt32(w.windowNumber), 1 << 0)?.takeRetainedValue(),
           let png = NSBitmapImageRep(cgImage: shot).representation(using: .png, properties: [:]) {
          try? png.write(to: URL(fileURLWithPath: args[i + 1]))
        }
        exit(0)
      }
      return
    }
    if let i = args.firstIndex(of: "--settingsshot"), args.count > i + 1 {
      // Opens Settings as a user does and takes a picture of the real window, with its glass.
      window.makeKeyAndOrderFront(nil)
      Task { @MainActor in
        try? await Task.sleep(nanoseconds: 800_000_000)
        openSettings()
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        // A third value scrolls the page down that many points first, to picture a section further down.
        if args.count > i + 2, let y = Double(args[i + 2]), let root = settings?.contentView {
          func all(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(all) }
          for sv in all(root) { sv.contentView.scroll(to: NSPoint(x: 0, y: y)); sv.reflectScrolledClipView(sv.contentView) }
          try? await Task.sleep(nanoseconds: 600_000_000)
        }
        typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        if let w = settings, let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
           let shot = unsafeBitCast(sym, to: Fn.self)(.null, 1 << 3, UInt32(w.windowNumber), 1 << 0)?.takeRetainedValue(),
           let png = NSBitmapImageRep(cgImage: shot).representation(using: .png, properties: [:]) {
          try? png.write(to: URL(fileURLWithPath: args[i + 1]))
          print("settings window \(Int(w.frame.width))x\(Int(w.frame.height)), a text field has the keys: \(w.firstResponder is NSTextView)")
          func scrolls(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(scrolls) }
          for sv in scrolls(w.contentView!) { print("scroll view \(type(of: sv)) style \(sv.scrollerStyle.rawValue) scroller \(type(of: sv.verticalScroller as Any)) hides \(sv.autohidesScrollers)") }
        }
        exit(0)
      }
      return
    }
    if args.contains("--speedtest") {
      // Scrolls the list up and down for a few seconds and reports what each step cost this app. What it costs
      // the system's own drawing is read from outside, while this runs.
      window.orderFrontRegardless()
      Task { @MainActor in
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        func scrolls(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(scrolls) }
        guard let sv = scrolls(window.contentView!).max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }) else { exit(1) }
        let far = max(0, (sv.documentView?.frame.height ?? 0) - sv.contentView.bounds.height)
        var costs: [Double] = []
        let start = CFAbsoluteTimeGetCurrent()
        while CFAbsoluteTimeGetCurrent() - start < 6 {
          let t = CFAbsoluteTimeGetCurrent() - start
          let t0 = CFAbsoluteTimeGetCurrent()
          sv.contentView.scroll(to: NSPoint(x: 0, y: far * (0.5 - 0.5 * cos(t * 3))))
          sv.reflectScrolledClipView(sv.contentView)
          window.displayIfNeeded()
          CATransaction.flush()
          costs.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
          try? await Task.sleep(nanoseconds: 8_000_000)
        }
        costs.sort()
        print(String(format: "scrolls %d px, %d steps, each step: middle %.2f ms, slow one in twenty %.2f ms, worst %.2f ms", Int(far), costs.count, costs[costs.count / 2], costs[costs.count * 95 / 100], costs.last ?? 0))
        exit(0)
      }
      return
    }
    if let i = args.firstIndex(of: "--scrolltest"), args.count > i + 1 {
      // Opens a pull request, throws its page to the very bottom many times, and checks nothing empty shows there.
      window.makeKeyAndOrderFront(nil)
      Task { @MainActor in
        await prs.refresh()
        let n = Int(args[i + 1]) ?? prs.prs.first?.id ?? 0
        prs.open(n)
        for _ in 0..<60 where prs.details[n] == nil { try? await Task.sleep(nanoseconds: 250_000_000) }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        func scrolls(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(scrolls) }
        guard let sv = scrolls(window.contentView!).max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }) else { exit(1) }
        var worst: CGFloat = 0
        for k in 0..<12 {
          // A hard fling: as far as it goes, again and again, letting the page settle between.
          let h = sv.documentView?.frame.height ?? 0
          sv.contentView.scroll(to: NSPoint(x: 0, y: max(0, h - sv.contentView.bounds.height)))
          sv.reflectScrolledClipView(sv.contentView)
          try? await Task.sleep(nanoseconds: 120_000_000)
          let h2 = sv.documentView?.frame.height ?? 0
          let past = sv.contentView.bounds.maxY - h2
          worst = max(worst, past)
          if k == 11 { print("page \(Int(h2)) high, shown to \(Int(sv.contentView.bounds.maxY)), empty space past the end \(Int(max(0, worst))) at most") }
        }
        typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
           let shot = unsafeBitCast(sym, to: Fn.self)(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)?.takeRetainedValue(),
           let png = NSBitmapImageRep(cgImage: shot).representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: args[i + 2 < args.count ? i + 2 : i + 1] + ".png")) }
        exit(0)
      }
      return
    }
    if args.contains("--realmergetest") {
      // Merges the pull requests of a throwaway repository for real and reports what the app showed: the first
      // through the app's own Merge, the second from outside (the command line), to see the app notice it.
      Task { @MainActor in
        await prs.refresh()
        let list = prs.prs.sorted { $0.number < $1.number }
        print("open: \(list.map { "#\($0.number) \($0.base) method \($0.mergeMethod) conflicting \($0.conflicting) state \($0.mergeState)" })")
        guard let own = list.first else { print("no pull request found"); exit(1) }
        var said: [String] = []
        prs.merge(own, anyway: true)
        for _ in 0..<120 {
          if let t = prs.toast, said.last != t { said.append(t) }
          if prs.merging.isEmpty, prs.merged.isEmpty, !said.isEmpty { break }
          try? await Task.sleep(nanoseconds: 250_000_000)
        }
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        print("own merge of #\(own.number): the app said \(said), cheered \(prs.cheered.contains(own.id)), still in the list \(prs.prs.contains { $0.id == own.id })")
        if list.count > 1 {
          let other = list[1]
          let m = await run(Config.gh, ["pr", "merge", "\(other.number)", "--repo", other.repo, "--squash"], mergeErr: true)
          print("outside merge of #\(other.number): \(m.ok ? "done" : m.out)")
          for _ in 0..<40 where !prs.cheered.contains(other.id) { try? await Task.sleep(nanoseconds: 2_000_000_000); await prs.refresh() }
          try? await Task.sleep(nanoseconds: 2_000_000_000)
          print("outside merge of #\(other.number): cheered \(prs.cheered.contains(other.id)), still in the list \(prs.prs.contains { $0.id == other.id })")
        }
        if list.count > 2 {
          let bad = list[2]
          said = []
          prs.merge(bad, anyway: true)
          for _ in 0..<120 {
            if let t = prs.toast, said.last != t { said.append(t) }
            if prs.merging.isEmpty, !said.isEmpty { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
          }
          print("merge of #\(bad.number), which conflicts: the app said \(said), cheered \(prs.cheered.contains(bad.id))")
        }
        exit(0)
      }
      return
    }
    if args.contains("--stackmergetest") {
      // Merges the first stack of the repository for real, approved or not, through the app's own path, and
      // reports what the app showed. Only for a throwaway repository.
      Task { @MainActor in
        await prs.refresh()
        for _ in 0..<60 where !prs.prs.contains(where: \.inStack) || !PRStore.hasStackTool { try? await Task.sleep(nanoseconds: 500_000_000) }
        let group = prs.prs.filter { $0.inStack }
        guard !group.isEmpty else { print("no stack found, stack tool \(PRStore.hasStackTool)"); exit(1) }
        print("stack \(group[0].stackNumber ?? 0): \(group.map { "#\($0.id)\($0.isDraft ? " draft" : "")" }.joined(separator: ", ")), header button would show: \(prs.wholeStackReady(group))")
        var said: [String] = []
        prs.mergeStack(group, only: group)
        var sawMerged = false
        for _ in 0..<240 {
          if let t = prs.toast, said.last != t { said.append(t) }
          if !prs.merged.isEmpty { sawMerged = true }
          if prs.stackMerging.isEmpty, prs.merged.isEmpty, prs.merging.isEmpty { break }
          try? await Task.sleep(nanoseconds: 250_000_000)
        }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let left = prs.prs.filter { g in group.contains { $0.id == g.id } }.map(\.id)
        print("the app said: \(said), showed Merged on the rows: \(sawMerged), rows left: \(left)")
        exit(0)
      }
      return
    }
    if args.contains("--pulsetest") {
      // Runs the pulse for half a minute and counts: how often it asked, how often GitHub said "changed",
      // and what it cost against the hourly limit.
      Task { @MainActor in
        func used() async -> Int {
          var r = URLRequest(url: URL(string: "https://api.github.com/rate_limit")!)
          r.setValue("bearer \(await GitHub.auth())", forHTTPHeaderField: "Authorization")
          guard let (d, _) = try? await GitHub.session.data(for: r), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                let core = (j["resources"] as? [String: Any])?["core"] as? [String: Any] else { return -1 }
          return core["used"] as? Int ?? -1
        }
        await prs.refresh()
        try? await Task.sleep(nanoseconds: 8_000_000_000)  // let the read-ahead of pages finish first
        let before = await used()
        prs.startPulse()
        try? await Task.sleep(nanoseconds: 30_000_000_000)
        let after = await used()
        print("30 seconds: asked \(prs.pulseAsked) times, answered nothing new \(prs.pulseQuiet) times, changes seen \(prs.pulseHits), counted against the hourly limit \(after - before)")
        exit(0)
      }
      return
    }
    if args.contains("--thinktest") {
      // A real question to the AI in use, while watching the menu bar dots: do they move, and stop after.
      installStatusItem()
      Task { @MainActor in
        guard let ai = Assistant.current else { print("no AI tool on this Mac"); exit(1) }
        var seen = Set<ObjectIdentifier>()
        let watch = Task { @MainActor in
          while !Task.isCancelled { if let i = statusItem?.button?.image { seen.insert(ObjectIdentifier(i)) }; try? await Task.sleep(nanoseconds: 20_000_000) }
        }
        let t = Date()
        let j = await ai.ask(verdictInstructions, "<<<OLDER MESSAGE\n(none)\n>>>\n<<<NEWEST MESSAGE\nREVIEW CHANGES_REQUESTED:\nPlease add a test for the retry path.\n>>>")
        let during = seen.count
        try? await Task.sleep(nanoseconds: 300_000_000)
        watch.cancel()
        print("\(ai.name): answered \(j != nil) in \(String(format: "%.1f", Date().timeIntervalSince(t)))s, different dot pictures shown while it worked \(during), back to rest after \(statusItem?.button?.image === AppDelegate.dots), still busy \(Thinking.isBusy)")
        exit(0)
      }
      return
    }
    if args.contains("--menutest") {
      // The dots and the shortcut: the window comes back exactly where and how big it was left, every time.
      installStatusItem(); installHotKey()
      UserDefaults.standard.set(true, forKey: "peekPlaced")
      Task { @MainActor in
        await prs.refresh()
        let v = (window.screen ?? NSScreen.main!).visibleFrame
        let mine = NSRect(x: v.minX + 300, y: v.minY + 120, width: 610, height: 640)
        window.setFrame(mine, display: true)
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        try? await Task.sleep(nanoseconds: 800_000_000)
        var out: [String] = []
        @MainActor func note(_ what: String) { out.append("\(what): showing \(window.isVisible), in sight \(windowInSight), same place and size \(window.frame == mine)") }
        statusClicked(); try? await Task.sleep(nanoseconds: 500_000_000); note("click on the dots")
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
        try? await Task.sleep(nanoseconds: 800_000_000)
        statusClicked(); try? await Task.sleep(nanoseconds: 700_000_000); note("click again, from Finder")
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
        try? await Task.sleep(nanoseconds: 800_000_000)
        window.orderOut(nil)
        // A real Control-Option-P, through the system, with Finder in front and the window hidden.
        for down in [true, false] {
          let e = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: CGKeyCode(kVK_ANSI_P), keyDown: down)
          e?.flags = [.maskControl, .maskAlternate]; e?.post(tap: .cghidEventTap)
        }
        try? await Task.sleep(nanoseconds: 900_000_000); note("Control-Option-P from Finder")
        let t = ProcessInfo.processInfo.systemUptime
        hotKeyPressed(); window.displayIfNeeded(); CATransaction.flush()
        out.append(String(format: "the shortcut again hides it in %.1f ms: hidden \(!window.isVisible)", (ProcessInfo.processInfo.systemUptime - t) * 1000))
        let t2 = ProcessInfo.processInfo.systemUptime
        hotKeyPressed(); window.displayIfNeeded(); CATransaction.flush()
        out.append(String(format: "and brings it back in %.1f ms, same place and size \(window.frame == mine)", (ProcessInfo.processInfo.systemUptime - t2) * 1000))
        print(out.joined(separator: "\n"))
        exit(0)
      }
      return
    }
    if args.contains("--switchtest") {
      // How long the window takes to come back when the app is switched to: from the ask to the drawn frame.
      window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      updateVisibility()
      Task { @MainActor in
        await prs.refresh()
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        var out: [String] = []
        for _ in 0..<5 {
          NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
          try? await Task.sleep(nanoseconds: 1_200_000_000)
          let t = ProcessInfo.processInfo.systemUptime
          NSApp.activate(ignoringOtherApps: true)
          window.makeKeyAndOrderFront(nil)
          window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded(); CATransaction.flush()
          out.append(String(format: "%.1f", (ProcessInfo.processInfo.systemUptime - t) * 1000))
          try? await Task.sleep(nanoseconds: 800_000_000)
        }
        print("switch to the app, ms: " + out.joined(separator: ", "))
        exit(0)
      }
      return
    }
    if let i = args.firstIndex(of: "--videotest"), args.count > i + 1 {
      // A film from disk: got ready the way a pointer on its picture does, then opened and checked that it plays.
      let file = URL(fileURLWithPath: args[i + 1]), u = "test://film"
      setbuf(stdout, nil)
      Task { @MainActor in
        PhotoViewer.warm(test: true)
        let still = await Task.detached { () -> NSImage? in
          let gen = AVAssetImageGenerator(asset: AVURLAsset(url: file)); gen.appliesPreferredTrackTransform = true
          return (try? gen.copyCGImage(at: CMTime(seconds: 0.4, preferredTimescale: 600), actualTime: nil)).map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
        }.value
        print("still frame read: \(still != nil)")
        Pictures.shared.images[u] = still
        Pictures.shared.videos[u] = file
        PhotoViewer.ready([u], first: 0)
        try? await Task.sleep(nanoseconds: 700_000_000)
        let t = ProcessInfo.processInfo.systemUptime
        PhotoViewer.show([u], at: 0, test: true)
        PhotoViewer.window?.displayIfNeeded(); CATransaction.flush()
        let open = (ProcessInfo.processInfo.systemUptime - t) * 1000
        let p = PhotoViewer.model.player(u, file: file)
        var started = -1.0
        for k in 0..<100 { if p.currentTime().seconds > 0.01 { started = Double(k) * 10; break }; try? await Task.sleep(nanoseconds: 10_000_000) }
        try? await Task.sleep(nanoseconds: 500_000_000)
        print(String(format: "film: window up in %.1f ms, picture moving within %.0f ms, playing %@, at %.2f s", open, started, p.rate > 0 ? "yes" : "no", p.currentTime().seconds))
        exit(0)
      }
      return
    }
    if let i = args.firstIndex(of: "--viewertest"), args.count > i + 1 {
      // What the list holds before GitHub was asked anything, then a picture of the photo viewer.
      let atStart = prs.prs.count
      Task { @MainActor in
        try? await Task.sleep(nanoseconds: 300_000_000)
        var report = "list at start, before any request: \(atStart) PRs, \(prs.thumbs.count) pictures, pages ready \(prs.details.count)\n"
        await prs.refresh()
        for _ in 0..<60 where prs.updated == nil || prs.loading { try? await Task.sleep(nanoseconds: 250_000_000) }
        report += "with a film: \(prs.prs.filter { !$0.videos.isEmpty }.map { "#\($0.id) (\($0.videos.count))" })\n"
        if let p = prs.prs.first(where: { !$0.videos.isEmpty }) ?? prs.prs.first(where: { $0.images.count > 1 }) ?? prs.prs.first(where: { !$0.images.isEmpty }) {
          for _ in 0..<40 where prs.thumbs[p.id] == nil { try? await Task.sleep(nanoseconds: 250_000_000) }
          if let small = prs.thumbs[p.id] {
            func ms(_ f: () -> Void) -> String {
              let t = ProcessInfo.processInfo.systemUptime; f(); CATransaction.flush()
              return String(format: "%.1f", (ProcessInfo.processInfo.systemUptime - t) * 1000)
            }
            let open = ms { PhotoViewer.show(p.media, at: 0, preview: small, test: true) }
            PhotoViewer.close()
            let reopen = ms { PhotoViewer.show(p.media, at: 0, preview: small, test: true) }
            let v = (window.screen ?? NSScreen.main!).visibleFrame, f = PhotoViewer.window?.frame ?? .zero
            report += "viewer window: first open \(open) ms, after that \(reopen) ms, size \(Int(f.width))x\(Int(f.height)) on a \(Int(v.width))x\(Int(v.height)) screen\n"
            let m = PhotoViewer.model
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let z = ms { for _ in 0..<60 { m.zoom(1.03, at: CGPoint(x: 200, y: -120)); PhotoViewer.window?.displayIfNeeded() } }
            let far = m.offset
            m.move(by: CGSize(width: 99999, height: 99999))
            report += "zoom: 60 steps drawn in \(z) ms, now \(Int(m.scale * 100))%, moved toward the pointer \(far.width < 0 && far.height > 0), a wild drag stays inside \(abs(m.offset.width) <= (m.fitted.width * m.scale - m.room.width) / 2 + 1)\n"
            m.zoom(0)
          }
          PhotoViewer.show(p.media, at: 0, test: true)
          for _ in 0..<80 where Pictures.shared.images[p.media[0]] == nil && !Pictures.shared.failed.contains(p.media[0]) { try? await Task.sleep(nanoseconds: 250_000_000) }
          try? await Task.sleep(nanoseconds: 2_500_000_000)
          report += "first is a film: \(Pictures.shared.videos[p.media[0]] != nil), failed: \(Pictures.shared.failed.contains(p.media[0]))\n"
          report += "viewer: #\(p.id), \(p.media.count) pictures and films, showing \(PhotoViewer.model.index + 1), zoom \(PhotoViewer.model.scale)\n"
          typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
          if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"), let w = PhotoViewer.window,
             let shot = unsafeBitCast(sym, to: Fn.self)(.null, 1 << 3, UInt32(w.windowNumber), 1 << 0)?.takeRetainedValue(),
             let png = NSBitmapImageRep(cgImage: shot).representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: args[i + 1]))
          }
          // And once more zoomed in on a spot left of and above the middle, as a wheel or a pinch there would leave it.
          PhotoViewer.model.zoom(3, at: CGPoint(x: -150, y: -80))
          try? await Task.sleep(nanoseconds: 600_000_000)
          report += "zoomed: \(Int(PhotoViewer.model.scale * 100))%, offset \(Int(PhotoViewer.model.offset.width)),\(Int(PhotoViewer.model.offset.height))\n"
          if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"), let w = PhotoViewer.window,
             let shot = unsafeBitCast(sym, to: Fn.self)(.null, 1 << 3, UInt32(w.windowNumber), 1 << 0)?.takeRetainedValue(),
             let png = NSBitmapImageRep(cgImage: shot).representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: args[i + 1] + ".zoom.png"))
          }
        }
        try? report.write(toFile: args[i + 1] + ".txt", atomically: true, encoding: .utf8)
        exit(0)
      }
      return
    }

    // Show the window IMMEDIATELY before wiring non-critical background services and observers.
    if ProcessInfo.processInfo.environment["PERCH_START"] != "hidden", Settings.isSetUp {
      if testing { window.makeKeyAndOrderFront(nil) } else { showApp() }
    }
    // First start: ask the few things the app cannot guess.
    if !Settings.isSetUp { openWelcome() }

    // Defer non-critical startup work until after the first painted frame.
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.updateVisibility()
      KeyHints.shared.start()
      Herald.onOpen = { [weak self] id in self?.prs.open(id); self?.showWindow() }
      AgentRuns.shared.onNeedsYou = { [weak self] r in
        guard let id = r.prID else { return }
        Herald.post(.init(id: id, status: .waiting, image: self?.prs.thumbs[id], icon: "hand.raised.fill", words: "\(r.kind.title) asks you"))
      }
      AgentRuns.shared.onFinished = { [weak self] r in
        guard let id = r.prID, r.state == .done else { return }
        Herald.post(.init(id: id, status: .approved, image: self?.prs.thumbs[id], icon: "checkmark", words: "\(r.kind.title) is done"))
      }
      if !testing {
        LoginItem.refresh()
        if !demo {
          self.giveLinksBack()
          self.prs.startPulse()
          Missions.shared.start()
          DispatchQueue.main.asyncAfter(deadline: .now() + 2) { OpenCardPanel.shared.warm() }
          Updater.start { [weak self] in self?.visible == true || self?.settings?.isVisible == true }
        }
      }
    }
    if !testing {
      DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { PhotoViewer.warm() }
      DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.warmDrop() }
      if !demo {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { Task { await BuildWay.shared.refresh(force: true) } }
      }
    }
    // Esc goes back from an open pull request, unless a text box has the keys.
    NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
      guard let self, e.window === self.window || e.window === self.app || e.window === self.drop else { return e }
      let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
      // Command-1 to 5 opens a page at the left. Option-Command-1 to 9 narrows the list to that repository,
      // Option-Command-0 shows all of them again.
      let typing = e.window?.firstResponder is NSTextView
      if let n = Keys.digits[e.keyCode], !typing {
        if mods == .command, let side: Side = [1: .finish, 2: .mine, 3: .review, 4: .team, 5: .agents][n], side != .agents || T3.installed || demo {
          // The quick look and the menu bar sheet draw their own lists, so a page opens in the app's window.
          if e.window !== self.app, CommandLine.arguments.count == 1 { self.raise() }
          self.prs.show(side)
          return nil
        }
        if mods == [.command, .option], Repos.many, n <= Repos.all.count {
          self.prs.nav.focus = n == 0 ? nil : Repos.all[n - 1]
          self.prs.nav.settings = false
          self.prs.opened = nil
          return nil
        }
      }
      // Command-[ goes back, as in every browser. Command-/ shows every shortcut.
      if mods == .command, e.charactersIgnoringModifiers == "[" { return !typing && self.prs.back() ? nil : e }
      if mods == .command, e.charactersIgnoringModifiers == "/", Settings.isSetUp { self.openShortcuts(); return nil }
      // Command-O opens the pull request on the screen where its work lives, in the app picked under Connections.
      if mods == .command, e.charactersIgnoringModifiers == "o", !self.prs.nav.settings, let id = self.prs.opened?.id {
        let t = self.prs.target(id)
        if let a = t.best(OpenPrefs.shared) { Opener.open(t, in: a); return nil }
      }
      guard e.keyCode == 53, !(e.window?.firstResponder is NSTextView) else { return e }
      // Esc in Settings is Cancel there, and must not also go back in the app's window.
      if e.window is SettingsWindow { return e }
      // Esc sends the panel away. In the app it goes back from an open pull request.
      if e.window === self.window, !CommandLine.arguments.contains("--app"), self.prs.nav.clash == nil, self.prs.opened == nil {
        if self.summoned { self.dismissSummoned() } else { self.window.orderOut(nil) }
      } else if !self.prs.back() { return e }
      return nil
    }
    NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
      Task { @MainActor in
        guard let self else { return }
        self.summoned = false
        // A quick look is gone the moment you turn to something else: a click on another app or on the desktop
        // sends it away. It stays drawn and clear, so the shortcut brings it back at once.
        if CommandLine.arguments.count == 1, self.window.showing { self.before = nil; self.window.veil() }
      }
    }
    // The quick look and the sheet of the menu bar are looks, not windows to keep: the moment you turn to
    // anything else, they go. Three signs of that, because no single one is told to the app every time: another
    // app comes forward (a click, Command-Tab, the Dock), a click lands outside Perch, or the keys go to
    // another window of Perch.
    if CommandLine.arguments.count == 1 {
      let mine = ProcessInfo.processInfo.processIdentifier
      NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
        let pid = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
        MainActor.assumeIsolated { if pid != mine { self?.looksAway() } }
      }
      NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.looksAway() }
      }
      _ = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
        MainActor.assumeIsolated { self?.looksAway() }
      }
      NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { [weak self] n in
        MainActor.assumeIsolated {
          guard let self, (n.object as? NSWindow) === self.window else { return }
          // After this turn, when the window that took the keys is known. A picture or a menu opened from the
          // quick look does not send it away. The app's own window does.
          DispatchQueue.main.async { if NSApp.keyWindow is DeskWindow || !NSApp.isActive { self.looksAway() } }
        }
      }
    }
    // Another screen, or a screen that changed its size: the limit on the size is taken again.
    for name in [NSApplication.didChangeScreenParametersNotification, NSWindow.didChangeScreenNotification] {
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
        MainActor.assumeIsolated {
          guard let self, CommandLine.arguments.count == 1, let a = self.app, n.object == nil || (n.object as? NSWindow) === a || n.object is NSApplication,
                let v = (a.screen ?? NSScreen.main)?.visibleFrame else { return }
          if Zoom.fit(v.size) { NotificationCenter.default.post(name: .zoomChanged, object: nil) }
        }
      }
    }
    NotificationCenter.default.addObserver(forName: .merged, object: nil, queue: .main) { _ in
      Task { @MainActor in Confetti.fire() }
    }
    NotificationCenter.default.addObserver(forName: .openSettings, object: nil, queue: .main) { [weak self] _ in
      Task { @MainActor in self?.openSettings() }
    }
    // Read everything again when the Mac wakes, instead of showing old data until the next tick.
    NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
      Task { @MainActor in
        guard let self else { return }
        await self.prs.refresh()
        if self.visible == true { self.runs.refresh() }
      }
    }
  }

  // MARK: Staying open

  /// Earlier versions could become the default browser to open pull request links. That is gone: for anyone who had
  /// it on, web links go back to the browser they had before, once.
  private func giveLinksBack() {
    let d = UserDefaults.standard
    defer { d.removeObject(forKey: "openLinks"); d.removeObject(forKey: "realBrowser") }
    guard d.bool(forKey: "openLinks"), let id = d.string(forKey: "realBrowser"),
          let browser = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
    for scheme in ["https", "http"] { NSWorkspace.shared.setDefaultApplication(at: browser, toOpenURLsWithScheme: scheme) { _ in } }
  }

  // Closing the window keeps the app running. The dots in the menu bar bring the window back.
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    showWindow()
    return false
  }

  @objc func showWindow() {
    // Not set up yet: the welcome is the only window there is.
    guard Settings.isSetUp else {
      if let w = settings, w.isVisible { NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil) } else { openWelcome() }
      return
    }
    showApp()
  }

  private var appContentReady = false

  private func ensureAppContent() {
    guard !appContentReady, app != nil else { return }
    appContentReady = true
    app.contentView = host(DeskRoot(runs: runs, prs: prs, nav: prs.nav))
    app.setFrameAutosaveName("App")
    let m = deskFloor(on: app.screen)
    app.minSize = m
    if app.frame.width < m.width || app.frame.height < m.height {
      var f = app.frame
      f.size = NSSize(width: max(f.width, m.width), height: max(f.height, m.height))
      app.setFrame(app.constrainFrameRect(f, to: app.screen), display: false)
    }
  }

  /// Brings the app's window up, where it was left.
  func showApp() {
    // A test or a picture has one window only.
    guard CommandLine.arguments.count == 1 else { bringBack(); return }
    ensureAppContent()
    if app.isMiniaturized { app.deminiaturize(nil) }
    app.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  /// Something was opened or closed. The quick look, when it is the one in view, makes room to read it and
  /// goes back to the height of its list after. With no quick look in view, the app comes up.
  private func picked(_ open: Bool) {
    Hover.clear()
    if let d = drop, d.shown { sizeDrop(list: nil); return }
    guard window.showing else { if open { showApp() }; return }
    guard CommandLine.arguments.count == 1 else { return }
    let reading = prs.nav.opened != nil || prs.nav.clash != nil
    guard reading, let area = (window.screen ?? NSScreen.main)?.visibleFrame else { Fit.summon(window, list: true, animate: true); return }
    var f = window.frame
    let mid = NSPoint(x: f.midX, y: f.midY)
    f.size = NSSize(width: min(max(z(620), f.width), area.width), height: min(max(z(700), f.height), area.height * 0.8))
    f.origin = NSPoint(x: min(max(mid.x - f.width / 2, area.minX), area.maxX - f.width), y: min(max(mid.y - f.height / 2, area.minY), area.maxY - f.height))
    window.setFrame(f, display: true, animate: true)
  }

  /// You turned to something else: the quick look and the sheet of the menu bar go.
  func looksAway() {
    drop?.orderOut(nil)
    if let v = PhotoViewer.window, v.level != .normal { v.level = .normal }
    if window.showing { summoned = false; before = nil; window.veil() }
  }

  /// The app comes up and the panel, its job done, goes away.
  private func raise() {
    drop?.orderOut(nil)
    if window.showing { summoned = false; before = nil; window.orderOut(nil) }
    showApp()
  }

  /// A view in a window. The window's size is the window's, not the page's: without this, every scroll step
  /// asked the whole page how big it wanted to be, and measured every line of it.
  private func host<V: View>(_ v: V) -> NSView {
    let h = NSHostingView(rootView: AnyView(v))
    h.sizingOptions = []
    return h
  }

  /// Puts the pages in their windows. A picture or a test of the app's design draws it in the first window.
  private func fill() {
    let desk = CommandLine.arguments.contains("--app")
    // `--drop` draws the sheet of the menu bar in the test window, for pictures.
    // `--wrapped <card>` draws that card of Perch Wrapped, still, for pictures.
    if let i = CommandLine.arguments.firstIndex(of: "--wrapped") {
      let n = CommandLine.arguments.count > i + 1 ? Int(CommandLine.arguments[i + 1]) ?? 0 : 0
      Story.shared.still = true; Story.shared.index = n
      Wrapped.shared.stats = Wrapped.demoStats()
      window.contentView = host(WrappedView(wrapped: Wrapped.shared, story: Story.shared))
      window.minSize = .zero
      return
    }
    window.contentView = desk ? host(DeskRoot(runs: runs, prs: prs, nav: prs.nav))
      : CommandLine.arguments.contains("--drop") ? host(DropRoot(prs: prs, nav: prs.nav)) : host(PeekRoot(prs: prs, nav: prs.nav))
    window.minSize = desk ? minDesk : minWindow
    if CommandLine.arguments.count == 1, app != nil, appContentReady { app.contentView = host(DeskRoot(runs: runs, prs: prs, nav: prs.nav)); app.minSize = deskFloor(on: app.screen) }
  }

  // MARK: Zoom

  @objc func openWrapped() { drop?.orderOut(nil); Wrapped.open() }

  @objc func zoomIn() { Zoom.grow() }
  @objc func zoomOut() { Zoom.shrink() }
  @objc func zoomReset() { Zoom.reset() }

  /// Every size in the window changed: draw it again at the new size, and keep the window at least as big
  /// as the new smallest size.
  private func zoomChanged() {
    fill()
    // The app's window grows to its new smallest size and stays on its screen. In full screen it already
    // has the whole screen, and the limit on the size keeps the page inside it.
    if let a = app, !a.styleMask.contains(.fullScreen), let v = (a.screen ?? NSScreen.main)?.visibleFrame {
      var f = a.frame
      let top = f.maxY
      f.size = NSSize(width: min(max(f.width, minDesk.width), v.width), height: min(max(f.height, minDesk.height), v.height))
      f.origin = NSPoint(x: min(max(f.minX, v.minX), v.maxX - f.width), y: min(max(top - f.height, v.minY), v.maxY - f.height))
      if f != a.frame { a.setFrame(f, display: true, animate: a.isVisible) }
    }
    var f = window.frame
    if f.width < minWindow.width || f.height < minWindow.height {
      let h = max(f.height, minWindow.height)
      f.origin.y -= h - f.height
      f.size = NSSize(width: max(f.width, minWindow.width), height: h)
      window.setFrame(f, display: true, animate: true)
    }
    prs.flash("Size \(Zoom.percent)%")
  }

  /// The app window never goes under its smallest size, whatever else changed the window's own limit.
  func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
    guard sender === app, !sender.styleMask.contains(.fullScreen) else { return frameSize }
    let m = deskFloor(on: sender.screen)
    return NSSize(width: max(frameSize.width, m.width), height: max(frameSize.height, m.height))
  }

  /// On another screen the smallest size is worked out again, so a smaller screen can still hold the window.
  func windowDidChangeScreen(_ n: Notification) {
    guard let w = n.object as? NSWindow, w === app else { return }
    w.minSize = deskFloor(on: w.screen)
  }

  // MARK: Work only while someone can see it

  func windowDidChangeOcclusionState(_ n: Notification) {
    guard (n.object as? NSWindow) === window || (n.object as? NSWindow) === app else { return }
    updateVisibility()
  }

  /// While the window, the welcome or Settings is open, Perch is a normal app: it is in Command-Tab and the Dock,
  /// also when another app covers it. Without that, the welcome went behind the first app clicked and there was
  /// no way back to it. Once they are closed it is only the dots in the menu bar again.
  func syncPolicy() {
    guard CommandLine.arguments.count == 1 else { return }
    let want: NSApplication.ActivationPolicy = app.isVisible || app.isMiniaturized || settings?.isVisible == true ? .regular : .accessory
    if NSApp.activationPolicy() != want { NSApp.setActivationPolicy(want) }
  }

  private func updateVisibility() {
    syncPolicy()
    let now = window.showing && window.occlusionState.contains(.visible) || app.isVisible && app.occlusionState.contains(.visible)
    guard now != visible else { return }
    visible = now
    runs.setVisible(now)
    prs.setVisible(now)
    Updater.visibilityChanged()
  }

  // MARK: Menu

  private func buildMenu() -> NSMenu {
    let main = NSMenu()
    func menu(_ title: String, _ build: (NSMenu) -> Void) {
      let item = NSMenuItem(), sub = NSMenu(title: title)
      build(sub)
      item.submenu = sub
      main.addItem(item)
    }
    func mine(_ m: NSMenu, _ title: String, _ sel: Selector, _ key: String = "") {
      m.addItem(withTitle: title, action: sel, keyEquivalent: key).target = self
    }
    menu("Perch") { m in
      m.addItem(withTitle: "About Perch", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
      m.addItem(.separator())
      mine(m, "Check for Updates…", #selector(checkForUpdates))
      mine(m, "Settings…", #selector(openSettings), ",")
      mine(m, "Perch Wrapped", #selector(openWrapped))
      mine(m, "Show the Welcome Again", #selector(openWelcome))
      m.addItem(.separator())
      m.addItem(withTitle: "Hide Perch", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
      let others = m.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
      others.keyEquivalentModifierMask = [.command, .option]
      m.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
      m.addItem(.separator())
      m.addItem(withTitle: "Quit Perch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }
    // Without an Edit menu, Cmd+V, Cmd+C and Cmd+A do nothing in text fields.
    menu("Edit") { m in
      m.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
      m.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
      m.addItem(.separator())
      m.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
      m.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
      m.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
      m.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    }
    menu("View") { m in
      mine(m, "Refresh", #selector(refreshAll), "r")
      mine(m, "Show News on the Screen", #selector(toggleNews))
      m.addItem(.separator())
      mine(m, "Actual Size", #selector(zoomReset), "0")
      mine(m, "Zoom In", #selector(zoomIn), "+")
      // Command-equals is the same key as plus without Shift; it works too, with no menu line of its own.
      let eq = NSMenuItem(title: "Zoom In", action: #selector(zoomIn), keyEquivalent: "=")
      eq.target = self; eq.isHidden = true; eq.allowsKeyEquivalentWhenHidden = true
      m.addItem(eq)
      mine(m, "Zoom Out", #selector(zoomOut), "-")
      m.addItem(.separator())
      mine(m, "Open the Logs Folder", #selector(openLogs))
    }
    // The pages, so the keys show in the menu bar too. The key monitor answers them first, in every window of Perch.
    menu("Go") { m in
      for (i, (title, sel)) in [("Finish Line", #selector(goFinish)), ("My PRs", #selector(goMine)), ("Review", #selector(goReview)), ("Team", #selector(goTeam))].enumerated() {
        mine(m, title, sel, "\(i + 1)")
      }
      if T3.installed || demo { mine(m, "Agents", #selector(goAgents), "5") }
      m.addItem(.separator())
      mine(m, "Back", #selector(goBack), "[")
      m.addItem(.separator())
      mine(m, "Keyboard Shortcuts", #selector(openShortcuts), "/")
    }
    menu("Window") { m in
      m.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
      m.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
      m.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
      m.addItem(.separator())
      mine(m, "Perch", #selector(showWindow))
      NSApp.windowsMenu = m
    }
    return main
  }

  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if item.action == #selector(toggleNews) { item.state = Herald.isOn ? .on : .off }
    if item.action == #selector(zoomIn) { return Zoom.canGrow }
    if item.action == #selector(zoomOut) { return Zoom.canShrink }
    if item.action == #selector(zoomReset) { return abs(Zoom.s - 1) > 0.001 }
    return true
  }

  @objc func checkForUpdates() {
    prs.flash("Checking for updates")
    Task {
      switch await Updater.check(now: true) {
      case .current: prs.flash("Perch \(Updater.current) is the latest")
      case .ready: break
      case .failed(let why): prs.flash(why)
      }
    }
  }

  @objc func refreshAll() {
    Feel.play(.tap)
    runs.refresh()
    Task { await prs.refresh() }
  }

  @objc func toggleNews() { Herald.isOn.toggle() }
  @objc func openLogs() { NSWorkspace.shared.open(Shell.logs) }

  /// The first minute: what the dots mean, GitHub, the repository, the extras. It ends with everything working.
  @objc func openWelcome() {
    settings?.close()
    let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
    w.title = "Welcome to Perch"
    w.titleVisibility = .hidden
    w.titlebarAppearsTransparent = true
    w.isMovableByWindowBackground = true
    w.isOpaque = false
    w.backgroundColor = .clear
    w.isReleasedWhenClosed = false
    let model = Onboard()
    onboard = model
    let finish: () -> Void = { [weak self, weak w] in
      w?.close()
      self?.runs.settingsChanged()
      self?.prs.settingsChanged()
      self?.showWindow()
      Confetti.fire()
    }
    onboardDone = finish
    // Closing the welcome while GitHub waits for the code stops that sign-in, so no tool is left running.
    NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak model, weak self] _ in
      Task { @MainActor in model?.cancelSignIn(); self?.syncPolicy() }
    }
    w.contentView = NSHostingView(rootView: OnboardView(m: model, done: finish))
    w.center()
    settings = w
    w.makeKeyAndOrderFront(nil)
    syncPolicy()
    NSApp.activate(ignoringOtherApps: true)
  }

  @objc func goFinish() { raise(); prs.show(.finish) }
  @objc func goMine() { raise(); prs.show(.mine) }
  @objc func goReview() { raise(); prs.show(.review) }
  @objc func goTeam() { raise(); prs.show(.team) }
  @objc func goAgents() { raise(); prs.show(.agents) }
  @objc func goBack() { if !(NSApp.keyWindow?.firstResponder is NSTextView) { _ = prs.back() } }
  @objc func openShortcuts() { if Settings.isSetUp { SetupView.open(.keys) } }

  @objc func openSettings() {
    // Once set up, Settings are a window of their own, the size of what they hold. The small panel is only
    // for the first start.
    if Settings.isSetUp { openSettingsWindow(); return }
    settings?.close()
    // A rounded panel of its own shape: no title bar strip, only the close button, at the corner.
    let w = RoundPanel(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
    w.title = Settings.isSetUp ? "Settings" : "Perch"
    w.titleVisibility = .hidden
    w.titlebarAppearsTransparent = true
    w.isMovableByWindowBackground = true
    w.isOpaque = false
    w.backgroundColor = .clear
    w.hasShadow = true
    w.isReleasedWhenClosed = false
    w.standardWindowButton(.miniaturizeButton)?.isHidden = true
    w.standardWindowButton(.zoomButton)?.isHidden = true
    w.contentView = NSHostingView(rootView: SetupView(first: !Settings.isSetUp, done: { [weak self, weak w] in
      w?.close()
      self?.runs.settingsChanged()
      self?.prs.settingsChanged()
    }))
    // Exactly the size of its rounded panel, so no empty window shows around it. The view must not size the
    // window itself: it would add the title bar's height on top.
    (w.contentView as? NSHostingView<SetupView>)?.sizingOptions = []
    w.setContentSize(SetupView.size)
    w.center()
    // On top of the main window when it shows, centered on it and a little above its middle.
    if let on: NSWindow = app.isVisible ? app : window.showing ? window : nil, let v = on.screen?.visibleFrame {
      var f = w.frame
      f.origin.x = min(max(on.frame.midX - f.width / 2, v.minX), v.maxX - f.width)
      f.origin.y = min(max(on.frame.midY - f.height / 2 + min(on.frame.height * 0.08, 60), v.minY), v.maxY - f.height)
      w.setFrame(f, display: false)
    }
    settings = w
    // A short fade in place of the system's zoom, so it is there at once.
    w.animationBehavior = .none
    w.alphaValue = 0
    NSApp.activate(ignoringOtherApps: true)
    w.makeKeyAndOrderFront(nil)
    NSAnimationContext.runAnimationGroup { c in c.duration = 0.12; w.animator().alphaValue = 1 }
    // Nothing is selected when Settings opens, so keys typed before a click on a field do not land in the
    // repository name. A field takes the keys once it is clicked.
    for delay in [0.0, 0.15] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak w] in w?.makeFirstResponder(nil) } }
    // A thin scroll bar over the list, shown only while it scrolls, whatever the Mac's scroll bar setting is.
    for delay in [0.0, 0.1, 0.5] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak w] in w.map(Self.quietScrollers) } }
  }

  /// Settings beside the app, not in place of it: a window with a sidebar, which keeps its own size and place.
  func openSettingsWindow() {
    if let w = settings, w.isVisible, w is SettingsWindow {
      NSApp.activate(ignoringOtherApps: true)
      w.makeKeyAndOrderFront(nil)
      return
    }
    settings?.close()
    // The page asks which tools are on this Mac. The first ask reads the shell's environment, which must
    // not happen while the page is being drawn.
    _ = Assistant.current
    let w = SettingsWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
    w.title = "Settings"
    w.titleVisibility = .hidden
    w.titlebarAppearsTransparent = true
    w.isReleasedWhenClosed = false
    w.tabbingMode = .disallowed
    w.collectionBehavior.insert(.fullScreenNone)
    // An empty toolbar makes the title bar as tall as System Settings', so the window's buttons sit in the sidebar.
    w.toolbar = NSToolbar(identifier: "settings")
    w.toolbarStyle = .unified
    w.toolbar?.showsBaselineSeparator = false
    // No Save: the window saves each change as it is made, and Esc or the close button just close it.
    w.contentView = NSHostingView(rootView: SetupView(first: false, done: { [weak self] in
      self?.runs.settingsChanged()
      self?.prs.settingsChanged()
      Task { await BuildWay.shared.refresh(force: true) }
    }, page: true))
    (w.contentView as? NSHostingView<SetupView>)?.sizingOptions = []
    let s = Zoom.s
    let v = (NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900))
    w.contentMinSize = NSSize(width: 680 * s, height: 440 * s)
    w.setContentSize(NSSize(width: min(860 * s, v.width - 80), height: min(620 * s, v.height - 80)))
    // Where it was last time, or over the middle of the app's window.
    if !w.setFrameUsingName("PerchSettings") {
      w.center()
      if app.isVisible {
        var f = w.frame
        f.origin.x = min(max(app.frame.midX - f.width / 2, v.minX), v.maxX - f.width)
        f.origin.y = min(max(app.frame.midY - f.height / 2, v.minY), v.maxY - f.height)
        w.setFrame(f, display: false)
      }
    }
    w.setFrameAutosaveName("PerchSettings")
    settings = w
    NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
      DispatchQueue.main.async { self?.syncPolicy() }
    }
    Hover.clear()
    NSApp.activate(ignoringOtherApps: true)
    w.makeKeyAndOrderFront(nil)
    syncPolicy()
    for delay in [0.0, 0.15] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak w] in w?.makeFirstResponder(nil) } }
    for delay in [0.0, 0.1, 0.5] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak w] in w.map(Self.quietScrollers) } }
  }

  static func quietScrollers(_ w: NSWindow) {
    func scrolls(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(scrolls) }
    for s in w.contentView.map(scrolls) ?? [] where s.scrollerStyle != .overlay {
      s.scrollerStyle = .overlay
      s.autohidesScrollers = true
    }
  }

  // MARK: Checks without a screen

  /// `--snapshot <file>` draws the window into a PNG and quits.
  private func snapshot(to file: String) {
    if CommandLine.arguments.contains("--grab") { window.orderFrontRegardless() }
    Task { @MainActor in
      await runs.read()
      await prs.refresh()
      await BuildWay.shared.refresh(force: true)
      // `--open <number> [--tab Files]` takes the picture of that pull request's page.
      let args = CommandLine.arguments
      if let i = args.firstIndex(of: "--open"), args.count > i + 1, let n = Int(args[i + 1]) {
        let tab = args.firstIndex(of: "--tab").flatMap { args.count > $0 + 1 ? DetailTab(rawValue: args[$0 + 1]) : nil } ?? .talk
        prs.open(n, tab: tab)
        // `--finish` shows the review being written, `--split` the side by side diff.
        if args.contains("--finish") { Reviewing.shared.finishing = n }
        if args.contains("--split") { Reviewing.shared.split = true }
        // `--capped` shows it after its review went back to the chat as many times as Perch sends it on its own.
        if args.contains("--capped") { for r in 1...Proof.rounds { prs.relayed["\(n)|r\(r)"] = Date().addingTimeInterval(Double(-600 * r)) } }
        if args.contains("--comment"), let f = prs.parsed[n]?.files.first(where: { $0.path.hasSuffix("InvoiceRow.tsx") }), let l = f.lines.first(where: { $0.new == 13 }) {
          Reviewing.shared.pick(n, f, l, side: "RIGHT", shift: false)
        }
      }
      // `--clash` takes the picture of the conflicts page of the first pull request that has conflicts.
      // `--settings <part>` takes the picture of that part of Settings.
      if args.contains("--settings") { openSettingsWindow() }
      if args.contains("--clash"), let p = prs.prs.first(where: \.conflicting) { prs.openClash(p) }
      try? await Task.sleep(nanoseconds: demo ? 1_500_000_000 : 14_000_000_000)
      // `--grab` takes the picture from the screen instead, so the glass is in it. The window has to be in view
      // for that. An app may always read its own windows, so this asks for no permission.
      if args.contains("--grab") {
        typealias Grab = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
           let cg = unsafeBitCast(sym, to: Grab.self)(.null, 8, UInt32(window.windowNumber), 1 | 8)?.takeRetainedValue() {
          try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
        } else { print("FAIL: no picture") }
        exit(0)
      }
      // `--slackcard <step>` takes the picture of the card that connects Slack, at step 1 to 3.
      if let i = args.firstIndex(of: "--slackcard") {
        let n = max(0, min(2, (Int(args.count > i + 1 ? args[i + 1] : "1") ?? 1) - 1))
        let f = SlackFlow(step: n, who: n == 2 ? SlackSetup.Who(name: "mira", team: "Acme", missing: []) : nil)
        if n == 0, args.contains("--json") { f.showJSON = true }
        if n == 2 { f.token = "xoxp-0000000000-0000000000" }
        let h = NSHostingView(rootView: SlackConnectCard(f).padding(30).background(deskColor))
        let w = NSWindow(contentRect: NSRect(x: -3000, y: 0, width: 520, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = h
        w.orderFrontRegardless()
        try? await Task.sleep(nanoseconds: 800_000_000)
        w.setContentSize(h.fittingSize)
        try? await Task.sleep(nanoseconds: 300_000_000)
        let rep = h.bitmapImageRepForCachingDisplay(in: h.bounds)!
        h.cacheDisplay(in: h.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
        exit(0)
      }
      // `--signin` takes the picture of the card that signs in to GitHub, with a code on it.
      if args.contains("--signin") {
        let m = Onboard(still: true); m.code = "7F2A-9KD4"; m.busy = "Waiting for GitHub"
        let h = NSHostingView(rootView: SignInCard(m: m, adding: args.contains("--adding")).padding(30).background(deskColor))
        let w = NSWindow(contentRect: NSRect(x: -3000, y: 0, width: 460, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = h
        w.orderFrontRegardless()
        try? await Task.sleep(nanoseconds: 800_000_000)
        w.setContentSize(h.fittingSize)
        try? await Task.sleep(nanoseconds: 300_000_000)
        let rep = h.bitmapImageRepForCachingDisplay(in: h.bounds)!
        h.cacheDisplay(in: h.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
        exit(0)
      }
      // `--drop` takes the picture of the sheet that hangs from the menu bar, as tall as its list.
      if args.contains("--drop") {
        let h = NSHostingView(rootView: AnyView(DropRoot(prs: prs, nav: prs.nav)))
        let w = NSWindow(contentRect: NSRect(x: -3000, y: 0, width: 460, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = h
        w.orderFrontRegardless()
        try? await Task.sleep(nanoseconds: 800_000_000)
        w.setContentSize(NSSize(width: 460, height: DropRoot.bar + dropList + z(10)))
        try? await Task.sleep(nanoseconds: 500_000_000)
        let rep = h.bitmapImageRepForCachingDisplay(in: h.bounds)!
        h.cacheDisplay(in: h.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
        exit(0)
      }
      let v = window.contentView!
      let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
      v.cacheDisplay(in: v.bounds, to: rep)
      try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
      exit(0)
    }
  }

  /// `--runtest <folder> <command>` starts a real project, checks it is seen and answers, and stops it.
  private func runTest(_ folder: String, _ command: String) {
    let p = Project(id: "test", name: "run-test", folder: folder, command: command)
    runs.projects = [p]
    Task { @MainActor in
      await runs.read()
      guard runs.own(p) == nil else { print("SKIP: something already runs there"); exit(3) }
      runs.run(p)
      var up: Server?
      for _ in 0..<120 {
        try? await Task.sleep(nanoseconds: 500_000_000)
        await runs.read()
        if let s = runs.own(p) { up = s; break }
      }
      guard let up, let port = up.port else { print("FAIL: nothing started. Log: \(runs.log(p).path)"); exit(1) }
      var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!); req.timeoutInterval = 5
      let answered = ((try? await URLSession.shared.data(for: req).1) as? HTTPURLResponse) != nil
      print("run: seen on :\(port), branch \(up.branch.debugDescription), pids \(up.pids), answers=\(answered)")
      runs.stop(up, of: p)
      var down = false
      for _ in 0..<20 {
        try? await Task.sleep(nanoseconds: 500_000_000)
        await runs.read()
        if runs.own(p) == nil { down = true; break }
      }
      print("stop: stopped=\(down)")
      print(answered && down ? "PASS" : "FAIL")
      exit(answered && down ? 0 : 1)
    }
  }

  /// `--windowtest <file>` shows the real window, saves a picture of it as the screen shows it, and,
  /// when macOS lets this app send clicks, clicks a row with a real mouse click from behind another app.
  private func windowTest(_ file: String) {
    selfTestLog = []
    window.level = .floating
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    updateVisibility()
    Task { @MainActor in
      try? await Task.sleep(nanoseconds: 9_000_000_000)
      var report = ["visible=\(window.occlusionState.contains(.visible)) key=\(window.isKeyWindow) frame=\(window.frame)"]
      typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
      if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") {
        let shot = unsafeBitCast(sym, to: Fn.self)(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)?.takeRetainedValue()
        if let shot, let png = NSBitmapImageRep(cgImage: shot).representation(using: .png, properties: [:]) {
          try? png.write(to: URL(fileURLWithPath: file))
          report.append("picture=\(shot.width)x\(shot.height)")
        } else { report.append("picture=none") }
      }
      let trusted = AXIsProcessTrusted()
      report.append("accessibility=\(trusted)")
      if trusted {
        // A real click, through the window server, while Finder is the app in front.
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        let screenH = NSScreen.screens[0].frame.height
        let at = CGPoint(x: window.frame.minX + 220, y: screenH - (window.frame.maxY - 240))
        let wasKey = window.isKeyWindow, t = ProcessInfo.processInfo.systemUptime
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
          CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: at, mouseButton: .left)?.post(tap: .cghidEventTap)
          try? await Task.sleep(nanoseconds: 60_000_000)
        }
        var ms = -1
        for _ in 0..<100 {
          if !selfTestLog!.isEmpty { ms = Int((ProcessInfo.processInfo.systemUptime - t) * 1000); break }
          try? await Task.sleep(nanoseconds: 10_000_000)
        }
        report.append("realClick keyBefore=\(wasKey) opened=\(selfTestLog!) after=\(ms)ms")
      }
      try? report.joined(separator: "\n").write(toFile: file + ".txt", atomically: true, encoding: .utf8)
      exit(0)
    }
  }

  /// `--detailtest <folder>` waits until every pull request is read ahead, then opens each one in the real
  /// window and times it: from the click's state change to the frame being drawn. It also saves a picture of
  /// each tab of one pull request (`--pr <number>`, or the first).
  private func detailTest(_ dir: String) {
    window.level = .floating
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    updateVisibility()
    Task { @MainActor in
      await prs.refresh()
      for _ in 0..<120 where prs.updated == nil || prs.loading { try? await Task.sleep(nanoseconds: 250_000_000) }
      let t0 = Date()
      for _ in 0..<480 {
        if demo || (prs.prs.allSatisfy { prs.details[$0.id] != nil } && prs.detailBusy.isEmpty) { break }
        try? await Task.sleep(nanoseconds: 250_000_000)
      }
      var report = ["read ahead: \(prs.details.count) of \(prs.prs.count) in \(String(format: "%.1f", Date().timeIntervalSince(t0)))s"]
      @MainActor func draw() { window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded(); CATransaction.flush() }
      @MainActor func timed(_ o: Opened) -> Double {
        let t = ProcessInfo.processInfo.systemUptime
        // The same path a click takes, with everything it sets off.
        prs.open(o.id, focus: o.focus, tab: o.tab)
        draw()
        return (ProcessInfo.processInfo.systemUptime - t) * 1000
      }
      for p in prs.prs {
        let a = timed(Opened(id: p.id))
        try? await Task.sleep(nanoseconds: 120_000_000)
        prs.opened = nil; draw()
        let b = timed(Opened(id: p.id, tab: .files))
        try? await Task.sleep(nanoseconds: 120_000_000)
        prs.opened = nil; draw()
        let c = timed(Opened(id: p.id, tab: .commits))
        try? await Task.sleep(nanoseconds: 120_000_000)
        prs.opened = nil; draw()
        let c2 = timed(Opened(id: p.id, tab: .commits))
        try? await Task.sleep(nanoseconds: 120_000_000)
        let t = ProcessInfo.processInfo.systemUptime
        prs.opened = nil; draw()
        let back = (ProcessInfo.processInfo.systemUptime - t) * 1000
        report.append(String(format: "   commits tab %.1f / again %.1f ms, back %.1f ms", c, c2, back))
        let d = prs.details[p.id]
        report.append(String(format: "#%d open %.1f ms, files tab %.1f ms (%d comments and reviews, %d files, %d diff lines)", p.id, a, b,
                             d?.events.count ?? 0, prs.parsed[p.id]?.files.count ?? 0, prs.parsed[p.id]?.files.reduce(0) { $0 + $1.lines.count } ?? 0))
      }
      typealias Fn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
      let grab = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage").map { unsafeBitCast($0, to: Fn.self) }
      let args = CommandLine.arguments
      let target = args.firstIndex(of: "--pr").flatMap { args.count > $0 + 1 ? Int(args[$0 + 1]) : nil } ?? prs.prs.first?.id
      if let target {
        for tab in DetailTab.allCases {
          prs.opened = nil; draw()
          prs.opened = Opened(id: target, tab: tab)
          try? await Task.sleep(nanoseconds: 1_500_000_000)
          if let shot = grab?(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)?.takeRetainedValue(),
             let png = NSBitmapImageRep(cgImage: shot).representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: dir + "/\(tab.rawValue).png"))
          }
        }
      }
      // Scrolling: the biggest pull request, each tab, from top to bottom in steps of 120 points, each step drawn.
      if let big = prs.prs.max(by: { (prs.parsed[$0.id]?.files.reduce(0) { $0 + $1.lines.count } ?? 0) < (prs.parsed[$1.id]?.files.reduce(0) { $0 + $1.lines.count } ?? 0) }) {
        @MainActor func scrolls(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(scrolls) }
        for tab in [DetailTab.talk, .files] {
          prs.opened = nil; draw()
          prs.opened = Opened(id: big.id, tab: tab)
          try? await Task.sleep(nanoseconds: 1_500_000_000)
          // Every file unfolded, so the diff is all there.
          guard let sv = scrolls(window.contentView!).max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }) else { continue }
          var times: [Double] = []
          var y: CGFloat = 0
          let tall = { sv.documentView?.frame.height ?? 0 }
          while y < tall() - sv.contentView.bounds.height, times.count < 600 {
            y += 120
            let t = ProcessInfo.processInfo.systemUptime
            sv.contentView.scroll(to: NSPoint(x: 0, y: min(y, tall())))
            sv.reflectScrolledClipView(sv.contentView)
            draw()
            times.append((ProcessInfo.processInfo.systemUptime - t) * 1000)
          }
          let sorted = times.sorted()
          report.append(String(format: "scroll #%d %@: %d steps, page %.0f pt, median %.1f ms, worst %.1f ms, over 16 ms: %d", big.id, tab.rawValue, times.count, tall(),
                               sorted.isEmpty ? 0 : sorted[sorted.count / 2], sorted.last ?? 0, times.filter { $0 > 16 }.count))
        }
      }
      try? report.joined(separator: "\n").write(toFile: dir + "/report.txt", atomically: true, encoding: .utf8)
      exit(0)
    }
  }

  /// `--selftest` clicks PR rows while another app is in front and prints whether each first click opened a link.
  private func selfTest() {
    selfTestLog = []
    window.orderFrontRegardless()
    Task { @MainActor in
      await runs.read()
      await prs.refresh()
      try? await Task.sleep(nanoseconds: 3_000_000_000)
      @MainActor func click(_ pt: NSPoint) async {
        for (i, t) in [NSEvent.EventType.leftMouseDown, .leftMouseUp].enumerated() {
          let e = NSEvent.mouseEvent(with: t, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: i == 0 ? 1 : 0)!
          NSApp.postEvent(e, atStart: false)
          try? await Task.sleep(nanoseconds: 80_000_000)
        }
      }
      var failed = 0
      let h = window.frame.height
      for y in stride(from: CGFloat(240), to: min(h - 60, 640), by: 80) {
        if CommandLine.arguments.contains("--front") { NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil) }
        else { NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate() }
        try? await Task.sleep(nanoseconds: 900_000_000)
        let before = selfTestLog!.count, wasKey = window.isKeyWindow
        await click(NSPoint(x: 220, y: h - y))
        try? await Task.sleep(nanoseconds: 500_000_000)
        let opened = selfTestLog!.count > before
        if !opened { failed += 1 }
        print("click y=\(Int(y)) keyBefore=\(wasKey) active=\(NSApp.isActive) hit=\(window.contentView!.hitTest(NSPoint(x: 220, y: h - y)).map { String(describing: type(of: $0)) } ?? "nil") ->", opened ? selfTestLog!.last! : "NOTHING")
      }
      print(failed == 0 ? "PASS" : "FAIL \(failed)")
      exit(failed == 0 ? 0 : 1)
    }
  }
}
