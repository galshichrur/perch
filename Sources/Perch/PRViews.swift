import AppKit
import SwiftUI

/// A row draws again only when what it shows has changed. It does not watch the store: the list hands it
/// its own few values, so news about one pull request does not make the other rows work.
struct PRRow: View, Equatable {
  let pr: PR
  let first: Bool
  let last: Bool
  let thumb: NSImage?
  let merging: MergeStep?
  let merged: Bool
  let sent: Bool
  let fresh: Bool
  let chats: [Chat]
  var flag: String? = nil     // a test removed, skipped or weakened, from the proof
  var oneWay = false          // a revert may not undo it: Merge asks first
  var narrow = false
  var history = true  // every review dot, or only the last
  var open = false    // this is the pull request being read
  var quick = false  // the quick look: the name and what it waits for, nothing more
  var roomy = false  // the app's list: a mark, the title and a time, with air around them
  var waiting = 0    // your comments on it that wait for the review to be sent
  let minute: Int  // changes once a minute, so "5m ago" stays true
  var openTarget: OpenTarget = OpenTarget()
  var openApp: OpenApp? = nil
  let store: PRStore

  static func == (a: PRRow, b: PRRow) -> Bool {
    a.pr == b.pr && a.first == b.first && a.last == b.last && a.thumb === b.thumb && a.merging == b.merging && a.merged == b.merged
      && a.sent == b.sent && a.fresh == b.fresh && a.chats == b.chats && a.flag == b.flag && a.oneWay == b.oneWay && a.narrow == b.narrow && a.quick == b.quick && a.history == b.history && a.open == b.open && a.waiting == b.waiting && a.roomy == b.roomy && a.minute == b.minute && a.openTarget == b.openTarget && a.openApp == b.openApp
  }
  @StateObject private var hoverBox = Box(false)
  private var hover: Bool { hoverBox.v }

  /// One quiet line under the title: what is going on, in words.
  private var line: String {
    if let step = merging { return step.title }
    var parts: [String] = []
    if let sent = pr.sentAt { parts.append("Sent \(agoWords(sent)), waiting for review") }
    else if let since = pr.pendingSince { parts.append(pr.rounds.isEmpty ? "Updated \(agoWords(since)), no review yet" : "Updated \(agoWords(since)), needs a new review") }
    else if pr.status == .waiting || pr.status == .blocked { parts.append(pr.note.isEmpty ? pr.status.label : pr.note) }
    if pr.ciFailed { parts.append("Checks failed") }
    else if let flag { parts.append(flag) }
    if pr.status == .approved, pr.held, pr.ask == nil { parts.append(pr.heldWhy) }
    if pr.conflicting { parts.append(pr.conflictFiles.map { $0.count == 1 ? "Conflict in \(($0[0] as NSString).lastPathComponent)" : "Conflicts in \($0.count) files" } ?? "Conflicts with \(pr.base)") }
    return parts.joined(separator: " · ")
  }

  var body: some View {
    Group { if quick { small } else { full } }
    .padding(.horizontal, z(10))
    .frame(height: z(roomy ? 46 : quick ? 60 : 54))
    // The one open beside the list, on the full screen desk, stays marked.
    .background(RoundedRectangle(cornerRadius: z(8)).fill(Color.primary.opacity(open ? 0.14 : hover ? 0.07 : 0)))
    .background { if fresh { FreshGlow(color: pr.status.color) } }
    .contentShape(Rectangle())
    .help(pr.title)
    // Pointing at a row with news is looking at it.
    // Pointing at a row is the moment before a click: the page is read now, if it is not current, so it opens ready.
    .onHover { Hover.set(hoverBox, $0, row: true); if $0 { store.seen(pr.id); store.warm(pr.id, stamp: pr.stamp, first: true) } }
    .onTapGesture {
      // The pull request opens here, in the window. With Command held it opens on GitHub.
      if NSEvent.modifierFlags.contains(.command) { openLink(pr.url) } else { store.open(pr.id) }
    }
    .contextMenu {
      Button("Open") { store.open(pr.id) }
      if pr.ask != nil { Button("Review the files") { store.open(pr.id, tab: .files) } }
      Button("Open on GitHub") { openLink(pr.url) }
      ForEach(chats.prefix(4)) { c in Button("Open the chat: \(c.title)") { T3.open(c) } }
      Button("Copy link") {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(pr.url, forType: .string)
        Feel.play(.copied)
      }
      Divider()
      if pr.ask == nil { Button(pr.sentAt != nil || sent ? "Send to Slack again" : "Send to Slack for review") { store.sendToSlack(pr) } }
      if pr.ask == nil, pr.status == .blocked { Button("Send the review back to the agent") { store.relay(pr) } }
      if let a = pr.ask, a != .approved { Button("Approve") { Task { _ = await store.review(pr.id, "APPROVE", "") } } }
      if pr.ciFailed { Button("See the failed checks") { store.open(pr.id, tab: .checks) } }
      if pr.canMerge { Button("Squash and merge") { store.merge(pr) } }
      if pr.conflicting, pr.ask == nil { Button("Resolve conflicts") { store.openClash(pr) } }
      if pr.ask == nil { Divider(); Button("Close…") { store.close(pr) } }
    }
  }

  /// The small views (the quick look and the sheet under the menu bar): a small dot is the only color,
  /// then the title and one grey line. The age sits on the right; under the pointer it makes room for the one action.
  private var small: some View {
    HStack(spacing: z(11)) {
      ZStack {
        // A stack is one chain: a line joins its rows. A group has no line, its pull requests do not depend on each other.
        VStack(spacing: 0) {
          Rectangle().fill((pr.kind == .stack || pr.hasParent) && !first ? Color.primary.opacity(roomy ? 0.22 : 0.12) : .clear).frame(width: z(roomy ? 2 : 1.5))
          Rectangle().fill((pr.kind == .stack || pr.hasChild) && !last ? Color.primary.opacity(roomy ? 0.22 : 0.12) : .clear).frame(width: z(roomy ? 2 : 1.5))
        }
        if roomy { mark } else { Circle().fill(pr.dot).frame(width: z(9), height: z(9)).opacity(pr.status == .checking ? 0.45 : 1) }
      }
      .frame(width: z(roomy ? 20 : 10))
      // The app's list gives every row its number, in one column, so the titles start in one line.
      if roomy {
        Text("#\(String(pr.number))").font(.system(size: Zoom.s * 12, weight: .medium, design: .rounded).monospacedDigit())
          .foregroundStyle(.tertiary).lineLimit(1).fixedSize().frame(minWidth: z(42), alignment: .leading)
      }
      VStack(alignment: .leading, spacing: z(4)) {
        Text(pr.title).font(.system(size: Zoom.s * (roomy ? 14 : 15), weight: roomy ? .medium : .semibold)).lineLimit(1).truncationMode(.tail)
        if !roomy { Text(meta).font(.system(size: Zoom.s * 12.5)).foregroundStyle(.secondary).lineLimit(1) }
      }
      Spacer(minLength: z(8))
      if merged {
        Text("Merged").font(.system(size: Zoom.s * 12.5, weight: .semibold)).foregroundStyle(Status.approved.color)
      } else if roomy {
        // The app's row keeps its facts in place; the one action comes in beside them under the pointer.
        if hover || merging != nil { actions }
        if let img = thumb { PRThumb(pr: pr, image: img, width: 64, height: 40) }
        facts
      } else {
        // The quick look stays minimal: the one action under the pointer, else the time. The picture keeps its place.
        if hover || merging != nil { actions }
        else if let at = when { Text(ago(at)).font(.system(size: Zoom.s * 12.5, design: .rounded).monospacedDigit()).foregroundStyle(.tertiary).fixedSize() }
        if let img = thumb { PRThumb(pr: pr, image: img, width: 68, height: 42) }
      }
      // Where the work lives, one press away: always shown, never only under the pointer.
      if !merged, let openApp, !openTarget.isEmpty { RowOpenButton(target: openTarget, app: openApp, size: roomy ? 26 : 22).equatable() }
    }
  }

