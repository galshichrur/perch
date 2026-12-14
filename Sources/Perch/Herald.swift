// News about a pull request, shown on the screen while you are doing something else: a small glass pill
// drops in under the menu bar with the state's color and icon, the pull request's picture and its number.
// An approval also throws a little confetti and plays a soft sound. A click brings the app up on that pull request.
import AppKit
import QuartzCore
import SwiftUI

@MainActor
enum Herald {
  struct Notice {
    let id: Int
    let status: Status
    let image: NSImage?
    var tint: Color? = nil   // news for a reviewer has its own color and icon
    var icon: String? = nil
    var words: String? = nil  // said in place of the number, for news that is more than a state
    var party = false         // a merge: the little burst and a sound, whatever the color
    var opensReviews = false

    static func reviews(_ requests: [PR], thumbnails: [Int: NSImage]) -> Notice? {
      guard let first = requests.first, let ask = first.ask else { return nil }
      let batch = requests.count > 1
      return Notice(id: first.id, status: .unreviewed, image: batch ? nil : thumbnails[first.id],
                    tint: ask.color, icon: ask.icon, words: batch ? "\(requests.count) reviews" : nil, opensReviews: batch)
    }
  }

  enum Presentation<Panel: AnyObject> {
    case idle, visible(Panel), dismissing(Panel)

    var panel: Panel? {
      switch self {
      case .idle: return nil
      case .visible(let current), .dismissing(let current): return current
      }
    }

    mutating func show(_ candidate: Panel) -> Bool {
      guard case .idle = self else { return false }
      self = .visible(candidate)
      return true
    }

    mutating func dismiss(_ candidate: Panel) -> Bool {
      guard case .visible(let current) = self, current === candidate else { return false }
      self = .dismissing(candidate)
      return true
    }

    mutating func closed(_ candidate: Panel) -> Bool {
      guard case .dismissing(let current) = self, current === candidate else { return false }
      self = .idle
      return true
    }
  }

  static var onOpen: ((Notice) -> Void)?
  static var isOn: Bool {
    get { !UserDefaults.standard.bool(forKey: "noticesOff") }
    set {
      UserDefaults.standard.set(!newValue, forKey: "noticesOff")
      if !newValue {
        queue.removeAll()
        if let panel { dismiss(panel) }
      }
    }
  }
  private static var presentation = Presentation<NSPanel>.idle
  static var panel: NSPanel? { presentation.panel }
  private static var queue: [Notice] = []

  static func post(_ n: Notice) {
    guard isOn else { return }
    queue.append(n)
    next()
  }

  private static func next() {
    guard isOn, panel == nil, !queue.isEmpty, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
    let size = NSSize(width: 460, height: 230)
    let f = screen.visibleFrame
    let p = NSPanel(contentRect: NSRect(x: f.midX - size.width / 2, y: f.maxY - size.height, width: size.width, height: size.height),
                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
    p.level = .statusBar; p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false
    p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    guard presentation.show(p) else { return }
    let notice = queue.removeFirst()
    let host = NSHostingView(rootView: HeraldView(notice: notice, open: { [weak p] in
      guard let p, dismiss(p) else { return }
      onOpen?(notice)
    }, close: { [weak p] in if let p { dismiss(p) } }))
    host.wantsLayer = true
    p.contentView = host
    p.orderFrontRegardless()
    if notice.status == .approved || notice.party {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { burst(in: host, at: CGPoint(x: size.width / 2, y: size.height - 46)) }
    }
    // A merge plays this on top of its own sound: the two together are the party.
    Feel.play(notice.status == .approved ? .approved : notice.status == .blocked ? .blocked : notice.tint != nil ? .asked : .news)
    DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak p] in if let p { dismiss(p) } }
  }

  @discardableResult private static func dismiss(_ target: NSPanel) -> Bool {
    guard presentation.dismiss(target) else { return false }
    NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; target.animator().alphaValue = 0 }, completionHandler: {
      Task { @MainActor in
        target.close()
        if presentation.closed(target) { next() }
      }
    })
    return true
  }

  /// A short burst of confetti out of the pill.
  private static func burst(in view: NSView, at point: CGPoint) {
    let e = CAEmitterLayer()
    e.emitterPosition = point
    e.emitterShape = .point
    e.beginTime = CACurrentMediaTime()
    let colors: [NSColor] = [.systemGreen, .systemMint, .systemYellow, .white, .systemTeal]
    e.emitterCells = colors.enumerated().map { i, c in
      let cell = CAEmitterCell()
      let size = i % 2 == 0 ? CGSize(width: 9, height: 5) : CGSize(width: 6, height: 6)
      let img = NSImage(size: size, flipped: false) { r in
        c.setFill()
        (i % 2 == 0 ? NSBezierPath(roundedRect: r, xRadius: 1.5, yRadius: 1.5) : NSBezierPath(ovalIn: r)).fill()
        return true
      }
      cell.contents = img.cgImage(forProposedRect: nil, context: nil, hints: nil)
      cell.birthRate = 60
      cell.lifetime = 2.2
      cell.velocity = 210; cell.velocityRange = 110
      cell.emissionRange = .pi * 2
      cell.yAcceleration = -330
      cell.spin = 4; cell.spinRange = 8
      cell.scaleRange = 0.4
      cell.alphaSpeed = -0.5
      return cell
    }
    view.layer?.addSublayer(e)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { e.birthRate = 0 }
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { e.removeFromSuperlayer() }
  }
}

