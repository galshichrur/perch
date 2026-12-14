// Slack missions: a Slack message that asks something of you pops up at the bottom right of the screen as a
// GTA 6 side-quest card. Perch reads Slack with your own token, read-only, and has your AI command line tool
// write each card in the game's voice. Off until you turn it on in Settings, Connections.
//
// Read-only means read-only: the reader below can call only Slack's read methods. It never posts, reacts,
// marks anything read or changes anything in Slack.
import AppKit
import CoreText
import SwiftUI

// MARK: - The mission

struct Mission: Identifiable, Equatable {
  let id: String        // the conversation and the message's time, so one message is one mission
  let who: String       // the sender's first name
  let title: String     // the objective, in capitals
  let line: String      // what they said, short, in their own voice
  let place: String     // "#design", "Direct message"
  let icon: Icon
  let link: String?
  let at: Date

  var initial: String { who.first.map { String($0).uppercased() } ?? "?" }

  /// The glyph on the map pin next to the card.
  enum Icon: String, CaseIterable {
    case review, bug, fix, ship, meet, question, food, doc, money, chat
    var symbol: String {
      switch self {
      case .review: return "eye.fill"
      case .bug: return "ladybug.fill"
      case .fix: return "wrench.adjustable.fill"
      case .ship: return "shippingbox.fill"
      case .meet: return "person.2.fill"
      case .question: return "questionmark"
      case .food: return "fork.knife"
      case .doc: return "doc.text.fill"
      case .money: return "dollarsign"
      case .chat: return "bubble.left.fill"
      }
    }
  }

  /// The three cards from the game, as Slack would bring them. Shown by "Show a sample" and the picture test.
  static let samples: [Mission] = [
    Mission(id: "sample-1", who: "Jess", title: "BRING JESS COFFEE", line: "Iced americano please. I'm so sleepy",
            place: "", icon: .food, link: nil, at: Date().addingTimeInterval(-240)),
    Mission(id: "sample-2", who: "Dana", title: "REVIEW DANA'S PR", line: "This branch isn't going to merge itself",
            place: "#engineering", icon: .review, link: nil, at: Date().addingTimeInterval(-60)),
    Mission(id: "sample-3", who: "Sam", title: "FIX THE LOGIN BUG", line: "Pleaseeeeeee",
            place: "Direct message", icon: .bug, link: nil, at: Date()),
  ]
}

// MARK: - The look

/// The game's colors, read off its own cards, and its type.
enum GTA {
  static let card = Color(red: 0x29 / 255, green: 0x30 / 255, blue: 0x4A / 255)
  static let pink = Color(red: 0xDD / 255, green: 0x72 / 255, blue: 0xA8 / 255)
  static let badge = Color(red: 0xE8 / 255, green: 0xA0 / 255, blue: 0xC0 / 255)
  static let tag = Color(red: 0xDF / 255, green: 0x6D / 255, blue: 0xA0 / 255)
  static let ink = Color(red: 0x1E / 255, green: 0x22 / 255, blue: 0x36 / 255)
  static let pin = Color(red: 0x23 / 255, green: 0x28 / 255, blue: 0x3C / 255)
  static let soft = Color(red: 0xE6 / 255, green: 0xE8 / 255, blue: 0xF0 / 255)
  static let rule = Color(red: 0x48 / 255, green: 0x4D / 255, blue: 0x66 / 255)
  static let foot = Color(red: 0xA6 / 255, green: 0xAB / 255, blue: 0xC2 / 255)

  /// Barlow Condensed ships inside Perch (Contents/Resources/Fonts, SIL Open Font License). It is the closest
  /// free face to the game's titles. Without it, the system's condensed heavy stands in.
  private static let loaded: Bool = {
    var dirs = [Bundle.main.resourceURL?.appendingPathComponent("Fonts")]
    dirs.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/Fonts"))
    for dir in dirs.compactMap({ $0 }) {
      guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
      let fonts = files.filter { $0.pathExtension == "ttf" }
      guard !fonts.isEmpty else { continue }
      for f in fonts { CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil) }
      return NSFont(name: "BarlowCondensed-Bold", size: 12) != nil
    }
    return false
  }()

  static func title(_ size: CGFloat, semi: Bool = false) -> Font {
    loaded ? .custom(semi ? "BarlowCondensed-SemiBold" : "BarlowCondensed-Bold", size: size)
      : .system(size: size * 0.92, weight: semi ? .bold : .heavy).width(.condensed)
  }
  static func body(_ size: CGFloat) -> Font {
    NSFont(name: "HelveticaNeue", size: size) != nil ? .custom("HelveticaNeue", size: size) : .system(size: size)
  }
}

