import AppKit
import Security

/// Keeps the app on the latest published build. It asks where "latest" points, and when that is newer it
/// downloads the build, checks it was signed with Perch's certificate, swaps the app and starts it again.
/// The swap waits until the window is out of sight, so it never happens under the user's hands.
@MainActor
enum Updater {
  static let releases = "https://github.com/galshichrur/perch/releases/latest"
  static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

  /// A build made by `./build.sh dev`. It stays as built: it never looks for a newer one by itself.
  static var dev: Bool { Bundle.main.object(forInfoDictionaryKey: "PerchDev") as? Bool == true }

  private static var staged: URL?     // a checked newer app, waiting for a good moment
  private static let checks = Checks()
  private static var timer: Timer?
  private static var windowVisible: () -> Bool = { true }

  static func start(windowVisible: @escaping () -> Bool) {
    guard Bundle.main.bundlePath.hasSuffix(".app"), !dev else { return }
    self.windowVisible = windowVisible
    Task { try? await Task.sleep(nanoseconds: 15_000_000_000); _ = await check() }
    // Every hour while awake. The timer stands still while the Mac sleeps, so waking up checks too,
    // once the network is back.
    timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
      Task { @MainActor in _ = await check() }
    }
    timer?.tolerance = 300
    NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
      Task { @MainActor in try? await Task.sleep(nanoseconds: 30_000_000_000); _ = await check() }
    }
  }

  /// The window went out of sight or came back. A waiting update goes in when nobody is looking.
  static func visibilityChanged() { if staged != nil, !windowVisible() { install() } }

  enum Result { case current, ready(String), failed(String) }

  @MainActor final class Checks {
    private var running: Task<Result, Never>?

    func start(_ read: @escaping @MainActor () async -> Result) -> Task<Result, Never> {
      if let running { return running }
      let task = Task {
        defer { running = nil }
        return await read()
      }
      running = task
      return task
    }
  }

  /// Looks for a newer build and gets it ready. `now` installs it right away (the user asked).
  @discardableResult
  static func check(now: Bool = false) async -> Result {
    if staged != nil { if now || !windowVisible() { install() }; return .ready("") }
    let result = await checks.start(prepare).value
    if case .ready = result, now || !windowVisible() { install() }
    return result
  }

  private static func prepare() async -> Result {
    guard let latest = await latestVersion() else { return .failed("Could not reach the download page") }
    guard newer(latest, than: current) else { return .current }
    guard let app = await fetch() else { return .failed("The download did not finish") }
    guard sameSigner(app) else { return .failed("The new build is not signed by Perch") }
    let v = Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    guard newer(v, than: current) else { return .current }
    staged = app
    return .ready(v)
  }

  // "latest" answers with a redirect to /releases/tag/v1.2.3. The last part is the version.
  static func latestVersion() async -> String? {
    var req = URLRequest(url: URL(string: releases)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
    req.httpMethod = "HEAD"
    guard let (_, resp) = try? await URLSession.shared.data(for: req), let tag = resp.url?.lastPathComponent, tag.hasPrefix("v") else { return nil }
    return String(tag.dropFirst())
  }

  static func newer(_ a: String, than b: String) -> Bool {
    let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(x.count, y.count) {
      let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
      if l != r { return l > r }
    }
    return false
  }

  // Downloads and unpacks next to the app, so the swap is a rename on one disk.
  private static func fetch() async -> URL? {
    let fm = FileManager.default
    let appURL = Bundle.main.bundleURL
    guard let dir = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: appURL, create: true),
          let (tmp, resp) = try? await URLSession.shared.download(from: URL(string: releases + "/download/Perch.zip")!),
          (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
    let zip = dir.appendingPathComponent("Perch.zip")
    guard (try? fm.moveItem(at: tmp, to: zip)) != nil else { return nil }
    let r = await run("/usr/bin/ditto", ["-x", "-k", zip.path, dir.path])
    let app = dir.appendingPathComponent("Perch.app")
    return r.ok && fm.fileExists(atPath: app.path) ? app : nil
  }

  /// What every published build is signed with: Perch's app id and Perch's own certificate. A copy built on a Mac
  /// without that certificate is signed ad hoc, and its own signature matches no release, so the new build is held
  /// to this fixed rule and not to the running copy's.
  static let requirement = #"identifier "dev.perch.Perch" and certificate leaf = H"cf455986ab4c4e89269a3307ec4b784731115f56""#

  /// True when the app at `url` was signed by Perch.
  static func sameSigner(_ url: URL) -> Bool {
    var req: SecRequirement?, other: SecStaticCode?
    guard SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req,
          SecStaticCodeCreateWithPath(url as CFURL, [], &other) == errSecSuccess, let other else { return false }
    let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
    return SecStaticCodeCheckValidity(other, flags, req) == errSecSuccess
  }

  private static func install() {
    guard let new = staged else { return }
    let fm = FileManager.default
    let appURL = Bundle.main.bundleURL
    let old = new.deletingLastPathComponent().appendingPathComponent("Perch-old.app")
    do {
      try fm.moveItem(at: appURL, to: old)
      do { try fm.moveItem(at: new, to: appURL) } catch { try? fm.moveItem(at: old, to: appURL); throw error }
    } catch {
      staged = nil  // no rights to this folder: stay on this build, try again at the next check
      return
    }
    // Start the new copy once this one is gone. It comes back the way it was: in front, or out of sight.
    let quiet = windowVisible() ? "" : "-g --env PERCH_START=hidden "
    let script = "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; "
      + "rm -rf '\(new.deletingLastPathComponent().path)'; /usr/bin/open \(quiet)'\(appURL.path)'"
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", script]
    try? p.run()
    exit(0)
  }
}
