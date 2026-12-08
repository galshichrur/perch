import AppKit
import Combine
import SwiftUI

// MARK: - Connecting Slack, one step at a time

/// The one way to connect Slack: a link opens Slack's own "create app" page with Perch's app already filled in,
/// so there is nothing to pick. The app gives a user token, so Perch posts as you, in any channel you are in,
/// whoever made it. The same token reads for missions.
enum SlackSetup {
  /// What the token may do: post as you, and read for missions. Nothing else.
  static let scopes = ["chat:write"] + SlackRead.scopes

  static var manifest: [String: Any] {
    [
      "display_information": ["name": "Perch", "description": "Sends your pull requests to review, as you.",
                              "background_color": "#1f2430"],
      "oauth_config": ["scopes": ["user": scopes]],
      "settings": ["org_deploy_enabled": false, "socket_mode_enabled": false, "token_rotation_enabled": false],
    ]
  }

  static var json: String {
    let d = (try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    return String(decoding: d, as: UTF8.self)
  }

  /// Slack's documented link into its create flow, with the manifest in it.
  static var createLink: String {
    let d = (try? JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])) ?? Data()
    var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
    let q = String(decoding: d, as: UTF8.self).addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    return "https://api.slack.com/apps?new_app=1&manifest_json=" + q
  }

  struct Who { let name, team: String; let missing: [String] }

  /// Asks Slack who the token is and what it may do. A string is what went wrong, in words.
  static func check(_ token: String) async -> Result<Who, SlackSetupError> {
    if token.hasPrefix("xoxb-") { return .failure(.init("That is the Bot token. Copy the User OAuth Token, it starts with xoxp-")) }
    guard token.hasPrefix("xoxp-") else { return .failure(.init("A user token starts with xoxp-")) }
    var req = URLRequest(url: URL(string: "https://slack.com/api/auth.test")!, timeoutInterval: 15)
    req.httpMethod = "POST"
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    guard let (data, resp) = try? await URLSession.shared.data(for: req),
          let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .failure(.init("Slack did not answer. Try again")) }
    guard j["ok"] as? Bool == true else { return .failure(.init(Slack.plain(j["error"] as? String ?? "error"))) }
    let has = Set(((resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "x-oauth-scopes") ?? "")
      .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    return .success(Who(name: j["user"] as? String ?? "you", team: j["team"] as? String ?? "your workspace",
                        missing: has.isEmpty ? [] : scopes.filter { !has.contains($0) }))
  }

  /// Opens the card. True when Slack is connected at the end.
  @MainActor static func start() async -> Bool {
    await Asking.card(SlackConnectCard(), width: 460, stays: true)
  }
}

struct SlackSetupError: Error { let words: String; init(_ w: String) { words = w } }

/// Four steps, one on screen at a time. Each says the one thing to press next. The token and the channel link
/// fill themselves in when you copy them in Slack.
final class SlackFlow: ObservableObject {
  @Published var step: Int
  @Published var token = ""
  @Published var channel = UserDefaults.standard.string(forKey: "slackChannel") ?? ""
  @Published var who: SlackSetup.Who?
  @Published var problem = ""
  @Published var checking = false
  @Published var copied = false
  @Published var showJSON = false
  var board = NSPasteboard.general.changeCount
  init(step: Int = 0, who: SlackSetup.Who? = nil, channel: String? = nil) {
    self.step = step; self.who = who
    if let channel { self.channel = channel }
  }
}

@MainActor
struct SlackConnectCard: View {
  @StateObject var f: SlackFlow
  private let tick = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

  init(_ flow: SlackFlow? = nil) { _f = StateObject(wrappedValue: flow ?? SlackFlow()) }

