// High-performance pure AppKit virtualized PR list (`NSScrollView` + `NSTableView` + custom-drawn cell reuse).
// Replaces SwiftUI `LazyVStack` / `VStack` in Desk and Quick Look lists so 200+ PR lists launch instantly and
// scroll at locked 120+ fps (< 2 ms/frame) with only ~14 live `NSTableCellView` instances in memory.
import AppKit
import CoreText
import SwiftUI

/// Flattened, equatable row descriptors fed to `PRTableView`.
enum PRTableEntry: Equatable {
  struct RepoHeadData: Equatable {
    let id: String
    let title: String
    let count: Int
    let open: Bool
    let solo: Bool
    let dots: [Color]
    let checking: [Bool]
    let key: String
  }

  struct GroupHeadData: Equatable {
    let id: String
    let group: [PR]
    let padTop: Bool
    let sharedChats: [Chat]
    let openTarget: OpenTarget
    let openApp: OpenApp?
    let wholeReady: Bool
    let partCount: Int
    let mergeStep: String?
    let mergeBusy: Bool
    let mergeUndo: Bool
    let anyMerged: Bool
  }

  struct RowData: Equatable {
    let pr: PR
    let first: Bool
    let last: Bool
    let thumb: NSImage?
    let merging: MergeStep?
    let merged: Bool
    let sent: Bool
    let fresh: Bool
    let chats: [Chat]
    let flag: String?
    let oneWay: Bool
    let waiting: Int
    let minute: Int
    let openTarget: OpenTarget
    let openApp: OpenApp?

    static func == (a: RowData, b: RowData) -> Bool {
      a.pr == b.pr && a.first == b.first && a.last == b.last && a.thumb === b.thumb && a.merging == b.merging
        && a.merged == b.merged && a.sent == b.sent && a.fresh == b.fresh && a.chats == b.chats
        && a.flag == b.flag && a.oneWay == b.oneWay && a.waiting == b.waiting && a.minute == b.minute
        && a.openTarget == b.openTarget && a.openApp == b.openApp
    }
  }

  case repoHead(RepoHeadData)
  case groupHead(GroupHeadData)
  case prRow(RowData)
  case closedHead(open: Bool, total: Int, loading: Bool)
  case closedRow(ClosedPR)
  case closedMore
  case closedEmpty

  var structuralID: String {
    switch self {
    case .repoHead(let d): return "rh:\(d.id):\(d.open)"
    case .groupHead(let d): return "gh:\(d.id):\(d.padTop)"
    case .prRow(let d): return "pr:\(d.pr.id)"
    case .closedHead(let o, _, _): return "ch:\(o)"
    case .closedRow(let c): return "cr:\(c.id)"
    case .closedMore: return "cm"
    case .closedEmpty: return "ce"
    }
  }

  func height(roomy: Bool) -> CGFloat {
    switch self {
    case .repoHead: return z(32) + z(roomy ? 8 : 4)
    case .groupHead(let d): return z(roomy ? 32 : 28) + (d.padTop ? z(roomy ? 18 : 8) : 0)
    case .prRow: return z(roomy ? 46 : 60)
    case .closedHead: return z(32) + z(roomy ? 18 : 8)
    case .closedRow: return z(34)
    case .closedMore: return z(38)
    case .closedEmpty: return z(44)
    }
  }
}

/// Cached fonts and SF Symbol images per zoom scale to avoid per-draw allocations.
@MainActor
private final class PRListStyleCache {
  let s: CGFloat
  let titleRoomy: NSFont
  let titleQuick: NSFont
  let numRoomy: NSFont
  let metaQuick: NSFont
  let timeQuick: NSFont
  let facts: NSFont
  let action: NSFont
  let groupRoomy: NSFont
  let groupQuick: NSFont
  let chip: NSFont
  let chipCount: NSFont
  let repoTitle: NSFont
  let repoCount: NSFont
  let badge: NSFont
  let faceInitial: NSFont
  let merged: NSFont
  let closedTitle: NSFont

  private var symbols: [String: NSImage] = [:]
  private var ellipsis: [String: CTLine] = [:]

  func ellipsisToken(font: NSFont, color: NSColor) -> CTLine {
    let key = "\(font.fontName)|\(Int((font.pointSize * 10).rounded()))|\(color.hash)"
    if let hit = ellipsis[key] { return hit }
    let attr = NSAttributedString(string: "…", attributes: [.font: font, .foregroundColor: color])
    let line = CTLineCreateWithAttributedString(attr)
    if ellipsis.count > 64 { ellipsis.removeAll(keepingCapacity: true) }
    ellipsis[key] = line
    return line
  }

  private static var cached: PRListStyleCache?
  static var current: PRListStyleCache {
    if let c = cached, c.s == Zoom.s { return c }
    let c = PRListStyleCache(s: Zoom.s)
    cached = c
    return c
  }

  private static func rounded(_ size: CGFloat, weight: NSFont.Weight, monoDigits: Bool = false) -> NSFont {
    let base = monoDigits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
    return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
  }

  init(s: CGFloat) {
    self.s = s
    titleRoomy = .systemFont(ofSize: s * 14, weight: .medium)
    titleQuick = .systemFont(ofSize: s * 15, weight: .semibold)
    numRoomy = Self.rounded(s * 12, weight: .medium, monoDigits: true)
    metaQuick = .systemFont(ofSize: s * 12.5, weight: .regular)
    timeQuick = Self.rounded(s * 12.5, weight: .regular, monoDigits: true)
    facts = Self.rounded(s * 11, weight: .medium, monoDigits: true)
    action = .systemFont(ofSize: s * 11.5, weight: .semibold)
    groupRoomy = .systemFont(ofSize: s * 12.5, weight: .semibold)
    groupQuick = .systemFont(ofSize: s * 12, weight: .semibold)
    chip = .systemFont(ofSize: s * 11, weight: .medium)
    chipCount = Self.rounded(s * 11.5, weight: .medium, monoDigits: true)
    repoTitle = .systemFont(ofSize: s * 14, weight: .semibold)
    repoCount = Self.rounded(s * 12, weight: .medium, monoDigits: true)
    badge = Self.rounded(s * 8.5, weight: .bold, monoDigits: true)
    faceInitial = Self.rounded(s * 8.5, weight: .bold)
    merged = .systemFont(ofSize: s * 12.5, weight: .semibold)
    closedTitle = .systemFont(ofSize: s * 13, weight: .medium)
  }

  func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight, tint: NSColor, tag: String = "") -> NSImage? {
    let key = "\(name)|\(Int((size * 10).rounded()))|\(Int((weight.rawValue * 100).rounded()))|\(tag.isEmpty ? String(tint.hash) : tag)"
    if let hit = symbols[key] { return hit }
    guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: size, weight: weight)) else { return nil }
    let img = NSImage(size: base.size, flipped: false) { rect in
      base.draw(in: rect)
      tint.set()
      rect.fill(using: .sourceAtop)
      return true
    }
    if symbols.count > 96 { symbols.removeAll(keepingCapacity: true) }
    symbols[key] = img
    return img
  }
}

