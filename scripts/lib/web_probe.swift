import AppKit
import Foundation
import WebKit

// Deterministic real-WebKit browser performance, flicker, and visual snapshot probe.
// Usage: web_probe --url <http://...> [--width 1440] [--height 900] [--settle 1400] [--shot <out.png>] [--early-shot <out.png>]

struct Args {
  var url = ""
  var width: CGFloat = 1440
  var height: CGFloat = 900
  var settleMs: Double = 1400
  var shotPath: String?
  var earlyShotPath: String?
}

func parseArgs() -> Args {
  var a = Args()
  let argv = Array(CommandLine.arguments.dropFirst())
  var i = 0
  while i < argv.count {
    switch argv[i] {
    case "--url": if i + 1 < argv.count { a.url = argv[i + 1]; i += 2 } else { i += 1 }
    case "--width": if i + 1 < argv.count { a.width = CGFloat(Double(argv[i + 1]) ?? 1440); i += 2 } else { i += 1 }
    case "--height": if i + 1 < argv.count { a.height = CGFloat(Double(argv[i + 1]) ?? 900); i += 2 } else { i += 1 }
    case "--settle": if i + 1 < argv.count { a.settleMs = Double(argv[i + 1]) ?? 1400; i += 2 } else { i += 1 }
    case "--shot": if i + 1 < argv.count { a.shotPath = argv[i + 1]; i += 2 } else { i += 1 }
    case "--early-shot": if i + 1 < argv.count { a.earlyShotPath = argv[i + 1]; i += 2 } else { i += 1 }
    default: i += 1
    }
  }
  return a
}

