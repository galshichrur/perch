// What a click on the dots in the menu bar brings down: a small Perch that hangs from the menu bar like a
// menu. It is not a window to move or keep. It holds the pull requests, everything the quick look does, and
// the few commands the app has.
import AppKit
import SwiftUI

/// A sheet with no frame of its own, hung under the menu bar. Esc or a click anywhere else sends it away.
final class DropWindow: NSPanel {
  override var canBecomeKey: Bool { true }
  override func cancelOperation(_ sender: Any?) { orderOut(nil) }
  private var watchers: [Any] = []

  /// It takes the keys without bringing the app forward, so the app's own window stays where it is. A click
  /// anywhere outside it, in another app or in one of Perch's windows, sends it away.
  func watch() {
    guard watchers.isEmpty else { return }
    if let g = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
      MainActor.assumeIsolated { self?.orderOut(nil) }
    }) { watchers.append(g) }
    if let l = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] e in
      if e.window is DeskWindow || e.window is MainWindow { self?.orderOut(nil) }
      return e
    }) { watchers.append(l) }
  }
  /// In view. The sheet is made once, soon after start, and from then on it is always drawn: away, it is only
  /// clear and lets clicks through. A window that is ordered out throws its picture away and needs 50 to 100 ms
  /// to draw again, so this is what lets a click show it on the next frame.
  private(set) var shown = false
  /// When it last went away. A click on the dots that sent it away must not bring it straight back.
  private(set) var closedAt = Date.distantPast

  /// Drawn, clear and out of the way of every click.
  func warm() {
    alphaValue = 0
    ignoresMouseEvents = true
    super.orderFront(nil)
  }

  /// It opens the way a menu does: at once, with a fade of a few frames.
  func show() {
    shown = true
    ignoresMouseEvents = false
    makeKeyAndOrderFront(nil)
    watch()
    NSAnimationContext.runAnimationGroup { c in
      c.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.06
      c.timingFunction = CAMediaTimingFunction(name: .easeOut)
      animator().alphaValue = 1
    }
  }

  /// Away: a short fade, then clear and warm again for the next click.
  override func orderOut(_ sender: Any?) {
    for w in watchers { NSEvent.removeMonitor(w) }
    watchers = []
    guard shown else { return }
    shown = false
    Hover.clear()
    closedAt = Date()
    ignoresMouseEvents = true
    NSAnimationContext.runAnimationGroup({ c in
      c.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.12
      c.timingFunction = CAMediaTimingFunction(name: .easeOut)
      animator().alphaValue = 0
    }, completionHandler: { [weak self] in
      MainActor.assumeIsolated {
        guard let self, !self.shown else { return }
        // Out and in again, so it no longer holds the keys, and its picture is drawn again while nobody waits.
        self.reorder()
      }
    })
  }
  private func reorder() { super.orderOut(nil); warm() }
  override func resignKey() {
    super.resignKey()
    // After this turn: a menu of its own may be what took the keys for a moment.
    DispatchQueue.main.async { [weak self] in if let self, !self.isKeyWindow, self.shown, self.attachedSheet == nil { self.orderOut(nil) } }
  }
}

struct DropRoot: View {
  let prs: PRStore
  @ObservedObject var nav: Nav
  @StateObject private var review: Box<Bool>

  init(prs: PRStore, nav: Nav) {
    self.prs = prs; self.nav = nav
    _review = StateObject(wrappedValue: Box(nav.side == .review))
  }

  private var app: AppDelegate? { NSApp.delegate as? AppDelegate }

  var body: some View {
    let home = nav.opened == nil && nav.clash == nil
    VStack(spacing: 0) {
      if home {
        PeekBar(store: prs, review: review, bare: true)
      } else {
        HStack(spacing: z(8)) {
          if let c = nav.clash { ClashBar(store: prs, id: c) } else if let o = nav.opened { DetailBar(store: prs, pages: prs.pages, opened: o) }
          IconButton(icon: "arrow.up.left.and.arrow.down.right", help: "Open in Perch") { NotificationCenter.default.post(name: .openApp, object: nil) }
        }
        .padding(.horizontal, z(12)).frame(maxWidth: .infinity).frame(height: DropRoot.bar)
      }
      ZStack(alignment: .top) {
        PRList(store: prs, nav: nav, review: review.v, fits: true, mini: true, measured: { h in app?.sizeDrop(list: h) })
          .opacity(home ? 1 : 0).allowsHitTesting(home)
        if let c = nav.clash { ClashPage(store: prs, clashes: prs.clashPage, id: c).id(c) }
        else if let o = nav.opened { DetailView(store: prs, opened: o).id(o.id) }
      }
      PRFooter(store: prs, review: review.v, focus: Repos.many ? nav.focus : nil, quiet: true)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(PeekGlass(menu: true))
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
    .ignoresSafeArea()
  }

  static var bar: CGFloat { z(48) }
  /// The sheet has no row of its own for commands: they sit at the right of its top bar, as four quiet
  /// marks, so the list starts at the top and nothing waits under it.
  static var commandsHeight: CGFloat { 0 }
}

/// Refresh, Settings, the app and the rest, at the right of the sheet's top bar. Plain marks with no
/// plate, lit only under the pointer, so the two lists stay what the eye goes to.
struct DropTools: View {
  private var app: AppDelegate? { NSApp.delegate as? AppDelegate }