/// A map pin: a round head that narrows to a point.
struct PinShape: Shape {
  func path(in r: CGRect) -> Path {
    let rad = r.width / 2, c = CGPoint(x: r.midX, y: r.minY + rad), tip = CGPoint(x: r.midX, y: r.maxY)
    let a = acos(min(1, rad / max(rad, tip.y - c.y)))   // where the sides leave the head
    var p = Path()
    p.move(to: tip)
    let from = Double.pi / 2 + a, to = Double.pi / 2 - a + 2 * .pi
    for i in 0...48 {
      let t = from + (to - from) * Double(i) / 48
      p.addLine(to: CGPoint(x: c.x + rad * cos(t), y: c.y + rad * sin(t)))
    }
    p.closeSubpath()
    return p
  }
}

/// The pin beside a card, the way the game marks a quest on the map: a dark pin with the quest's glyph, a heart,
/// a broken white ring, and under it how long ago it came in, where the game shows the distance.
struct MissionPin: View {
  let icon: Mission.Icon
  let at: Date

  var body: some View {
    VStack(spacing: 2) {
      ZStack {
        Circle().trim(from: 0, to: 0.37).rotation(.degrees(108))
          .stroke(.white, style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
        Circle().trim(from: 0, to: 0.24).rotation(.degrees(-12))
          .stroke(.white, style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
        PinShape().fill(GTA.pin).frame(width: 25, height: 32)
          .overlay(alignment: .top) {
            Image(systemName: icon.symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(GTA.pink)
              .frame(width: 25, height: 25)
          }
          .offset(y: 1)
        Image(systemName: "heart.fill").font(.system(size: 11.5)).foregroundStyle(GTA.pink)
          .shadow(color: .black.opacity(0.25), radius: 1)
          .offset(x: 13, y: -15)
      }
      .frame(width: 50, height: 50)
      TimelineView(.periodic(from: .now, by: 30)) { ctx in
        Text(Self.age(at, ctx.date)).font(GTA.title(15.5)).foregroundStyle(.white)
          .shadow(color: .black.opacity(0.9), radius: 0, x: 1, y: 0).shadow(color: .black.opacity(0.9), radius: 0, x: -1, y: 0)
          .shadow(color: .black.opacity(0.9), radius: 0, x: 0, y: 1).shadow(color: .black.opacity(0.9), radius: 0, x: 0, y: -1)
      }
    }
    .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
  }

  static func age(_ at: Date, _ now: Date) -> String {
    let s = Int(now.timeIntervalSince(at))
    return s < 60 ? "now" : s < 3600 ? "\(s / 60) min" : s < 86400 ? "\(s / 3600) hr" : "\(s / 86400) d"
  }
}

/// The hollow pin before the place, at the foot of the card.
private struct PlaceGlyph: View {
  var body: some View {
    ZStack(alignment: .top) {
      PinShape().stroke(GTA.foot, lineWidth: 1.4).frame(width: 11, height: 14)
      Circle().stroke(GTA.foot, lineWidth: 1.3).frame(width: 3.6, height: 3.6).padding(.top, 3.7)
    }
  }
}

/// One card, drawn the way the game draws a new quest: the pink rule along the top, the letter in its pink square,
/// the objective in condensed capitals, "+♥ … will appreciate this", their words, and where it came from.
struct MissionCard: View {
  static let width: CGFloat = 384
  let m: Mission
  var fresh = true
  var open: () -> Void = {}
  var close: () -> Void = {}
  @StateObject private var hover = Box(false)
  @StateObject private var drawn = Box(false)

  var body: some View {
    HStack(alignment: .center, spacing: 8) {
      MissionPin(icon: m.icon, at: m.at)
      card
    }
    .onAppear { withAnimation(.easeOut(duration: 0.55).delay(0.12)) { drawn.v = true } }
  }

  private var card: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: 14) {
        Text(m.initial).font(GTA.title(23, semi: true)).foregroundStyle(GTA.ink)
          .frame(width: 38, height: 38).background(GTA.badge)
        Text(m.title).font(GTA.title(28)).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.75)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 4)
        Button(action: close) {
          Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white.opacity(hover.v ? 0.95 : 0.42))
            .frame(width: 22, height: 22)
            .background(Circle().fill(.white.opacity(hover.v ? 0.12 : 0)))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hover.v = $0 }
        .help("Dismiss")
      }
      .padding(.top, 17)
      HStack(spacing: 7) {
        HStack(spacing: 1) {
          Text("+").font(.system(size: 12, weight: .heavy)).foregroundStyle(GTA.pink)
          Image(systemName: "heart.fill").font(.system(size: 13)).foregroundStyle(GTA.pink)
        }
        Text("\(m.who) will appreciate this").font(GTA.body(15.5)).foregroundStyle(GTA.soft).lineLimit(1)
      }
      .padding(.top, 14)
      Text(m.line).font(GTA.body(15.5)).foregroundStyle(.white).lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 9)
      if !m.place.isEmpty {
        Rectangle().fill(GTA.rule).frame(height: 1).padding(.top, 15)
        HStack(spacing: 7) {
          PlaceGlyph()
          Text(m.place).font(GTA.body(14)).foregroundStyle(GTA.foot).lineLimit(1)
        }
        .padding(.top, 11)
      }
    }
    .padding(.leading, 16).padding(.trailing, 10).padding(.bottom, 16)
    .frame(width: Self.width, alignment: .leading)
    .background(GTA.card.opacity(0.97))
    .overlay(alignment: .topLeading) {
      // The pink rule draws itself in from the left, the way the game's card arrives.
      GTA.pink.frame(width: drawn.v ? Self.width : 0, height: 3)
    }
    .overlay(alignment: .topTrailing) {
      if fresh {
        Text("NEW QUEST").font(GTA.title(14)).tracking(0.6).foregroundStyle(GTA.ink)
          .padding(.horizontal, 7).frame(height: 20).background(GTA.tag)
          .padding(.top, 3).padding(.trailing, 14)
          .transition(.opacity)
      }
    }
    .shadow(color: .black.opacity(0.32), radius: 14, y: 6)
    .contentShape(Rectangle())
    .onTapGesture(perform: open)
    .help(m.link == nil ? "" : "Open in Slack")
  }
}

