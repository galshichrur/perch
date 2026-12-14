import AppKit
import SwiftUI

/// A pull request that is no longer open: merged, or closed without a merge.
struct ClosedPR: Identifiable, Equatable {
  let id: Int
  let title: String
  let url: String
  let merged: Bool
  let at: Date
}

extension PRStore {
  /// Reads closed pull requests, newest first, thirty at a time. Plain GitHub data, no model.
  /// Without `more` it reads the newest page again and keeps the older ones already shown.
  func loadClosed(more: Bool = false) async {
    if closedLoading { return }
    if demo {
      let titles = ["Keyboard shortcuts in the editor", "Faster first load", "Invite people by link", "Fix a broken avatar upload", "Drop the old billing page", "Comments on a board"]
      closed = titles.enumerated().map { i, t in
        ClosedPR(id: 409 - i * 3, title: t, url: "https://github.com/acme/atlas/pull/\(409 - i * 3)", merged: i != 4, at: Date().addingTimeInterval(-Double(i + 1) * 40 * 3600))
      }
      closedTotal = 148; closedCursor = nil
      return
    }
    guard Settings.isSetUp else { return }
    if more && closedCursor == nil { return }
    guard let ticket = reads.begin(.closed) else { return }
    defer { reads.finish(ticket) }
    let query = """
    query($q:String!,$after:String){search(query:$q,type:ISSUE,first:30,after:$after){issueCount pageInfo{hasNextPage endCursor}
    nodes{... on PullRequest{number title url merged mergedAt closedAt repository{nameWithOwner}}}}}
    """
    var vars: [String: Any] = ["q": "\(Repos.query) is:pr is:closed author:\(Config.author) sort:updated-desc"]
    if more, let c = closedCursor { vars["after"] = c }
    guard let data = await GitHub.graphql(query, vars), reads.owns(ticket),
          let search = data["search"] as? [String: Any],
          let nodes = search["nodes"] as? [[String: Any]] else { return }
    let page = nodes.compactMap { o -> ClosedPR? in
      guard let num = o["number"] as? Int, let repo = Repos.named((o["repository"] as? [String: Any])?["nameWithOwner"] as? String) else { return nil }
      let n = Repos.id(repo, num)
      let when = (o["mergedAt"] as? String) ?? (o["closedAt"] as? String) ?? ""
      return ClosedPR(id: n, title: clean(o["title"] as? String ?? ""), url: o["url"] as? String ?? "",
                      merged: o["merged"] as? Bool ?? false, at: fastISO8601(when) ?? .distantPast)
    }
    closedTotal = search["issueCount"] as? Int ?? page.count
    let info = search["pageInfo"] as? [String: Any]
    let next = info?["hasNextPage"] as? Bool == true ? info?["endCursor"] as? String : nil
    let ids = Set(page.map(\.id))
    if more {
      closed += page.filter { p in !closed.contains { $0.id == p.id } }
      closedCursor = next
    } else {
      // Keep the older pages the user already asked for.
      let had = closed.count > page.count
      closed = page + closed.filter { !ids.contains($0.id) }
      if !had { closedCursor = next }
    }
  }
}

/// The closed pull requests, in a card under the open ones. It stays shut, and asks GitHub nothing, until it is opened.
struct ClosedCard: View {
  @ObservedObject var store: PRStore
  private let tint = Palette.colors[Palette.graphite].color

  var body: some View {
    if Settings.isSetUp, store.blocked == nil || !store.prs.isEmpty {
      SectionHead(title: "Closed", count: store.closedOpen && store.closedTotal > 0 ? store.closedTotal : nil, open: store.closedOpen,
                  help: store.closedOpen ? "Hide the closed PRs" : "Show the closed PRs") {
        withAnimation(.snappy(duration: 0.22)) { store.closedOpen.toggle() }
        if store.closedOpen { Task { await store.loadClosed() } }
      } mark: {
        Image(systemName: "archivebox.fill").font(.system(size: Zoom.s * 9.5, weight: .bold)).foregroundStyle(Color.primary.opacity(0.85))
          .frame(width: z(20), height: z(20))
          .background(RoundedRectangle(cornerRadius: z(6), style: .continuous).fill(tint.opacity(0.4)))
      } tail: {
        if store.closedLoading { ProgressView().controlSize(.small) }
      }
      if store.closedOpen, store.closed.isEmpty {
        if !store.closedLoading {
          Text("No closed PRs").font(.system(size: Zoom.s * 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, z(14))
        }
      } else if store.closedOpen {
        Card(tint: tint) {
          ForEach(store.closed) { ClosedRow(pr: $0, store: store) }
          if store.closedCursor != nil {
            Button { Task { await store.loadClosed(more: true) } } label: {
              Text("Show more").font(.system(size: Zoom.s * 11, weight: .semibold))
                .padding(.horizontal, z(12)).frame(height: z(26))
                .glass(Capsule(), plain: Color.primary.opacity(0.13))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain).disabled(store.closedLoading).padding(.vertical, z(8))
          }
        }
      }
    }
  }
}

struct ClosedRow: View {
  let pr: ClosedPR
  @ObservedObject var store: PRStore
  @StateObject private var h = Box(false)
  private let purple = Color(red: 0.72, green: 0.48, blue: 0.98)

  var body: some View {
    HStack(spacing: z(10)) {
      Image(systemName: pr.merged ? "arrow.triangle.merge" : "xmark")
        .font(.system(size: Zoom.s * 10, weight: .bold)).foregroundStyle(pr.merged ? purple : Color.secondary)
        .frame(width: z(18))
      Text((Repos.many ? Repos.short(Repos.repo(of: pr.id)) + " " : "") + "#\(String(Repos.number(of: pr.id)))").font(.system(size: Zoom.s * 12, weight: .semibold).monospacedDigit()).foregroundStyle(.secondary)
      Text(pr.title).font(.system(size: Zoom.s * 13, weight: .medium)).lineLimit(1).truncationMode(.tail)
      Spacer(minLength: z(8))
      Text((pr.merged ? "Merged " : "Closed ") + agoWords(pr.at)).font(.system(size: Zoom.s * 11)).foregroundStyle(.secondary).fixedSize()
    }
    .padding(.horizontal, z(10))
    .frame(height: z(30))
    .background(RoundedRectangle(cornerRadius: z(8)).fill(Color.primary.opacity(h.v ? 0.07 : 0)))
    .contentShape(Rectangle())
    .help(pr.title)
    // Pointing at a row starts reading it, so the click that follows finds it ready.
    .onHover { Hover.set(h, $0, row: true); if $0 { store.warm(pr.id, stamp: "") } }
    .onTapGesture { if NSEvent.modifierFlags.contains(.command) { openLink(pr.url) } else { store.open(pr.id) } }
    .contextMenu {
      Button("Open") { store.open(pr.id) }
      Button("Open on GitHub") { openLink(pr.url) }
      Button("Copy link") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(pr.url, forType: .string); Feel.play(.copied) }
    }
  }
}