  private let titles = ["Make Perch's Slack app", "Install it", "Copy your token", "Pick the channel"]

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 12) {
        MarkView(mark: .slack, size: 40, tile: .primary)
        VStack(alignment: .leading, spacing: 2) {
          Text("Connect Slack").font(.system(size: 16, weight: .semibold))
          Text("Perch posts as you, in any channel you are in.").font(.system(size: 12.5)).foregroundStyle(.secondary)
        }
        Spacer()
        Text("\(f.step + 1) of 4").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).monospacedDigit()
      }
      progress.padding(.top, 16)
      Text(titles[f.step]).font(.system(size: 15, weight: .semibold)).padding(.top, 18)
      Group {
        switch f.step {
        case 0: make
        case 1: install
        case 2: tokenStep
        default: channelStep
        }
      }
      .padding(.top, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
      HStack {
        if f.step > 0 { Button("Back") { go(f.step - 1) } }
        Spacer()
        Button("Cancel") { Asking.finish(false) }.keyboardShortcut(.cancelAction)
        next
      }
      .controlSize(.large).padding(.top, 20)
    }
    .padding(22)
    .frame(width: 460)
    .background(WindowGlass())
    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
    .ignoresSafeArea()
    .onReceive(tick) { _ in watchClipboard() }
  }

  private var progress: some View {
    HStack(spacing: 6) {
      ForEach(0..<4) { i in
        Capsule().fill(i <= f.step ? Color.accentColor : Color.primary.opacity(0.1)).frame(height: 4)
      }
    }
    .animation(.easeOut(duration: 0.25), value: f.step)
  }

  // MARK: The steps

  private var make: some View {
    VStack(alignment: .leading, spacing: 12) {
      say("Press Open Slack. Slack's page opens with Perch's app already written in, so there is nothing to choose.")
      bullets(["Pick your workspace, then press Next", "Press Create"])
      HStack(spacing: 8) {
        Button { openLink(SlackSetup.createLink); Feel.play(.sent) } label: { Label("Open Slack", systemImage: "arrow.up.right") }
          .buttonStyle(.borderedProminent)
        Button(f.showJSON ? "Hide the JSON" : "Show the JSON") { withAnimation(.easeOut(duration: 0.2)) { f.showJSON.toggle() }; Asking.refit() }
          .buttonStyle(.plain).foregroundStyle(.secondary).font(.system(size: 12.5, weight: .medium)).padding(.leading, 6)
      }
      if f.showJSON {
        VStack(alignment: .leading, spacing: 6) {
          say("If the page opens empty: press Create New App, From a manifest, pick your workspace, choose JSON and paste this.")
          ScrollView {
            Text(SlackSetup.json).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading).padding(10)
          }
          .frame(height: 130)
          .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
          Button { copy(SlackSetup.json) } label: { Label(f.copied ? "Copied" : "Copy JSON", systemImage: f.copied ? "checkmark" : "doc.on.doc") }
        }
      }
    }
  }

  private var install: some View {
    VStack(alignment: .leading, spacing: 12) {
      say("Slack now shows your new app's page.")
      bullets(["Press Install to Workspace", "Press Allow"])
      say("Your workspace may ask an admin to approve it first. Then come back here.").foregroundStyle(.tertiary)
    }
  }

  private var tokenStep: some View {
    VStack(alignment: .leading, spacing: 12) {
      bullets(["In Slack's sidebar, open OAuth & Permissions", "Copy the User OAuth Token. It starts with xoxp-"])
      say("Perch picks it up as soon as you copy it.")
      SecureField("", text: $f.token, prompt: Text("xoxp-")).textFieldStyle(.roundedBorder)
        .onSubmit { verify() }
      status
    }
  }

  private var channelStep: some View {
    VStack(alignment: .leading, spacing: 12) {
      bullets(["In Slack, right-click the channel for reviews", "Choose Copy, then Copy link"])
      say("Any channel you are in works, also one someone else made.")
      TextField("", text: $f.channel, prompt: Text("https://….slack.com/archives/C…")).textFieldStyle(.roundedBorder)
      if !f.channel.isEmpty, Slack.id(in: f.channel) == nil {
        Label("That is not a channel link yet", systemImage: "exclamationmark.circle").font(.system(size: 12.5)).foregroundStyle(Status.waiting.color)
      } else if Slack.id(in: f.channel) != nil {
        Label("Channel \(Slack.id(in: f.channel)!)", systemImage: "checkmark.circle.fill").font(.system(size: 12.5)).foregroundStyle(Status.approved.color)
      }
    }
  }

  @ViewBuilder private var status: some View {
    if f.checking {
      HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Asking Slack").font(.system(size: 12.5)).foregroundStyle(.secondary) }
    } else if let who = f.who {
      VStack(alignment: .leading, spacing: 4) {
        Label("You are \(who.name) in \(who.team)", systemImage: "checkmark.circle.fill").foregroundStyle(Status.approved.color)
        if !who.missing.isEmpty {
          Text("Missing \(who.missing.joined(separator: ", ")). Make the app again from step 1.").foregroundStyle(Status.waiting.color)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .font(.system(size: 12.5))
    } else if !f.problem.isEmpty {
      Label(f.problem, systemImage: "exclamationmark.circle").font(.system(size: 12.5)).foregroundStyle(Status.waiting.color)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder private var next: some View {
    switch f.step {
    case 0: Button("I made it") { go(1) }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
    case 1: Button("I installed it") { go(2) }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
    case 2:
      if f.who == nil { Button("Check") { verify() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(f.token.isEmpty || f.checking) }
      else { Button("Next") { go(3) }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(f.who?.missing.contains("chat:write") == true) }
    default:
      Button("Connect") { finish() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(Slack.id(in: f.channel) == nil)
    }
  }

  // MARK: Doing

  private func go(_ n: Int) {
    withAnimation(.easeOut(duration: 0.2)) { f.step = n; f.showJSON = false }
    Feel.play(.step)
    Asking.refit()
  }

  private func verify() {
    let t = f.token.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty, !f.checking else { return }
    f.checking = true; f.problem = ""; f.who = nil; Asking.refit()
    Task { @MainActor in
      switch await SlackSetup.check(t) {
      case .success(let w): f.who = w; Feel.play(.sent)
      case .failure(let e): f.problem = e.words
      }
      f.checking = false; Asking.refit()
    }
  }

  private func finish() {
    let t = f.token.trimmingCharacters(in: .whitespacesAndNewlines)
    if !t.isEmpty { Secret.save("slack-token", t); Since.mark("slack") }
    UserDefaults.standard.set(f.channel.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "slackChannel")
    Feel.play(.sent)
    Asking.finish(true)
  }

  /// A token or a channel link copied in Slack lands in its field by itself.
  private func watchClipboard() {
    let pb = NSPasteboard.general
    guard pb.changeCount != f.board else { return }
    f.board = pb.changeCount
    guard let s = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), s.count < 400 else { return }
    if f.step == 2, s.hasPrefix("xox"), s != f.token { f.token = s; verify() }
    if f.step == 3, s.contains("slack.com/archives/"), Slack.id(in: s) != nil { f.channel = s; Feel.play(.copied) }
  }

  private func copy(_ s: String) {
    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string)
    f.board = NSPasteboard.general.changeCount
    f.copied = true; Feel.play(.copied)
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { f.copied = false }
  }

  // MARK: Pieces

  private func say(_ s: String) -> Text {
    Text(s).font(.system(size: 13)).foregroundStyle(.secondary)
  }

  private func bullets(_ lines: [String]) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
        HStack(alignment: .firstTextBaseline, spacing: 9) {
          Text("\(i + 1)").font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(.secondary)
            .frame(width: 20, height: 20).background(Circle().fill(Color.primary.opacity(0.08)))
          Text(l).font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }
}