// MARK: - The stack at the bottom right

/// The cards on screen. The newest is at the bottom, older ones move up. A few at a time: the rest wait and come
/// back as you close cards. A card stays until you close it, or press it to go to the message.
@MainActor
final class MissionBoard: ObservableObject {
  static let shared = MissionBoard()
  static let most = 3

  @Published private(set) var shown: [Mission] = []   // oldest first, so the newest sits at the bottom
  @Published private(set) var waiting: [Mission] = []  // newest last
  private(set) var panel: NSPanel?
  private var size: CGSize = .zero

  func post(_ m: Mission, sound: Bool = true) {
    guard !shown.contains(where: { $0.id == m.id }), !waiting.contains(where: { $0.id == m.id }) else { return }
    show()
    withAnimation(.spring(response: 0.5, dampingFraction: 0.82)) {
      shown.append(m)
      if shown.count > Self.most { waiting.append(shown.removeFirst()) }
      if waiting.count > 30 { waiting.removeFirst(waiting.count - 30) }
    }
    refit()
    if sound { Feel.play(.mission) }
  }

  func close(_ id: String) {
    withAnimation(.spring(response: 0.42, dampingFraction: 0.9)) {
      shown.removeAll { $0.id == id }
      if shown.count < Self.most, let back = waiting.popLast() { shown.insert(back, at: 0) }
    }
    refit()
    if shown.isEmpty { hideSoon() }
  }

  func closeAll() {
    withAnimation(.easeOut(duration: 0.25)) { shown = []; waiting = [] }
    hideSoon()
  }

  private func show() {
    if panel == nil {
      let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel],
                      backing: .buffered, defer: false)
      p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
      p.level = .statusBar; p.hidesOnDeactivate = false; p.isReleasedWhenClosed = false
      p.becomesKeyOnlyIfNeeded = true
      p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
      let host = NSHostingView(rootView: MissionStackView(board: self))
      host.sizingOptions = []
      p.contentView = host
      panel = p
    }
    panel?.alphaValue = 1
    panel?.orderFrontRegardless()
  }

  private func hideSoon() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
      guard let self, self.shown.isEmpty else { return }
      self.panel?.orderOut(nil)
    }
  }

  /// The stack's own size, as SwiftUI lays it out. The panel grows at once and shrinks once the leaving card is gone,
  /// so nothing is cut while it moves. It keeps to the bottom right corner of the screen in use.
  private func refit() {
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      // Measured on a copy without the outer frame, which would let it take any size.
      self.fit(NSHostingView(rootView: MissionStackView(board: self, measuring: true)).fittingSize)
    }
  }

  private func fit(_ s: CGSize) {
    size = s
    let place = { [weak self] in
      guard let self, let p = self.panel, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
      let f = screen.visibleFrame
      let w = self.size.width, h = self.size.height
      p.setFrame(NSRect(x: f.maxX - w, y: f.minY, width: w, height: h), display: true)
    }
    if let p = panel, s.height < p.frame.height {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in if self?.size == s { place() } }
    } else {
      place()
    }
  }
}

struct MissionStackView: View {
  @ObservedObject var board: MissionBoard
  var measuring = false

