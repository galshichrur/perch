import CoreGraphics
import Darwin
import Foundation

// Usage:
//   launch_probe [--timeout <sec>] [--idle <sec>] [--settle <sec>] -- <cmd> [args...]
// Measures:
//   1. first_window_ms: spawn -> first on-screen window owned by child PID (width >= 200, height >= 100)
//   2. If --idle > 0: waits --settle seconds, then samples CPU % and physical memory footprint / RSS over --idle seconds.

func nowNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

func hasVisibleWindow(pid: pid_t) -> Bool {
  guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
    return false
  }
  for w in list {
    guard let owner = w[kCGWindowOwnerPID as String] as? Int32, owner == pid else { continue }
    let alpha = (w[kCGWindowAlpha as String] as? Double) ?? 1.0
    guard alpha > 0.01 else { continue }
    if let b = w[kCGWindowBounds as String] as? [String: Any] {
      let width = (b["Width"] as? Double) ?? 0
      let height = (b["Height"] as? Double) ?? 0
      if width >= 200 && height >= 100 { return true }
    }
  }
  return false
}

func readRusage(pid: pid_t) -> rusage_info_v4? {
  var info = rusage_info_v4()
  let rc = withUnsafeMutablePointer(to: &info) { ptr -> Int32 in
    ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { _ in
      proc_pid_rusage(pid, RUSAGE_INFO_V4, UnsafeMutableRawPointer(ptr).assumingMemoryBound(to: rusage_info_t?.self))
    }
  }
  return rc == 0 ? info : nil
}

// Convert mach absolute time units to nanoseconds
var tbInfo = mach_timebase_info_data_t()
mach_timebase_info(&tbInfo)
func machToNs(_ t: UInt64) -> UInt64 {
  return t / UInt64(tbInfo.denom) * UInt64(tbInfo.numer) + (t % UInt64(tbInfo.denom)) * UInt64(tbInfo.numer) / UInt64(tbInfo.denom)
}

var timeoutSec = 15.0
var idleSec = 0.0
var settleSec = 2.5
var args = Array(CommandLine.arguments.dropFirst())
var cmdIdx = 0

while cmdIdx < args.count {
  let a = args[cmdIdx]
  if a == "--" { cmdIdx += 1; break }
  else if a == "--timeout", cmdIdx + 1 < args.count { timeoutSec = Double(args[cmdIdx + 1]) ?? 15.0; cmdIdx += 2 }
  else if a == "--idle", cmdIdx + 1 < args.count { idleSec = Double(args[cmdIdx + 1]) ?? 0.0; cmdIdx += 2 }
  else if a == "--settle", cmdIdx + 1 < args.count { settleSec = Double(args[cmdIdx + 1]) ?? 2.5; cmdIdx += 2 }
  else { break }
}

guard cmdIdx < args.count else {
  fputs("usage: launch_probe [--timeout s] [--idle s] [--settle s] -- <cmd> [args...]\n", stderr)
  exit(2)
}

let cmd = Array(args[cmdIdx...])
let proc = Process()
proc.executableURL = URL(fileURLWithPath: cmd[0])
proc.arguments = Array(cmd.dropFirst())
proc.standardOutput = FileHandle.nullDevice
proc.standardError = FileHandle.nullDevice

let t0 = nowNs()
do {
  try proc.run()
} catch {
  fputs("spawn failed: \(error)\n", stderr)
  exit(1)
}
let pid = proc.processIdentifier
var firstWindowMs = -1.0
let deadline = t0 + UInt64(timeoutSec * 1e9)

while nowNs() < deadline {
  if !proc.isRunning { break }
  if hasVisibleWindow(pid: pid) {
    firstWindowMs = Double(nowNs() - t0) / 1e6
    break
  }
  usleep(500) // 0.5 ms polling
}

if firstWindowMs < 0 {
  proc.terminate()
  fputs("timeout waiting for visible window\n", stderr)
  exit(1)
}

var idleCpuPct = -1.0
var physFootprintMB = -1.0
var rssMB = -1.0
var peakFootprintMB = -1.0

if idleSec > 0 {
  usleep(useconds_t(settleSec * 1e6))
  let tStart = nowNs()
  let r0 = readRusage(pid: pid)
  usleep(useconds_t(idleSec * 1e6))
  let tEnd = nowNs()
  let r1 = readRusage(pid: pid)
  if let r0, let r1 {
    let cpuNs = machToNs((r1.ri_user_time + r1.ri_system_time) &- (r0.ri_user_time + r0.ri_system_time))
    let wallNs = tEnd &- tStart
    idleCpuPct = wallNs > 0 ? (Double(cpuNs) / Double(wallNs)) * 100.0 : 0.0
    physFootprintMB = Double(r1.ri_phys_footprint) / (1024.0 * 1024.0)
    rssMB = Double(r1.ri_resident_size) / (1024.0 * 1024.0)
    peakFootprintMB = Double(r1.ri_lifetime_max_phys_footprint) / (1024.0 * 1024.0)
  }
} else if let r = readRusage(pid: pid) {
  physFootprintMB = Double(r.ri_phys_footprint) / (1024.0 * 1024.0)
  rssMB = Double(r.ri_resident_size) / (1024.0 * 1024.0)
  peakFootprintMB = Double(r.ri_lifetime_max_phys_footprint) / (1024.0 * 1024.0)
}

kill(pid, SIGTERM)
for _ in 0..<20 {
  if !proc.isRunning { break }
  usleep(25_000)
}
if proc.isRunning { kill(pid, SIGKILL) }
proc.waitUntilExit()

print(String(format: "first_window_ms=%.2f idle_cpu_pct=%.3f phys_mb=%.2f rss_mb=%.2f peak_phys_mb=%.2f",
             firstWindowMs, idleCpuPct, physFootprintMB, rssMB, peakFootprintMB))