let probeScript = #"""
(function(){
  const W = window.__webProbe = {
    fcp: -1, lcp: -1, lcpEl: "", cls: 0,
    jsErrors: [],
    revealFlickers: 0,
    revealFlickerEls: [],
    heroWipes: 0,
    verFlashes: 0,
    initialVer: null,
    domAtDCL: 0,
    domAtLoad: 0,
    firstHeroMs: -1,
    fontsReadyMs: -1
  };
  window.addEventListener("error", e => W.jsErrors.push((e.message || "error") + "@" + (e.lineno || 0)));
  window.addEventListener("unhandledrejection", e => W.jsErrors.push("rejection:" + String(e.reason || "")));

  try {
    new PerformanceObserver(list => {
      for (const e of list.getEntries()) {
        if (e.name === "first-contentful-paint" && W.fcp < 0) W.fcp = e.startTime;
      }
    }).observe({ type: "paint", buffered: true });
  } catch (_) {}

  try {
    new PerformanceObserver(list => {
      for (const e of list.getEntries()) {
        W.lcp = e.startTime;
        const el = e.element;
        W.lcpEl = el ? (el.tagName + (el.className ? "." + String(el.className).trim().split(/\s+/).join(".") : "")) : "";
      }
    }).observe({ type: "largest-contentful-paint", buffered: true });
  } catch (_) {}

  try {
    new PerformanceObserver(list => {
      for (const e of list.getEntries()) {
        if (!e.hadRecentInput) W.cls += e.value;
      }
    }).observe({ type: "layout-shift", buffered: true });
  } catch (_) {}

  // Track flicker:
  // 1) Elements that were rendered visible (opacity >= 0.5) and then suddenly dropped to opacity <= 0.1 (flash-then-hide).
  // 2) Hero .shot .w getting its innerHTML replaced after already having an .app child (double-render flicker).
  // 3) .ver text mutating after initial parse (version flash).
  const wasVis = new WeakMap();
  const seenFlicker = new WeakSet();
  let heroHadApp = false;
  let lastVer = null;

  function sampleVisibility() {
    const t = performance.now();
    if (t > 900) return;
    const targets = document.querySelectorAll("main .lap, main .head, main .pn, main section>.card, .say>*, .shot");
    for (const el of targets) {
      const r = el.getBoundingClientRect();
      if (r.bottom <= 0 || r.top >= window.innerHeight) continue;
      const op = parseFloat(getComputedStyle(el).opacity || "1");
      const prev = wasVis.get(el);
      if (prev === undefined) {
        if (op >= 0.5) wasVis.set(el, true);
      } else if (prev === true && op <= 0.15 && !seenFlicker.has(el)) {
        seenFlicker.add(el);
        W.revealFlickers++;
        W.revealFlickerEls.push(el.tagName + "." + String(el.className || "").trim().replace(/\s+/g, "."));
      }
    }
    const ver = document.querySelector(".ver");
    if (ver) {
      const txt = ver.textContent.trim();
      if (W.initialVer === null) { W.initialVer = txt; lastVer = txt; }
      else if (txt !== lastVer) { lastVer = txt; W.verFlashes++; }
    }
    requestAnimationFrame(sampleVisibility);
  }
  requestAnimationFrame(sampleVisibility);

  const mo = new MutationObserver(muts => {
    for (const m of muts) {
      if (m.type === "attributes" && m.attributeName === "class" && m.target && m.target.classList) {
        if (m.target.classList.contains("rv") && !m.target.classList.contains("in") && !seenFlicker.has(m.target)) {
          const r = m.target.getBoundingClientRect();
          if (r.height > 0 && r.bottom > 0 && r.top < window.innerHeight) {
            seenFlicker.add(m.target);
            W.revealFlickers++;
            W.revealFlickerEls.push("dyn-rv:" + m.target.tagName + "." + String(m.target.className || "").trim().replace(/\s+/g, "."));
          }
        }
      }
      if (m.target && m.target.classList && m.target.classList.contains("w") && m.target.closest && m.target.closest(".shot")) {
        const hasApp = !!m.target.querySelector(".app");
        if (hasApp && !heroHadApp) {
          heroHadApp = true;
          W.firstHeroMs = performance.now();
        } else if (heroHadApp && m.removedNodes && m.removedNodes.length > 0) {
          W.heroWipes++;
        }
      }
      if (m.target && m.target.classList && m.target.classList.contains("ver")) {
        const txt = m.target.textContent.trim();
        if (lastVer !== null && txt !== lastVer) { lastVer = txt; W.verFlashes++; }
      }
    }
  });
  mo.observe(document.documentElement, { childList: true, subtree: true, characterData: true, attributes: true, attributeFilter: ["class"] });

  document.addEventListener("DOMContentLoaded", () => {
    W.domAtDCL = document.getElementsByTagName("*").length;
    const ver = document.querySelector(".ver");
    if (ver && W.initialVer === null) { W.initialVer = ver.textContent.trim(); lastVer = W.initialVer; }
  });
  window.addEventListener("load", () => {
    W.domAtLoad = document.getElementsByTagName("*").length;
  });
  if (document.fonts && document.fonts.ready) {
    document.fonts.ready.then(() => { W.fontsReadyMs = performance.now(); });
  }
})();
"""#

let collectScript = #"""
(function(){
  const W = window.__webProbe || {};
  const nav = performance.getEntriesByType("navigation")[0] || {};
  const paints = performance.getEntriesByType("paint") || [];
  let fcp = W.fcp;
  if (fcp < 0) {
    const p = paints.find(x => x.name === "first-contentful-paint");
    if (p) fcp = p.startTime;
  }
  const res = performance.getEntriesByType("resource") || [];
  const localRes = res.filter(r => r.name.startsWith(location.origin));
  const extRes = res.filter(r => !r.name.startsWith(location.origin));
  let totalEncoded = (nav.encodedBodySize || 0);
  let totalTransfer = (nav.transferSize || 0);
  let fontBytes = 0, imgBytes = 0, cssBytes = 0;
  for (const r of localRes) {
    const sz = r.encodedBodySize || r.transferSize || 0;
    totalEncoded += sz;
    totalTransfer += (r.transferSize || sz);
    if (r.name.includes(".woff2")) fontBytes += sz;
    else if (/\.(webp|png|jpe?g|svg|avif)/.test(r.name)) imgBytes += sz;
    else if (r.name.includes(".css")) cssBytes += sz;
  }
  const activeAnims = (document.getAnimations ? document.getAnimations().filter(a => a.playState === "running").length : 0);
  const h1El = document.querySelector("h1");
  const shotEl = document.querySelector(".shot");
  const h1Opacity = h1El ? Number(parseFloat(getComputedStyle(h1El).opacity || "1").toFixed(3)) : 1;
  const shotOpacity = shotEl ? Number(parseFloat(getComputedStyle(shotEl).opacity || "1").toFixed(3)) : 1;
  return JSON.stringify({
    fcp_ms: Number((fcp || 0).toFixed(2)),
    lcp_ms: Number(((W.lcp > 0 ? W.lcp : fcp) || 0).toFixed(2)),
    lcp_el: W.lcpEl || "",
    cls: Number((W.cls || 0).toFixed(4)),
    dcl_ms: Number((nav.domContentLoadedEventEnd || 0).toFixed(2)),
    load_ms: Number((nav.loadEventEnd || 0).toFixed(2)),
    fonts_ready_ms: Number((W.fontsReadyMs || 0).toFixed(2)),
    first_hero_ms: Number((W.firstHeroMs || 0).toFixed(2)),
    dom_dcl: W.domAtDCL || 0,
    dom_load: W.domAtLoad || document.getElementsByTagName("*").length,
    local_requests: localRes.length + 1,
    ext_requests: extRes.length,
    total_bytes: totalEncoded,
    font_bytes: fontBytes,
    img_bytes: imgBytes,
    css_bytes: cssBytes,
    reveal_flickers: W.revealFlickers || 0,
    reveal_flicker_els: W.revealFlickerEls || [],
    hero_wipes: W.heroWipes || 0,
    ver_flashes: W.verFlashes || 0,
    h1_opacity: h1Opacity,
    shot_opacity: shotOpacity,
    active_animations: activeAnims,
    js_errors: W.jsErrors || []
  });
})();
"""#

@MainActor
final class Runner: NSObject, WKNavigationDelegate {
  let args: Args
  let window: NSWindow
  let webView: WKWebView
  var finished = false
  var earlyCaptured = false

  init(args: Args) {
    self.args = args
    let cfg = WKWebViewConfiguration()
    cfg.websiteDataStore = .nonPersistent()
    let ucc = WKUserContentController()
    ucc.addUserScript(WKUserScript(source: probeScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    cfg.userContentController = ucc

    let rect = NSRect(x: 0, y: 0, width: args.width, height: args.height)
    window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
    window.backgroundColor = NSColor(white: 0.11, alpha: 1)
    window.level = .floating
    window.alphaValue = 0.02
    window.ignoresMouseEvents = true
    window.collectionBehavior = [.transient, .ignoresCycle]
    webView = WKWebView(frame: rect, configuration: cfg)
    window.contentView = webView
    super.init()
    webView.navigationDelegate = self
  }

  func start() {
    guard let url = URL(string: args.url) else {
      fputs("invalid url: \(args.url)\n", stderr)
      exit(2)
    }
    window.orderFrontRegardless()
    webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 15))
    DispatchQueue.main.asyncAfter(deadline: .now() + 15.0) { [weak self] in
      guard let self, !self.finished else { return }
      fputs("timeout waiting for page load\n", stderr)
      exit(1)
    }
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    if let early = args.earlyShotPath, !earlyCaptured {
      earlyCaptured = true
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
        self?.snapshot(to: early)
      }
    }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    let delay = args.settleMs / 1000.0
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
      self?.collectAndExit()
    }
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    fputs("nav failed: \(error)\n", stderr)
    exit(1)
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    fputs("provisional nav failed: \(error)\n", stderr)
    exit(1)
  }

  private func snapshot(to path: String, done: (() -> Void)? = nil) {
    let cfg = WKSnapshotConfiguration()
    cfg.rect = CGRect(x: 0, y: 0, width: args.width, height: args.height)
    webView.takeSnapshot(with: cfg) { img, _ in
      if let img, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
         let png = rep.representation(using: .png, properties: [:]) {
        try? png.write(to: URL(fileURLWithPath: path))
      }
      done?()
    }
  }

  private func collectAndExit() {
    guard !finished else { return }
    finished = true
    webView.evaluateJavaScript(collectScript) { [weak self] res, err in
      guard let self else { exit(1) }
      if let err { fputs("eval error: \(err)\n", stderr); exit(1) }
      let json = (res as? String) ?? "{}"
      if let shot = self.args.shotPath {
        self.snapshot(to: shot) {
          print(json)
          fflush(stdout)
          exit(0)
        }
      } else {
        print(json)
        fflush(stdout)
        exit(0)
      }
    }
  }
}

let args = parseArgs()
MainActor.assumeIsolated {
  let app = NSApplication.shared
  app.setActivationPolicy(.accessory)
  let runner = Runner(args: args)
  runner.start()
  app.run()
}