struct HeraldView: View {
  let notice: Herald.Notice
  let open: () -> Void
  let close: () -> Void
  @StateObject private var shown = Box(false)
  @StateObject private var ring = Box(false)
  @StateObject private var hover = Box(false)

  var body: some View {
    let color = notice.tint ?? notice.status.color
    VStack {
      HStack(spacing: 12) {
        ZStack {
          // Rings that leave the icon, like a drop in water.
          ForEach(0..<2, id: \.self) { i in
            Circle().strokeBorder(color, lineWidth: 2)
              .scaleEffect(ring.v ? 2.3 : 1).opacity(ring.v ? 0 : 0.7)
              .animation(.easeOut(duration: 1.5).repeatCount(notice.status == .approved ? 4 : 2, autoreverses: false).delay(Double(i) * 0.45), value: ring.v)
          }
          Circle().fill(color.gradient)
          Image(systemName: notice.icon ?? notice.status.icon).font(.system(size: 17, weight: .heavy))
            .foregroundStyle(notice.status == .waiting ? Color.black.opacity(0.8) : .white)
            .scaleEffect(shown.v ? 1 : 0.3)
        }
        .frame(width: 40, height: 40)
        if let img = notice.image {
          Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
            .frame(width: 78, height: 48, alignment: .top).clipped()
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(color, lineWidth: 1.5))
        }
        Text(notice.words ?? (Repos.many ? Repos.short(Repos.repo(of: notice.id)) + " " : "") + "#\(String(Repos.number(of: notice.id)))").font(.system(size: 17, weight: .bold, design: .rounded).monospacedDigit()).foregroundStyle(.white)
          .padding(.trailing, 6)
      }
      .padding(.vertical, 10).padding(.leading, 12).padding(.trailing, 14)
      .plate(Capsule(), tint: color, glass: true)
      .shadow(color: color.opacity(0.45), radius: hover.v ? 26 : 18, y: 6)
      .scaleEffect(hover.v ? 1.04 : 1)
      .contentShape(Capsule())
      .onHover { Hover.set(hover, $0) }
      .onTapGesture(perform: open)
      .offset(y: shown.v ? 14 : -90)
      .opacity(shown.v ? 1 : 0)
      .animation(.spring(response: 0.5, dampingFraction: 0.62), value: shown.v)
      .animation(.easeOut(duration: 0.15), value: hover.v)
      .help(notice.opensReviews ? "Click to open reviews" : "Click to open the pull request")
      Spacer()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .environment(\.colorScheme, .dark)
    .onAppear { shown.v = true; ring.v = true }
  }
}

/// Marks a row whose pull request has news nobody looked at yet: a soft breathing light in the state's color.
struct FreshGlow: View {
  let color: Color
  var body: some View {
    Breath(color: NSColor(color), radius: 8, low: 0.45).allowsHitTesting(false)
  }
}

/// A shape that breathes: its light goes up and down, for as long as it shows. The system's own layer animation
/// does it, on the graphics chip. A SwiftUI animation that repeats forever works the app's main thread on every
/// frame, which cost about a third of a processor core while a row with news was on screen.
struct Breath: NSViewRepresentable {
  let color: NSColor
  var radius: CGFloat = 8
  var low: Float = 0.45
  var filled = true

  func makeNSView(context: Context) -> NSView {
    let v = NSView()
    v.wantsLayer = true
    paint(v)
    return v
  }
  func updateNSView(_ v: NSView, context: Context) { paint(v) }

  private func paint(_ v: NSView) {
    guard let l = v.layer else { return }
    l.cornerRadius = radius; l.cornerCurve = .continuous
    l.backgroundColor = color.withAlphaComponent(filled ? 0.24 : 1).cgColor
    l.borderColor = filled ? color.withAlphaComponent(0.9).cgColor : nil
    l.borderWidth = filled ? 1.5 : 0
    if l.animation(forKey: "breath") == nil {
      let a = CABasicAnimation(keyPath: "opacity")
      a.fromValue = 1; a.toValue = low
      a.duration = 1.1; a.autoreverses = true; a.repeatCount = .infinity
      a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
      l.add(a, forKey: "breath")
    }
  }
}