/// Pure AppKit `NSViewRepresentable` wrapping `NSScrollView` + `NSTableView` with reused custom-drawn cells.
struct PRTableView: NSViewRepresentable {
  let entries: [PRTableEntry]
  let roomy: Bool
  let store: PRStore
  let nav: Nav
  let onMeasure: ((CGFloat) -> Void)?

  func makeCoordinator() -> Coordinator { Coordinator(store: store, nav: nav, roomy: roomy) }

  func makeNSView(context: Context) -> NSScrollView {
    let sv = NSScrollView()
    sv.drawsBackground = false
    sv.borderType = .noBorder
    sv.hasVerticalScroller = true
    sv.hasHorizontalScroller = false
    sv.scrollerStyle = .overlay
    sv.autohidesScrollers = true
    sv.automaticallyAdjustsContentInsets = false
    sv.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: z(4), right: 0)

    let tv = PRFastTableView()
    tv.autoresizingMask = [.width]
    tv.headerView = nil
    tv.backgroundColor = .clear
    tv.selectionHighlightStyle = .none
    tv.intercellSpacing = .zero
    tv.gridStyleMask = []
    tv.usesAutomaticRowHeights = false
    tv.rowSizeStyle = .custom
    tv.focusRingType = .none
    tv.style = .plain
    tv.allowsEmptySelection = true
    tv.allowsMultipleSelection = false
    tv.allowsColumnReordering = false
    tv.allowsColumnResizing = false
    tv.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle

    let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
    col.resizingMask = .autoresizingMask
    tv.addTableColumn(col)

    tv.delegate = context.coordinator
    tv.dataSource = context.coordinator
    tv.coordinator = context.coordinator
    context.coordinator.tableView = tv

    sv.documentView = tv
    return sv
  }

  func updateNSView(_ sv: NSScrollView, context: Context) {
    let c = context.coordinator
    c.store = store
    c.nav = nav
    c.update(entries: entries, roomy: roomy, zoom: Zoom.s)
    if let onMeasure {
      let total = c.totalHeight + z(4)
      if abs(c.lastReportedHeight - total) > 0.5 {
        c.lastReportedHeight = total
        DispatchQueue.main.async { onMeasure(total) }
      }
    }
  }

  @MainActor
  final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var store: PRStore
    var nav: Nav
    var roomy: Bool
    var entries: [PRTableEntry] = []
    var heights: [CGFloat] = []
    var totalHeight: CGFloat = 0
    var lastZoom: CGFloat = -1
    var lastReportedHeight: CGFloat = -1
    var hoveredRow: Int = -1
    fileprivate weak var tableView: PRFastTableView?

    init(store: PRStore, nav: Nav, roomy: Bool) {
      self.store = store
      self.nav = nav
      self.roomy = roomy
    }

    func update(entries newEntries: [PRTableEntry], roomy newRoomy: Bool, zoom: CGFloat) {
      guard let tv = tableView else { return }
      let structuralChange: Bool = {
        if self.roomy != newRoomy || self.lastZoom != zoom || self.entries.count != newEntries.count { return true }
        for i in 0..<newEntries.count {
          if self.entries[i].structuralID != newEntries[i].structuralID { return true }
        }
        return false
      }()
      let oldEntries = self.entries
      self.roomy = newRoomy
      self.lastZoom = zoom
      self.entries = newEntries

      if structuralChange {
        var hs: [CGFloat] = []
        hs.reserveCapacity(newEntries.count)
        var sum: CGFloat = 0
        for e in newEntries {
          let h = e.height(roomy: newRoomy)
          hs.append(h)
          sum += h
        }
        self.heights = hs
        self.totalHeight = sum
        if hoveredRow >= newEntries.count { hoveredRow = -1 }
        tv.reloadData()
      } else {
        // Fast surgical update: only repaint visible cells whose data actually changed.
        let vis = tv.rows(in: tv.visibleRect)
        guard vis.length > 0 else { return }
        let lo = max(0, vis.location)
        let hi = min(newEntries.count, vis.location + vis.length)
        for row in lo..<hi where oldEntries[row] != newEntries[row] {
          if let cell = tv.view(atColumn: 0, row: row, makeIfNecessary: false) as? PRTableCell {
            cell.configure(entry: newEntries[row], roomy: newRoomy, hovered: row == hoveredRow, store: store, nav: nav)
          }
        }
      }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
      row < heights.count ? heights[row] : z(46)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
      guard row < entries.count else { return nil }
      let id = NSUserInterfaceItemIdentifier("prcell")
      let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? PRTableCell) ?? {
        let v = PRTableCell()
        v.identifier = id
        return v
      }()
      cell.configure(entry: entries[row], roomy: roomy, hovered: row == hoveredRow, store: store, nav: nav)
      return cell
    }

    func setHovered(_ row: Int, pointInRow: NSPoint?) {
      guard let tv = tableView else { return }
      let clamped = (row >= 0 && row < entries.count) ? row : -1
      if clamped != hoveredRow {
        let prev = hoveredRow
        hoveredRow = clamped
        for r in [prev, clamped] where r >= 0 && r < entries.count {
          if let cell = tv.view(atColumn: 0, row: r, makeIfNecessary: false) as? PRTableCell {
            cell.setHovered(r == hoveredRow)
          }
        }
        if clamped >= 0, case .prRow(let d) = entries[clamped] {
          store.seen(d.pr.id)
          store.warm(d.pr.id, stamp: d.pr.stamp, first: true)
          tv.toolTip = d.pr.title
        } else {
          tv.toolTip = nil
        }
      }
      if clamped >= 0, let pt = pointInRow,
         let cell = tv.view(atColumn: 0, row: clamped, makeIfNecessary: false) as? PRTableCell {
        cell.pointerMoved(to: pt)
      }
    }
  }
}

/// Table view with a single shared `NSTrackingArea` (zero per-cell tracking area churn during 120fps scroll)
/// and crisp hit-testing for thumbnails (press-to-open), hover action pills, open-app buttons, and context menus.
@MainActor
private final class PRFastTableView: NSTableView {
  weak var coordinator: PRTableView.Coordinator?
  private var tracking: NSTrackingArea?
  private var pressedRow: Int = -1
  private var consumedDown = false