  var body: some View {
    HStack(spacing: z(2)) {
      Tool(icon: "arrow.clockwise", help: "Refresh (⌘R)") { app?.refreshAll() }
      Tool(icon: "gearshape", help: "Settings (⌘,)") { app?.drop?.orderOut(nil); app?.openSettings() }
      Tool(icon: "arrow.up.forward.app", help: "Open Perch") { app?.drop?.orderOut(nil); app?.showWindow() }
      Menu {
        Button("Perch Wrapped") { app?.openWrapped() }
        Button("Check for Updates…") { app?.checkForUpdates() }
        Divider()
        Text("Perch \(Updater.current)")
        Button("Quit Perch") { NSApp.terminate(nil) }
      } label: {
        Image(systemName: "ellipsis").font(.system(size: Zoom.s * 12.5, weight: .medium))
          .frame(width: z(26), height: z(26)).contentShape(Rectangle())
      }
      .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().foregroundStyle(.secondary).help("More")
    }
  }

  private struct Tool: View {
    let icon: String
    let help: String
    let action: () -> Void
    @StateObject private var h = Box(false)
    var body: some View {
      Button(action: action) {
        Image(systemName: icon).font(.system(size: Zoom.s * 12.5, weight: .medium))
          .foregroundStyle(h.v ? Color.primary : Color.secondary)
          .frame(width: z(26), height: z(26))
          .background(RoundedRectangle(cornerRadius: z(7), style: .continuous).fill(Color.primary.opacity(h.v ? 0.08 : 0)))
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain).help(help)
      .onHover { Hover.set(h, $0) }
      .animation(.easeOut(duration: 0.1), value: h.v)
    }
  }
}

extension AppDelegate {
  /// A click on the dots: the sheet comes down under them, and a second click sends it back up.
  func toggleDrop() {
    if let d = drop, d.shown { d.orderOut(nil); return }
    // The same click can reach the app twice: once as a click outside the sheet, which closes it, and then as
    // the click on the dots. The second must not open it again.
    if let d = drop, Date().timeIntervalSince(d.closedAt) < 0.35 { return }
    // The quick look and the sheet are two looks at the same thing. One at a time.
    if window.showing { summoned = false; before = nil; window.orderOut(nil) }
    let d = drop ?? makeDrop()
    sizeDrop(list: nil)
    d.show()
    Feel.play(.step)
  }

  /// Made and drawn ahead of the first click, so that click has nothing to build.
  func warmDrop() {
    guard drop == nil, Settings.isSetUp, statusItem != nil else { return }
    let d = makeDrop()
    sizeDrop(list: nil)
    d.warm()
  }

  private func makeDrop() -> DropWindow {
    let d = DropWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 420), styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
    d.isOpaque = false
    d.backgroundColor = .clear
    d.hasShadow = true
    d.level = .statusBar
    d.isReleasedWhenClosed = false
    d.isFloatingPanel = true
    d.hidesOnDeactivate = false
    d.animationBehavior = .none
    d.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    let v = NSHostingView(rootView: AnyView(DropRoot(prs: prs, nav: prs.nav)))
    v.sizingOptions = []
    v.wantsLayer = true
    d.contentView = v
    drop = d
    return d
  }

  /// The sheet is as tall as what is in it, up to most of the screen. Like a menu, it hangs from the menu bar
  /// with its left edge under the dots and opens to the right, unless the screen ends first.
  func sizeDrop(list: CGFloat?) {
    if let list, list > 0 { dropList = list }
    guard let d = drop,
          let b = statusItem?.button, let bw = b.window, let screen = bw.screen ?? NSScreen.main else { return }
    let at = bw.convertToScreen(b.convert(b.bounds, to: nil)), v = screen.visibleFrame
    let reading = prs.nav.opened != nil || prs.nav.clash != nil
    let most = min(v.height * (reading ? 0.82 : 0.75), z(reading ? 780 : 700))
    let want = reading ? most : DropRoot.bar + (dropList > 0 ? dropList + z(10) : z(240)) + DropRoot.commandsHeight
    let size = NSSize(width: min(z(reading ? 580 : 460), v.width - 16), height: min(max(want, z(260)), most))
    let f = NSRect(x: min(max(at.minX, v.minX + 8), v.maxX - size.width - 8), y: v.maxY - size.height - 3, width: size.width, height: size.height)
    if abs(f.height - d.frame.height) > 1 || abs(f.width - d.frame.width) > 1 || abs(f.minX - d.frame.minX) > 1 || abs(f.maxY - d.frame.maxY) > 1 {
      d.setFrame(f, display: true, animate: d.shown)
      d.invalidateShadow()
    }
  }
}
