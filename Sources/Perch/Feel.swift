// The small sounds and trackpad taps that say something happened. Every moment has one voice, kept here, so
// the same thing always sounds the same and Settings can turn sounds or taps off.
import AppKit

@MainActor
enum Feel {
  enum Moment: CaseIterable {
    case merged        // a pull request landed
    case approved      // a yes, yours or the reviewer's
    case blocked       // a review asks for changes
    case asked         // someone wants your review
    case mission       // a Slack message became a mission card
    case news          // any other change of state
    case sent          // a link, a review or a message left
    case copied
    case serverUp, serverStopped, serverFailed
    case picked        // one side of a conflict chosen
    case settled       // conflicts pushed
    case failed        // an action that did not go through
    case tap           // a press worth feeling, with no sound
    case step          // a switch between sides, a fold, a zoom step

    /// The system sound and how loud. All of them ship with macOS, so the app carries no sound files.
    var sound: (name: String, volume: Float)? {
      switch self {
      case .merged: return ("Hero", 0.55)
      case .approved: return ("Glass", 0.6)
      case .blocked: return ("Purr", 0.5)
      case .asked: return ("Ping", 0.3)
      case .mission: return ("Blow", 0.32)
      case .news: return ("Tink", 0.3)
      case .sent: return ("Bottle", 0.32)
      case .copied: return ("Tink", 0.28)
      case .serverUp: return ("Submarine", 0.3)
      case .serverStopped: return ("Pop", 0.3)
      case .serverFailed, .failed: return ("Basso", 0.28)
      case .picked: return ("Pop", 0.22)
      case .settled: return ("Glass", 0.45)
      case .tap, .step: return nil
      }
    }

    var tap: NSHapticFeedbackManager.FeedbackPattern {
      switch self {
      case .merged, .approved, .settled, .serverUp, .mission: return .levelChange
      case .step, .picked, .copied: return .alignment
      default: return .generic
      }
    }

    var name: String {
      switch self {
      case .merged: return "Merged"
      case .approved: return "Approved"
      case .blocked: return "Changes asked"
      case .asked: return "Review wanted"
      case .mission: return "New mission"
      case .news: return "News"
      case .sent: return "Sent"
      case .copied: return "Copied"
      case .serverUp: return "Server up"
      case .serverStopped: return "Server stopped"
      case .serverFailed, .failed: return "Did not work"
      case .picked: return "Picked"
      case .settled: return "Conflicts settled"
      case .tap, .step: return ""
      }
    }
  }

  static var sounds: Bool {
    get { !UserDefaults.standard.bool(forKey: "soundsOff") }
    set { UserDefaults.standard.set(!newValue, forKey: "soundsOff") }
  }
  static var taps: Bool {
    get { !UserDefaults.standard.bool(forKey: "tapsOff") }
    set { UserDefaults.standard.set(!newValue, forKey: "tapsOff") }
  }

  /// Tests and pictures taken without a screen make no noise.
  private static let mute = CommandLine.arguments.contains { $0 == "--snapshot" || ($0.hasPrefix("--") && $0.hasSuffix("test")) }
  private static var last: [String: Date] = [:]

  static func play(_ m: Moment) {
    guard !mute else { return }
    if taps { NSHapticFeedbackManager.defaultPerformer.perform(m.tap, performanceTime: .now) }
    guard sounds, let s = m.sound else { return }
    sound(s.name, s.volume)
  }

  /// One system sound by name. The same one twice in a breath plays once, so a burst of news is not a drum roll.
  static func sound(_ name: String, _ volume: Float) {
    guard !mute, sounds else { return }
    if let t = last[name], Date().timeIntervalSince(t) < 0.12 { return }
    last[name] = Date()
    guard let s = NSSound(named: name)?.copy() as? NSSound else { return }
    s.volume = volume
    s.play()
  }

  /// Every sound in a row, for Settings: what each moment sounds like.
  static let tour: [Moment] = [.copied, .picked, .sent, .asked, .serverUp, .blocked, .approved, .merged]
}