  override var isOpaque: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let ta = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
    addTrackingArea(ta)
    tracking = ta
  }

  private func updateHover(with event: NSEvent) {
    let p = convert(event.locationInWindow, from: nil)
    let r = row(at: p)
    if r >= 0, let cell = view(atColumn: 0, row: r, makeIfNecessary: false) {
      coordinator?.setHovered(r, pointInRow: cell.convert(p, from: self))
    } else {
      coordinator?.setHovered(-1, pointInRow: nil)
    }
  }

  override func mouseMoved(with event: NSEvent) { updateHover(with: event) }
  override func mouseEntered(with event: NSEvent) { updateHover(with: event) }
  override func mouseExited(with event: NSEvent) { coordinator?.setHovered(-1, pointInRow: nil) }

  override func mouseDown(with event: NSEvent) {
    let p = convert(event.locationInWindow, from: nil)
    let r = row(at: p)
    pressedRow = r
    consumedDown = false
    guard r >= 0, let cell = view(atColumn: 0, row: r, makeIfNecessary: false) as? PRTableCell else { return }
    let local = cell.convert(p, from: self)
    if cell.handleMouseDown(at: local, event: event) {
      consumedDown = true
    }
  }

  override func mouseUp(with event: NSEvent) {
    defer { pressedRow = -1; consumedDown = false }
    guard !consumedDown else { return }
    let p = convert(event.locationInWindow, from: nil)
    let r = row(at: p)
    guard r >= 0, r == pressedRow, let cell = view(atColumn: 0, row: r, makeIfNecessary: false) as? PRTableCell else { return }
    let local = cell.convert(p, from: self)
    cell.handleMouseUp(at: local, event: event)
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let p = convert(event.locationInWindow, from: nil)
    let r = row(at: p)
    guard r >= 0, let cell = view(atColumn: 0, row: r, makeIfNecessary: false) as? PRTableCell else { return nil }
    let local = cell.convert(p, from: self)
    return cell.contextMenu(at: local)
  }
}

/// Single custom-drawn cell handling PR rows, group headers, repo headers, and closed rows with ZERO subviews.
@MainActor
private final class PRTableCell: NSTableCellView {
  private var entry: PRTableEntry?
  private var roomy = false
  private var hovered = false
  private weak var store: PRStore?
  private weak var nav: Nav?

  // Interactive hit rects updated on draw/layout
  private var thumbRect: CGRect = .zero
  private var actionRect: CGRect = .zero
  private var openRect: CGRect = .zero
  private var stackLinkRect: CGRect = .zero
  private var mergeStackRect: CGRect = .zero
  private var sharedOpenRect: CGRect = .zero
  private var thumbWarmedURL: String?
  /// The pointer is on the open button: it draws lit. Its card opens on a press only.
  private var openHot = false

