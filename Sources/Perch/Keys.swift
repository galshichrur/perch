// The keyboard. One list of every shortcut feeds the Shortcuts tab in Settings, and holding Command alone for a
// moment puts each one on the screen, beside the thing it opens. Nothing here fades: keys are pressed many
// times a day, so their answer is instant.
import AppKit
import SwiftUI

/// Every shortcut, in the groups the Shortcuts tab shows.
enum Keys {
  struct Item: Identifiable { let keys: String; let title: String; var id: String { keys + title } }
  struct Group: Identifiable { let title: String; let note: String; let items: [Item]; var id: String { title } }

  static var all: [Group] {
    [
      Group(title: "Move around", note: "Hold ⌘ to see them on the screen", items: [
        Item(keys: "⌘1", title: "Finish line"),
        Item(keys: "⌘2", title: "My PRs"),
        Item(keys: "⌘3", title: "Review"),
        Item(keys: "⌘4", title: "Team"),
      ] + (T3.installed || demo ? [Item(keys: "⌘5", title: "Agents")] : []) + [
        Item(keys: "⌥⌘1 to 9", title: "Show one repository"),
        Item(keys: "⌥⌘0", title: "Show every repository"),
        Item(keys: "⌘[  or  Esc", title: "Back"),
      ]),
      Group(title: "The app", note: "", items: [
        Item(keys: "⌘R", title: "Refresh"),
        Item(keys: "⌘,", title: "Settings"),
        Item(keys: "⌘/", title: "These shortcuts"),
        Item(keys: "⌘+  ⌘-  ⌘0", title: "Bigger, smaller, actual size"),
      ]),
      Group(title: "On a pull request", note: "The letters work while no text box has the keys", items: [
        Item(keys: "⌘O", title: "Open in your app"),
        Item(keys: "C", title: "Conversation"),
        Item(keys: "F", title: "Files changed"),
        Item(keys: "R", title: "Review it"),
        Item(keys: "J  K", title: "Next file, previous file"),
        Item(keys: "N  P", title: "Next change, previous change"),
        Item(keys: "V", title: "Mark the file viewed"),
        Item(keys: "X", title: "Fold or open the file"),
        Item(keys: "U", title: "Side by side, or one column"),
        Item(keys: "S", title: "Only what changed since your last look"),
        Item(keys: "⌘P  or  T", title: "Find a file"),
        Item(keys: "⌘↩", title: "Send a comment or a review"),
      ]),
      Group(title: "Anywhere on the Mac", note: "", items: [
        Item(keys: "⌥Space  or  ⌃⌥P", title: "Open Perch"),
      ]),
    ]
  }

  /// The number keys by key code, so Option does not turn them into other letters.
  static let digits: [UInt16: Int] = [29: 0, 18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]
}

/// Whether Command is held alone long enough to show the shortcuts on the screen.
@MainActor
final class KeyHints: ObservableObject {
  static let shared = KeyHints()
  @Published private(set) var showing = CommandLine.arguments.contains("--hints")
  private var pending: DispatchWorkItem?

  /// Watches the modifier keys of the app's own windows. Any other key, or any other modifier, hides the hints.
  func start() {
    NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .leftMouseDown]) { [weak self] e in
      self?.saw(e)
      return e
    }
    NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.hide() }
    }
  }

  private func saw(_ e: NSEvent) {
    guard e.type == .flagsChanged, e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function]) == .command else {
      // A click while the hints show still lands: only a key or another modifier ends the look.
      if e.type != .leftMouseDown { hide() }
      return
    }
    pending?.cancel()
    let w = DispatchWorkItem { [weak self] in self?.showing = true }
    pending = w
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: w)
  }

  private func hide() {
    pending?.cancel(); pending = nil
    if showing { showing = false }
  }
}

