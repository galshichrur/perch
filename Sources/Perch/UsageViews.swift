// AI usage at the foot of the sidebar: one quiet row per account, its mark, its name and what is left of the limit
// that runs out first. Click a row for every limit, when each fills again, and the plan.
import AppKit
import SwiftUI

private func leftColor(_ left: Double, _ p: Quota.Provider) -> Color {
  left <= 10 ? Status.blocked.color : left <= 25 ? Color.orange : p.color
}

/// A thin bar of what is left.
private struct LeftBar: View {
  let left: Double?
  let color: Color
  var height: CGFloat = 4

  var body: some View {
    GeometryReader { g in
      ZStack(alignment: .leading) {
        Capsule().fill(Color.primary.opacity(0.09))
        if let left {
          Capsule().fill(color).frame(width: max(left > 0 ? height : 0, g.size.width * left / 100))
        }
      }
    }
    .frame(height: height)
    .animation(.easeOut(duration: 0.4), value: left)
  }
}

/// The sidebar's usage section. It stays away when no AI CLI is logged in on this Mac.
struct SideUsage: View {
  @ObservedObject private var store = UsageStore.shared

  var body: some View {
    if !store.accounts.isEmpty {
      VStack(alignment: .leading, spacing: z(2)) {
        Text("Usage").font(.system(size: Zoom.s * 11.5, weight: .semibold)).foregroundStyle(.tertiary).padding(.leading, z(10)).padding(.bottom, z(2))
        ForEach(store.accounts) { a in UsageRow(account: a, state: store.states[a.id] ?? .loading) }
      }
      .padding(.bottom, z(8))
    }
  }
}

private struct UsageRow: View {
  let account: Quota.Account
  let state: UsageStore.State
  @StateObject private var h = Box(false)
  @StateObject private var open = Box(false)

  var body: some View {
    let w = state.usage?.tightest
    let failed: Bool = { if case .failed = state { return true }; return false }()
    Button { open.v.toggle() } label: {
      HStack(spacing: z(10)) {
        Image(systemName: account.provider.symbol).font(.system(size: Zoom.s * 11, weight: .bold))
          .foregroundStyle(account.provider.color).frame(width: z(20))
        Text(account.provider.title).font(.system(size: Zoom.s * 13, weight: .medium)).lineLimit(1).fixedSize()
        Spacer(minLength: z(6))
        if failed && w == nil {
          Image(systemName: "exclamationmark.circle").font(.system(size: Zoom.s * 11)).foregroundStyle(.tertiary)
        } else {
          LeftBar(left: w?.left, color: leftColor(w?.left ?? 100, account.provider)).frame(minWidth: z(14), maxWidth: z(40))
          Text(w.map { "\(Int($0.left.rounded()))%" } ?? "")
            .font(.system(size: Zoom.s * 11.5, design: .rounded).monospacedDigit())
            .foregroundStyle(w.map { $0.left <= 10 } == true ? AnyShapeStyle(Status.blocked.color) : AnyShapeStyle(.secondary))
            .frame(width: z(32), alignment: .trailing)
        }
      }
      .padding(.leading, z(10)).padding(.trailing, z(8)).frame(height: z(32))
      .background(RoundedRectangle(cornerRadius: z(9), style: .continuous).fill(Color.primary.opacity(h.v || open.v ? 0.05 : 0)))
      .contentShape(Rectangle())
    }
    .buttonStyle(Press()).onHover { Hover.set(h, $0, row: true) }
    .help(w.map { "\(Int($0.left.rounded()))% left of the \($0.label.lowercased()) limit" } ?? account.provider.title)
    .popover(isPresented: $open.v, arrowEdge: .trailing) { UsageCard(account: account) }
  }
}

/// Everything about one account's usage, in a small card.
private struct UsageCard: View {
  let account: Quota.Account
  @ObservedObject private var store = UsageStore.shared

  var body: some View {
    let state = store.states[account.id] ?? .loading
    VStack(alignment: .leading, spacing: z(14)) {
      HStack(spacing: z(8)) {
        Image(systemName: account.provider.symbol).font(.system(size: Zoom.s * 12, weight: .bold)).foregroundStyle(account.provider.color)
        Text(account.provider.title).font(.system(size: Zoom.s * 15, weight: .semibold))
        if let plan = state.usage?.plan {
          Text(plan).font(.system(size: Zoom.s * 11, weight: .medium)).foregroundStyle(.secondary)
            .padding(.horizontal, z(7)).padding(.vertical, z(2)).background(Capsule().fill(Color.primary.opacity(0.07)))
        }
        Spacer(minLength: 0)
      }
      .overlay(alignment: .bottomLeading) {
        if let email = account.email {
          Text(email).font(.system(size: Zoom.s * 11.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            .offset(y: z(18))
        }
      }
      .padding(.bottom, account.email == nil ? 0 : z(14))

      if let u = state.usage {
        ForEach(u.windows, id: \.self) { w in
          VStack(alignment: .leading, spacing: z(6)) {
            HStack(alignment: .firstTextBaseline) {
              Text(w.label).font(.system(size: Zoom.s * 12.5, weight: .medium))
              Spacer()
              Text(w.left <= 0 ? "Used up" : "\(Int(w.left.rounded()))% left")
                .font(.system(size: Zoom.s * 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(w.left <= 10 ? Status.blocked.color : Color.primary)
            }
            LeftBar(left: w.left, color: leftColor(w.left, account.provider), height: z(6))
            if let when = Quota.until(w.resets) {
              Text(when == "now" ? "Fills again now" : "Fills again \(when)").font(.system(size: Zoom.s * 11)).foregroundStyle(.tertiary)
            }
          }
        }
      } else if case .loading = state {
        LeftBar(left: nil, color: .clear, height: z(6))
      }
      if case .failed(let why, _) = state {
        Label(why, systemImage: "exclamationmark.triangle.fill").font(.system(size: Zoom.s * 11.5)).foregroundStyle(.orange)
      }

      HStack {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
          Text(store.updated.map { "Updated \($0.formatted(.relative(presentation: .named)))" } ?? "Looking…")
        }
        .font(.system(size: Zoom.s * 11)).foregroundStyle(.tertiary)
        Spacer()
        Button { Task { await store.load() } } label: {
          Image(systemName: "arrow.clockwise").font(.system(size: Zoom.s * 11, weight: .semibold)).foregroundStyle(.secondary)
        }
        .buttonStyle(Press()).help("Look again")
      }
    }
    .padding(z(16)).frame(width: z(260))
  }
}
