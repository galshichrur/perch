import AppKit
import SwiftUI

// The command line tools ship no plugin for the State macro, so small view state lives in a box.
final class Box<T>: ObservableObject {
  @Published var v: T
  init(_ v: T) { self.v = v }
}

/// When the self-test runs, links are written here instead of opened.
nonisolated(unsafe) var selfTestLog: [String]? = nil

/// Opens a link in the default browser and brings the browser to the front.
func openLink(_ link: String) {
  guard let url = URL(string: link) else { return }
  if selfTestLog != nil { selfTestLog!.append(link); return }
  NSWorkspace.shared.open(url)
}

/// Words that may hold markdown [links](url). A pressed link goes to the browser through openLink.
struct Linked: View {
  let words: String
  init(_ words: String) { self.words = words }
  /// Links drawn in the accent color and underlined, so they read as something to press.
  private var text: AttributedString {
    var a = (try? AttributedString(markdown: words, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(words)
    for r in a.runs.filter({ $0.link != nil }).map(\.range) {
      a[r].underlineStyle = .single
      a[r].foregroundColor = .accentColor
    }
    return a
  }
  var body: some View {
    Text(text).environment(\.openURL, OpenURLAction { url in openLink(url.absoluteString); return .handled })
  }
}

/// A small round button. Quiet until the pointer is on it.
struct IconButton: View {
  let icon: String
  let help: String
  var tint: Color = .primary
  var filled = false
  let action: () -> Void
  @StateObject private var h = Box(false)

  var body: some View {
    Button(action: action) {
      Image(systemName: icon)
        .font(.system(size: Zoom.s * 10.5, weight: .bold))
        .foregroundStyle(filled ? Color.white : Color.primary.opacity(0.75))
        .frame(width: z(24), height: z(24))
        .glass(Circle(), tint: filled ? .accentColor : nil, plain: filled ? Color.accentColor.opacity(h.v ? 0.3 : 0.2) : Color.primary.opacity(h.v ? 0.2 : 0.12))
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .help(help)
    .onHover { Hover.set(h, $0) }
  }
}

/// `--plain` draws every pane and button without the system glass. Glass does not draw off screen, so
/// pictures of the window taken without a screen use this.
let plainMode = CommandLine.arguments.contains("--plain")
/// `--light` and `--dark` draw a picture or a test in that look, whatever the Mac is set to.
let lightTest = CommandLine.arguments.contains("--light")

/// The few colors that are not the same thing in the light look and the dark one. Everything else is the
/// system's own primary and secondary, which follow the Mac by themselves.
enum Tone {
  static func of(dark: NSColor, light: NSColor) -> NSColor {
    NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light }
  }
  /// The app's sheet: nearly black, or a soft paper grey that white cards stand on.
  static let desk = of(dark: NSColor(white: 0.115, alpha: 1), light: NSColor(white: 0.955, alpha: 1))
  /// A card. On dark it is a little lighter than what is under it. On light it is white.
  static let card = Color(nsColor: of(dark: NSColor(white: 1, alpha: 0.05), light: NSColor(white: 1, alpha: 0.86)))
  /// An opaque elevated floating surface (e.g. review composer) so scrolling content never bleeds through.
  static let sheet = Color(nsColor: of(dark: NSColor(white: 0.165, alpha: 0.98), light: NSColor(white: 0.99, alpha: 0.98)))
  /// A sunk box inside a card: code, a quote, a diff line.
  static let well = Color(nsColor: of(dark: NSColor(white: 0, alpha: 0.18), light: NSColor(white: 0, alpha: 0.045)))
}

extension View {
  /// A flat button: one quiet fill, or its color when it has one, and a little more light under the pointer.
  /// Buttons are not glass. There are dozens of them in a list that scrolls, and glass on each one cost more
  /// than everything else the window draws.
  @ViewBuilder func glass<S: Shape>(_ shape: S, tint: Color? = nil, plain: Color, on: Bool = true) -> some View {
    if on { modifier(FlatButton(shape: shape, tint: tint, plain: plain)) } else { self }
  }
}

private struct FlatButton<S: Shape>: ViewModifier {
  let shape: S
  let tint: Color?
  let plain: Color
  @StateObject private var h = Box(false)
  @Environment(\.isEnabled) private var enabled
  @Environment(\.colorScheme) private var scheme

  func body(content: Content) -> some View {
    content
      // A button that is off is drawn faded by the system. On a light sheet its color needs all its strength,
      // or the white words on it are lost.
      .background(shape.fill(tint?.opacity(enabled || scheme == .dark ? 0.82 : 1) ?? plain))
      .overlay(shape.fill((tint == nil ? Color.primary : Color.white).opacity(h.v && enabled ? (tint == nil ? 0.07 : 0.12) : 0)).allowsHitTesting(false))
      .animation(.easeOut(duration: 0.12), value: h.v)
      .onHover { Hover.set(h, $0) }
  }
}

/// How big the main window draws everything: text, buttons, gaps. Command-plus and Command-minus change it,
/// and so does Settings. Every size in the window's views goes through `z`.
@MainActor
enum Zoom {
  nonisolated static let steps: [CGFloat] = [0.8, 0.9, 1, 1.1, 1.2, 1.35, 1.5]
  /// The size the user asked for. What is drawn is this, or less on a screen too small to hold the app at it.
  nonisolated(unsafe) private static var wanted: CGFloat = {
    // `--zoom <factor>` draws the window at that size, for pictures taken without a screen.
    let args = CommandLine.arguments
    let v = args.firstIndex(of: "--zoom").flatMap { args.count > $0 + 1 ? Double(args[$0 + 1]) : nil } ?? UserDefaults.standard.double(forKey: "zoom")
    return v > 0 ? min(max(v, steps.first!), steps.last!) : 1
  }()
  /// The biggest size at which the smallest app window still fits the screen. Past it the window could not
  /// hold its own page, in full screen too, and the page was cut off at both edges.
  nonisolated(unsafe) private(set) static var most: CGFloat = steps.last!
  nonisolated(unsafe) private(set) static var s: CGFloat = wanted
  /// The smallest app window at 100%.
  nonisolated static let desk = CGSize(width: 1080, height: 560)
  static var percent: Int { Int((s * 100).rounded()) }
  static var canGrow: Bool { s < most - 0.001 }
  static var canShrink: Bool { s > steps.first! + 0.001 }

  /// The screen the app is on, or a new one: take the limit again. True when the size drawn changed.
  @discardableResult static func fit(_ screen: CGSize) -> Bool {
    most = steps.last { desk.width * $0 <= screen.width && desk.height * $0 <= screen.height } ?? steps.first!
    let v = min(wanted, most)
    guard abs(v - s) > 0.001 else { return false }
    s = v
    return true
  }

  static func set(_ v: CGFloat) {
    let v = min(max(v, steps.first!), most)
    guard abs(v - s) > 0.001 else { return }
    s = v
    wanted = v
    UserDefaults.standard.set(Double(v), forKey: "zoom")
    Feel.play(.step)
    NotificationCenter.default.post(name: .zoomChanged, object: nil)
  }
  static func grow() { set(steps.first { $0 > s + 0.001 } ?? s) }
  static func shrink() { set(steps.last { $0 < s - 0.001 } ?? s) }
  static func reset() { set(1) }
}

/// What the pointer is over. SwiftUI tells a view that the pointer came, and does not always tell it that the
/// pointer left: not when the view is covered or hidden under it, not when its window turns clear, and not
/// always after a click that changes the page. A row that was never told stayed lit, and so did the next one.
/// So one place keeps the lit row and the lit control: lighting one puts the last one out, and anything that
/// takes the page from under the pointer puts both out.
@MainActor
enum Hover {
  private static weak var row: Box<Bool>?
  private static weak var control: Box<Bool>?

  static func set(_ box: Box<Bool>, _ on: Bool, row isRow: Bool = false) {
    if on {
      let last = isRow ? row : control
      if let last, last !== box, last.v { last.v = false }
      if isRow { row = box } else { control = box }
    }
    if box.v != on { box.v = on }
  }

  /// The page under the pointer changed or went away.
  static func clear() {
    if let r = row, r.v { r.v = false }
    if let c = control, c.v { c.v = false }
    row = nil; control = nil
  }
}

extension Notification.Name { static let zoomChanged = Notification.Name("perch.zoomChanged") }

/// A size in the main window at the chosen zoom.
func z(_ v: CGFloat) -> CGFloat { v * Zoom.s }

/// Empty title bar space that drags the window, the way a real title bar does. A double-click does what
/// System Settings says a double-click on a title bar does.
struct WindowDragArea: NSViewRepresentable {
  final class DragView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with e: NSEvent) {
      guard let w = window else { return }
      if e.clickCount == 2 {
        switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
        case "Minimize": w.performMiniaturize(nil)
        case "None": break
        default: w.performZoom(nil)
        }
      } else {
        w.performDrag(with: e)
      }
    }
  }
  func makeNSView(context: Context) -> DragView { DragView() }
  func updateNSView(_ v: DragView, context: Context) {}
}