/// A shortcut drawn as a small key, the way it shows while Command is held.
struct KeyCap: View {
  let keys: String
  var body: some View {
    Text(keys).font(.system(size: Zoom.s * 11, weight: .semibold, design: .rounded)).monospacedDigit()
      .foregroundStyle(Color(nsColor: .windowBackgroundColor))
      .padding(.horizontal, z(6)).frame(minWidth: z(22), minHeight: z(19))
      .background(RoundedRectangle(cornerRadius: z(5), style: .continuous).fill(Color.primary.opacity(0.82)))
      .fixedSize()
  }
}

extension View {
  /// Puts the shortcut over this view while Command is held. Instant, no fade.
  func keyHint(_ keys: String?, _ alignment: Alignment = .center) -> some View {
    modifier(KeyHintOverlay(keys: keys, alignment: alignment))
  }
}

private struct KeyHintOverlay: ViewModifier {
  let keys: String?
  let alignment: Alignment
  @ObservedObject private var hints = KeyHints.shared
  func body(content: Content) -> some View {
    content.overlay(alignment: alignment) {
      if hints.showing, let keys { KeyCap(keys: keys).allowsHitTesting(false).transaction { $0.animation = nil } }
    }
  }
}

/// The Shortcuts tab in Settings: every key, in groups, each as it is pressed.
struct ShortcutsBody: View {
  var body: some View {
    VStack(alignment: .leading, spacing: z(22)) {
      ForEach(Keys.all) { g in
        VStack(alignment: .leading, spacing: z(8)) {
          HStack(alignment: .firstTextBaseline, spacing: z(8)) {
            Text(g.title).font(.system(size: Zoom.s * 14, weight: .medium))
            if !g.note.isEmpty { Image(systemName: "info.circle").font(.system(size: Zoom.s * 12.5)).foregroundStyle(.tertiary).help(g.note) }
          }
          .padding(.horizontal, z(4))
          VStack(spacing: 0) {
            ForEach(Array(g.items.enumerated()), id: \.element.id) { i, item in
              if i > 0 { Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 1).padding(.leading, z(14)) }
              HStack {
                Text(item.title).font(.system(size: Zoom.s * 13.5))
                Spacer(minLength: z(12))
                HStack(spacing: z(4)) {
                  ForEach(item.keys.components(separatedBy: "  "), id: \.self) { part in
                    if part == "or" { Text("or").font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary) }
                    else { Key(text: part) }
                  }
                }
              }
              .padding(.horizontal, z(14)).frame(minHeight: z(40))
            }
          }
          .background(RoundedRectangle(cornerRadius: z(12), style: .continuous).fill(Tone.card))
          .overlay(RoundedRectangle(cornerRadius: z(12), style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 1))
        }
      }
    }
  }

  /// One key as printed on the keyboard: light, with a soft edge, unlike the dark cap that shows while ⌘ is held.
  private struct Key: View {
    let text: String
    var body: some View {
      Text(text).font(.system(size: Zoom.s * 12, weight: .medium, design: .rounded)).monospacedDigit()
        .padding(.horizontal, z(7)).frame(minWidth: z(24), minHeight: z(22))
        .background(RoundedRectangle(cornerRadius: z(6), style: .continuous).fill(Color.primary.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: z(6), style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
    }
  }
}

extension PRStore {
  /// Opens one of the pages at the left. The sidebar and the keys both come here, so they never differ.
  func show(_ side: Side) {
    if nav.side != side { Feel.play(.step) }
    if side == .team { openTeam() }
    // Moving between pages is done many times a day, so it is instant: no fade, no slide.
    nav.settings = false; nav.opened = nil; nav.clash = nil; nav.side = side
  }

  /// One step back: out of Settings, the conflicts page or a pull request. False when there is nowhere to go.
  func back() -> Bool {
    if nav.settings { nav.settings = false } else if nav.clash != nil { nav.clash = nil } else if nav.opened != nil { nav.opened = nil } else { return false }
    return true
  }
}