  override var isFlipped: Bool { true }
  override var isOpaque: Bool { false }
  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    needsDisplay = true
  }

  func configure(entry: PRTableEntry, roomy: Bool, hovered: Bool, store: PRStore, nav: Nav) {
    let same = (self.entry == entry && self.roomy == roomy && self.hovered == hovered)
    self.entry = entry
    self.roomy = roomy
    self.hovered = hovered
    self.store = store
    self.nav = nav
    if !same {
      thumbRect = .zero; actionRect = .zero; openRect = .zero
      stackLinkRect = .zero; mergeStackRect = .zero; sharedOpenRect = .zero
      thumbWarmedURL = nil
      if openHot { openHot = false }
      needsDisplay = true
    }
  }

  func setHovered(_ h: Bool) {
    guard hovered != h else { return }
    hovered = h
    if !h, openHot { openHot = false }
    needsDisplay = true
  }

  /// The open button under the pointer, if any: where it is and what it opens.
  private func openButton(at pt: NSPoint) -> (CGRect, OpenTarget, OpenApp)? {
    switch entry {
    case .prRow(let d): if !openRect.isEmpty, openRect.contains(pt), !d.merged, let app = d.openApp, !d.openTarget.isEmpty { return (openRect, d.openTarget, app) }
    case .groupHead(let d): if !sharedOpenRect.isEmpty, sharedOpenRect.contains(pt), let app = d.openApp, !d.openTarget.isEmpty { return (sharedOpenRect, d.openTarget, app) }
    default: break
    }
    return nil
  }

  func pointerMoved(to pt: NSPoint) {
    if openButton(at: pt) != nil {
      if !openHot { openHot = true; needsDisplay = true }
    } else if openHot {
      openHot = false; needsDisplay = true
    }
    guard case .prRow(let d) = entry, !thumbRect.isEmpty, thumbRect.contains(pt) else { return }
    let first = d.pr.videos.isEmpty ? (d.pr.media.firstIndex(of: d.pr.imageURL ?? "") ?? 0) : 0
    let u = d.pr.media.indices.contains(first) ? d.pr.media[first] : ""
    if thumbWarmedURL != u, !d.pr.media.isEmpty {
      thumbWarmedURL = u
      PhotoViewer.ready(d.pr.media, first: first)
    }
  }

  // MARK: Mouse Handling

  func handleMouseDown(at pt: NSPoint, event: NSEvent) -> Bool {
    guard let entry else { return false }
    // The open card opens on the press itself, not on the release.
    if case .prRow(let d) = entry, !openRect.isEmpty, openRect.contains(pt), !d.merged, let app = d.openApp, !d.openTarget.isEmpty {
      OpenCardPanel.shared.toggle(self, rect: openRect, target: d.openTarget, app: app)
      return true
    }
    if case .groupHead(let d) = entry, !sharedOpenRect.isEmpty, sharedOpenRect.contains(pt), let app = d.openApp, !d.openTarget.isEmpty {
      OpenCardPanel.shared.toggle(self, rect: sharedOpenRect, target: d.openTarget, app: app)
      return true
    }
    if case .prRow(let d) = entry, !thumbRect.isEmpty, thumbRect.contains(pt), let img = d.thumb {
      let first = d.pr.videos.isEmpty ? (d.pr.media.firstIndex(of: d.pr.imageURL ?? "") ?? 0) : 0
      PhotoViewer.show(d.pr.media, at: first, preview: d.pr.videos.isEmpty ? img : nil)
      return true
    }
    return false
  }

  func handleMouseUp(at pt: NSPoint, event: NSEvent) {
    guard let entry, let store else { return }
    switch entry {
    case .repoHead(let d):
      guard !d.solo, let nav else { return }
      Feel.play(.step)
      nav.folded[d.key] = d.open
    case .groupHead(let d):
      if !mergeStackRect.isEmpty, mergeStackRect.contains(pt) {
        if d.wholeReady || d.mergeBusy || d.mergeUndo {
          if !d.mergeBusy { store.mergeStack(d.group) }
        } else if d.partCount > 0, d.group[0].inStack {
          let m = NSMenu()
          let item = NSMenuItem(title: "Merge only the first \(d.partCount). The rest are pushed again and may need a new review", action: #selector(doMenuAction(_:)), keyEquivalent: "")
          item.target = self
          item.representedObject = { store.mergeStack(d.group) } as () -> Void
          m.addItem(item)
          m.popUp(positioning: nil, at: NSPoint(x: mergeStackRect.minX, y: mergeStackRect.maxY + 4), in: self)
        }
        return
      }
      if !stackLinkRect.isEmpty, stackLinkRect.contains(pt), let num = d.group[0].stackNumber {
        openLink("https://github.com/\(d.group[0].repo)/stack/\(num)")
      }
    case .prRow(let d):
      if !actionRect.isEmpty, actionRect.contains(pt), !d.merged {
        let busy = MergeLook.of(d.merging, oneWay: false).busy
        if busy { return }
        if d.pr.canMerge || (d.merging != nil && !d.pr.inStack) { store.merge(d.pr) }
        else if d.pr.conflicting, d.pr.ask == nil { store.openClash(d.pr) }
        else if let a = d.pr.ask, a.yours { store.open(d.pr.id, tab: .files) }
        return
      }
      if event.modifierFlags.contains(.command) { openLink(d.pr.url) }
      else { store.open(d.pr.id) }
    case .closedHead:
      store.closedOpen.toggle()
      if store.closedOpen { Task { await store.loadClosed() } }
    case .closedRow(let c):
      if event.modifierFlags.contains(.command) { openLink(c.url) }
      else { store.open(c.id) }
    case .closedMore:
      Task { await store.loadClosed(more: true) }
    case .closedEmpty:
      break
    }
  }

  func contextMenu(at pt: NSPoint) -> NSMenu? {
    guard let entry, let store else { return nil }
    if case .prRow(let d) = entry {
      // Right-clicking the Open app button shows the app picker menu.
      if !openRect.isEmpty, openRect.contains(pt), !d.openTarget.isEmpty {
        return openAppMenu(d.openTarget)
      }
      let pr = d.pr
      let m = NSMenu()
      func add(_ title: String, _ fn: @escaping () -> Void) {
        let item = NSMenuItem(title: title, action: #selector(doMenuAction(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = fn
        m.addItem(item)
      }
      add("Open") { store.open(pr.id) }
      if pr.ask != nil { add("Review the files") { store.open(pr.id, tab: .files) } }
      add("Open on GitHub") { openLink(pr.url) }
      for c in d.chats.prefix(4) { add("Open the chat: \(c.title)") { T3.open(c) } }
      add("Copy link") {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(pr.url, forType: .string)
        Feel.play(.copied)
      }
      m.addItem(.separator())
      if pr.ask == nil { add(pr.sentAt != nil || d.sent ? "Send to Slack again" : "Send to Slack for review") { store.sendToSlack(pr) } }
      if pr.ask == nil, pr.status == .blocked { add("Send the review back to the agent") { store.relay(pr) } }
      if let a = pr.ask, a != .approved { add("Approve") { Task { _ = await store.review(pr.id, "APPROVE", "") } } }
      if pr.ciFailed { add("See the failed checks") { store.open(pr.id, tab: .checks) } }
      if pr.canMerge { add("Squash and merge") { store.merge(pr) } }
      if pr.conflicting, pr.ask == nil { add("Resolve conflicts") { store.openClash(pr) } }
      if pr.ask == nil { m.addItem(.separator()); add("Close…") { store.close(pr) } }
      return m
    }
    if case .groupHead(let d) = entry, !sharedOpenRect.isEmpty, sharedOpenRect.contains(pt), !d.openTarget.isEmpty {
      return openAppMenu(d.openTarget)
    }
    return nil
  }

  private func openAppMenu(_ target: OpenTarget) -> NSMenu {
    let m = NSMenu()
    for a in OpenApp.installed where target.can(a) {
      if a == .t3 && target.chats.count > 1 {
        let sub = NSMenu()
        for c in target.chats.prefix(8) {
          let ci = NSMenuItem(title: c.title, action: #selector(doMenuAction(_:)), keyEquivalent: "")
          ci.target = self
          ci.representedObject = { Opener.open(target, in: .t3, chat: c) } as () -> Void
          sub.addItem(ci)
        }
        let parent = NSMenuItem(title: "Open in T3 Code", action: nil, keyEquivalent: "")
        parent.submenu = sub
        m.addItem(parent)
      } else {
        let item = NSMenuItem(title: "Open in \(a.name)", action: #selector(doMenuAction(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = { Opener.open(target, in: a) } as () -> Void
        m.addItem(item)
      }
    }
    m.addItem(.separator())
    let def = NSMenuItem(title: "Choose the Default App…", action: #selector(doMenuAction(_:)), keyEquivalent: "")
    def.target = self
    def.representedObject = { SetupView.open(.agents) } as () -> Void
    m.addItem(def)
    return m
  }

  @objc private func doMenuAction(_ sender: NSMenuItem) {
    (sender.representedObject as? () -> Void)?()
  }

  // MARK: Drawing

  override func draw(_ dirtyRect: NSRect) {
    guard let entry else { return }
    let st = PRListStyleCache.current
    switch entry {
    case .repoHead(let d): drawRepoHead(d, st: st)
    case .groupHead(let d): drawGroupHead(d, st: st)
    case .prRow(let d): drawPRRow(d, st: st)
    case .closedHead(let open, let total, let loading): drawClosedHead(open: open, total: total, loading: loading, st: st)
    case .closedRow(let c): drawClosedRow(c, st: st)
    case .closedMore: drawClosedMore(st: st)
    case .closedEmpty: drawClosedEmpty(st: st)
    }
  }

  private func makeLine(_ text: String, font: NSFont, color: NSColor) -> (line: CTLine, width: CGFloat, ascent: CGFloat, descent: CGFloat) {
    let attr = CFAttributedStringCreateMutable(nil, 0)!
    CFAttributedStringReplaceString(attr, CFRange(location: 0, length: 0), text as CFString)
    let range = CFRange(location: 0, length: CFAttributedStringGetLength(attr))
    CFAttributedStringSetAttribute(attr, range, kCTFontAttributeName, font)
    CFAttributedStringSetAttribute(attr, range, kCTForegroundColorAttributeName, color.cgColor)
    let line = CTLineCreateWithAttributedString(attr)
    var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
    let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
    return (line, width, ascent, descent)
  }

  private func drawText(_ text: String, font: NSFont, color: NSColor, in rect: CGRect, align: NSTextAlignment = .left) {
    guard !text.isEmpty, rect.width > 1, let cg = NSGraphicsContext.current?.cgContext else { return }
    let m = makeLine(text, font: font, color: color)
    var line = m.line
    var w = m.width
    if w > rect.width + 0.5 {
      let tok = PRListStyleCache.current.ellipsisToken(font: font, color: color)
      if let trunc = CTLineCreateTruncatedLine(line, Double(rect.width), .end, tok) {
        line = trunc
        w = CGFloat(CTLineGetTypographicBounds(trunc, nil, nil, nil))
      }
    }
    let x: CGFloat
    switch align {
    case .right: x = rect.maxX - w
    case .center: x = rect.midX - w / 2
    default: x = rect.minX
    }
    let baseY = rect.midY + (m.ascent - m.descent) / 2
    cg.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    cg.textPosition = CGPoint(x: x, y: baseY)
    CTLineDraw(line, cg)
  }

  @discardableResult
  private func drawRight(_ text: String, font: NSFont, color: NSColor, rightX: CGFloat, midY: CGFloat) -> CGFloat {
    guard !text.isEmpty, let cg = NSGraphicsContext.current?.cgContext else { return 0 }
    let m = makeLine(text, font: font, color: color)
    let w = ceil(m.width)
    cg.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    cg.textPosition = CGPoint(x: rightX - m.width, y: midY + (m.ascent - m.descent) / 2)
    CTLineDraw(m.line, cg)
    return w
  }

  @discardableResult
  private func drawLeft(_ text: String, font: NSFont, color: NSColor, leftX: CGFloat, midY: CGFloat) -> CGFloat {
    guard !text.isEmpty, let cg = NSGraphicsContext.current?.cgContext else { return 0 }
    let m = makeLine(text, font: font, color: color)
    let w = ceil(m.width)
    cg.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    cg.textPosition = CGPoint(x: leftX, y: midY + (m.ascent - m.descent) / 2)
    CTLineDraw(m.line, cg)
    return w
  }

  private func measureWidth(_ text: String, font: NSFont) -> CGFloat {
    guard !text.isEmpty else { return 0 }
    return ceil(makeLine(text, font: font, color: .labelColor).width)
  }

  private func drawRepoHead(_ d: PRTableEntry.RepoHeadData, st: PRListStyleCache) {
    let padX = z(10)
    let h = z(32)
    let box = CGRect(x: padX, y: 0, width: bounds.width - padX * 2, height: h)
    if hovered && !d.solo {
      NSColor.labelColor.withAlphaComponent(0.06).setFill()
      NSBezierPath(roundedRect: box, xRadius: z(10), yRadius: z(10)).fill()
    }
    var x = box.minX + z(14)
    let titleW = measureWidth(d.title, font: st.repoTitle)
    drawText(d.title, font: st.repoTitle, color: .labelColor, in: CGRect(x: x, y: 0, width: min(titleW, box.width * 0.6), height: h))
    x += min(titleW, box.width * 0.6) + z(8)
    let countStr = "\(d.count)"
    let countW = measureWidth(countStr, font: st.repoCount)
    drawText(countStr, font: st.repoCount, color: .secondaryLabelColor, in: CGRect(x: x, y: 0, width: countW + 2, height: h))

    var rx = box.maxX - z(14)
    if !d.solo {
      let chev = st.symbol(d.open ? "chevron.down" : "chevron.right", size: Zoom.s * 9.5, weight: .bold, tint: .tertiaryLabelColor)
      if let chev {
        let cw = chev.size.width, ch = chev.size.height
        chev.draw(in: CGRect(x: rx - z(7) - cw / 2, y: (h - ch) / 2, width: cw, height: ch))
      }
      rx -= z(14) + z(8)
    }
    if !d.open {
      let dotS = z(7), gap = z(4)
      let shownDots = min(d.dots.count, 14)
      for idx in (0..<shownDots).reversed() {
        rx -= dotS
        NSColor(d.dots[idx]).withAlphaComponent(d.checking[idx] ? 0.45 : 1).setFill()
        NSBezierPath(ovalIn: CGRect(x: rx, y: (h - dotS) / 2, width: dotS, height: dotS)).fill()
        rx -= gap
      }
    }
  }

  private func drawGroupHead(_ d: PRTableEntry.GroupHeadData, st: PRListStyleCache) {
    stackLinkRect = .zero; mergeStackRect = .zero; sharedOpenRect = .zero
    let padX = z(10)
    let topOff = d.padTop ? z(roomy ? 18 : 8) : 0
    let y0 = topOff + z(8)
    let h = bounds.height - topOff - z(12)
    var x = padX + z(10)
    var rx = bounds.width - padX - z(10)

    // Right side: stack merge button / partial approval / shared chat button
    if (d.wholeReady || d.mergeBusy || d.mergeUndo), !d.anyMerged {
      let title = d.mergeStep ?? (d.group.count == 1 ? "Merge" : "Merge all \(d.group.count)")
      let tw = measureWidth(title, font: st.action)
      let iconW = z(14)
      let pw = tw + iconW + z(22)
      let ph = z(24)
      let rect = CGRect(x: rx - pw, y: y0 + (h - ph) / 2, width: pw, height: ph)
      mergeStackRect = rect
      NSColor.labelColor.withAlphaComponent(0.09).setFill()
      NSBezierPath(roundedRect: rect, xRadius: ph / 2, yRadius: ph / 2).fill()
      let tint = NSColor(Status.approved.color)
      if let sym = st.symbol(d.mergeUndo ? "arrow.uturn.backward" : "arrow.triangle.merge", size: Zoom.s * 10, weight: .bold, tint: tint) {
        let sw = sym.size.width, sh = sym.size.height
        sym.draw(in: CGRect(x: rect.minX + z(10), y: rect.midY - sh / 2, width: sw, height: sh))
      }
      drawText(title, font: st.action, color: tint, in: CGRect(x: rect.minX + z(10) + iconW, y: rect.minY, width: tw + 2, height: ph))
      rx = rect.minX - z(8)
    } else if d.partCount > 0, d.group[0].inStack {
      let label = "\(d.partCount) of \(d.group.count) approved"
      let lw = measureWidth(label, font: st.chip)
      let rect = CGRect(x: rx - lw - 4, y: y0, width: lw + 4, height: h)
      mergeStackRect = rect
      drawText(label, font: st.chip, color: .secondaryLabelColor, in: rect, align: .right)
      rx = rect.minX - z(8)
    }

    if !d.sharedChats.isEmpty, let app = d.openApp, !d.openTarget.isEmpty {
      let sz = z(24)
      let rect = CGRect(x: rx - Self.openWidth(sz), y: y0 + (h - sz) / 2, width: Self.openWidth(sz), height: sz)
      sharedOpenRect = rect
      drawOpenAppIcon(app: app, target: d.openTarget, in: rect)
      rx = rect.minX - z(8)
    }

    // Left side: group name + KindChip
    let nameFont = roomy ? st.groupRoomy : st.groupQuick
    let name = d.group[0].groupName
    let maxNameW = max(40, rx - x - z(80))
    let nameW = min(measureWidth(name, font: nameFont), maxNameW)
    drawText(name, font: nameFont, color: .secondaryLabelColor, in: CGRect(x: x, y: y0, width: nameW + 2, height: h))
    x += nameW + z(8)

    let first = d.group[0]
    let n = d.group.count
    if first.kind == .other {
      let cnt = "\(n)"
      drawText(cnt, font: st.chipCount, color: .tertiaryLabelColor, in: CGRect(x: x, y: y0, width: measureWidth(cnt, font: st.chipCount) + 4, height: h))
    } else {
      let isStack = first.kind == .stack
      let label = isStack ? "Stack of \(n), merges in order" : "Group of \(n), any order"
      let lw = measureWidth(label, font: st.chip)
      let iconW = z(13)
      let cw = min(lw + iconW + z(18), max(0, rx - x))
      if cw > z(30) {
        let ch = z(20)
        let cr = CGRect(x: x, y: y0 + (h - ch) / 2, width: cw, height: ch)
        if isStack, first.stackNumber != nil { stackLinkRect = cr }
        NSColor(first.tint).withAlphaComponent(0.2).setFill()
        NSBezierPath(roundedRect: cr, xRadius: ch / 2, yRadius: ch / 2).fill()
        let fg = NSColor.labelColor.withAlphaComponent(0.75)
        if let sym = st.symbol(isStack ? "square.stack.3d.up.fill" : "square.grid.2x2.fill", size: Zoom.s * 9, weight: .semibold, tint: fg) {
          let sw = sym.size.width, sh = sym.size.height
          sym.draw(in: CGRect(x: cr.minX + z(8), y: cr.midY - sh / 2, width: sw, height: sh))
        }
        drawText(label, font: st.chip, color: fg, in: CGRect(x: cr.minX + z(8) + iconW, y: cr.minY, width: cr.width - z(16) - iconW, height: ch))
      }
    }
  }

  private func drawPRRow(_ d: PRTableEntry.RowData, st: PRListStyleCache) {
    thumbRect = .zero; actionRect = .zero; openRect = .zero
    let pr = d.pr
    let padX = z(10)
    let rowRect = CGRect(x: padX, y: 0, width: bounds.width - padX * 2, height: bounds.height)
    let r = z(8)

    if d.fresh {
      NSColor(pr.status.color).withAlphaComponent(0.10).setFill()
      NSBezierPath(roundedRect: rowRect, xRadius: r, yRadius: r).fill()
    }
    if hovered {
      NSColor.labelColor.withAlphaComponent(0.07).setFill()
      NSBezierPath(roundedRect: rowRect, xRadius: r, yRadius: r).fill()
    }

    var x = rowRect.minX + z(10)
    var rx = rowRect.maxX - z(10)

    // 1. Left column: stack connector line + status mark/dot
    let markColW = z(roomy ? 20 : 10)
    let midX = x + markColW / 2
    let midY = rowRect.midY
    let lineW = z(roomy ? 2 : 1.5)
    let lineColor = NSColor.labelColor.withAlphaComponent(roomy ? 0.22 : 0.12)
    let ask = pr.ask == .team ? nil : pr.ask
    let quiet = roomy && ask == nil && (pr.status == .unreviewed || pr.status == .checking) && !pr.ciFailed && !pr.conflicting
    let gapR: CGFloat = quiet ? z(6.5) : 0
    if (pr.kind == .stack || pr.hasParent) && !d.first {
      lineColor.setFill()
      CGRect(x: midX - lineW / 2, y: 0, width: lineW, height: max(0, midY - gapR)).fill()
    }
    if (pr.kind == .stack || pr.hasChild) && !d.last {
      lineColor.setFill()
      CGRect(x: midX - lineW / 2, y: midY + gapR, width: lineW, height: max(0, rowRect.height - (midY + gapR))).fill()
    }
    if roomy {
      if quiet {
        let ds = z(13)
        let ring = NSBezierPath(ovalIn: CGRect(x: midX - ds / 2, y: midY - ds / 2, width: ds, height: ds))
        ring.lineWidth = z(1.5)
        NSColor.secondaryLabelColor.withAlphaComponent(0.6).setStroke()
        ring.stroke()
      } else {
        let ds = z(18)
        let color = pr.conflicting || pr.ciFailed ? Status.blocked.color : pr.dot
        NSColor(color).setFill()
        NSBezierPath(ovalIn: CGRect(x: midX - ds / 2, y: midY - ds / 2, width: ds, height: ds)).fill()
        let iconName = pr.conflicting ? "arrow.triangle.merge" : pr.ciFailed ? "xmark" : (ask?.icon ?? pr.status.icon)
        let iconColor: NSColor = (pr.status == .waiting && color == pr.dot && ask == nil) ? NSColor.black.withAlphaComponent(0.75) : .white
        if let sym = st.symbol(iconName, size: Zoom.s * 8.5, weight: .heavy, tint: iconColor) {
          let sw = sym.size.width, sh = sym.size.height
          sym.draw(in: CGRect(x: midX - sw / 2, y: midY - sh / 2, width: sw, height: sh))
        }
      }
    } else {
      let ds = z(9)
      NSColor(pr.dot).withAlphaComponent(pr.status == .checking ? 0.45 : 1).setFill()
      NSBezierPath(ovalIn: CGRect(x: midX - ds / 2, y: midY - ds / 2, width: ds, height: ds)).fill()
    }
    x += markColW + z(11)

    // 2. Roomy PR number column
    if roomy {
      let nw = drawLeft("#\(pr.number)", font: st.numRoomy, color: .tertiaryLabelColor, leftX: x, midY: midY)
      x += max(z(42), nw) + z(11)
    }

    // 3. Right side (laid out right-to-left so title takes exact remaining space)
    if !d.merged, let app = d.openApp, !d.openTarget.isEmpty {
      let sz = z(roomy ? 26 : 22)
      let rect = CGRect(x: rx - Self.openWidth(sz), y: midY - sz / 2, width: Self.openWidth(sz), height: sz)
      openRect = rect
      drawOpenAppIcon(app: app, target: d.openTarget, in: rect)
      rx = rect.minX - z(11)
    }

    let when = pr.sentAt ?? pr.pendingSince ?? pr.rounds.last?.at ?? pr.touched ?? pr.createdAt
    if d.merged {
      let mw = drawRight("Merged", font: st.merged, color: NSColor(Status.approved.color), rightX: rx, midY: midY)
      rx -= mw + z(11)
    } else if roomy {
      // Facts columns: time | +adds -dels | comments | author initial
      let timeStr = when.map(ago) ?? ""
      let tw = drawRight(timeStr, font: st.facts, color: .tertiaryLabelColor, rightX: rx, midY: midY)
      rx -= max(z(26), tw) + z(12)

      let diffColW = z(78)
      if pr.plus + pr.minus > 0 {
        let mw = drawRight("−\(pr.minus)", font: st.facts, color: NSColor(Status.blocked.color).withAlphaComponent(0.9), rightX: rx, midY: midY)
        drawRight("+\(pr.plus)", font: st.facts, color: NSColor(Status.approved.color).withAlphaComponent(0.9), rightX: rx - mw - z(4), midY: midY)
      }
      rx -= diffColW + z(12)

      let cmtColW = z(30)
      if pr.comments > 0 {
        let cw = drawRight("\(pr.comments)", font: st.facts, color: .secondaryLabelColor, rightX: rx, midY: midY)
        let bColor = pr.unresolved > 0 ? NSColor(Ask.back.color) : NSColor.secondaryLabelColor
        if let sym = st.symbol(pr.unresolved > 0 ? "bubble.left.fill" : "bubble.left", size: Zoom.s * 9.5, weight: .semibold, tint: bColor, tag: pr.unresolved > 0 ? "ub" : "sb") {
          let sw = sym.size.width, sh = sym.size.height
          sym.draw(in: CGRect(x: rx - cw - z(3) - sw, y: midY - sh / 2, width: sw, height: sh))
        }
      }
      rx -= cmtColW + z(12)

      if pr.ask != nil {
        let fs = z(16)
        let fr = CGRect(x: rx - fs, y: midY - fs / 2, width: fs, height: fs)
        if !pr.avatar.isEmpty, let av = Pictures.shared.images[pr.avatar] {
          NSGraphicsContext.saveGraphicsState()
          NSBezierPath(ovalIn: fr).addClip()
          av.draw(in: fr, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
          NSGraphicsContext.restoreGraphicsState()
        } else {
          let palIdx = abs(pr.author.hashValue) % Palette.graphite
          NSColor(Palette.colors[palIdx].color).setFill()
          NSBezierPath(ovalIn: fr).fill()
          let initial = String(pr.author.prefix(1)).uppercased()
          drawText(initial, font: st.faceInitial, color: .white, in: fr, align: .center)
        }
        rx = fr.minX - z(11)
      }

      if let img = d.thumb {
        let tw = z(64), th = z(40)
        let tr = CGRect(x: rx - tw, y: midY - th / 2, width: tw, height: th)
        thumbRect = tr
        drawThumb(img, pr: pr, in: tr, st: st)
        rx = tr.minX - z(11)
      }

      if hovered || d.merging != nil {
        if let title = actionTitle(d) {
          rx = drawActionPill(title, rightX: rx, midY: midY, st: st) - z(11)
        }
      }
    } else {
      // Quick Look right side: thumbnail, then hover action pill or age
      if let img = d.thumb {
        let tw = z(68), th = z(42)
        let tr = CGRect(x: rx - tw, y: midY - th / 2, width: tw, height: th)
        thumbRect = tr
        drawThumb(img, pr: pr, in: tr, st: st)
        rx = tr.minX - z(11)
      }
      if hovered || d.merging != nil, let title = actionTitle(d) {
        rx = drawActionPill(title, rightX: rx, midY: midY, st: st) - z(11)
      } else if let when {
        let t = ago(when)
        let tw = measureWidth(t, font: st.timeQuick)
        drawText(t, font: st.timeQuick, color: .tertiaryLabelColor, in: CGRect(x: rx - tw, y: 0, width: tw + 2, height: rowRect.height), align: .right)
        rx -= tw + z(11)
      }
    }

    // 4. Title (and Quick Look meta subtitle) in remaining space
    let textW = max(40, rx - x)
    if roomy {
      drawText(pr.title, font: st.titleRoomy, color: .labelColor, in: CGRect(x: x, y: 0, width: textW, height: rowRect.height))
    } else {
      let titleH = ceil(st.titleQuick.ascender - st.titleQuick.descender + 2)
      let metaH = ceil(st.metaQuick.ascender - st.metaQuick.descender + 2)
      let gap = z(4)
      let topY = midY - (titleH + gap + metaH) / 2
      drawText(pr.title, font: st.titleQuick, color: .labelColor, in: CGRect(x: x, y: topY, width: textW, height: titleH))
      drawText(metaLine(d), font: st.metaQuick, color: .secondaryLabelColor, in: CGRect(x: x, y: topY + titleH + gap, width: textW, height: metaH))
    }
  }

  private func actionTitle(_ d: PRTableEntry.RowData) -> String? {
    if d.pr.canMerge || (d.merging != nil && !d.pr.inStack) { return MergeLook.of(d.merging, oneWay: d.oneWay).short }
    if d.pr.conflicting, d.pr.ask == nil { return "Resolve" }
    if let a = d.pr.ask, a.yours { return "Review" }
    return nil
  }

  private func drawActionPill(_ title: String, rightX: CGFloat, midY: CGFloat, st: PRListStyleCache) -> CGFloat {
    let tw = measureWidth(title, font: st.action)
    let pw = tw + z(20)
    let ph = z(24)
    let rect = CGRect(x: rightX - pw, y: midY - ph / 2, width: pw, height: ph)
    actionRect = rect
    NSColor.labelColor.withAlphaComponent(0.09).setFill()
    NSBezierPath(roundedRect: rect, xRadius: ph / 2, yRadius: ph / 2).fill()
    drawText(title, font: st.action, color: .labelColor, in: rect, align: .center)
    return rect.minX
  }

  private func drawThumb(_ img: NSImage, pr: PR, in rect: CGRect, st: PRListStyleCache) {
    let rad = z(rect.height > 34 ? 7 : 5)
    let clip = NSBezierPath(roundedRect: rect, xRadius: rad, yRadius: rad)
    NSGraphicsContext.saveGraphicsState()
    clip.addClip()
    // Aspect-fill top-aligned matching SwiftUI `.aspectRatio(contentMode: .fill).frame(..., alignment: .top)`
    let iw = max(1, img.size.width), ih = max(1, img.size.height)
    let scale = max(rect.width / iw, rect.height / ih)
    let dw = iw * scale, dh = ih * scale
    let drawRect = CGRect(x: rect.midX - dw / 2, y: rect.minY, width: dw, height: dh)
    img.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSNumber(value: NSImageInterpolation.medium.rawValue)])
    NSGraphicsContext.restoreGraphicsState()

    clip.lineWidth = 0.5
    NSColor.labelColor.withAlphaComponent(0.15).setStroke()
    clip.stroke()

    if pr.media.count > 1 || !pr.videos.isEmpty {
      let bh = z(13)
      let label = pr.media.count > 1 ? "\(pr.media.count)" : ""
      let lw = label.isEmpty ? 0 : measureWidth(label, font: st.badge)
      let iconW = z(9)
      let bw = iconW + (lw > 0 ? lw + z(2) : 0) + z(8)
      let br = CGRect(x: rect.maxX - bw - z(2), y: rect.maxY - bh - z(2), width: bw, height: bh)
      NSColor.black.withAlphaComponent(0.62).setFill()
      NSBezierPath(roundedRect: br, xRadius: bh / 2, yRadius: bh / 2).fill()
      if let sym = st.symbol(pr.videos.isEmpty ? "square.on.square" : "play.fill", size: Zoom.s * 7, weight: .bold, tint: .white) {
        let sw = sym.size.width, sh = sym.size.height
        sym.draw(in: CGRect(x: br.minX + z(4), y: br.midY - sh / 2, width: sw, height: sh))
      }
      if !label.isEmpty {
        drawText(label, font: st.badge, color: .white, in: CGRect(x: br.minX + z(4) + iconW + z(1), y: br.minY, width: lw + 2, height: bh))
      }
    }
  }

  /// How wide the open button is for a given height: a circle.
  private static func openWidth(_ h: CGFloat) -> CGFloat { h }

  /// The open button, drawn the way `RowOpenButton` looks: one quiet glyph. Under the pointer it darkens and sits
  /// on a soft circle.
  private func drawOpenAppIcon(app: OpenApp, target: OpenTarget, in rect: CGRect) {
    let hot = openHot
    let h = rect.height
    if hot {
      NSColor.labelColor.withAlphaComponent(0.1).setFill()
      NSBezierPath(roundedRect: rect, xRadius: h / 2, yRadius: h / 2).fill()
    }
    let st = PRListStyleCache.current
    let tint: NSColor = hot ? .labelColor : .secondaryLabelColor
    if let glyph = st.symbol(app.symbol, size: h * 0.5, weight: .regular, tint: tint, tag: hot ? "open-hot" : "open") {
      glyph.draw(in: CGRect(x: rect.midX - glyph.size.width / 2, y: rect.midY - glyph.size.height / 2, width: glyph.size.width, height: glyph.size.height))
    }
    if target.working {
      let ds = z(6)
      let dr = CGRect(x: rect.maxX - ds, y: rect.minY, width: ds, height: ds)
      NSColor.controlAccentColor.setFill()
      NSBezierPath(ovalIn: dr).fill()
      let ring = NSBezierPath(ovalIn: dr)
      ring.lineWidth = 1.5
      NSColor.windowBackgroundColor.setStroke()
      ring.stroke()
    }
  }

  private func metaLine(_ d: PRTableEntry.RowData) -> String {
    let pr = d.pr
    var parts = ["#\(pr.number)"]
    if pr.ask != nil {
      parts.append(pr.author)
      if d.waiting > 0 { parts.append(d.waiting == 1 ? "1 comment not sent" : "\(d.waiting) comments not sent") }
      else if pr.ask == .back { parts.append("changed since your review") }
    } else if let step = d.merging { parts.append(step.title) }
    else if pr.ciFailed { parts.append("Checks failed") }
    else if let flag = d.flag { parts.append(flag) }
    else if pr.conflicting { parts.append("Conflicts") }
    else if pr.sentAt != nil { parts.append("Waiting for review") }
    else if pr.pendingSince != nil { parts.append(pr.rounds.isEmpty ? "No review yet" : "Needs a new review") }
    else { parts.append(pr.note.isEmpty ? pr.status.label : pr.note) }
    return parts.joined(separator: " · ")
  }

  private func drawClosedHead(open: Bool, total: Int, loading: Bool, st: PRListStyleCache) {
    let padX = z(10)
    let topOff = z(roomy ? 18 : 8)
    let h = z(32)
    let box = CGRect(x: padX, y: topOff, width: bounds.width - padX * 2, height: h)
    if hovered {
      NSColor.labelColor.withAlphaComponent(0.06).setFill()
      NSBezierPath(roundedRect: box, xRadius: z(10), yRadius: z(10)).fill()
    }
    var x = box.minX + z(14)
    let bs = z(20)
    let br = CGRect(x: x, y: box.midY - bs / 2, width: bs, height: bs)
    NSColor(Palette.colors[Palette.graphite].color).withAlphaComponent(0.4).setFill()
    NSBezierPath(roundedRect: br, xRadius: z(6), yRadius: z(6)).fill()
    if let sym = st.symbol("archivebox.fill", size: Zoom.s * 9.5, weight: .bold, tint: NSColor.labelColor.withAlphaComponent(0.85)) {
      sym.draw(in: CGRect(x: br.midX - sym.size.width / 2, y: br.midY - sym.size.height / 2, width: sym.size.width, height: sym.size.height))
    }
    x += bs + z(8)
    let tw = measureWidth("Closed", font: st.repoTitle)
    drawText("Closed", font: st.repoTitle, color: .labelColor, in: CGRect(x: x, y: topOff, width: tw + 2, height: h))
    x += tw + z(8)
    if open && total > 0 {
      let cs = "\(total)"
      drawText(cs, font: st.repoCount, color: .secondaryLabelColor, in: CGRect(x: x, y: topOff, width: measureWidth(cs, font: st.repoCount) + 4, height: h))
    }
    let rx = box.maxX - z(14)
    if let chev = st.symbol(open ? "chevron.down" : "chevron.right", size: Zoom.s * 9.5, weight: .bold, tint: .tertiaryLabelColor) {
      chev.draw(in: CGRect(x: rx - z(7) - chev.size.width / 2, y: box.midY - chev.size.height / 2, width: chev.size.width, height: chev.size.height))
    }
  }

  private func drawClosedRow(_ c: ClosedPR, st: PRListStyleCache) {
    let padX = z(10)
    let box = CGRect(x: padX, y: 0, width: bounds.width - padX * 2, height: bounds.height)
    if hovered {
      NSColor.labelColor.withAlphaComponent(0.07).setFill()
      NSBezierPath(roundedRect: box, xRadius: z(8), yRadius: z(8)).fill()
    }
    var x = box.minX + z(10)
    let iconColor: NSColor = c.merged ? NSColor(red: 0.72, green: 0.48, blue: 0.98, alpha: 1) : .secondaryLabelColor
    let iconW = z(18)
    if let sym = st.symbol(c.merged ? "arrow.triangle.merge" : "xmark", size: Zoom.s * 10, weight: .bold, tint: iconColor) {
      sym.draw(in: CGRect(x: x + (iconW - sym.size.width) / 2, y: box.midY - sym.size.height / 2, width: sym.size.width, height: sym.size.height))
    }
    x += iconW + z(10)
    let numStr = (Repos.many ? Repos.short(Repos.repo(of: c.id)) + " " : "") + "#\(Repos.number(of: c.id))"
    let nw = max(z(42), measureWidth(numStr, font: st.numRoomy))
    drawText(numStr, font: st.numRoomy, color: .secondaryLabelColor, in: CGRect(x: x, y: 0, width: nw, height: box.height))
    x += nw + z(10)
    let agoStr = (c.merged ? "Merged " : "Closed ") + agoWords(c.at)
    let aw = measureWidth(agoStr, font: st.facts)
    let rx = box.maxX - z(10)
    drawText(agoStr, font: st.facts, color: .secondaryLabelColor, in: CGRect(x: rx - aw, y: 0, width: aw + 2, height: box.height), align: .right)
    drawText(c.title, font: st.closedTitle, color: .labelColor, in: CGRect(x: x, y: 0, width: max(40, rx - aw - z(10) - x), height: box.height))
  }

  private func drawClosedMore(st: PRListStyleCache) {
    let label = "Show more"
    let lw = measureWidth(label, font: st.action)
    let pw = lw + z(24), ph = z(26)
    let r = CGRect(x: bounds.midX - pw / 2, y: bounds.midY - ph / 2, width: pw, height: ph)
    NSColor.labelColor.withAlphaComponent(hovered ? 0.12 : 0.08).setFill()
    NSBezierPath(roundedRect: r, xRadius: ph / 2, yRadius: ph / 2).fill()
    drawText(label, font: st.action, color: .secondaryLabelColor, in: r, align: .center)
  }

  private func drawClosedEmpty(st: PRListStyleCache) {
    drawText("No closed PRs", font: st.groupQuick, color: .secondaryLabelColor, in: bounds, align: .center)
  }
}
