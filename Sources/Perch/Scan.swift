// Asks the kernel which processes listen on a port and where they run from. No lsof, no ps: a full
// read takes a few milliseconds, so it can run every few seconds without being felt.
import Darwin
import Foundation

struct Listener {
  let pid: Int32
  let ports: [Int]
  let cwd: String
}

enum Scan {
  /// Every process on this Mac that listens on a TCP port, with the folder it runs from.
  static func listeners() -> [Listener] {
    listenersAndNamed(nil).listeners
  }

  /// Single-pass kernel scan: finds both TCP listeners and processes matching `named` in one `proc_listallpids` walk,
  /// filtering to the current user's UID before calling `PROC_PIDLISTFDS` and reusing a single FD buffer.
  static func listenersAndNamed(_ matchName: String?) -> (listeners: [Listener], named: [(pid: Int32, cwd: String)]) {
    let myUID = getuid()
    var listeners: [Listener] = []
    var matched: [(pid: Int32, cwd: String)] = []
    var fdBuf = [proc_fdinfo](repeating: proc_fdinfo(), count: 256)
    let fdStride = MemoryLayout<proc_fdinfo>.stride
    let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.size)
    let sockSize = Int32(MemoryLayout<socket_fdinfo>.size)

    for pid in pids() {
      var bsd = proc_bsdinfo()
      guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSize) == bsdSize else { continue }
      // Skip system/root daemons that cannot belong to the user's dev servers (eliminates >60% of FDs syscalls).
      guard bsd.pbi_uid == myUID else { continue }

      var dirCached: String?? = nil
      func getDir() -> String? {
        if let d = dirCached { return d }
        let d = cwd(pid)
        dirCached = .some(d)
        return d
      }