  var body: some View {
    if measuring { stack } else { stack.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing) }
  }

  private var stack: some View {
    VStack(alignment: .trailing, spacing: 12) {
      if !board.waiting.isEmpty {
        Text("+\(board.waiting.count) MORE \(board.waiting.count == 1 ? "QUEST" : "QUESTS")")
          .font(GTA.title(14)).tracking(0.6).foregroundStyle(GTA.ink)
          .padding(.horizontal, 8).frame(height: 21).background(GTA.badge)
          .transition(.opacity)
      }
      ForEach(board.shown) { m in
        MissionCard(m: m, fresh: m.id == board.shown.last?.id,
                    open: {
                      if let link = m.link { openLink(link) }
                      board.close(m.id)
                    },
                    close: { board.close(m.id) })
          .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                  removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .trailing))))
      }
    }
    .padding(EdgeInsets(top: 22, leading: 22, bottom: 20, trailing: 20))   // room for the shadows
    .fixedSize()
  }
}

// MARK: - Reading Slack, read-only

/// Slack's Web API with your token. Only the methods in `allowed` can be called, and each of them only reads.
enum SlackRead {
  static let allowed: Set<String> = ["auth.test", "conversations.list", "users.conversations", "conversations.history", "conversations.replies", "users.info"]
  /// The user token scopes missions need. All of them only read.
  static let scopes = ["channels:read", "channels:history", "groups:read", "groups:history",
                       "im:read", "im:history", "mpim:read", "mpim:history", "users:read"]

  enum Failure: Error { case limited(TimeInterval), slack(String), network }

  struct Me { let id, team, teamURL, name, teamName: String; let scopes: Set<String> }

  struct Convo {
    let id: String
    let kind: String     // im, mpim, channel
    let name: String     // the channel's name, or the other person's id in a direct message
  }

  struct Message {
    let channel: String
    let ts: String
    let user: String
    let text: String
    let thread: String?
  }

  private static func call(_ method: String, _ query: [String: String], token: String) async throws -> ([String: Any], HTTPURLResponse?) {
    precondition(allowed.contains(method), "Slack missions only read")
    var c = URLComponents(string: "https://slack.com/api/" + method)!
    c.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
    var req = URLRequest(url: c.url!, timeoutInterval: 20)
    req.httpMethod = "GET"
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    guard let (data, resp) = try? await URLSession.shared.data(for: req) else { throw Failure.network }
    let http = resp as? HTTPURLResponse
    if http?.statusCode == 429 {
      throw Failure.limited(TimeInterval(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60)
    }
    guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.network }
    if j["ok"] as? Bool != true { throw Failure.slack(j["error"] as? String ?? "unknown_error") }
    return (j, http)
  }

  static func publicChannel(_ name: String, token: String) async throws -> String? {
    do {
      return try await Slack.lookup(name) { cursor in
        var query = ["types": "public_channel", "exclude_archived": "true", "limit": "200"]
        if !cursor.isEmpty { query["cursor"] = cursor }
        let (result, _) = try await call("conversations.list", query, token: token)
        guard let channels = result["channels"] as? [[String: Any]] else { throw Failure.network }
        return (channels, (result["response_metadata"] as? [String: Any])?["next_cursor"] as? String ?? "")
      }
    } catch Failure.slack("missing_scope") { throw SlackSetupError("Reconnect Slack with channels:read or paste the channel link.") }
    catch Failure.slack(let code) { throw SlackSetupError(Slack.plain(code)) }
    catch Failure.limited(let seconds) { throw SlackSetupError("Slack rate limit. Try again in \(Int(seconds)) seconds.") }
    catch { throw SlackSetupError("Could not load Slack channels. Nothing was posted.") }
  }