extension View {
  /// The pane under a group of rows: flat, one quiet fill and a hairline, the same for every group. Only a
  /// pane that floats over other things (a notice on the desktop, the bar over a picture) asks for glass.
  @ViewBuilder func plate<S: Shape>(_ shape: S, tint: Color? = nil, glass floats: Bool = false) -> some View {
    if #available(macOS 26.0, *), floats && !plainMode {
      self.background { shape.fill(.clear).glassEffect(tint.map { SwiftUI.Glass.regular.tint($0.opacity(0.09)) } ?? SwiftUI.Glass.regular, in: shape) }
    } else {
      self.background(shape.fill(Tone.card)).overlay(shape.stroke(Color.primary.opacity(0.06), lineWidth: 1).allowsHitTesting(false))
    }
  }
}

/// The window's glass. Follows the window, so it costs nothing while the app is not in front.
struct WindowGlass: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let v = NSVisualEffectView()
    if plainMode { v.wantsLayer = true; v.layer?.backgroundColor = NSColor(white: lightTest ? 0.93 : 0.155, alpha: 1).cgColor; v.state = .inactive; v.material = .windowBackground }
    v.material = .underWindowBackground; v.blendingMode = .behindWindow
    // Always the same look: switching to the app must not repaint the whole window in another material.
    v.state = .active
    return v
  }
  func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// One card: a rounded box that holds a group of rows.