      if let matchName {
        let isMatch = withUnsafePointer(to: &bsd.pbi_name) {
          $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) * 2) { String(cString: $0) == matchName }
        } || withUnsafePointer(to: &bsd.pbi_comm) {
          $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN)) { String(cString: $0) == matchName }
        }
        if isMatch, let dir = getDir() { matched.append((pid, dir)) }
      }

      let neededBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
      guard neededBytes > 0 else { continue }
      let neededCount = Int(neededBytes) / fdStride
      if fdBuf.count < neededCount { fdBuf = [proc_fdinfo](repeating: proc_fdinfo(), count: neededCount + 64) }
      let usedBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fdBuf, Int32(fdBuf.count * fdStride))
      guard usedBytes > 0 else { continue }
      let count = Int(usedBytes) / fdStride
      var ports: [Int] = []
      for i in 0..<count {
        let fd = fdBuf[i]
        guard fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { continue }
        var info = socket_fdinfo()
        guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, sockSize) == sockSize,
              info.psi.soi_kind == Int32(SOCKINFO_TCP),
              info.psi.soi_proto.pri_tcp.tcpsi_state == Int32(TSI_S_LISTEN) else { continue }
        let port = Int(UInt16(truncatingIfNeeded: info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport).bigEndian)
        if port > 0, !ports.contains(port) { ports.append(port) }
      }
      if !ports.isEmpty, let dir = getDir() {
        ports.sort()
        listeners.append(Listener(pid: pid, ports: ports, cwd: dir))
      }
    }
    return (listeners, matched)
  }

  private static func pids() -> [Int32] {
    let n = proc_listallpids(nil, 0)
    guard n > 0 else { return [] }
    var buf = [Int32](repeating: 0, count: Int(n) + 64)
    let got = proc_pidinfo_listall(&buf)
    return got > 0 ? Array(buf.prefix(Int(got))).filter { $0 > 0 } : []
  }

  private static func proc_pidinfo_listall(_ buf: inout [Int32]) -> Int32 {
    proc_listallpids(&buf, Int32(buf.count * MemoryLayout<Int32>.size))
  }

  /// Every process with this name, and the folder it runs from. Used to find desktop windows.
  static func named(_ name: String) -> [(pid: Int32, cwd: String)] {
    listenersAndNamed(name).named
  }

  nonisolated(unsafe) private static var rootCache: [String: String] = [:]
  nonisolated(unsafe) private static var originCache: [String: String] = [:]
  private static let lock = NSLock()

  /// The checkout a folder is in: the nearest folder above it that holds a ".git".
  static func gitRoot(of dir: String) -> String? {
    lock.lock(); defer { lock.unlock() }
    if let r = rootCache[dir] { return r.isEmpty ? nil : r }
    if rootCache.count > 512 { rootCache.removeAll(keepingCapacity: true) }
    var at = dir
    while at.count > 1 {
      if FileManager.default.fileExists(atPath: at + "/.git") { rootCache[dir] = at; return at }
      at = (at as NSString).deletingLastPathComponent
    }
    rootCache[dir] = ""
    return nil
  }

  /// Where a checkout's remote lives, in one spelling ("github.com/owner/name"), or empty.
  static func origin(of root: String) -> String {
    lock.lock(); defer { lock.unlock() }
    if let o = originCache[root] { return o }
    if originCache.count > 512 { originCache.removeAll(keepingCapacity: true) }
    var out = ""
    if let cfg = try? String(contentsOfFile: gitDir(of: root, common: true) + "/config", encoding: .utf8),
       let at = cfg.range(of: "[remote \"origin\"]"),
       let line = cfg[at.upperBound...].split(separator: "\n").first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("url") }),
       let eq = line.firstIndex(of: "=") {
      out = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces).lowercased()
      for cut in ["https://", "http://", "ssh://", "git@"] where out.hasPrefix(cut) { out.removeFirst(cut.count) }
      if let at = out.firstIndex(of: "@") { out = String(out[out.index(after: at)...]) }
      out = out.replacingOccurrences(of: ":", with: "/")
      if out.hasSuffix(".git") { out.removeLast(4) }
    }
    originCache[root] = out
    return out
  }

  static func cwd(_ pid: Int32) -> String? {
    var info = proc_vnodepathinfo()
    let len = Int32(MemoryLayout<proc_vnodepathinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, len) == len else { return nil }
    return withUnsafePointer(to: &info.pvi_cdir.vip_path) {
      $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
    }
  }

  /// A process's parent, and whether it leads its session (a terminal's own shell does).
  static func parent(_ pid: Int32) -> (pid: Int32, leadsSession: Bool)? {
    var info = proc_bsdinfo()
    let len = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, len) == len else { return nil }
    return (Int32(info.pbi_ppid), getsid(pid) == pid)
  }

  /// The command line a process was started with.
  static func command(_ pid: Int32) -> [String] {
    var mib = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
    var raw = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &raw, &size, nil, 0) == 0 else { return [] }
    let argc = raw.withUnsafeBytes { Int($0.load(as: Int32.self)) }
    // After the count: the program path, padding, then the arguments.
    let parts = raw[4..<size].split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
    return parts.count > argc ? Array(parts[1...argc]) : []
  }

  /// The folder that holds a checkout's git data. For a linked worktree, `common` gives the main
  /// checkout's folder, where the remotes and the list of worktrees live.
  static func gitDir(of root: String, common: Bool = false) -> String {
    let git = root + "/.git"
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: git, isDirectory: &isDir), !isDir.boolValue,
          let line = try? String(contentsOfFile: git, encoding: .utf8), line.hasPrefix("gitdir: ") else { return git }
    let to = line.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines)
    let own = to.hasPrefix("/") ? to : root + "/" + to
    guard common, let up = try? String(contentsOfFile: own + "/commondir", encoding: .utf8) else { return own }
    let rel = up.trimmingCharacters(in: .whitespacesAndNewlines)
    return URL(fileURLWithPath: rel.hasPrefix("/") ? rel : own + "/" + rel).standardized.path
  }

  /// The checked-out branch, read from the HEAD file. Empty when HEAD is detached or there is no git.
  static func branch(of root: String) -> String {
    guard let head = try? String(contentsOfFile: gitDir(of: root) + "/HEAD", encoding: .utf8),
          head.hasPrefix("ref: refs/heads/") else { return "" }
    return head.dropFirst(16).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// The other worktrees of the same repository: where agents and side branches usually run.
  static func worktrees(of root: String) -> [String] {
    let dir = gitDir(of: root, common: true) + "/worktrees"
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [] }
    let me = URL(fileURLWithPath: root).standardized.path
    var out: [String] = []
    // The main checkout is a worktree too, when the project folder is one of the linked ones.
    let main = URL(fileURLWithPath: gitDir(of: root, common: true)).deletingLastPathComponent().standardized.path
    if main != me { out.append(main) }
    for n in names {
      guard let line = try? String(contentsOfFile: dir + "/" + n + "/gitdir", encoding: .utf8) else { continue }
      let path = URL(fileURLWithPath: line.trimmingCharacters(in: .whitespacesAndNewlines)).deletingLastPathComponent().standardized.path
      if path != me, FileManager.default.fileExists(atPath: path) { out.append(path) }
    }
    return out
  }
}
