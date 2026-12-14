// Closing a pull request well: a reason in a click, a note if you want one, and the chat that wrote it hears why,
// so its next try starts from your "no" instead of from scratch.
import SwiftUI

/// What the close card holds while it is open.
@MainActor final class CloseForm: ObservableObject {
  @Published var reason: String?
  @Published var note = ""
  @Published var tell: Bool
  init(tell: Bool) { self.tell = tell }

  static let reasons = ["Not needed", "Wrong approach", "Too big, split it", "Done another way"]

  /// The words that go on the pull request and to the chat. Empty when nothing was picked or typed.
  var words: String {
    let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
    switch (reason, n.isEmpty) {
    case (nil, true): return ""
    case (nil, false): return n
    case (let r?, true): return r
    case (let r?, false): return "\(r). \(n)"
    }
  }
}

struct CloseCard: View {
  let pr: PR
  let chat: Chat?
  @ObservedObject var form: CloseForm

  var body: some View {
    VStack(spacing: 0) {
      AccessTile(icon: "xmark", tint: Color(white: 0.5), size: 40).padding(.top, 24)
      Text("Close #\(pr.number)?").font(.system(size: 16, weight: .semibold)).padding(.top, 14)
      Text(pr.title).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).padding(.top, 4).padding(.horizontal, 8)

      LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
        ForEach(CloseForm.reasons, id: \.self) { r in
          let on = form.reason == r
          Button { Feel.play(.tap); form.reason = on ? nil : r } label: {
            Text(r).font(.system(size: 12.5, weight: on ? .semibold : .medium)).lineLimit(1)
              .frame(maxWidth: .infinity).frame(height: 30)
              .foregroundStyle(on ? Color.white : Color.primary)
              .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(on ? Color.accentColor : Color.primary.opacity(0.07)))
              .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.top, 18)

      TextField("Add a note (optional)", text: $form.note, axis: .vertical)
        .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(1...3)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.07)))
        .padding(.top, 8)

      if let chat {
        Toggle(isOn: $form.tell) {
          VStack(alignment: .leading, spacing: 1) {
            Text("Tell its agent why").font(.system(size: 13, weight: .medium))
            Text(chat.title).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
          }
        }
        .toggleStyle(.switch).controlSize(.small).padding(.top, 14)
      }

      HStack(spacing: 8) {
        Button { Asking.finish(false) } label: { Text("Cancel").frame(maxWidth: .infinity) }
          .keyboardShortcut(.cancelAction)
        Button { Asking.finish(true) } label: { Text("Close pull request").fontWeight(.semibold).frame(maxWidth: .infinity) }
          .buttonStyle(.borderedProminent).tint(.red)
      }
      .controlSize(.large).padding(.top, 20).padding(.bottom, 18)
    }
    .padding(.horizontal, 22)
    .frame(width: 380)
    .background(WindowGlass())
    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
    .ignoresSafeArea()
  }
}

extension Relay {
  /// What the chat that wrote a pull request hears when it is closed.
  static func closed(number: Int, repo: String, words: String) -> String {
    var out = "Pull request #\(number) in \(repo), the one you opened in this conversation, was just closed by the person who reviews it."
    out += words.isEmpty ? " They gave no reason." : "\n\nTheir reason: \(words)"
    out += "\n\nDo not reopen it and do not push to its branch. If the reason points to a better way to do this, say so in one or two sentences and wait for an answer."
    return out
  }
}

extension PRStore {
  /// Asks why in a small card, then closes the pull request with that reason as its last comment, and tells its chat.
  func close(_ pr: PR) {
    guard merging[pr.id] == nil || merging[pr.id]?.wait != nil, !merged.contains(pr.id) else { return }
    let scope = reads.scope
    // The session that wrote it, found on this Mac whichever app ran it, comes before a T3 Code chat.
    let writer = demo ? nil : Writers.shared.byPR[pr.id]
    let chat = writer.map { Chat(id: $0.id, title: $0.title.isEmpty ? $0.kind.title : "\($0.kind.title): \($0.title)", updated: $0.updated, working: $0.live, archived: false) }
      ?? chats[pr.id]?.first { !$0.archived } ?? chats[pr.id]?.first
    let form = CloseForm(tell: chat != nil)
    Task {
      guard await Asking.card(CloseCard(pr: pr, chat: chat, form: form), width: 380) else { return }
      // A merge counting down on it would land after the close, or fail on a closed pull request.
      guard reads.scope == scope, !merged.contains(pr.id) else { return }
      disarm(pr.id)
      guard merging[pr.id] == nil else { return }
      merging[pr.id] = .closing
      defer { merging[pr.id] = nil }
      let words = form.words
      flash("Closing #\(pr.number)", for: 10)
      let ok = demo ? true : await run(Config.gh, ["pr", "close", "\(pr.number)", "--repo", pr.repo] + (words.isEmpty ? [] : ["--comment", "Closed: \(words)"]), timeout: 30).ok
      guard ok else {
        Feel.play(.failed)
        flash("Could not close #\(pr.number). It is still open")
        return
      }
      // The same ways a review goes back: the session that wrote it, then its chat. Told only when one took it.
      var told = false
      let text = Relay.closed(number: pr.number, repo: pr.repo, words: words)
      if form.tell, !demo {
        if let writer, !writer.live {
          told = await AgentRuns.shared.reach(kind: writer.kind, title: "#\(pr.number) closed", prID: pr.id, cwd: writer.cwd, session: writer.id, prompt: text)
        }
        if !told, let t3 = chats[pr.id]?.first(where: { !$0.archived }) ?? chats[pr.id]?.first {
          // Reviews of it may have gone to a chat of its own, when the first was busy. That one is working on it now.
          let own = fixers[String(pr.id)]
          let to = await Task.detached(priority: .userInitiated) { own.flatMap { T3.state(of: $0) == nil ? nil : $0 } }.value ?? t3.id
          told = await T3.send(to, text)
        }
      }
      Feel.play(.step)
      let tried = form.tell && chat != nil
      flash(told || (demo && tried) ? "Closed #\(pr.number) and told its agent why" : tried ? "Closed #\(pr.number). Its agent could not be reached" : "Closed #\(pr.number)", for: 4)
      leave(pr.id)
    }
  }
}