  @ViewBuilder private var actions: some View {
    if pr.canMerge || (merging != nil && !pr.inStack) {
      let look = MergeLook.of(merging, oneWay: oneWay)
      quiet(look.short, help: look.help) { store.merge(pr) }
    } else if pr.conflicting, pr.ask == nil {
      quiet("Resolve", help: "See the conflicts and pick what to keep") { store.openClash(pr) }
    } else if let a = pr.ask, a.yours {
      quiet("Review", help: a == .new ? "Open its files and review" : "The author changed it since your review") { store.open(pr.id, tab: .files) }
    }
  }

  /// The moment the row's time counts from: sent, changed, last reviewed, or else last touched on GitHub.
  private var when: Date? { pr.sentAt ?? pr.pendingSince ?? pr.rounds.last?.at ?? pr.touched ?? pr.createdAt }

  /// The app's row, at the right: who wrote it, its place in the stack, the talk, the size and the time.
  /// Small and grey, digits in one width, and never wrapped: the title gives way first.
  private var facts: some View {
    let small = Font.system(size: Zoom.s * 11, weight: .medium, design: .rounded).monospacedDigit()
    return HStack(spacing: z(12)) {
      if pr.ask != nil {
        Face(login: pr.author, url: pr.avatar, size: 16).help(pr.author)
      }
      // The talk, the size and the time keep their places on every row, so they read as columns.
      HStack(spacing: z(3)) {
        if pr.comments > 0 {
          Image(systemName: pr.unresolved > 0 ? "bubble.left.fill" : "bubble.left").font(.system(size: Zoom.s * 9.5, weight: .semibold))
            .foregroundStyle(pr.unresolved > 0 ? Ask.back.color : Color.secondary)
          Text("\(pr.comments)").foregroundStyle(.secondary)
        }
      }
      .frame(minWidth: z(30), alignment: .trailing)
      .help(pr.comments == 0 ? "" : pr.unresolved > 0 ? "\(pr.comments) comments, \(pr.unresolved) not resolved" : "\(pr.comments) comments")
      HStack(spacing: z(4)) {
        if pr.plus + pr.minus > 0 {
          Text("+\(pr.plus)").foregroundStyle(Status.approved.color.opacity(0.9))
          Text("−\(pr.minus)").foregroundStyle(Status.blocked.color.opacity(0.9))
        }
      }
      .frame(minWidth: z(78), alignment: .trailing)
      .help(pr.files > 0 ? "\(pr.plus) lines added, \(pr.minus) removed, in \(pr.files) files" : "Lines added and removed")
      Text(when.map(ago) ?? "").foregroundStyle(.tertiary).frame(minWidth: z(26), alignment: .trailing)
    }
    .font(small).lineLimit(1).fixedSize()
  }

  /// Where it stands, as one small mark: the color says how it is, the shape says why. The words are a pointer away.
  private var mark: some View {
    // A teammate's pull request is marked by where its review stands, like your own.
    let ask = pr.ask == .team ? nil : pr.ask
    let quiet = ask == nil && (pr.status == .unreviewed || pr.status == .checking) && !pr.ciFailed && !pr.conflicting
    let color = pr.conflicting || pr.ciFailed ? Status.blocked.color : pr.dot
    let icon = pr.conflicting ? "arrow.triangle.merge" : pr.ciFailed ? "xmark" : ask?.icon ?? pr.status.icon
    return ZStack {
      if quiet { Circle().strokeBorder(Color.secondary.opacity(0.6), lineWidth: z(1.5)).frame(width: z(13), height: z(13)) }
      else {
        Circle().fill(color).frame(width: z(18), height: z(18))
        Image(systemName: icon).font(.system(size: Zoom.s * 8.5, weight: .heavy)).foregroundStyle(pr.status == .waiting && color == pr.dot && ask == nil ? Color.black.opacity(0.75) : .white)
      }
    }
    .help(meta)
  }

  /// The grey line of a small row: the number, then who wrote it or what it waits for.
  private var meta: String {
    var parts = ["#\(pr.number)"]
    if pr.ask != nil {
      parts.append(pr.author)
      if waiting > 0 { parts.append(waiting == 1 ? "1 comment not sent" : "\(waiting) comments not sent") }
      else if pr.ask == .back { parts.append("changed since your review") }
    } else if let step = merging { parts.append(step.title) }
    else if pr.ciFailed { parts.append("Checks failed") }
    else if let flag { parts.append(flag) }
    else if pr.conflicting { parts.append("Conflicts") }
    else if pr.sentAt != nil { parts.append("Waiting for review") }
    else if pr.pendingSince != nil { parts.append(pr.rounds.isEmpty ? "No review yet" : "Needs a new review") }
    else { parts.append(pr.note.isEmpty ? pr.status.label : pr.note) }
    return parts.joined(separator: " · ")
  }

