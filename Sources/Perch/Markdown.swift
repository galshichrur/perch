// GitHub's Markdown, drawn with the app's own views. No web view: a web view takes a process and a moment
// to start, and the point of the pull request page is that it is there at once.
import AppKit
import AVFoundation
import Combine
import ImageIO
import SwiftUI

struct MDBlock: Identifiable, @unchecked Sendable {
  enum Kind {
    case heading(Int, AttributedString)
    case para(AttributedString)
    case item(indent: Int, mark: String, done: Bool?, text: AttributedString)
    case code(String)
    case image(String, width: CGFloat? = nil)  // the width an <img> asks for, as GitHub honors it
    case rule
    case table(head: [AttributedString], rows: [[AttributedString]])
  }
  let id: Int
  let kind: Kind
  var quoted = false  // inside a "> " block: drawn quieter, with a bar beside it
}

enum Markdown {
  private static func re(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: o) }
  private static let comment = re("<!--.*?-->", [.dotMatchesLineSeparators])
  private static let linkedImage = re(#"\[(!\[[^\]]*\]\([^)]*\))\]\([^)]*\)"#)
  private static let mdImage = re(#"!\[[^\]]*\]\(([^)\s]+)[^)]*\)"#)
  private static let htmlImage = re(#"<img[^>]*?src=["']([^"']+)["'][^>]*>"#, [.caseInsensitive])
  private static let imgWidth = re(#"\swidth=["']?(\d+)["'\s/>]"#, [.caseInsensitive])
  private static let htmlVideo = re(#"<video[^>]*?src=["']([^"']+)["'][^>]*>(\s*</video>)?"#, [.caseInsensitive])
  private static let anyTag = re(#"</?[a-zA-Z][a-zA-Z0-9-]*(\s[^<>]*)?/?>"#)
  private static let listItem = re(#"^(\s*)([-*+]|\d+[.)])\s+(.*)$"#)
  private static let heading = re(#"^\s{0,3}(#{1,6})\s+(.*?)\s*#*\s*$"#)
  private static let tableRule = re(#"^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?\s*$"#)
  private static let prLink = re(#"(?<![\(\[<"'])https://github\.com/[\w.-]+/[\w.-]+/pull/(\d+)(?![\w/#?])"#)
  private static let attachment = re(#"^https://github\.com/user-attachments/assets/[a-z0-9-]+$"#)

  /// The HTML people and bots put in comments, turned into the Markdown that means the same.
  /// What has no Markdown twin (a details box, a definition list) keeps its words and loses its tags.
  private static let htmlRules: [(NSRegularExpression, String)] = {
    let o: NSRegularExpression.Options = [.caseInsensitive, .dotMatchesLineSeparators]
    var rules: [(NSRegularExpression, String)] = [
      // Small icons inside a sentence: not worth a picture of their own.
      (re(#"<img[^>]*\.svg[^>]*>"#, o), ""),
      (re(#"<img[^>]*(width|height)=["']?\d{1,2}["']?(\s[^>]*)?>"#, o), ""),
      (re(#"</?details[^>]*>"#, o), "\n\n"),
      (re(#"<a\s[^>]*?href=["']([^"']+)["'][^>]*>(.*?)</a>"#, o), "[$2]($1)"),
      (re(#"</?(b|strong)(\s[^>]*)?>"#, o), "**"),
      (re(#"</?(i|em)(\s[^>]*)?>"#, o), "*"),
      (re(#"</?(code|kbd|samp|tt)(\s[^>]*)?>"#, o), "`"),
      (re(#"</?(del|s|strike)(\s[^>]*)?>"#, o), "~~"),
      (re(#"<br\s*/?>"#, o), "\n"),
      (re(#"<hr\s*/?>"#, o), "\n\n---\n\n"),
      (re(#"<li[^>]*>"#, o), "\n- "),
      (re(#"</?(p|div|ul|ol|dl|dt|dd|blockquote|section|center|table|thead|tbody|tr)(\s[^>]*)?>"#, o), "\n\n"),
      (re(#"</(li|td|th)>"#, o), " "),
    ]
    for n in 1...6 { rules.append((re("<h\(n)[^>]*>(.*?)</h\(n)>", o), "\n\n" + String(repeating: "#", count: n) + " $1\n\n")) }
    return rules
  }()

  private static func sub(_ r: NSRegularExpression, _ s: String, _ with: String) -> String {
    r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: with)
  }
  private static func groups(_ r: NSRegularExpression, _ s: String) -> [String]? {
    guard let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
    return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
  }

  private static let summary = re(#"<summary[^>]*>(.*?)</summary>"#, [.caseInsensitive, .dotMatchesLineSeparators])

  /// The title of a details box becomes a bold line of its own, with whatever tags it held taken out.
  private static func summaries(_ t: String) -> String {
    var out = "", at = t.startIndex
    for m in summary.matches(in: t, range: NSRange(t.startIndex..., in: t)) {
      guard let whole = Range(m.range, in: t), let inner = Range(m.range(at: 1), in: t) else { continue }
      let words = sub(anyTag, String(t[inner]), "").replacingOccurrences(of: "*", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
      out += t[at..<whole.lowerBound] + (words.isEmpty ? "\n\n" : "\n\n**\(words)**\n\n")
      at = whole.upperBound
    }
    return out + t[at...]
  }

  /// Applies the HTML rules to everything that is not inside a code fence.
  private static func html(_ text: String) -> String {
    guard text.contains("<") else { return text }
    var out: [String] = []
    var chunk: [String] = []
    var fenced = false
    func close() {
      guard !chunk.isEmpty else { return }
      var t = chunk.joined(separator: "\n")
      chunk = []
      if t.contains("<") { t = summaries(t); for (r, with) in htmlRules { t = sub(r, t, with) } }
      out.append(t)
    }
    for line in text.components(separatedBy: "\n") {
      let t = line.trimmingCharacters(in: .whitespaces)
      if t.hasPrefix("```") || t.hasPrefix("~~~") {
        if !fenced { close() }
        fenced.toggle()
        out.append(line)
      } else if fenced || t.hasPrefix(">") { if !fenced { close() }; out.append(line) } else { chunk.append(line) }
    }
    close()
    return out.joined(separator: "\n")
  }

  /// Takes out whatever tags are left, but not inside `code`, where "<T>" is text.
  private static func stripTags(_ s: String) -> String {
    guard s.contains("<") else { return s }
    return s.components(separatedBy: "`").enumerated().map { $0.offset % 2 == 0 ? sub(anyTag, $0.element, "") : $0.element }.joined(separator: "`")
  }

  static func inline(_ s: String) -> AttributedString {
    // A bare link to a pull request reads as its number.
    let t = sub(prLink, stripTags(s), "[#$1]($0)")
    let o = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
    return (try? AttributedString(markdown: t, options: o)) ?? AttributedString(t)
  }

  static func parse(_ source: String) -> [MDBlock] {
    guard !source.isEmpty else { return [] }
    let text = sub(linkedImage, sub(comment, source.replacingOccurrences(of: "\r\n", with: "\n"), ""), "$1")
    return blocks(text, quoted: false, depth: 0).enumerated().map { MDBlock(id: $0.offset, kind: $0.element.0, quoted: $0.element.1) }
  }

  private static func blocks(_ source: String, quoted: Bool, depth: Int) -> [(MDBlock.Kind, Bool)] {
    var out: [(MDBlock.Kind, Bool)] = []
    func add(_ k: MDBlock.Kind) {
      // A heading or a paragraph that lost all its words to the tag removal is nothing to draw.
      switch k {
      case .heading(_, let t), .para(let t): if String(t.characters).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
      default: break
      }
      out.append((k, quoted))
    }
    let lines = html(source).components(separatedBy: "\n")
    var para: [String] = []

    func flush() {
      guard !para.isEmpty else { return }
      var s = para.joined(separator: "\n")
      para = []
      // Pictures come out of the sentence and stand under it.
      var pics: [(String, CGFloat?)] = []
      for r in [mdImage, htmlImage, htmlVideo] {
        for m in r.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
          guard let g = Range(m.range(at: 1), in: s), let whole = Range(m.range, in: s) else { continue }
          let w = groups(imgWidth, String(s[whole])).flatMap { Double($0[1]) }.map { CGFloat($0) }
          pics.append((String(s[g]), w))
        }
        s = sub(r, s, "")
      }
      let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
      if !t.isEmpty, !stripTags(t).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { add(.para(inline(t))) }
      for p in pics { add(.image(p.0, width: p.1)) }
    }
    func cells(_ line: String) -> [String] {
      var t = line.trimmingCharacters(in: .whitespaces)
      if t.hasPrefix("|") { t.removeFirst() }
      if t.hasSuffix("|") { t.removeLast() }
      return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    var i = 0
    while i < lines.count {
      let line = lines[i]
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
        flush()
        let fence = String(trimmed.prefix(3))
        var code: [String] = []
        i += 1
        while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) { code.append(lines[i]); i += 1 }
        add(.code(code.joined(separator: "\n")))
      } else if trimmed.isEmpty {
        flush()
      } else if let g = groups(heading, line) {
        flush(); add(.heading(g[1].count, inline(g[2])))
      } else if ["---", "***", "___"].contains(trimmed) {
        flush(); add(.rule)
      } else if trimmed.contains("|"), i + 1 < lines.count, groups(tableRule, lines[i + 1]) != nil {
        flush()
        let head = cells(line).map(inline)
        var rows: [[AttributedString]] = []
        i += 2
        while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty { rows.append(cells(lines[i]).map(inline)); i += 1 }
        add(.table(head: head, rows: rows))
        continue
      } else if trimmed.hasPrefix(">"), depth < 4 {
        flush()
        // What is quoted is Markdown too: a heading, a list or a table inside a quote is drawn as one.
        var q: [String] = []
        while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
          var t = lines[i].trimmingCharacters(in: .whitespaces); t.removeFirst()
          if t.hasPrefix(" ") { t.removeFirst() }
          if !t.trimmingCharacters(in: .whitespaces).hasPrefix("[!") { q.append(t) }
          i += 1
        }
        out += blocks(q.joined(separator: "\n"), quoted: true, depth: depth + 1)
        continue
      } else if let g = groups(listItem, line) {
        flush()
        var body = g[3]
        var done: Bool?
        if body.hasPrefix("[ ] ") { done = false; body.removeFirst(4) } else if body.lowercased().hasPrefix("[x] ") { done = true; body.removeFirst(4) }
        // Lines that only continue the item belong to it.
        while i + 1 < lines.count, lines[i + 1].hasPrefix("  "), groups(listItem, lines[i + 1]) == nil,
              !lines[i + 1].trimmingCharacters(in: .whitespaces).isEmpty, !lines[i + 1].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
          body += " " + lines[i + 1].trimmingCharacters(in: .whitespaces); i += 1
        }
        let mark = g[2].first!.isNumber ? g[2].replacingOccurrences(of: ")", with: ".") : "•"
        add(.item(indent: min(g[1].count / 2, 4), mark: mark, done: done, text: inline(body)))
      } else if groups(attachment, trimmed) != nil {
        flush(); add(.image(trimmed))
      } else {
        para.append(line)
      }
      i += 1
    }
    flush()
    return out
  }
}

struct MarkdownView: View {
  let blocks: [MDBlock]

  /// Text that follows text is one piece, so a selection can run across paragraphs, headings and lists.
  private struct Part: Identifiable {
    let id: Int
    var text: [MDBlock] = []
    var other: MDBlock?
    var quoted = false
  }
  private var parts: [Part] {
    var out: [Part] = []
    for b in blocks {
      switch b.kind {
      case .heading, .para, .item:
        if let l = out.last, l.other == nil, l.quoted == b.quoted { out[out.count - 1].text.append(b) } else { out.append(Part(id: b.id, text: [b], quoted: b.quoted)) }
      default: out.append(Part(id: b.id, other: b, quoted: b.quoted))
      }
    }
    return out
  }

  var body: some View {
    VStack(alignment: .leading, spacing: z(9)) {
      ForEach(parts) { part in
        Group { if let b = part.other { other(b) } else { SelectableText(blocks: part.text) } }
          .padding(.leading, part.quoted ? z(14) : 0)
          .overlay(alignment: .leading) {
            if part.quoted { RoundedRectangle(cornerRadius: z(1.5)).fill(Color.primary.opacity(0.22)).frame(width: z(3)) }
          }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private func other(_ b: MDBlock) -> some View {
    switch b.kind {
    case .code(let s):
      ScrollView(.horizontal, showsIndicators: false) {
        Text(s).font(.system(size: Zoom.s * 11.5, design: .monospaced)).fixedSize().padding(z(10)).textSelection(.enabled)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: z(9), style: .continuous).fill(Tone.well))
    case .image(let url, let width):
      RemoteImage(url: url, width: width)
    case .rule:
      Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1).padding(.vertical, z(4))
    case .table(let head, let rows):
      Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 7) {
        GridRow { ForEach(Array(head.enumerated()), id: \.offset) { Text($0.element).font(.system(size: Zoom.s * 12, weight: .semibold)) } }
        Rectangle().fill(Color.primary.opacity(0.14)).frame(height: 1)
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
          GridRow { ForEach(Array(row.enumerated()), id: \.offset) { Text($0.element).font(.system(size: Zoom.s * 12)).fixedSize(horizontal: false, vertical: true) } }
        }
      }
      .textSelection(.enabled)
      .padding(z(10))
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: z(9), style: .continuous).fill(Tone.well))
    default: EmptyView()
    }
  }
}

/// A run of paragraphs, headings and list items in one real text view. Text picks up with the mouse the way
/// it does in any Mac app: drag across paragraphs, double-click a word, copy with Command-C.
struct SelectableText: NSViewRepresentable {
  let blocks: [MDBlock]
  @Environment(\.openURL) private var openURL

  final class Coordinator: NSObject, NSTextViewDelegate {
    var key = ""
    var open: ((URL) -> Void)?
    /// Heights already measured for this text, by width. SwiftUI asks again on every scroll step when the text
    /// sits on glass, and measuring a long text each time made a big page scroll at a few frames a second.
    var heights: [CGFloat: CGFloat] = [:]
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
      guard let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)) else { return false }
      open?(url)
      return true
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator() }

  /// Wraps its text at its own width, whatever width it was last asked about.
  final class Wrapping: NSTextView {
    override func setFrameSize(_ newSize: NSSize) {
      super.setFrameSize(newSize)
      if let tc = textContainer, tc.containerSize.width != newSize.width {
        tc.containerSize = NSSize(width: newSize.width, height: .greatestFiniteMagnitude)
      }
    }
  }

  func makeNSView(context: Context) -> NSTextView {
    let v = Wrapping(frame: .zero)
    v.isEditable = false; v.isSelectable = true; v.drawsBackground = false
    v.textContainerInset = .zero
    v.textContainer?.lineFragmentPadding = 0
    v.textContainer?.widthTracksTextView = false
    v.isVerticallyResizable = false; v.isHorizontallyResizable = false
    v.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
    v.delegate = context.coordinator
    v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return v
  }

  func updateNSView(_ v: NSTextView, context: Context) {
    let open = openURL
    context.coordinator.open = { open($0) }
    let key = blocks.map { "\($0.id)" }.joined(separator: ",") + "|" + String(describing: blocks.count)
    let text = Self.build(blocks)
    if context.coordinator.key != key || v.string != text.string {
      context.coordinator.key = key
      context.coordinator.heights = [:]
      v.textStorage?.setAttributedString(text)
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView v: NSTextView, context: Context) -> CGSize? {
    // Measured on its own, without touching the view: SwiftUI asks about several widths before it settles, and the
    // view must keep wrapping at the width it is finally given, not the last one asked about.
    guard let text = v.textStorage else { return nil }
    var w = proposal.width ?? 400
    if !w.isFinite || w < 40 { w = 400 }
    if let h = context.coordinator.heights[w] { return CGSize(width: w, height: h) }
    let r = text.boundingRect(with: NSSize(width: w, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
    let h = ceil(r.height)
    if context.coordinator.heights.count > 24 { context.coordinator.heights = [:] }
    context.coordinator.heights[w] = h
    return CGSize(width: w, height: h)
  }

  private static func rounded(_ size: CGFloat) -> NSFont {
    let f = NSFont.systemFont(ofSize: size, weight: .bold)
    return f.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? f
  }

  static func build(_ blocks: [MDBlock]) -> NSAttributedString {
    let out = NSMutableAttributedString()
    for (i, b) in blocks.enumerated() {
      let p = NSMutableParagraphStyle()
      p.lineSpacing = z(2.5); p.paragraphSpacing = z(9)
      var font = NSFont.systemFont(ofSize: z(13))
      let color: NSColor = b.quoted ? .secondaryLabelColor : .labelColor
      var lead = ""
      var body = AttributedString()
      switch b.kind {
      case .heading(let level, let t):
        font = rounded(z(level == 1 ? 18 : (level == 2 ? 16 : 14))); body = t
        p.paragraphSpacingBefore = i == 0 ? 0 : (level <= 2 ? 8 : 4)
      case .para(let t): body = t
      case .item(let indent, let mark, let done, let t):
        body = t
        lead = (done == true ? "✓" : (done == false ? "○" : mark)) + "\t"
        let x = z(CGFloat(indent) * 16 + 2)
        p.firstLineHeadIndent = x; p.headIndent = x + z(20)
        p.tabStops = [NSTextTab(textAlignment: .left, location: x + z(20))]
        p.paragraphSpacing = z(5)
      default: continue
      }
      let s = NSMutableAttributedString(string: lead, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
      for run in body.runs {
        // A line break inside a paragraph stays inside it.
        let words = String(body[run.range].characters).replacingOccurrences(of: "\n", with: "\u{2028}")
        var f = font
        var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: color]
        if let intent = run.inlinePresentationIntent {
          if intent.contains(.code) {
            // No box behind it: a box breaks apart where the line wraps. The letters alone say "code".
            f = .monospacedSystemFont(ofSize: font.pointSize - 0.5, weight: .medium)
          }
          if intent.contains(.stronglyEmphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }
          if intent.contains(.emphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
          if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        }
        attrs[.font] = f
        if let link = run.link { attrs[.link] = link }
        s.append(NSAttributedString(string: words, attributes: attrs))
      }
      if i < blocks.count - 1 { s.append(NSAttributedString(string: "\n", attributes: [.font: font])) }
      s.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: s.length))
      out.append(s)
    }
    return out
  }
}

/// Pictures and films from pull requests: fetched once with the GitHub sign-in, kept on disk, shared in memory.
/// Per-URL observable slot so loading one image invalidates ONLY views displaying that specific URL.
@MainActor
final class PictureSlot: ObservableObject {
  @Published var image: NSImage?
  @Published var thumb: NSImage?
  @Published var video: URL?
  @Published var failed = false
}

/// A film is kept whole and gets a still picture of itself, so it can stand wherever a picture does.
/// Decodes all bitmaps off the main thread (`kCGImageSourceShouldCacheImmediately`) and notifies per-URL slots
/// instead of broadcasting a global dictionary mutation across every view.
@MainActor
final class Pictures: ObservableObject {
  static let shared = Pictures()
  var images: [String: NSImage] = [:]
  var stripThumbs: [String: NSImage] = [:]
  var videos: [String: URL] = [:]
  var failed: Set<String> = []
  let onLoaded = PassthroughSubject<String, Never>()

  private var slots: [String: PictureSlot] = [:]
  private var asked: Set<String> = []
  private var askedThumb: Set<String> = []
  private let dir: URL = {
    let u = Config.supportDir.appendingPathComponent("pictures")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
  }()

  private var warmed: Set<String> = []
  private var order: [String] = []
  private var thumbOrder: [String] = []
  /// Limits concurrent background image decodes to avoid saturating CPU/RAM on 20-image PRs.
  private static let decodeSem = DispatchSemaphore(value: 4)

  func slot(for url: String) -> PictureSlot {
    if let existing = slots[url] { return existing }
    let s = PictureSlot()
    s.image = images[url]
    s.thumb = stripThumbs[url] ?? images[url]
    s.video = videos[url]
    s.failed = failed.contains(url)
    slots[url] = s
    if slots.count > 160 {
      // Keep active/cached slots; prune cold entries so memory stays bounded.
      let keep = Set(order).union(thumbOrder)
      slots = slots.filter { keep.contains($0.key) || $0.key == url }
    }
    return s
  }

  private nonisolated static func diskKey(_ url: String) -> String {
    String(url.utf8.reduce(UInt64(5381)) { ($0 << 5) &+ $0 &+ UInt64($1) }, radix: 36)
  }

  /// Off-main-thread pre-decoded image loader: forces decompression on the background thread so main-thread paint is instant.
  private nonisolated static func decodeFromDisk(_ file: URL, maxPixels: Int) -> NSImage? {
    decodeSem.wait()
    defer { decodeSem.signal() }
    guard let src = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
    let opts: CFDictionary = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixels,
      kCGImageSourceShouldCacheImmediately: true,
    ] as CFDictionary
    guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts) else { return nil }
    return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
  }

  /// Lightweight 320px thumbnail path for `PictureStrip` (uses ~0.2 MB instead of 15 MB per tile).
  func wantThumb(_ url: String) {
    if stripThumbs[url] != nil || images[url] != nil { return }
    guard !askedThumb.contains(url), URL(string: url) != nil else { return }
    askedThumb.insert(url)
    let name = Self.diskKey(url)
    let dir = self.dir
    let stillPNG = dir.appendingPathComponent(name + ".png")
    let stillJPG = dir.appendingPathComponent(name + ".jpg")
    let films = ["mp4", "mov"].map { dir.appendingPathComponent(name + "." + $0) }
    Task.detached(priority: .userInitiated) {
      let fm = FileManager.default
      let diskFile = fm.fileExists(atPath: stillJPG.path) ? stillJPG : (fm.fileExists(atPath: stillPNG.path) ? stillPNG : nil)
      let film = films.first { fm.fileExists(atPath: $0.path) }
      if let diskFile, let thumb = Self.decodeFromDisk(diskFile, maxPixels: 320) {
        await MainActor.run {
          let me = Pictures.shared
          if let film { me.videos[url] = film; me.slots[url]?.video = film }
          me.stripThumbs[url] = thumb
          me.thumbOrder.removeAll { $0 == url }
          me.thumbOrder.append(url)
          while me.thumbOrder.count > 80 {
            let old = me.thumbOrder.removeFirst()
            me.stripThumbs[old] = nil
            me.askedThumb.remove(old)
          }
          me.slots[url]?.thumb = thumb
        }
        return
      }
      // Not on disk yet: fall back to full download pipeline which also populates thumb.
      await MainActor.run { Pictures.shared.want(url, show: true) }
    }
  }

  /// Gets a picture or film. With `show` false it is only fetched to disk, so it is there when wanted,
  /// without a decoded copy in memory.
  func want(_ url: String, show: Bool = true) {
    guard let remote = URL(string: url) else { return }
    if show {
      if images[url] != nil {
        // Touch LRU order
        order.removeAll { $0 == url }; order.append(url)
        return
      }
      guard !asked.contains(url) else { return }
      asked.insert(url)
    } else {
      guard !asked.contains(url), !warmed.contains(url) else { return }
      warmed.insert(url)
    }
    let name = Self.diskKey(url)
    let stillPNG = dir.appendingPathComponent(name + ".png")
    let stillJPG = dir.appendingPathComponent(name + ".jpg")
    let films = ["mp4", "mov"].map { dir.appendingPathComponent(name + "." + $0) }
    Task.detached(priority: show ? .userInitiated : .utility) {
      let fm = FileManager.default
      var film = films.first { fm.fileExists(atPath: $0.path) }
      var diskFile: URL? = fm.fileExists(atPath: stillJPG.path) ? stillJPG : (fm.fileExists(atPath: stillPNG.path) ? stillPNG : nil)
      if diskFile == nil, film == nil {
        var req = URLRequest(url: remote)
        if remote.host?.hasSuffix("github.com") == true || remote.host?.hasSuffix("githubusercontent.com") == true {
          req.setValue("token \(await GitHub.auth())", forHTTPHeaderField: "Authorization")
        }
        if let (tmp, resp) = try? await GitHub.session.download(for: req), (resp as? HTTPURLResponse)?.statusCode == 200 {
          if let src = CGImageSourceCreateWithURL(tmp as CFURL, nil), CGImageSourceGetCount(src) > 0,
             let small = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                         kCGImageSourceThumbnailMaxPixelSize: 2400] as CFDictionary) {
            if let jpg = NSBitmapImageRep(cgImage: small).representation(using: .jpeg, properties: [.compressionFactor: 0.88]) {
              try? jpg.write(to: stillJPG)
              diskFile = stillJPG
            }
            try? fm.removeItem(at: tmp)
          } else {
            // Not a picture. Keep it as a film if a player can read it.
            let to = films[resp.mimeType == "video/quicktime" ? 1 : 0]
            try? fm.removeItem(at: to)
            if (try? fm.moveItem(at: tmp, to: to)) != nil { film = to }
          }
        }
      }
      if let f = film, diskFile == nil {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: f))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 2400, height: 2400)
        if let cg = try? gen.copyCGImage(at: CMTime(seconds: 0.4, preferredTimescale: 600), actualTime: nil),
           let jpg = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.88]) {
          try? jpg.write(to: stillJPG)
          diskFile = stillJPG
        } else { try? fm.removeItem(at: f); film = nil }
      }
      guard show else { return }
      let got = diskFile.flatMap { Self.decodeFromDisk($0, maxPixels: 2400) }
      let gotFilm = film
      await MainActor.run {
        let me = Pictures.shared
        if let gotFilm { me.videos[url] = gotFilm; me.slots[url]?.video = gotFilm }
        guard let got else {
          me.failed.insert(url)
          me.slots[url]?.failed = true
          me.onLoaded.send(url)
          return
        }
        me.images[url] = got
        me.order.removeAll { $0 == url }
        me.order.append(url)
        // LRU eviction capped at 24 full-res decoded bitmaps so memory stays bounded.
        while me.order.count > 24 {
          let old = me.order.removeFirst()
          me.images[old] = nil
          me.asked.remove(old)
          me.slots[old]?.image = nil
        }
        if let slot = me.slots[url] {
          slot.image = got
          if slot.thumb == nil { slot.thumb = got }
        }
        me.onLoaded.send(url)
      }
    }
  }
}

struct RemoteImage: View {
  let url: String
  var width: CGFloat? = nil
  @StateObject private var slot: PictureSlot
  @Environment(\.pictureSet) private var set

  init(url: String, width: CGFloat? = nil) {
    self.url = url
    self.width = width
    _slot = StateObject(wrappedValue: Pictures.shared.slot(for: url))
  }

  var body: some View {
    if let img = slot.image {
      // As GitHub draws it: the width the <img> asks for, else the picture's own width, never wider than the text.
      let px = CGFloat(img.representations.first?.pixelsWide ?? Int(img.size.width))
      Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
        .frame(maxWidth: width ?? px, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: z(9), style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: z(9), style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .overlay {
          if slot.video != nil {
            Image(systemName: "play.fill").font(.system(size: Zoom.s * 20, weight: .bold)).foregroundStyle(.white)
              .frame(width: z(54), height: z(54)).plate(Circle())
          }
        }
        .contentShape(Rectangle())
        .onTapGesture { PhotoViewer.show(set.contains(url) ? set : [url], at: set.firstIndex(of: url) ?? 0) }
        .help(slot.video != nil ? "Click to play" : "Click to see it big")
    } else if slot.failed {
      Button { openLink(url) } label: { Label("Open the attachment", systemImage: "paperclip").font(.system(size: Zoom.s * 12, weight: .medium)) }
        .buttonStyle(.plain).foregroundStyle(.secondary)
    } else {
      RoundedRectangle(cornerRadius: z(9), style: .continuous).fill(Color.primary.opacity(0.06)).frame(height: z(120))
        .onAppear { Pictures.shared.want(url) }
    }
  }
}