  static func me(token: String) async throws -> Me {
    let (j, http) = try await call("auth.test", [:], token: token)
    let scopes = Set((http?.value(forHTTPHeaderField: "x-oauth-scopes") ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    return Me(id: j["user_id"] as? String ?? "", team: j["team_id"] as? String ?? "", teamURL: j["url"] as? String ?? "",
              name: j["user"] as? String ?? "", teamName: j["team"] as? String ?? "", scopes: scopes)
  }

  /// The kinds of conversation the token may both list and read.
  static func kinds(_ scopes: Set<String>) -> [String] {
    [("im", "im"), ("mpim", "mpim"), ("public_channel", "channels"), ("private_channel", "groups")]
      .filter { scopes.contains("\($0.1):read") && scopes.contains("\($0.1):history") }.map(\.0)
  }

  static func convos(token: String, kinds: [String]) async throws -> [Convo] {
    var out: [Convo] = [], cursor = ""
    for _ in 0..<8 {
      var q = ["types": kinds.joined(separator: ","), "exclude_archived": "true", "limit": "200"]
      if !cursor.isEmpty { q["cursor"] = cursor }
      let (j, _) = try await call("users.conversations", q, token: token)
      for c in j["channels"] as? [[String: Any]] ?? [] {
        guard let id = c["id"] as? String else { continue }
        if c["is_im"] as? Bool == true {
          if c["is_user_deleted"] as? Bool == true { continue }
          out.append(Convo(id: id, kind: "im", name: c["user"] as? String ?? ""))
        } else if c["is_mpim"] as? Bool == true {
          out.append(Convo(id: id, kind: "mpim", name: ""))
        } else {
          out.append(Convo(id: id, kind: "channel", name: c["name"] as? String ?? ""))
        }
      }
      cursor = ((j["response_metadata"] as? [String: Any])?["next_cursor"] as? String) ?? ""
      if cursor.isEmpty { break }
    }
    return out
  }

  /// New messages in one conversation, oldest first.
  static func history(token: String, channel: String, after: String) async throws -> [Message] {
    let (j, _) = try await call("conversations.history", ["channel": channel, "oldest": after, "limit": "30"], token: token)
    let quiet: Set<String> = ["channel_join", "channel_leave", "channel_topic", "channel_purpose", "channel_name",
                              "bot_message", "message_changed", "message_deleted", "pinned_item", "reminder_add", "huddle_thread"]
    return (j["messages"] as? [[String: Any]] ?? []).compactMap { m in
      guard let ts = m["ts"] as? String, let user = m["user"] as? String, m["bot_id"] == nil else { return nil }
      if let sub = m["subtype"] as? String, quiet.contains(sub) { return nil }
      let text = m["text"] as? String ?? ""
      guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
      return Message(channel: channel, ts: ts, user: user, text: text, thread: m["thread_ts"] as? String)
    }
    .sorted { (Double($0.ts) ?? 0) < (Double($1.ts) ?? 0) }
  }

  /// Your own messages in a channel since `after` that have replies, with the time of the newest reply.
  static func threads(token: String, channel: String, me: String, after: String) async throws -> [(ts: String, latest: String)] {
    let (j, _) = try await call("conversations.history", ["channel": channel, "oldest": after, "limit": "200"], token: token)
    return (j["messages"] as? [[String: Any]] ?? []).compactMap { m in
      guard m["user"] as? String == me, let ts = m["ts"] as? String, let latest = m["latest_reply"] as? String,
            (m["reply_count"] as? Int ?? 0) > 0 else { return nil }
      return (ts, latest)
    }
  }

  /// The replies in one thread after `after`, oldest first, without the message that started it.
  static func replies(token: String, channel: String, thread: String, after: String) async throws -> [Message] {
    let (j, _) = try await call("conversations.replies", ["channel": channel, "ts": thread, "oldest": after, "limit": "50"], token: token)
    return (j["messages"] as? [[String: Any]] ?? []).compactMap { m in
      guard let ts = m["ts"] as? String, ts != thread, (Double(ts) ?? 0) > (Double(after) ?? 0),
            let user = m["user"] as? String, m["bot_id"] == nil, m["subtype"] == nil else { return nil }
      let text = m["text"] as? String ?? ""
      guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
      return Message(channel: channel, ts: ts, user: user, text: text, thread: thread)
    }
    .sorted { (Double($0.ts) ?? 0) < (Double($1.ts) ?? 0) }
  }

  /// A person's first name as they show it.
  static func firstName(token: String, user: String) async throws -> String {
    let (j, _) = try await call("users.info", ["user": user], token: token)
    let u = j["user"] as? [String: Any] ?? [:], p = u["profile"] as? [String: Any] ?? [:]
    let full = [p["first_name"], p["display_name"], p["real_name"], u["real_name"], u["name"]]
      .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? "Someone"
    return String(full.split(separator: " ").first ?? Substring(full))
  }
}

// MARK: - Watching

/// Watches Slack while missions are on. Every minute it reads what is new in your direct messages, group
/// messages and the channels where someone mentions you, and hands what asks something of you to the AI.
@MainActor
final class Missions: ObservableObject {
  static let shared = Missions()

  enum State: Equatable {
    case off, checking
    case noToken
    case needsScopes([String])
    case broken(String)
    case watching(Int)
  }

  @Published private(set) var state: State = .off
  @Published private(set) var whoAmI = ""      // "gal in Cabinet"
  @Published private(set) var missing: [String] = []

  static var isOn: Bool { UserDefaults.standard.bool(forKey: "missions") }


  private var loop: Task<Void, Never>?
  private var me: SlackRead.Me?
  private var convos: [SlackRead.Convo] = []
  private var convosAt = Date.distantPast
  private var turn = 0
  private var names: [String: String] = UserDefaults.standard.dictionary(forKey: "missions.names") as? [String: String] ?? [:]
  /// The newest message already read, per conversation. Older ones are never read again.
  private var seen: [String: String] = UserDefaults.standard.dictionary(forKey: "missions.seen") as? [String: String] ?? [:]
  /// When each conversation last had a new message, so busy ones are read every minute and quiet ones in turn.
  private var lively: [String: Double] = [:]
  /// The newest reply already read in each thread you started, by "channel/ts".
  private var replied: [String: String] = UserDefaults.standard.dictionary(forKey: "missions.replied") as? [String: String] ?? [:]
  private var threadTurn = 0

  func start() {
    guard Self.isOn, loop == nil else { return }
    state = .checking
    loop = Task { [weak self] in
      while !Task.isCancelled {
        guard let wait = await self?.round() else { return }
        try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
      }
    }
  }

  func stop() {
    loop?.cancel(); loop = nil
    me = nil; convos = []; convosAt = .distantPast
    whoAmI = ""; missing = []
    state = .off
  }

  func setOn(_ on: Bool) {
    UserDefaults.standard.set(on, forKey: "missions")
    if on { start() } else { stop() }
  }

  /// After a new token or new scopes: read who we are again and start over.
  func recheck() {
    stop()
    start()
  }

  private static func now() -> String { String(format: "%.6f", Date().timeIntervalSince1970) }

  /// One look at Slack. Returns how long to wait before the next one.
  private func round() async -> TimeInterval {
    guard let token = Secret.get("slack-token") else { state = .noToken; return 30 }
    return await poll(token: token, identify: SlackRead.me)
  }

  func poll(token: String, identify: (String) async throws -> SlackRead.Me) async -> TimeInterval {
    do {
      if me == nil {
        let m = try await identify(token)
        try Task.checkCancellation()
        me = m
        whoAmI = "\(m.name) in \(m.teamName)"
        missing = SlackRead.scopes.filter { !m.scopes.contains($0) }
      }
      guard let me else { return 60 }
      let kinds = SlackRead.kinds(me.scopes)
      if kinds.isEmpty { state = .needsScopes(missing); self.me = nil; return 45 }
      if Date().timeIntervalSince(convosAt) > 20 * 60 {
        let channels = try await SlackRead.convos(token: token, kinds: kinds)
        try Task.checkCancellation()
        convos = channels
        convosAt = Date()
      }
      state = .watching(convos.count)
      var found: [(SlackRead.Message, SlackRead.Convo)] = []
      let fresh = seen.isEmpty
      if fresh || UserDefaults.standard.string(forKey: "missions.started") == nil {
        UserDefaults.standard.set(Self.now(), forKey: "missions.started")
      }
      let started = UserDefaults.standard.string(forKey: "missions.started") ?? Self.now()
      for c in pick() {
        guard !Task.isCancelled else { return 60 }
        // The first time missions run, every conversation starts from now. A conversation that turns up later, like a
        // new direct message, is read from when missions started, so the message that opened it is not lost.
        guard let after = seen[c.id] ?? (fresh ? nil : started) else { seen[c.id] = Self.now(); continue }
        // A night away does not come back as a pile: only the last two hours count.
        let floor = Date().timeIntervalSince1970 - 2 * 3600
        let from = String(format: "%.6f", max(Double(after) ?? floor, floor))
        let msgs = try await SlackRead.history(token: token, channel: c.id, after: from)
        try Task.checkCancellation()
        if let last = msgs.last { seen[c.id] = last.ts; lively[c.id] = Double(last.ts) ?? 0 }
        for m in msgs where m.user != me.id && Self.forMe(m, in: c, me: me.id) { found.append((m, c)) }
      }
      UserDefaults.standard.set(seen, forKey: "missions.seen")
      found += try await threadReplies(token: token, me: me, started: started)
      try Task.checkCancellation()
      if !found.isEmpty { await write(found.suffix(10).map { $0 }, token: token, me: me) }
      return 60
    } catch SlackRead.Failure.limited(let s) {
      return max(s, 30)
    } catch SlackRead.Failure.slack(let code) {
      guard !Task.isCancelled else { return 0 }
      me = nil
      state = .broken(Slack.plain(code))
      return code == "invalid_auth" || code == "token_revoked" ? 300 : 120
    } catch {
      return 90
    }
  }

  /// Replies under your own messages, like a review back under a pull request you posted: they name nobody, but
  /// they are for you. A few channels a minute, in turn, looking back two days; a thread is only opened when it has
  /// a reply newer than the last one read.
  private func threadReplies(token: String, me: SlackRead.Me, started: String) async throws -> [(SlackRead.Message, SlackRead.Convo)] {
    let channels = convos.filter { $0.kind == "channel" }
    guard !channels.isEmpty else { return [] }
    let back = String(format: "%.6f", Date().timeIntervalSince1970 - 2 * 86400)
    let floor = max(Double(started) ?? 0, Date().timeIntervalSince1970 - 2 * 3600)
    var out: [(SlackRead.Message, SlackRead.Convo)] = []
    for i in 0..<min(4, channels.count) {
      try Task.checkCancellation()
      let c = channels[(threadTurn + i) % channels.count]
      let threads = try await SlackRead.threads(token: token, channel: c.id, me: me.id, after: back)
      try Task.checkCancellation()
      for t in threads {
        let key = c.id + "/" + t.ts
        let after = replied[key] ?? String(format: "%.6f", floor)
        guard (Double(t.latest) ?? 0) > (Double(after) ?? 0) else { continue }
        let msgs = try await SlackRead.replies(token: token, channel: c.id, thread: t.ts, after: after)
        try Task.checkCancellation()
        replied[key] = t.latest
        for m in msgs where m.user != me.id { out.append((m, SlackRead.Convo(id: c.id, kind: "thread", name: c.name))) }
      }
    }
    threadTurn = (threadTurn + 4) % max(channels.count, 1)
    // Threads older than the look-back are forgotten.
    let old = Date().timeIntervalSince1970 - 3 * 86400
    replied = replied.filter { (Double($0.key.split(separator: "/").last ?? "") ?? 0) > old }
    UserDefaults.standard.set(replied, forKey: "missions.replied")
    return out
  }

  /// Which conversations to read this minute: the busy ones every time, and the rest a few at a time, in turn.
  private func pick() -> [SlackRead.Convo] {
    let recent = Date().timeIntervalSince1970 - 6 * 3600
    let hot = convos.filter { (lively[$0.id] ?? 0) > recent }
    let cold = convos.filter { (lively[$0.id] ?? 0) <= recent }
    // Slack lets a token read about fifty times a minute. Stay well under it.
    let budget = 32   // and up to four more for replies in your threads
    var out = Array(hot.prefix(20))
    let room = max(0, budget - out.count)
    guard !cold.isEmpty, room > 0 else { return out }
    // Direct messages come round twice as often as channels.
    let order = cold.filter { $0.kind != "channel" } + cold.filter { $0.kind != "channel" } + cold.filter { $0.kind == "channel" }
    for i in 0..<min(room, order.count) {
      let c = order[(turn + i) % order.count]
      if !out.contains(where: { $0.id == c.id }) { out.append(c) }
    }
    turn = (turn + room) % max(order.count, 1)
    return out
  }

  /// A direct or group message is always for you. In a channel, only when it names you or everyone.
  static func forMe(_ m: SlackRead.Message, in c: SlackRead.Convo, me: String) -> Bool {
    if c.kind != "channel" { return true }
    return m.text.contains("<@\(me)>") || m.text.contains("<!here") || m.text.contains("<!channel")
  }

  private func name(_ user: String, token: String) async -> String {
    if let n = names[user] { return n }
    guard !Task.isCancelled, let n = try? await SlackRead.firstName(token: token, user: user), !Task.isCancelled else { return "Someone" }
    names[user] = n
    UserDefaults.standard.set(names, forKey: "missions.names")
    return n
  }

  /// Slack's markup, as people read it: <@U1> is @Jess, <#C1|eng> is #eng, a link is its label.
  private func plain(_ text: String, token: String) async -> String {
    var out = text
    let rx = try! NSRegularExpression(pattern: "<([^>]+)>")
    for m in rx.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
      guard let r = Range(m.range, in: text), let inner = Range(m.range(at: 1), in: text) else { continue }
      let body = String(text[inner])
      let parts = body.split(separator: "|", maxSplits: 1).map(String.init)
      var said = ""
      if body.hasPrefix("@") { said = "@" + (await name(String(parts[0].dropFirst()), token: token)) }
      else if body.hasPrefix("#") { said = "#" + (parts.count > 1 ? parts[1] : "channel") }
      else if body.hasPrefix("!") { said = "@" + (parts.count > 1 ? parts[1].replacingOccurrences(of: "@", with: "") : String(parts[0].dropFirst())) }
      else { said = parts.count > 1 ? parts[1] : "a link" }
      out.replaceSubrange(r, with: said)
    }
    return out.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
  }

  private func write(_ found: [(SlackRead.Message, SlackRead.Convo)], token: String, me: SlackRead.Me) async {
    var asks: [Ask] = []
    for (i, (m, c)) in found.enumerated() {
      let who = await name(m.user, token: token)
      let place = c.kind == "im" ? "Direct message" : c.kind == "mpim" ? "Group message"
        : c.kind == "thread" ? "Thread in #" + c.name : "#" + c.name
      var link: String? = nil
      if !me.teamURL.isEmpty {
        link = me.teamURL + "archives/\(c.id)/p" + m.ts.replacingOccurrences(of: ".", with: "")
        if let t = m.thread, t != m.ts { link! += "?thread_ts=\(t)&cid=\(c.id)" }
      }
      asks.append(Ask(n: i + 1, id: c.id + "/" + m.ts, who: who, place: place, text: await plain(m.text, token: token),
                      link: link, at: Date(timeIntervalSince1970: Double(m.ts) ?? Date().timeIntervalSince1970)))
    }
    let myName = await name(me.id, token: token)
    guard !Task.isCancelled, let owner = loop else { return }
    let made = await Self.cards(for: asks, me: myName)
    for (k, mission) in made.enumerated() {
      DispatchQueue.main.asyncAfter(deadline: .now() + Double(k) * 0.7) {
        if !owner.isCancelled { MissionBoard.shared.post(mission) }
      }
    }
  }

  // MARK: Writing the cards

  struct Ask {
    let n: Int
    let id, who, place, text: String
    let link: String?
    let at: Date
  }

  /// Short on purpose: it runs on a small model, often, and the cards are a few words each.
  static let voice = """
  You write GTA 6 side-quest cards from Slack messages sent to ME. Answer every message, in order, with its number.
  keep is true for every message that says something real to ME: an ask, a question, a greeting or anything that \
  waits for my reply in a Direct message, a review or feedback on my work (left comments, approved, needs changes, \
  one nit), a reply in a thread I started, news about something of mine, a question to a group I could answer.
  keep is false only for noise: ok, thanks, thank you, lol, nice, +1, emoji alone, a joke, chatter in a channel \
  that is not about me, an announcement for everyone.
  When keep is true, also write:
  - title: what to do next as a GTA mission objective. 2 to 5 words, imperative, ALL CAPS, no punctuation except \
  an apostrophe. Name the sender by first name, never he, she, him or her. Like: BRING JESS COFFEE, REVIEW DANA'S \
  PR, FIX THE LOGIN BUG, READ DANA'S REVIEW, ANSWER YOAV, CHECK NOA'S UPDATE.
  - line: the sender's own words cut to one short casual line, at most 45 characters. Keep their voice, slang and \
  stretched letters, like "Pleaseeeee". No quotes, emoji, @names or links.
  - icon: one of review, bug, fix, ship, meet, question, food, doc, money, chat.
  JSON only: {"cards":[{"n":1,"keep":true,"title":"...","line":"...","icon":"..."},{"n":2,"keep":false}]}
  """

  static func cards(for asks: [Ask], me: String) async -> [Mission] {
    guard !asks.isEmpty else { return [] }
    let data = "ME: \(me)\n" + asks.map { "\($0.n) | \($0.who) in \($0.place.replacingOccurrences(of: "Thread in", with: "a thread I started in")): \(String($0.text.prefix(500)).replacingOccurrences(of: "\n", with: " "))" }
      .joined(separator: "\n")
    guard let ai = Assistant.current, let j = await ai.ask(voice, data, timeout: 60),
          let list = j["cards"] as? [[String: Any]] else {
      // With no AI to read them, every message that reached you becomes a plain card.
      return asks.map { plainCard($0) }
    }
    return list.compactMap { o in
      guard o["keep"] as? Bool == true, let n = (o["n"] as? Int) ?? Int(o["n"] as? String ?? ""), let a = asks.first(where: { $0.n == n }) else { return nil }
      let title = (o["title"] as? String ?? "").uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
      let line = (o["line"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "\"“” \n"))
      guard !title.isEmpty else { return plainCard(a) }
      return Mission(id: a.id, who: a.who, title: String(title.prefix(40)), line: line.isEmpty ? short(a.text) : String(line.prefix(60)),
                     place: a.place, icon: Mission.Icon(rawValue: o["icon"] as? String ?? "") ?? .chat, link: a.link, at: a.at)
    }
  }

  private static func plainCard(_ a: Ask) -> Mission {
    Mission(id: a.id, who: a.who, title: "ANSWER \(a.who.uppercased())", line: short(a.text), place: a.place, icon: .chat, link: a.link, at: a.at)
  }

  private static func short(_ s: String) -> String {
    let one = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    return one.count <= 48 ? one : String(one.prefix(46)).trimmingCharacters(in: .whitespaces) + "…"
  }
}