  private func quiet(_ title: String, help: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title).font(.system(size: Zoom.s * 11.5, weight: .semibold)).foregroundStyle(.primary)
        .padding(.horizontal, z(10)).frame(height: z(24))
        .background(Capsule().fill(Color.primary.opacity(0.09)))
        .contentShape(Capsule())
    }
    .buttonStyle(.plain).disabled(MergeLook.of(merging, oneWay: false).busy).help(help)
  }

  private var full: some View {
    HStack(spacing: z(12)) {
      ZStack {
        // The line that ties a stack together.
        VStack(spacing: z(0)) {
          // One unbroken line down a stack, also past two pull requests that sit on the same parent.
          Rectangle().fill((pr.kind == .stack || pr.hasParent) && !first ? pr.tint.opacity(0.45) : .clear).frame(width: z(2))
          Rectangle().fill((pr.kind == .stack || pr.hasChild) && !last ? pr.tint.opacity(0.45) : .clear).frame(width: z(2))
        }
        if pr.kind == .stack {
          // The number is the PR's place in the stack: 1 lands first.
          Circle().fill(pr.dot).frame(width: z(17), height: z(17))
            .overlay(Text("\(pr.order)").font(.system(size: Zoom.s * 10, weight: .bold).monospacedDigit()).foregroundStyle(.white))
            .opacity(pr.status == .checking ? 0.45 : 1)
        } else {
          Circle().fill(pr.dot).frame(width: z(10), height: z(10))
            .opacity(pr.status == .checking ? 0.45 : 1)
        }
      }
      // Every row of a stack starts on the same line. Two pull requests on the same parent used to step in,
      // which broke the line that ties the stack together and pushed their titles out of column.
      .frame(width: z(18))

      VStack(alignment: .leading, spacing: z(3)) {
        HStack(alignment: .firstTextBaseline, spacing: z(6)) {
          Text("#\(String(pr.number))").font(.system(size: Zoom.s * 12, weight: .semibold).monospacedDigit()).foregroundStyle(.secondary)
          // The real title, on one line. One too long is cut at the end; the whole of it shows on hover.
          Text(pr.title).font(.system(size: Zoom.s * 13.5, weight: .semibold)).lineLimit(1).truncationMode(.tail)
        }
        // Under it: what needs doing, when something does. Otherwise the AI's one line on what the pull request is.
        if pr.ask != nil {
          // Somebody else's work: who wrote it, then the AI's line on what it is.
          HStack(spacing: z(5)) {
            Face(login: pr.author, url: pr.avatar, size: 14)
            Text(pr.author).font(.system(size: Zoom.s * 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
            let rest = ([pr.isDraft ? "Draft" : "", pr.short, pr.ciFailed ? "Checks failed" : ""]).filter { !$0.isEmpty }.joined(separator: " · ")
            if !rest.isEmpty, !quick { Text("· " + rest).font(.system(size: Zoom.s * 11)).foregroundStyle(.tertiary).lineLimit(1) }
          }
        }
        else if !line.isEmpty { Text(line).font(.system(size: Zoom.s * 11)).foregroundStyle(.secondary).lineLimit(1) }
        else if !pr.short.isEmpty, !quick { Text(pr.short).font(.system(size: Zoom.s * 11)).foregroundStyle(.tertiary).lineLimit(1) }
      }
      Spacer(minLength: z(6))

      if let openApp, !openTarget.isEmpty { RowOpenButton(target: openTarget, app: openApp).equatable() }
      if pr.ask != nil, !narrow {
        Text("+\(pr.plus) −\(pr.minus)").font(.system(size: Zoom.s * 10.5, weight: .medium, design: .rounded).monospacedDigit()).foregroundStyle(.tertiary).fixedSize()
          .help("Lines added and removed")
      }
      // The reviews are the story of the pull request, so they are the biggest thing on the row.
      RoundsStrip(pr: pr, store: store, few: narrow, latest: !history)

      if let img = thumb, !narrow { PRThumb(pr: pr, image: img, width: 66, height: 42) }

      // One button at most, and only for the two things that finish a pull request: merge it, or review it.
      if merged {
        MergedPill()
      } else if pr.canMerge || (merging != nil && !pr.inStack) {
        // While it merges the button stays where it is and says what it is doing, so nothing jumps.
        let look = MergeLook.of(merging, oneWay: oneWay)
        pill(look.icon, look.title, look.color, help: look.help) { store.merge(pr) }
      } else if pr.conflicting, pr.ask == nil {
        pill("arrow.triangle.merge", "Resolve", Status.blocked.color, help: "See the conflicts and pick what to keep") { store.openClash(pr) }
      } else if let a = pr.ask {
        if a.yours { pill("eye.fill", "Review", a.color, help: a == .new ? "Open its files and review" : "The author changed it since your review") { store.open(pr.id, tab: .files) } }
      }
      // Sending for review has no button: it made rows with and without it line up differently.
      // It is in the right-click menu, where it says when the link is already sent.
    }
  }

  private func pill(_ icon: String?, _ title: String, _ color: Color?, help: String, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: z(5)) {
        if let icon { Image(systemName: icon).font(.system(size: Zoom.s * 10, weight: .bold)) } else { ProgressView().controlSize(.mini) }
        Text(title).font(.system(size: Zoom.s * 11.5, weight: .semibold))
      }
      .padding(.horizontal, z(12)).frame(height: z(28)).foregroundStyle(color == nil ? Color.primary : Color.white)
      .glass(Capsule(), tint: color, plain: (color ?? Color.primary).opacity(0.2))
      .contentShape(Capsule())
    }
    .buttonStyle(.plain).disabled(MergeLook.of(merging, oneWay: false).busy).help(help)
  }
}

/// What the Merge button turns into once GitHub has merged: solid green, a check that pops in.
struct MergedPill: View {
  @StateObject private var shown = Box(false)
  var body: some View {
    HStack(spacing: z(5)) {
      Image(systemName: "checkmark").font(.system(size: Zoom.s * 10.5, weight: .heavy))
        .scaleEffect(shown.v ? 1 : 0.2).rotationEffect(.degrees(shown.v ? 0 : -40))
      Text("Merged").font(.system(size: Zoom.s * 11.5, weight: .bold))
    }
    .padding(.horizontal, z(12)).frame(height: z(28)).foregroundStyle(.white)
    .background(Capsule().fill(Status.approved.color))
    .shadow(color: Status.approved.color.opacity(shown.v ? 0.6 : 0), radius: z(10))
    .scaleEffect(shown.v ? 1 : 0.85)
    .onAppear { withAnimation(.spring(response: 0.34, dampingFraction: 0.55)) { shown.v = true } }
    .help("Merged into main")
  }
}

/// The PR's reviews as dots, oldest on the left, each with how long ago it was. The last one is the verdict
/// that counts, so it is the biggest. A ring is a change nobody has reviewed yet. A click opens that review.
struct RoundsStrip: View {
  let pr: PR
  let store: PRStore
  var all = false  // the page of the pull request shows every review, and bigger
  var few = false  // a narrow window: only the latest reviews
  var latest = false  // only where it stands now: the last review, or the wait for the next one