struct Card<Content: View>: View {
  var tint: Color? = nil
  var flat = false  // the quick look: no box, the rows lie on the panel itself
  @ViewBuilder var content: Content
  @ViewBuilder var body: some View {
    if flat {
      VStack(spacing: z(0)) { content }
    } else {
      VStack(spacing: z(0)) { content }
        .padding(z(4))
        .plate(RoundedRectangle(cornerRadius: z(16), style: .continuous), tint: tint)
    }
  }
}

/// The quick look's sheet: a dark, dense glass with a hairline around it, so it reads as a panel that popped
/// up over the work and not as one more window.
struct PeekGlass: View {
  var menu = false  // under the menu bar: the system's own menu material, so it reads as a menu
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    ZStack {
      PeekBlur(menu: menu)
      // The app's own sheet color, thin enough that what is behind the panel shows through.
      if !menu { Color(nsColor: Tone.desk).opacity(scheme == .dark ? 0.45 : 0.4) }
    }
  }
}

private struct PeekBlur: NSViewRepresentable {
  var menu = false
  func makeNSView(context: Context) -> NSVisualEffectView {
    let v = NSVisualEffectView()
    if plainMode { v.wantsLayer = true; v.layer?.backgroundColor = NSColor(white: lightTest ? 0.96 : 0.09, alpha: 1).cgColor; v.state = .inactive; return v }
    v.material = menu ? .menu : .hudWindow; v.blendingMode = .behindWindow; v.state = .active
    return v
  }
  func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// A window whose own frame is clear, for content that draws its own rounded shape. Esc closes it.
final class RoundPanel: NSWindow {
  override func cancelOperation(_ sender: Any?) { close() }
}

/// The Settings window. Esc closes it, as Cancel does.
final class SettingsWindow: NSWindow {
  override func cancelOperation(_ sender: Any?) { close() }
}