  var body: some View {
    let shown = all ? pr.rounds.suffix(16) : (latest ? pr.rounds.suffix(pr.pendingSince == nil ? 1 : 0) : pr.rounds.suffix((pr.pendingSince == nil ? 4 : 3) - (few ? 2 : 0)))
    let k: CGFloat = all ? 1.35 : 1
    HStack(alignment: .center, spacing: z(all ? 8 : 4)) {
      if pr.rounds.count > shown.count, !latest {
        Text("+\(pr.rounds.count - shown.count)").font(.system(size: Zoom.s * 10, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
          .padding(.trailing, z(2))
      }
      ForEach(Array(shown.enumerated()), id: \.element.key) { i, r in
        let last = pr.pendingSince == nil && i == shown.count - 1
        RoundDot(time: r.at, big: last, scale: k, help: "Review \(pr.rounds.count - shown.count + i + 1), \(agoWords(r.at)): \(r.note.isEmpty ? r.status.label : r.note). Click to read it") {
          store.open(pr.id, focus: r.key)
        } mark: {
          Circle().fill(r.status.color).frame(width: z((last ? 19 : (all ? 16 : 13)) * k), height: z((last ? 19 : (all ? 16 : 13)) * k))
            .overlay { if last || all { Image(systemName: r.status.icon).font(.system(size: Zoom.s * (last ? 9 : 7.5) * k, weight: .heavy)).foregroundStyle(r.status == .waiting ? Color.black.opacity(0.75) : .white) } }
            .opacity(last ? 1 : 0.8)
        }
      }
      if let since = pr.pendingSince {
        RoundDot(time: pr.sentAt ?? since, big: true, scale: k, help: pr.ask == .new ? "Waits for your review" : (pr.ask == .back ? "Changed since your review" : (pr.sentAt != nil ? "Sent, waiting for review" : "Updated, not reviewed yet"))) {
          store.open(pr.id)
        } mark: {
          if pr.sentAt != nil {
            Image(systemName: "clock.fill").font(.system(size: Zoom.s * 18 * k)).foregroundStyle(.secondary)
          } else {
            Circle().strokeBorder(pr.ask?.color ?? Color.secondary, lineWidth: 2).frame(width: z(19) * k, height: z(19) * k)
          }
        }
      }
    }
  }
}

/// One review dot with its age under it. It grows a little under the pointer, so it reads as something to click.
struct RoundDot<Mark: View>: View {
  let time: Date
  let big: Bool
  var scale: CGFloat = 1
  let help: String
  let action: () -> Void
  @ViewBuilder var mark: Mark
  @StateObject private var h = Box(false)

  var body: some View {
    VStack(spacing: z(3)) {
      mark.frame(width: z(20) * scale, height: z(20) * scale).scaleEffect(h.v ? 1.22 : 1)
      Text(ago(time)).font(.system(size: Zoom.s * 9.5 * min(scale, 1.2), weight: big ? .bold : .medium, design: .rounded).monospacedDigit())
        .foregroundStyle(big ? Color.primary.opacity(0.85) : Color.secondary)
    }
    .frame(width: z(28) * scale, height: z(40) * scale)
    .background(RoundedRectangle(cornerRadius: z(7), style: .continuous).fill(Color.primary.opacity(h.v ? 0.1 : 0)))
    .contentShape(Rectangle())
    .onHover { Hover.set(h, $0) }
    .onTapGesture(perform: action)
    .animation(.easeOut(duration: 0.12), value: h.v)
    .help(help)
  }
}

/// How the open pull requests stand, in words, in the middle of the title bar.
struct StatusPills: View {
  @ObservedObject var store: PRStore
  var review = false
  var focus: String? = nil

  var body: some View {
    // The words go first when the window gets narrow, then the counts are all that is left.
    ViewThatFits(in: .horizontal) {
      pills(words: true)
      pills(words: false)
    }
  }

  private func pills(words: Bool) -> some View {
    let counts: [(icon: String, color: Color, label: String, n: Int)] = review
      ? [Ask.new, .back, .waiting, .approved].map { a in (a.icon, a.color, a.label, store.asks.filter { $0.ask == a && (focus == nil || $0.repo == focus) }.count) }
      : [(Status.approved, "Approved"), (.waiting, "Need the yes"), (.blocked, "Not ready"), (.unreviewed, "No review")].map { s, label in (s.icon, s.color, label, store.prs.filter { $0.status == s && (focus == nil || $0.repo == focus) }.count) }
    return HStack(spacing: z(6)) {
      ForEach(counts, id: \.label) { c in
        if c.n > 0 {
          HStack(spacing: z(5)) {
            Image(systemName: c.icon).font(.system(size: Zoom.s * 8, weight: .heavy)).foregroundStyle(c.color)
            Text("\(c.n)").font(.system(size: Zoom.s * 12, weight: .bold, design: .rounded).monospacedDigit())
            if words { Text(c.label).font(.system(size: Zoom.s * 11.5, weight: .medium)).foregroundStyle(.secondary) }
          }
          .padding(.horizontal, z(9)).frame(height: z(22))
          .background(Capsule().fill(c.color.opacity(0.18)))
        }
      }
    }
    .fixedSize()
  }
}

/// A few grey shapes where the list will be, for the very first start, before anything was ever read.
struct Skeleton: View {
  @StateObject private var on = Box(false)

  var body: some View {
    VStack(spacing: z(8)) {
      ForEach(0..<3, id: \.self) { i in
        Card {
          VStack(alignment: .leading, spacing: z(14)) {
            bar(150, 16)
            ForEach(0..<(3 - i), id: \.self) { j in
              HStack(spacing: z(10)) { Circle().fill(Color.primary.opacity(0.1)).frame(width: z(12), height: z(12)); bar(CGFloat(300 - j * 50), 11); Spacer() }
            }
          }
          .padding(z(12)).frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
    .opacity(on.v ? 0.55 : 1)
    .animation(on.v ? .easeInOut(duration: 0.8).repeatForever(autoreverses: true) : .default, value: on.v)
    .onAppear { on.v = true }
    .onDisappear { on.v = false }
  }
  private func bar(_ w: CGFloat, _ h: CGFloat) -> some View {
    RoundedRectangle(cornerRadius: z(h / 2)).fill(Color.primary.opacity(0.1)).frame(width: z(w), height: z(h))
  }
}

/// Refresh and settings. They sit at the right of the window's title bar.
struct PRHeader: View {
  @ObservedObject var store: PRStore

  func count(_ s: Status) -> Int { store.prs.filter { $0.status == s }.count }

  var body: some View {
    HStack(spacing: z(8)) {
      Button { Task { await store.refresh() } } label: {
        Image(systemName: "arrow.clockwise").font(.system(size: Zoom.s * 11, weight: .semibold))
          .rotationEffect(.degrees(store.loading ? 360 : 0))
          .animation(store.loading ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default, value: store.loading)
          .frame(width: z(26), height: z(26)).glass(Circle(), plain: Color.primary.opacity(0.08)).contentShape(Circle())
      }
      .buttonStyle(.plain).foregroundStyle(.secondary).help("Refresh")
      Button { NotificationCenter.default.post(name: .openSettings, object: nil) } label: {
        Image(systemName: "gearshape.fill").font(.system(size: Zoom.s * 11)).frame(width: z(26), height: z(26)).glass(Circle(), plain: Color.primary.opacity(0.08)).contentShape(Circle())
      }
      .buttonStyle(.plain).foregroundStyle(.secondary).help("Settings")
    }
  }
}

/// Every open pull request, in cards: stacks first, then groups, then the ones on their own.
struct PRList: View {
  @ObservedObject var store: PRStore
  let nav: Nav
  @ObservedObject private var listNav: ListNav
  var review = false  // the pull requests that wait for you, in the same cards
  var team = false    // the team's other open pull requests
  var fits = false    // in the panel: the panel takes the list's height
  var calm = false    // the app's list: plain rows on the sheet, no boxes
  var mini = false    // under the menu bar: one dot a row, the last one
  var measured: ((CGFloat) -> Void)? = nil  // the sheet under the menu bar takes the height itself
  @ObservedObject private var draftCounts = DraftCounts.shared
  @ObservedObject private var openPrefs = OpenPrefs.shared
  @ObservedObject private var writers = Writers.shared
  @ObservedObject private var checkouts = Checkouts.shared

  init(store: PRStore, nav: Nav, review: Bool = false, team: Bool = false, fits: Bool = false, calm: Bool = false, mini: Bool = false, measured: ((CGFloat) -> Void)? = nil) {
    self.store = store
    self.nav = nav
    self._listNav = ObservedObject(wrappedValue: nav.list)
    self.review = review
    self.team = team
    self.fits = fits
    self.calm = calm
    self.mini = mini
    self.measured = measured
  }

  private var shown: [PR] {
    var all = team ? store.team : review ? store.asks : store.prs
    if Repos.many, let f = listNav.focus { all = all.filter { $0.repo == f } }
    if review || team, let who = listNav.person, all.contains(where: { $0.author == who }) { all = all.filter { $0.author == who } }
    return all
  }
  /// With several repositories, each one is a section. The ones where something needs you come first.
  private var sections: [RepoSection] {
    var by: [String: [[PR]]] = [:], order: [String] = []
    for g in groups { if by[g[0].repo] == nil { order.append(g[0].repo) }; by[g[0].repo, default: []].append(g) }
    let all = order.map { RepoSection(id: $0, groups: by[$0] ?? []) }
    return all.filter { $0.needs > 0 } + all.filter { $0.needs == 0 }
  }
  private func key(_ s: RepoSection) -> String { (team ? "t:" : review ? "r:" : "") + s.id }
  /// Open unless folded by hand. Left alone, a section is open when something in it needs you.
  private func isOpen(_ s: RepoSection) -> Bool {
    if !Repos.many || listNav.focus == s.id { return true }
    return !(listNav.folded[key(s)] ?? (!team && s.needs == 0))
  }

  var groups: [[PR]] {
    var out: [[PR]] = []
    for p in shown {
      if let l = out.last, l[0].group == p.group { out[out.count - 1].append(p) } else { out.append([p]) }
    }
    return out
  }

  var body: some View {
    // The panel always shows the short form of a row, whatever its width and the zoom.
    GeometryReader { geo in list(narrow: fits || calm || geo.size.width < z(600), room: geo.size.height) }
      .onAppear { if team { store.openTeam() } }
  }

  /// Narrow: each row drops its picture and keeps fewer reviews, so the title keeps room to read.
  /// One row, built on its own so the list above stays quick to compile. What a row is given here is all it is
  /// drawn again for: a thing it reads from the store by itself, and not from here, would show late or never.
  private func row(_ p: PR, first: Bool, last: Bool, narrow: Bool) -> some View {
    // Every pull request opens its own work, in a stack too: a stack can be made in several chats.
    let chats: [Chat] = store.chats[p.id] ?? []
    let history: Bool = !mini && (review ? Settings.historyReview : Settings.historyMine)
    // PRList is hidden behind opacity(0) whenever a detail page is open, so observing `nav.opened` is redundant.
    let open = false
    // Your own pull requests carry the proof's warning. On the review side the review itself is the look.
    let proof: Proof? = p.ask == nil ? store.proof(p.id) : nil
    let target = store.target(p.id, chats: chats)
    let app = target.isEmpty ? nil : target.best(openPrefs)
    return PRRow(pr: p, first: first, last: last, thumb: store.thumbs[p.id], merging: store.merging[p.id], merged: store.merged.contains(p.id),
                 sent: store.sent.contains(p.id), fresh: store.fresh.contains(p.id), chats: chats, flag: proof?.flag, oneWay: proof?.oneWay != nil,
                 narrow: narrow, history: history, open: open, quick: fits || calm, roomy: calm, waiting: draftCounts.counts[p.id] ?? 0,
                 minute: Int(Date().timeIntervalSince1970 / 60), openTarget: target, openApp: app, store: store).equatable()
  }

  /// Flattened item for `LazyVStack` in plain (flat-card) mode so 200+ PR lists virtualize every row cleanly.
  private enum FlatItem: Identifiable {
    case repoHead(RepoSection, Bool)
    case groupHead([PR], Bool)
    case prRow(PR, Bool, Bool)
    var id: String {
      switch self {
      case .repoHead(let s, _): return "rh:\(s.id)"
      case .groupHead(let g, _): return "gh:\(g[0].cardID)"
      case .prRow(let p, _, _): return "pr:\(p.id)"
      }
    }
  }

  private func flatItems(from secs: [RepoSection]) -> [FlatItem] {
    var items: [FlatItem] = []
    items.reserveCapacity(shown.count + secs.count * 3)
    var firstGroup = true
    for s in secs {
      if Repos.many { items.append(.repoHead(s, isOpen(s))) }
      guard isOpen(s) else { continue }
      for g in s.groups {
        items.append(.groupHead(g, !firstGroup))
        firstGroup = false
        let lastIdx = g.count - 1
        for (i, p) in g.enumerated() {
          items.append(.prRow(p, i == 0, i == lastIdx))
        }
      }
    }
    return items
  }

  private func groupHeader(_ g: [PR], plain: Bool, narrow: Bool) -> some View {
    let shared = store.sharedChats(g)
    return HStack(spacing: z(8)) {
      if !plain { ColorTile(pr: g[0], store: store) }
      Text(g[0].groupName).font(.system(size: Zoom.s * (calm ? 12.5 : plain ? 12 : 16), weight: plain ? .semibold : .bold, design: plain ? .default : .rounded)).foregroundStyle(plain ? Color.secondary : Color.primary).lineLimit(1)
      if plain { KindChip(group: g) }
      Spacer()
      // The chat that made the whole stack or group. It shows here once, not again on every row.
      if !shared.isEmpty { OpenButton(store: store, id: g[0].id, chats: shared) }
      // A stack goes in as one, when all of it is approved: all or none, in one click.
      let part = store.readyPart(of: g)
      let step = part.first.flatMap { store.merging[$0.id] }
      let busy = (g[0].stackNumber.map { store.stackMerging.contains($0) } ?? false) || MergeLook.of(step, oneWay: false).busy
      let undo = step?.undo == true
      if (store.wholeStackReady(g) || busy || undo), !part.contains(where: { store.merged.contains($0.id) }) {
        Button { store.mergeStack(g) } label: {
          HStack(spacing: z(5)) {
            if busy { ProgressView().controlSize(.mini) } else { Image(systemName: undo ? "arrow.uturn.backward" : "arrow.triangle.merge").font(.system(size: Zoom.s * 10, weight: .bold)) }
            Text(step?.title ?? (g.count == 1 ? "Merge" : "Merge all \(g.count)")).font(.system(size: Zoom.s * 11.5, weight: .semibold))
          }
          // The small views keep it quiet: green text on a faint plate, not a filled pill.
          .padding(.horizontal, z(plain ? 10 : 12)).frame(height: z(plain ? 24 : 26)).foregroundStyle(plain ? Status.approved.color : .white)
          .background { if plain { Capsule().fill(Color.primary.opacity(0.09)) } }
          .glass(Capsule(), tint: plain ? nil : Status.approved.color, plain: plain ? .clear : Status.approved.color.opacity(0.3))
          .contentShape(Capsule())
        }
        .buttonStyle(.plain).disabled(busy)
        .help(undo ? "Keep the stack open" : "Squash and merge the whole stack, all of it or none of it")
      } else if !part.isEmpty, g[0].inStack {
        // Part of the stack is approved. Merging only that part makes GitHub push the rest again, which can
        // cost the rest their approvals, so it is not one click: it waits in a menu, with the warning.
        Menu {
          Button("Merge only the first \(part.count). The rest are pushed again and may need a new review") { store.mergeStack(g) }
        } label: {
          Text("\(part.count) of \(g.count) approved").font(.system(size: Zoom.s * 11, weight: .medium))
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("The stack merges in one click when all \(g.count) are approved")
      }
      if !plain { HStack(spacing: z(4)) {
        Image(systemName: g[0].kind == .stack ? "arrow.down" : (g[0].kind == .group ? "circle.grid.2x2.fill" : "circle.dotted"))
          .font(.system(size: Zoom.s * 9, weight: .bold))
        Text(g[0].kind == .stack ? (narrow ? "Stack of \(g.count)" : "Stack of \(g.count), in order") : (g[0].kind == .group ? (narrow ? "Group of \(g.count)" : "Group of \(g.count), no order") : "\(g.count) not linked"))
          .font(.system(size: Zoom.s * 11, weight: .medium))
      }
      .foregroundStyle(Color.primary.opacity(0.8))
      .padding(.horizontal, z(8)).padding(.vertical, z(3))
      .background(Capsule().fill(g[0].tint.opacity(0.22)))
      .fixedSize() }
    }
    .padding(.horizontal, z(10)).padding(.top, z(8)).padding(.bottom, z(4))
  }

  private func tableEntries(from secs: [RepoSection]) -> [PRTableEntry] {
    var out: [PRTableEntry] = []
    out.reserveCapacity(shown.count + secs.count * 3 + (store.closedOpen ? store.closed.count + 2 : 1))
    let minute = Int(Date().timeIntervalSince1970 / 60)
    var firstGroup = true
    for s in secs {
      let open = isOpen(s)
      if Repos.many {
        let all = s.all
        out.append(.repoHead(.init(
          id: s.id, title: Repos.short(s.id), count: all.count, open: open, solo: listNav.focus == s.id,
          dots: all.prefix(14).map(\.dot), checking: all.prefix(14).map { $0.status == .checking }, key: key(s)
        )))
      }
      guard open else { continue }
      for g in s.groups {
        let shared = store.sharedChats(g)
        let sharedTarget = shared.isEmpty ? OpenTarget() : store.target(g[0].id, chats: shared)
        let sharedApp = sharedTarget.isEmpty ? nil : sharedTarget.best(openPrefs)
        let part = store.readyPart(of: g)
        let step = part.first.flatMap { store.merging[$0.id] }
        let busy = (g[0].stackNumber.map { store.stackMerging.contains($0) } ?? false) || MergeLook.of(step, oneWay: false).busy
        let undo = step?.undo == true
        let anyMerged = part.contains(where: { store.merged.contains($0.id) })
        out.append(.groupHead(.init(
          id: g[0].cardID, group: g, padTop: !firstGroup, sharedChats: shared,
          openTarget: sharedTarget, openApp: sharedApp,
          wholeReady: store.wholeStackReady(g), partCount: part.count,
          mergeStep: step?.title, mergeBusy: busy, mergeUndo: undo, anyMerged: anyMerged
        )))
        firstGroup = false
        let lastIdx = g.count - 1
        for (i, p) in g.enumerated() {
          let chats = store.chats[p.id] ?? []
          let proof: Proof? = p.ask == nil ? store.proof(p.id) : nil
          let target = store.target(p.id, chats: chats)
          let app = target.isEmpty ? nil : target.best(openPrefs)
          out.append(.prRow(.init(
            pr: p, first: i == 0, last: i == lastIdx, thumb: store.thumbs[p.id],
            merging: store.merging[p.id], merged: store.merged.contains(p.id),
            sent: store.sent.contains(p.id), fresh: store.fresh.contains(p.id),
            chats: chats, flag: proof?.flag, oneWay: proof?.oneWay != nil,
            waiting: draftCounts.counts[p.id] ?? 0, minute: minute,
            openTarget: target, openApp: app
          )))
        }
      }
    }
    if !review, !team, !fits, store.updated != nil || !store.prs.isEmpty, Settings.isSetUp, store.blocked == nil || !store.prs.isEmpty {
      out.append(.closedHead(open: store.closedOpen, total: store.closedTotal, loading: store.closedLoading))
      if store.closedOpen {
        if store.closed.isEmpty {
          if !store.closedLoading { out.append(.closedEmpty) }
        } else {
          for c in store.closed { out.append(.closedRow(c)) }
          if store.closedCursor != nil { out.append(.closedMore) }
        }
      }
    }
    return out
  }

  @ViewBuilder
  private func list(narrow: Bool, room: CGFloat) -> some View {
    let plain = fits || calm
    let secs = sections
    if plain && measured == nil && !shown.isEmpty {
      // Pure AppKit virtualized table for Desk & Quick Look: O(visible rows) views, 120+ fps even at 200+ PRs.
      let stripHeight: CGFloat = ((review || team) && !mini) ? z(36) : 0
      VStack(alignment: .leading, spacing: 0) {
        if review || team, !mini {
          let pool = team ? store.team : store.asks
          PeopleStrip(nav: nav, asks: Repos.many && listNav.focus != nil ? pool.filter { $0.repo == listNav.focus } : pool, small: plain, team: team)
            .padding(.horizontal, z(10))
            .padding(.bottom, z(calm ? 12 : 6))
        }
        PRTableView(entries: tableEntries(from: secs), roomy: calm, store: store, nav: nav,
                    onMeasure: fits ? { h in Fit.seen(room: room, list: h + stripHeight, real: !shown.isEmpty) } : nil)
      }
    } else {
      let useLazy = plain && (!fits || shown.count > 25)
      let needsMeasure = measured != nil || fits
      ScrollView(showsIndicators: true) {
        Group {
          if useLazy {
            LazyVStack(alignment: .leading, spacing: 0) {
              if review || team, !mini {
                let pool = team ? store.team : store.asks
                PeopleStrip(nav: nav, asks: Repos.many && nav.focus != nil ? pool.filter { $0.repo == nav.focus } : pool, small: plain, team: team)
                  .padding(.bottom, z(calm ? 18 : 8))
              }
              ForEach(flatItems(from: secs)) { item in
                switch item {
                case .repoHead(let s, let open):
                  RepoHead(section: s, open: open, review: review, solo: nav.focus == s.id, small: plain) {
                    Feel.play(.step); withAnimation(.snappy(duration: 0.22)) { nav.folded[key(s)] = open }
                  }
                  .padding(.bottom, z(calm ? 8 : 4))
                case .groupHead(let g, let padTop):
                  groupHeader(g, plain: true, narrow: narrow)
                    .padding(.top, padTop ? z(calm ? 18 : 8) : 0)
                case .prRow(let p, let first, let last):
                  row(p, first: first, last: last, narrow: narrow)
                }
              }
              emptyOrClosed
                .padding(.top, z(calm ? 18 : 8))
            }
          } else {
            VStack(alignment: .leading, spacing: z(calm ? 18 : 8)) {
              // Who wrote what waits for you: a chip each, to take one person's pull requests at a time.
              if review || team, !mini {
                let pool = team ? store.team : store.asks
                PeopleStrip(nav: nav, asks: Repos.many && nav.focus != nil ? pool.filter { $0.repo == nav.focus } : pool, small: plain, team: team)
              }
              ForEach(secs) { s in
                if Repos.many {
                  RepoHead(section: s, open: isOpen(s), review: review, solo: nav.focus == s.id, small: plain) {
                    Feel.play(.step); withAnimation(.snappy(duration: 0.22)) { nav.folded[key(s)] = isOpen(s) }
                  }
                }
                if isOpen(s) {
                  ForEach(s.groups, id: \.[0].cardID) { g in
                    Card(tint: g[0].tint, flat: plain) {
                      groupHeader(g, plain: plain, narrow: narrow)
                      ForEach(Array(g.enumerated()), id: \.element.id) { i, p in
                        row(p, first: i == 0, last: i == g.count - 1, narrow: narrow)
                          .transition(.asymmetric(insertion: .opacity, removal: .opacity.combined(with: .scale(scale: 0.97, anchor: .top))))
                      }
                    }
                  }
                }
              }
              emptyOrClosed
            }
          }
        }
        .padding(.horizontal, z(10)).padding(.bottom, z(4))
        .background(QuietScroller())
        // How tall the list is, against the room it has: only measured for panels/drop sheets that size to content.
        .background {
          if needsMeasure {
            GeometryReader { c in
              Color.clear.onAppear { measured?(c.size.height); Fit.seen(room: room, list: c.size.height, real: fits && measured == nil && !shown.isEmpty) }
                .onChange(of: c.size.height) { _, h in measured?(h); Fit.seen(room: room, list: h, real: fits && measured == nil && !shown.isEmpty) }
                .onChange(of: room) { _, r in Fit.seen(room: r, list: c.size.height, real: fits && measured == nil && !shown.isEmpty) }
            }
          }
        }
      }
    }
  }

  @ViewBuilder private var emptyOrClosed: some View {
    if shown.isEmpty {
      let failed = store.error ?? (team ? store.teamError : nil)
      if failed == nil, (team ? store.teamUpdated : review ? store.askUpdated : store.updated) == nil, Settings.isSetUp { Skeleton() } else if failed == nil, let b = store.blocked {
        VStack(spacing: z(10)) {
          Text(b.text).font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary)
          Button("Fix on GitHub") { if let u = URL(string: b.link) { NSWorkspace.shared.open(u) } }.controlSize(.small)
        }.frame(maxWidth: .infinity).padding(.vertical, z(40))
      } else {
        Text(failed ?? (team ? "No other open PRs in these repositories" : review ? "Nothing waits for your review" : "No open PRs"))
          .font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, z(40))
      }
    }
    // Not before the list was read once: a lone "Closed" card on an empty window says nothing.
    if !review, !team, !fits, store.updated != nil || !store.prs.isEmpty { ClosedCard(store: store) }
  }
}

/// The group's icon. A click opens the colors: one of eight, or let the app choose.
struct ColorTile: View {
  let pr: PR
  @ObservedObject var store: PRStore
  @StateObject private var open = Box(false)
  @StateObject private var h = Box(false)

  var body: some View {
    Button { open.v.toggle() } label: {
      Image(systemName: pr.groupIcon).font(.system(size: Zoom.s * 11, weight: .bold)).foregroundStyle(Color.primary.opacity(0.9))
        .frame(width: z(24), height: z(24))
        .background(RoundedRectangle(cornerRadius: z(7), style: .continuous).fill(pr.tint.opacity(h.v ? 0.5 : 0.35)))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain).help("Change the color").onHover { Hover.set(h, $0) }
    .popover(isPresented: $open.v, arrowEdge: .bottom) {
      VStack(alignment: .leading, spacing: z(10)) {
        HStack(spacing: z(8)) {
          ForEach(Array(Palette.colors.enumerated()), id: \.offset) { i, c in
            Button { store.setColor(pr.groupKey, i); open.v = false } label: {
              Circle().fill(c.color.gradient).frame(width: z(22), height: z(22))
                .overlay(Image(systemName: "checkmark").font(.system(size: Zoom.s * 9, weight: .heavy)).foregroundStyle(.white).opacity(pr.hue == i ? 1 : 0))
                .padding(z(3))
                .overlay(Circle().strokeBorder(c.color.opacity(pr.hue == i ? 0.9 : 0), lineWidth: 1.5))
            }
            .buttonStyle(.plain).help(c.name)
          }
        }
        if store.chose(pr.groupKey) {
          Button { store.setColor(pr.groupKey, nil); open.v = false } label: {
            Label("Let Perch choose", systemImage: "wand.and.stars").font(.system(size: Zoom.s * 12, weight: .medium))
          }
          .buttonStyle(.plain).foregroundStyle(.secondary)
        }
      }
      .padding(z(14))
    }
  }
}

/// One quiet line under the list: the last message, or when the list was last read.
struct PRFooter: View {
  @ObservedObject var store: PRStore
  var review = false
  var focus: String? = nil
  var quiet = false  // the quick look: nothing at all unless there is something to say
  @ViewBuilder var body: some View {
    if !quiet || store.toast != nil || store.error != nil || store.blocked != nil { bar }
  }
  private var bar: some View {
    HStack {
      Text(store.toast ?? store.error ?? store.blocked?.text ?? (store.updated.map { "Updated \($0.formatted(date: .omitted, time: .shortened))" } ?? ""))
        .lineLimit(1)
      Spacer()
      if !quiet { Text(review ? "\(store.asks.filter { $0.ask?.yours == true && (focus == nil || $0.repo == focus) }.count) for you" : "\(store.prs.filter { focus == nil || $0.repo == focus }.count) open") }
    }
    .font(.system(size: Zoom.s * 10.5)).foregroundStyle(.tertiary)
    .padding(.horizontal, z(16)).padding(.vertical, z(7))
  }
}

/// At start the window takes the height of what is in it, so no empty space is left under the last card.
/// Only at start: once the app runs, the window keeps the size you give it.
@MainActor
enum Fit {
  private static let started = Date()
  private static var pending: DispatchWorkItem?

  /// What the window needs around the list, and how tall the list is. Kept up to date for the shortcut.
  private static var chrome: CGFloat?
  private static var listHeight: CGFloat = 0

  /// The most the quick look takes of a screen: well short of its height, so it always reads as a small panel.
  static func tallest(_ area: NSRect) -> CGFloat { max(min(area.height * 0.62, z(640)), z(320)) }

  /// The shortcut brings the window to the middle of the screen the pointer is on, as tall as its list.
  static func summon(_ w: NSWindow, list fits: Bool, animate: Bool = false) {
    let mouse = NSEvent.mouseLocation
    guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? w.screen ?? NSScreen.main else { return }
    let area = screen.visibleFrame
    var f = w.frame
    if fits {
      // As tall as its list, and never a tall sheet: past this the list scrolls.
      if let chrome, listHeight > 0 { f.size.height = max(chrome + listHeight + z(6), w.minSize.height) }
      f.size.height = min(f.height, tallest(area))
    }
    // One small width. The rows show their short form in it: the name, what it waits for, and its one button.
    f.size.width = max(z(620), w.minSize.width)
    f.size.height = min(f.height, area.height)
    f.size.width = min(f.width, area.width)
    f.origin.x = (area.midX - f.width / 2).rounded()
    // A little above the middle, where the eye rests.
    f.origin.y = min(area.midY - f.height / 2 + area.height * 0.04, area.maxY - f.height).rounded()
    if abs(f.height - w.frame.height) > 2 || abs(f.width - w.frame.width) > 2 || abs(f.minX - w.frame.minX) > 2 || abs(f.minY - w.frame.minY) > 2 { w.setFrame(f, display: true, animate: animate) }
  }

  static func seen(room: CGFloat, list: CGFloat, real: Bool) {
    if real, room > 0, list > 0, let w = NSApp.windows.first(where: { $0 is MainWindow }) {
      chrome = w.frame.height - room
      listHeight = list
    }
    guard real, !demo, Date().timeIntervalSince(started) < 12, room > 0, list > 0 else { return }
    pending?.cancel()
    // A short wait, so the height is taken once the list has settled and not for every row that arrives.
    let work = DispatchWorkItem {
      guard let w = NSApp.windows.first(where: { $0 is MainWindow }), let screen = w.screen ?? NSScreen.main,
            (NSApp.delegate as? AppDelegate)?.prs.opened == nil else { return }
      var f = w.frame
      let top = f.maxY
      let want = f.height - room + list + z(6)
      f.size.height = min(max(want, w.minSize.height), tallest(screen.visibleFrame))
      f.origin.y = max(top - f.size.height, screen.visibleFrame.minY)
      if abs(f.height - w.frame.height) > 2 { w.setFrame(f, display: true, animate: (w as? MainWindow)?.showing ?? w.isVisible) }
    }
    pending = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
  }
}

/// What holds the pull requests of a card together, said once at its top: a stack goes in order, one on the
/// next; a group is one piece of work in any order. A stack's chip opens the stack on GitHub.
struct KindChip: View {
  let group: [PR]

  var body: some View {
    let first = group[0]
    let n = group.count
    if first.kind == .other {
      Text("\(n)").font(.system(size: Zoom.s * 11.5, weight: .medium, design: .rounded).monospacedDigit()).foregroundStyle(.tertiary)
    } else {
      let stack = first.kind == .stack
      let chip = HStack(spacing: z(4)) {
        Image(systemName: stack ? "square.stack.3d.up.fill" : "square.grid.2x2.fill").font(.system(size: Zoom.s * 9, weight: .semibold))
        Text(stack ? "Stack of \(n), merges in order" : "Group of \(n), any order").font(.system(size: Zoom.s * 11, weight: .medium))
      }
      .foregroundStyle(Color.primary.opacity(0.75))
      .padding(.horizontal, z(8)).frame(height: z(20))
      .background(Capsule().fill(first.tint.opacity(0.2)))
      .fixedSize()
      if stack, let num = first.stackNumber {
        Button { openLink("https://github.com/\(first.repo)/stack/\(num)") } label: { chip }
          .buttonStyle(.plain).help("Open stack \(num) on GitHub")
      } else {
        chip
      }
    }
  }
}

/// The pull request's picture on its row: the first screenshot, with a badge when there are more or a film.
/// The pointer arriving gets the sharp copy ready, and the press itself, not the release, opens all of them.
struct PRThumb: View {
  let pr: PR
  let image: NSImage
  let width: CGFloat
  let height: CGFloat
  @StateObject private var pressed = Box(false)

  var body: some View {
    let first = pr.videos.isEmpty ? (pr.media.firstIndex(of: pr.imageURL ?? "") ?? 0) : 0
    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
      .frame(width: z(width), height: z(height), alignment: .top).clipped()
      .clipShape(RoundedRectangle(cornerRadius: z(height > 34 ? 7 : 5), style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: z(height > 34 ? 7 : 5), style: .continuous).stroke(Color.primary.opacity(0.15), lineWidth: 0.5))
      .overlay(alignment: .bottomTrailing) {
        if pr.media.count > 1 || !pr.videos.isEmpty {
          HStack(spacing: z(2)) {
            Image(systemName: pr.videos.isEmpty ? "square.on.square" : "play.fill").font(.system(size: Zoom.s * 7, weight: .bold))
            if pr.media.count > 1 { Text("\(pr.media.count)").font(.system(size: Zoom.s * 8.5, weight: .bold, design: .rounded).monospacedDigit()) }
          }
          .foregroundStyle(.white).padding(.horizontal, z(4)).frame(height: z(13))
          .background(Capsule().fill(Color.black.opacity(0.62))).padding(z(2))
        }
      }
      .contentShape(Rectangle())
      .onHover { if $0 { PhotoViewer.ready(pr.media, first: first) } }
      .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { _ in
        guard !pressed.v else { return }
        pressed.v = true
        PhotoViewer.show(pr.media, at: first, preview: pr.videos.isEmpty ? image : nil)
      }.onEnded { _ in pressed.v = false })
      .help(pr.media.count > 1 ? "Click to see all \(pr.media.count)" : pr.videos.isEmpty ? "Click to see it big" : "Click to play the film")
  }
}
