// GitHub's Markdown, drawn with the app's own views. No web view: a web view takes a process and a moment
// to start, and the point of the pull request page is that it is there at once.
import AppKit
import AVFoundation
import Combine
import ImageIO
import SwiftUI

/// Lightweight native Swift inline rich-text representation replacing Foundation `AttributedString`
/// inside `MDBlock`. Eliminates thousands of `AttributedString.Guts` / `AttributeContainer` allocations
/// during Markdown parsing while building `NSAttributedString` directly in `SelectableText`.
struct MDRich: Sendable {
  struct Span: Sendable {
    var text: String
    var style: UInt8 = 0  // 1: bold, 2: italic, 4: code, 8: strike
    var link: String? = nil
  }
  static let boldMask: UInt8 = 1
  static let italicMask: UInt8 = 2
  static let codeMask: UInt8 = 4
  static let strikeMask: UInt8 = 8

  var plain: String
  var spans: [Span]  // empty => single plain unstyled run == `plain`

  init(_ plain: String, spans: [Span] = []) {
    self.plain = plain
    self.spans = spans
  }

  /// Lazily materialized only for SwiftUI table cells (`MarkdownView.other(.table)`).
  var attributed: AttributedString {
    if spans.isEmpty { return AttributedString(plain) }
    var out = AttributedString()
    for sp in spans {
      var a = AttributedString(sp.text)
      var intent: InlinePresentationIntent = []
      if sp.style & Self.boldMask != 0 { intent.insert(.stronglyEmphasized) }
      if sp.style & Self.italicMask != 0 { intent.insert(.emphasized) }
      if sp.style & Self.codeMask != 0 { intent.insert(.code) }
      if sp.style & Self.strikeMask != 0 { intent.insert(.strikethrough) }
      if !intent.isEmpty { a.inlinePresentationIntent = intent }
      if let l = sp.link, let u = URL(string: l) { a.link = u }
      out.append(a)
    }
    return out
  }
}

struct MDBlock: Identifiable, @unchecked Sendable {
  enum Kind {
    case heading(Int, MDRich)
    case para(MDRich)
    case item(indent: Int, mark: String, done: Bool?, text: MDRich)
    case code(String)
    case image(String, width: CGFloat? = nil)  // the width an <img> asks for, as GitHub honors it
    case rule
    case table(head: [MDRich], rows: [[MDRich]])
  }
  let id: Int
  let kind: Kind
  var quoted = false  // inside a "> " block: drawn quieter, with a bar beside it
  let sig: Int        // precomputed content signature so SelectableText skips rebuild on cache hit

  init(id: Int, kind: Kind, quoted: Bool = false) {
    self.id = id
    self.kind = kind
    self.quoted = quoted
    var h: UInt64 = 14695981039346656037
    @inline(__always) func mix(_ v: UInt64) { h = (h ^ v) &* 1099511628211 }
    @inline(__always) func mixBytes(_ s: String) {
      mix(UInt64(s.utf8.count))
      for b in s.utf8.prefix(64) { mix(UInt64(b)) }
    }
    mix(UInt64(bitPattern: Int64(id)))
    mix(quoted ? 1 : 0)
    switch kind {
    case .heading(let lvl, let t):
      mix(1); mix(UInt64(lvl)); mixBytes(t.plain)
    case .para(let t):
      mix(2); mixBytes(t.plain)
    case .item(let indent, let mark, let done, let t):
      mix(3); mix(UInt64(indent)); mixBytes(mark); mix(done == true ? 2 : done == false ? 1 : 0); mixBytes(t.plain)
    case .code(let c):
      mix(4); mix(UInt64(c.utf8.count))
    case .image(let u, let w):
      mix(5); mixBytes(u); mix(w.map { UInt64($0) } ?? 0)
    case .rule:
      mix(6)
    case .table(let head, let rows):
      mix(7); mix(UInt64(head.count)); mix(UInt64(rows.count))
    }
    self.sig = Int(bitPattern: UInt(truncatingIfNeeded: h))
  }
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

  /// The HTML people and bots put in comments, turned into the Markdown that means the same.
  /// What has no Markdown twin (a details box, a definition list) keeps its words and loses its tags.
  private static let htmlRules: [(needle: String, regex: NSRegularExpression, with: String)] = {
    let o: NSRegularExpression.Options = [.caseInsensitive, .dotMatchesLineSeparators]
    var rules: [(String, NSRegularExpression, String)] = [
      // Small icons inside a sentence: not worth a picture of their own.
      ("<img", re(#"<img[^>]*\.svg[^>]*>"#, o), ""),
      ("<img", re(#"<img[^>]*(width|height)=["']?\d{1,2}["']?(\s[^>]*)?>"#, o), ""),
      ("details", re(#"</?details[^>]*>"#, o), "\n\n"),
      ("<a", re(#"<a\s[^>]*?href=["']([^"']+)["'][^>]*>(.*?)</a>"#, o), "[$2]($1)"),
      ("<", re(#"</?(b|strong)(\s[^>]*)?>"#, o), "**"),
      ("<", re(#"</?(i|em)(\s[^>]*)?>"#, o), "*"),
      ("<", re(#"</?(code|kbd|samp|tt)(\s[^>]*)?>"#, o), "`"),
      ("<", re(#"</?(del|s|strike)(\s[^>]*)?>"#, o), "~~"),
      ("<br", re(#"<br\s*/?>"#, o), "\n"),
      ("<hr", re(#"<hr\s*/?>"#, o), "\n\n---\n\n"),
      ("<li", re(#"<li[^>]*>"#, o), "\n- "),
      ("<", re(#"</?(p|div|ul|ol|dl|dt|dd|blockquote|section|center|table|thead|tbody|tr)(\s[^>]*)?>"#, o), "\n\n"),
      ("</", re(#"</(li|td|th)>"#, o), " "),
    ]
    for n in 1...6 { rules.append(("<h\(n)", re("<h\(n)[^>]*>(.*?)</h\(n)>", o), "\n\n" + String(repeating: "#", count: n) + " $1\n\n")) }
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
    guard t.range(of: "<summary", options: .caseInsensitive) != nil else { return t }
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
    var hasLT = false
    for b in text.utf8 where b == 60 { hasLT = true; break }
    guard hasLT else { return text }
    var out: [String] = []
    var chunk: [Substring] = []
    var fenced = false
    func close() {
      guard !chunk.isEmpty else { return }
      var t = chunk.joined(separator: "\n")
      chunk.removeAll(keepingCapacity: true)
      if containsByte(t[...], 60) {
        t = summaries(t)
        let low = t.lowercased()
        for rule in htmlRules {
          if rule.needle == "<" || low.contains(rule.needle) {
            t = sub(rule.regex, t, rule.with)
            if !containsByte(t[...], 60) { break }
          }
        }
      }
      out.append(t)
    }
    for line in splitLinesUTF8(text) {
      let t = trimSpaces(line)
      if hasUTF8Prefix3(t, 96, 96, 96) || hasUTF8Prefix3(t, 126, 126, 126) {
        if !fenced { close() }
        fenced.toggle()
        out.append(String(line))
      } else if fenced || firstByte(t) == 62 {
        if !fenced { close() }
        out.append(String(line))
      } else {
        chunk.append(line)
      }
    }
    close()
    return out.joined(separator: "\n")
  }

  // MARK: Pure UTF-8 Byte Helpers (zero ICU canonical equivalence / zero NSString bridging)

  @inline(__always) private static func isSpace(_ b: UInt8) -> Bool { b == 32 || b == 9 || b == 13 }
  @inline(__always) private static func isAsciiAlpha(_ b: UInt8) -> Bool { (b >= 65 && b <= 90) || (b >= 97 && b <= 122) }
  @inline(__always) private static func isAsciiDigit(_ b: UInt8) -> Bool { b >= 48 && b <= 57 }
  @inline(__always) private static func isAsciiAlnum(_ b: UInt8) -> Bool { isAsciiAlpha(b) || isAsciiDigit(b) }
  @inline(__always) private static func isWordChar(_ b: UInt8) -> Bool { isAsciiAlnum(b) || b == 95 }
  @inline(__always) private static func isRepoChar(_ b: UInt8) -> Bool { isWordChar(b) || b == 46 || b == 45 }

  @inline(__always) private static func firstByte(_ s: Substring) -> UInt8? { s.utf8.first }
  @inline(__always) private static func lastByte(_ s: Substring) -> UInt8? { s.utf8.last }

  @inline(__always) private static func containsByte(_ s: Substring, _ needle: UInt8) -> Bool {
    for b in s.utf8 where b == needle { return true }
    return false
  }

  @inline(__always) private static func hasUTF8Prefix2(_ s: Substring, _ b0: UInt8, _ b1: UInt8) -> Bool {
    let u = s.utf8
    var i = u.startIndex
    guard i < u.endIndex, u[i] == b0 else { return false }
    i = u.index(after: i)
    return i < u.endIndex && u[i] == b1
  }

  @inline(__always) private static func hasUTF8Prefix3(_ s: Substring, _ b0: UInt8, _ b1: UInt8, _ b2: UInt8) -> Bool {
    let u = s.utf8
    var i = u.startIndex
    guard i < u.endIndex, u[i] == b0 else { return false }
    i = u.index(after: i)
    guard i < u.endIndex, u[i] == b1 else { return false }
    i = u.index(after: i)
    return i < u.endIndex && u[i] == b2
  }

  private static let ghPrefixBytes: [UInt8] = Array("https://github.com/".utf8)
  private static let pullPrefixBytes: [UInt8] = Array("/pull/".utf8)
  private static let httpPrefixBytes: [UInt8] = Array("http://".utf8)
  private static let httpsPrefixBytes: [UInt8] = Array("https://".utf8)
  private static let attachPrefixBytes: [UInt8] = Array("https://github.com/user-attachments/assets/".utf8)

  @inline(__always) private static func matchBytes(_ u: Substring.UTF8View, at start: String.Index, _ pat: [UInt8]) -> String.Index? {
    var i = start
    for p in pat {
      guard i < u.endIndex, u[i] == p else { return nil }
      i = u.index(after: i)
    }
    return i
  }

  private static func splitLinesUTF8(_ s: String) -> [Substring] {
    let u = s.utf8
    var out: [Substring] = []
    out.reserveCapacity(max(16, u.count / 40))
    var start = u.startIndex
    var i = start
    let end = u.endIndex
    while i < end {
      if u[i] == 10 { // '\n'
        out.append(s[start..<i])
        i = u.index(after: i)
        start = i
      } else {
        i = u.index(after: i)
      }
    }
    out.append(s[start..<end])
    return out
  }

  private static func splitPipeUTF8(_ s: Substring) -> [Substring] {
    let u = s.utf8
    var out: [Substring] = []
    out.reserveCapacity(6)
    var start = u.startIndex
    var i = start
    let end = u.endIndex
    while i < end {
      if u[i] == 124 { // '|'
        out.append(trimSpaces(s[start..<i]))
        i = u.index(after: i)
        start = i
      } else {
        i = u.index(after: i)
      }
    }
    out.append(trimSpaces(s[start..<end]))
    return out
  }

  private static func trimSpaces(_ s: Substring) -> Substring {
    let u = s.utf8
    var a = u.startIndex, b = u.endIndex
    while a < b {
      let c = u[a]
      if c == 32 || c == 9 || c == 13 { a = u.index(after: a) } else { break }
    }
    while b > a {
      let p = u.index(before: b)
      let c = u[p]
      if c == 32 || c == 9 || c == 13 { b = p } else { break }
    }
    return s[a..<b]
  }

  private static func parseHeading(_ line: Substring) -> (level: Int, text: Substring)? {
    let u = line.utf8
    var i = u.startIndex
    var lead = 0
    while i < u.endIndex, u[i] == 32, lead < 3 { i = u.index(after: i); lead += 1 }
    var hashes = 0
    while i < u.endIndex, u[i] == 35, hashes < 6 { i = u.index(after: i); hashes += 1 }
    guard hashes > 0, i < u.endIndex, u[i] == 32 || u[i] == 9 else { return nil }
    while i < u.endIndex, u[i] == 32 || u[i] == 9 { i = u.index(after: i) }
    var end = u.endIndex
    while end > i {
      let p = u.index(before: end)
      if u[p] == 32 || u[p] == 9 || u[p] == 13 { end = p } else { break }
    }
    var hashEnd = end
    while hashEnd > i {
      let p = u.index(before: hashEnd)
      if u[p] == 35 { hashEnd = p } else { break }
    }
    if hashEnd < end, hashEnd == i || u[u.index(before: hashEnd)] == 32 || u[u.index(before: hashEnd)] == 9 {
      end = hashEnd
      while end > i {
        let p = u.index(before: end)
        if u[p] == 32 || u[p] == 9 { end = p } else { break }
      }
    }
    return (hashes, line[i..<end])
  }

  private static func parseListItem(_ line: Substring) -> (indent: Int, mark: String, rest: Substring)? {
    let u = line.utf8
    var i = u.startIndex
    var indent = 0
    while i < u.endIndex, u[i] == 32 || u[i] == 9 { indent += 1; i = u.index(after: i) }
    guard i < u.endIndex else { return nil }
    let b = u[i]
    let mark: String
    if b == 45 || b == 42 || b == 43 { // '-', '*', '+'
      i = u.index(after: i)
      mark = "•"
    } else if isAsciiDigit(b) {
      let numStart = i
      while i < u.endIndex, isAsciiDigit(u[i]) { i = u.index(after: i) }
      guard i < u.endIndex, u[i] == 46 || u[i] == 41 else { return nil } // '.' or ')'
      let digits = String(line[numStart..<i])
      i = u.index(after: i)
      mark = digits + "."
    } else {
      return nil
    }
    guard i < u.endIndex, u[i] == 32 || u[i] == 9 else { return nil }
    while i < u.endIndex, u[i] == 32 || u[i] == 9 { i = u.index(after: i) }
    return (indent, mark, line[i...])
  }

  private static func isTableRule(_ line: Substring) -> Bool {
    let u = line.utf8
    var i = u.startIndex
    var hasCell = false
    var dashRun = 0
    var maxRun = 0
    while i < u.endIndex {
      let b = u[i]
      if b == 45 { // '-'
        dashRun += 1
        if dashRun > maxRun { maxRun = dashRun }
      } else if b == 124 { // '|'
        if dashRun >= 2 { hasCell = true }
        dashRun = 0
      } else if b == 58 || b == 32 || b == 9 || b == 13 { // ':' or whitespace
        if dashRun >= 2 { hasCell = true }
        dashRun = 0
      } else {
        return false
      }
      i = u.index(after: i)
    }
    if dashRun >= 2 { hasCell = true }
    return hasCell && maxRun >= 2
  }

  private static func isAttachmentURL(_ trimmed: Substring) -> Bool {
    let u = trimmed.utf8
    guard let tailStart = matchBytes(u, at: u.startIndex, attachPrefixBytes), tailStart < u.endIndex else { return false }
    var i = tailStart
    while i < u.endIndex {
      let b = u[i]
      if !((b >= 97 && b <= 122) || (b >= 48 && b <= 57) || b == 45) { return false }
      i = u.index(after: i)
    }
    return true
  }

  private static func isRule(_ trimmed: Substring) -> Bool {
    let u = trimmed.utf8
    guard u.count == 3 else { return false }
    let b0 = u[u.startIndex]
    guard b0 == 45 || b0 == 42 || b0 == 95 else { return false } // '-', '*', '_'
    let i1 = u.index(after: u.startIndex)
    let i2 = u.index(after: i1)
    return u[i1] == b0 && u[i2] == b0
  }

  // MARK: Single-Pass Native Inline Markdown Parser

  private static func hasInlineSpecial(_ s: Substring) -> Bool {
    let u = s.utf8
    var i = u.startIndex
    while i < u.endIndex {
      let b = u[i]
      if b == 42 || b == 95 || b == 96 || b == 126 || b == 91 || b == 60 || b == 92 { return true }
      if b == 104, matchBytes(u, at: i, ghPrefixBytes) != nil { return true }
      i = u.index(after: i)
    }
    return false
  }

  @inline(__always) private static func appendStyled(_ text: Substring, style: UInt8, link: String?, plain: inout String, spans: inout [MDRich.Span]) {
    guard !text.isEmpty else { return }
    plain.append(contentsOf: text)
    spans.append(MDRich.Span(text: String(text), style: style, link: link))
  }

  private static func isPunctuation(_ b: UInt8) -> Bool {
    (b >= 33 && b <= 47) || (b >= 58 && b <= 64) || (b >= 91 && b <= 96) || (b >= 123 && b <= 126)
  }

  private static func matchPRLink(_ s: Substring, at i: String.Index) -> (end: String.Index, digits: Substring)? {
    let u = s.utf8
    if i > u.startIndex {
      let prev = u[u.index(before: i)]
      if prev == 40 || prev == 91 || prev == 60 || prev == 34 || prev == 39 { return nil }
    }
    guard var j = matchBytes(u, at: i, ghPrefixBytes) else { return nil }
    let ownerStart = j
    while j < u.endIndex, isRepoChar(u[j]) { j = u.index(after: j) }
    guard j > ownerStart, j < u.endIndex, u[j] == 47 else { return nil } // '/'
    j = u.index(after: j)
    let repoStart = j
    while j < u.endIndex, isRepoChar(u[j]) { j = u.index(after: j) }
    guard j > repoStart, let afterPull = matchBytes(u, at: j, pullPrefixBytes) else { return nil }
    j = afterPull
    let digStart = j
    while j < u.endIndex, isAsciiDigit(u[j]) { j = u.index(after: j) }
    guard j > digStart else { return nil }
    if j < u.endIndex {
      let next = u[j]
      if isWordChar(next) || next == 47 || next == 35 || next == 63 { return nil }
    }
    return (j, s[digStart..<j])
  }

  private static func matchHTMLTag(_ s: Substring, at i: String.Index) -> String.Index? {
    let u = s.utf8
    var j = u.index(after: i)
    guard j < u.endIndex else { return nil }
    if u[j] == 47 { j = u.index(after: j) } // optional '/'
    guard j < u.endIndex, isAsciiAlpha(u[j]) else { return nil }
    j = u.index(after: j)
    while j < u.endIndex, isAsciiAlnum(u[j]) || u[j] == 45 { j = u.index(after: j) }
    guard j < u.endIndex else { return nil }
    if u[j] == 62 { return u.index(after: j) } // '>'
    if u[j] == 47 {
      let k = u.index(after: j)
      return (k < u.endIndex && u[k] == 62) ? u.index(after: k) : nil
    }
    guard u[j] == 32 || u[j] == 9 || u[j] == 10 || u[j] == 13 else { return nil }
    while j < u.endIndex {
      let b = u[j]
      if b == 60 { return nil } // '<'
      if b == 62 { return u.index(after: j) } // '>'
      j = u.index(after: j)
    }
    return nil
  }

  private static func parseInline(_ s: Substring, style: UInt8, link: String?, depth: Int, plain: inout String, spans: inout [MDRich.Span]) {
    guard !s.isEmpty else { return }
    if depth >= 6 || !hasInlineSpecial(s) {
      appendStyled(s, style: style, link: link, plain: &plain, spans: &spans)
      return
    }
    let u = s.utf8
    var i = u.startIndex
    var plainStart = i
    let end = u.endIndex

    @inline(__always) func flush(_ to: String.Index) {
      if plainStart < to {
        appendStyled(s[plainStart..<to], style: style, link: link, plain: &plain, spans: &spans)
      }
    }

    while i < end {
      let b = u[i]

      // Backslash escape
      if b == 92 {
        let next = u.index(after: i)
        if next < end, isPunctuation(u[next]) {
          flush(i)
          plainStart = next
          i = u.index(after: next)
          continue
        }
        i = next
        continue
      }

      // Inline code span: `...`
      if b == 96 {
        var ticks = 0
        var j = i
        while j < end, u[j] == 96 { ticks += 1; j = u.index(after: j) }
        let contentStart = j
        var scan = j
        var foundClose: (String.Index, String.Index)?
        while scan < end {
          if u[scan] == 96 {
            let cs = scan
            var c = 0
            while scan < end, u[scan] == 96 { c += 1; scan = u.index(after: scan) }
            if c == ticks { foundClose = (cs, scan); break }
          } else {
            scan = u.index(after: scan)
          }
        }
        if let (cs, ce) = foundClose {
          flush(i)
          var inner = s[contentStart..<cs]
          if inner.utf8.count >= 2, inner.utf8.first == 32, inner.utf8.last == 32, inner.utf8.contains(where: { $0 != 32 }) {
            inner = inner.dropFirst().dropLast()
          }
          appendStyled(inner, style: style | MDRich.codeMask, link: link, plain: &plain, spans: &spans)
          i = ce
          plainStart = i
          continue
        }
        i = j
        continue
      }

      // Autolink <https://...> or HTML tag <...>
      if b == 60 {
        let afterLt = u.index(after: i)
        if matchBytes(u, at: afterLt, httpsPrefixBytes) != nil || matchBytes(u, at: afterLt, httpPrefixBytes) != nil {
          var j = afterLt
          var valid = false
          while j < end {
            let c = u[j]
            if c == 62 { valid = true; break }
            if c == 32 || c == 9 || c == 10 || c == 13 || c == 60 { break }
            j = u.index(after: j)
          }
          if valid {
            flush(i)
            let urlStr = String(s[afterLt..<j])
            appendStyled(s[afterLt..<j], style: style, link: urlStr, plain: &plain, spans: &spans)
            i = u.index(after: j)
            plainStart = i
            continue
          }
        }
        if let afterTag = matchHTMLTag(s, at: i) {
          flush(i)
          i = afterTag
          plainStart = i
          continue
        }
        i = afterLt
        continue
      }

      // Bare GitHub PR URL: https://github.com/owner/repo/pull/N -> #N
      if b == 104, link == nil, let pr = matchPRLink(s, at: i) {
        flush(i)
        let label = "#" + pr.digits
        plain.append(label)
        spans.append(MDRich.Span(text: label, style: style, link: String(s[i..<pr.end])))
        i = pr.end
        plainStart = i
        continue
      }

      // Markdown link: [label](url)
      if b == 91 {
        var j = u.index(after: i)
        var bracketDepth = 1
        var labelEnd: String.Index?
        while j < end {
          let c = u[j]
          if c == 92 {
            j = u.index(after: j)
            if j < end { j = u.index(after: j) }
            continue
          }
          if c == 96 {
            var tc = 0
            while j < end, u[j] == 96 { tc += 1; j = u.index(after: j) }
            while j < end {
              if u[j] == 96 {
                var cc = 0
                while j < end, u[j] == 96 { cc += 1; j = u.index(after: j) }
                if cc == tc { break }
              } else { j = u.index(after: j) }
            }
            continue
          }
          if c == 91 { bracketDepth += 1 }
          else if c == 93 {
            bracketDepth -= 1
            if bracketDepth == 0 { labelEnd = j; break }
          }
          j = u.index(after: j)
        }
        if let le = labelEnd {
          let afterRb = u.index(after: le)
          if afterRb < end, u[afterRb] == 40 { // '('
            var k = u.index(after: afterRb)
            var parenDepth = 1
            var urlEnd: String.Index?
            while k < end {
              let c = u[k]
              if c == 10 || c == 13 { break }
              if c == 92 {
                k = u.index(after: k)
                if k < end { k = u.index(after: k) }
                continue
              }
              if c == 40 { parenDepth += 1 }
              else if c == 41 {
                parenDepth -= 1
                if parenDepth == 0 { urlEnd = k; break }
              }
              k = u.index(after: k)
            }
            if let ue = urlEnd {
              var rawURL = trimSpaces(s[u.index(after: afterRb)..<ue])
              let ru = rawURL.utf8
              var spIdx = ru.startIndex
              while spIdx < ru.endIndex {
                if ru[spIdx] == 32 || ru[spIdx] == 9 { rawURL = rawURL[..<spIdx]; break }
                spIdx = ru.index(after: spIdx)
              }
              if rawURL.utf8.first == 60, rawURL.utf8.last == 62, rawURL.utf8.count >= 2 { rawURL = rawURL.dropFirst().dropLast() }
              flush(i)
              let resolved = rawURL.isEmpty ? link : String(rawURL)
              parseInline(s[u.index(after: i)..<le], style: style, link: resolved, depth: depth + 1, plain: &plain, spans: &spans)
              i = u.index(after: ue)
              plainStart = i
              continue
            }
          }
        }
        i = u.index(after: i)
        continue
      }

      // Strikethrough: ~~...~~
      if b == 126 {
        let next = u.index(after: i)
        if next < end, u[next] == 126 {
          let innerStart = u.index(after: next)
          if innerStart < end, !isSpace(u[innerStart]) {
            var scan = innerStart
            var closeAt: String.Index?
            while scan < end {
              if u[scan] == 126 {
                let s2 = u.index(after: scan)
                if s2 < end, u[s2] == 126, scan > innerStart, !isSpace(u[u.index(before: scan)]) {
                  closeAt = scan; break
                }
              }
              scan = u.index(after: scan)
            }
            if let ca = closeAt {
              flush(i)
              parseInline(s[innerStart..<ca], style: style | MDRich.strikeMask, link: link, depth: depth + 1, plain: &plain, spans: &spans)
              i = u.index(ca, offsetBy: 2)
              plainStart = i
              continue
            }
          }
        }
        i = next
        continue
      }

      // Emphasis / Strong: *, **, ***, _, __, ___
      if b == 42 || b == 95 {
        let isUnder = (b == 95)
        if isUnder, i > u.startIndex, isAsciiAlnum(u[u.index(before: i)]) {
          i = u.index(after: i)
          continue
        }
        var count = 0
        var j = i
        while j < end, u[j] == b, count < 3 { count += 1; j = u.index(after: j) }
        if j < end, !isSpace(u[j]) && u[j] != 10 {
          var scan = j
          var closeAt: String.Index?
          while scan < end {
            let sc = u[scan]
            if sc == 92 {
              scan = u.index(after: scan)
              if scan < end { scan = u.index(after: scan) }
              continue
            }
            if sc == 96 {
              var tc = 0
              while scan < end, u[scan] == 96 { tc += 1; scan = u.index(after: scan) }
              while scan < end {
                if u[scan] == 96 {
                  var cc = 0
                  while scan < end, u[scan] == 96 { cc += 1; scan = u.index(after: scan) }
                  if cc == tc { break }
                } else { scan = u.index(after: scan) }
              }
              continue
            }
            if sc == b {
              let runStart = scan
              var rc = 0
              while scan < end, u[scan] == b { rc += 1; scan = u.index(after: scan) }
              if rc >= count, runStart > j, !isSpace(u[u.index(before: runStart)]) && u[u.index(before: runStart)] != 10 {
                if !isUnder || scan == end || !isAsciiAlnum(u[scan]) {
                  closeAt = runStart
                  break
                }
              }
              continue
            }
            scan = u.index(after: scan)
          }
          if let ca = closeAt {
            flush(i)
            let add: UInt8 = count == 3 ? (MDRich.boldMask | MDRich.italicMask) : (count == 2 ? MDRich.boldMask : MDRich.italicMask)
            parseInline(s[j..<ca], style: style | add, link: link, depth: depth + 1, plain: &plain, spans: &spans)
            i = u.index(ca, offsetBy: count)
            plainStart = i
            continue
          }
        }
        i = j
        continue
      }

      i = u.index(after: i)
    }
    flush(end)
  }

  private static func inline(_ s: Substring) -> MDRich {
    if !hasInlineSpecial(s) { return MDRich(String(s)) }
    var plain = ""
    plain.reserveCapacity(s.utf8.count)
    var spans: [MDRich.Span] = []
    spans.reserveCapacity(4)
    parseInline(s, style: 0, link: nil, depth: 0, plain: &plain, spans: &spans)
    return MDRich(plain, spans: spans)
  }

  static func parse(_ source: String) -> [MDBlock] {
    guard !source.isEmpty else { return [] }
    // Single-pass UTF-8 pre-scan (0.25 ms on 500 KB) replacing 4 slow ICU String.contains() scans (~72 ms).
    var hasCR = false
    var hasComment = false
    var hasLinkedImg = false
    var hasLT = false
    var prev: UInt8 = 0
    for b in source.utf8 {
      if b == 13 { hasCR = true }
      else if b == 60 { hasLT = true }
      else if b == 33 && prev == 60 { hasComment = true }
      else if b == 91 && prev == 33 { hasLinkedImg = true }
      prev = b
    }
    var text = hasCR ? source.replacingOccurrences(of: "\r\n", with: "\n") : source
    if hasComment { text = sub(comment, text, "") }
    if hasLinkedImg { text = sub(linkedImage, text, "$1") }
    let raw = blocks(text, quoted: false, depth: 0, hasLT: hasLT)
    var out: [MDBlock] = []
    out.reserveCapacity(raw.count)
    for (idx, item) in raw.enumerated() {
      out.append(MDBlock(id: idx, kind: item.0, quoted: item.1))
    }
    return out
  }

  private static func blocks(_ source: String, quoted: Bool, depth: Int, hasLT: Bool = true) -> [(MDBlock.Kind, Bool)] {
    var out: [(MDBlock.Kind, Bool)] = []
    @inline(__always) func isBlank(_ t: MDRich) -> Bool {
      t.plain.utf8.allSatisfy { $0 == 32 || $0 == 9 || $0 == 10 || $0 == 13 }
    }
    func add(_ k: MDBlock.Kind) {
      // A heading or a paragraph that lost all its words to the tag removal is nothing to draw.
      switch k {
      case .heading(_, let t), .para(let t): if isBlank(t) { return }
      default: break
      }
      out.append((k, quoted))
    }
    let normalized = hasLT ? html(source) : source
    let lines = splitLinesUTF8(normalized)
    var para: [Substring] = []

    func flush() {
      guard !para.isEmpty else { return }
      var s = para.count == 1 ? String(para[0]) : para.joined(separator: "\n")
      para.removeAll(keepingCapacity: true)
      // Pictures come out of the sentence and stand under it.
      var pics: [(String, CGFloat?)] = []
      var hasBangBracket = false
      var hasAngle = false
      var pb: UInt8 = 0
      for b in s.utf8 {
        if b == 60 { hasAngle = true }
        else if b == 91 && pb == 33 { hasBangBracket = true }
        pb = b
      }
      let hasHtmlImg = hasAngle && (s.range(of: "<img", options: .caseInsensitive) != nil)
      let hasHtmlVid = hasAngle && (s.range(of: "<video", options: .caseInsensitive) != nil)
      if hasBangBracket || hasHtmlImg || hasHtmlVid {
        var regs: [NSRegularExpression] = []
        if hasBangBracket { regs.append(mdImage) }
        if hasHtmlImg { regs.append(htmlImage) }
        if hasHtmlVid { regs.append(htmlVideo) }
        for r in regs {
          for m in r.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let g = Range(m.range(at: 1), in: s), let whole = Range(m.range, in: s) else { continue }
            let w = groups(imgWidth, String(s[whole])).flatMap { Double($0[1]) }.map { CGFloat($0) }
            pics.append((String(s[g]), w))
          }
          s = sub(r, s, "")
        }
      }
      let t = trimSpaces(s[...])
      if !t.isEmpty {
        let parsed = inline(t)
        if !isBlank(parsed) { add(.para(parsed)) }
      }
      for p in pics { add(.image(p.0, width: p.1)) }
    }
    func cells(_ line: Substring) -> [Substring] {
      var t = trimSpaces(line)
      if firstByte(t) == 124 { t = t.dropFirst() }
      if lastByte(t) == 124 { t = t.dropLast() }
      return splitPipeUTF8(t)
    }

    var i = 0
    let count = lines.count
    while i < count {
      let line = lines[i]
      let trimmed = trimSpaces(line)
      guard let fb = firstByte(trimmed) else {
        flush()
        i += 1
        continue
      }
      if (fb == 96 && hasUTF8Prefix3(trimmed, 96, 96, 96)) || (fb == 126 && hasUTF8Prefix3(trimmed, 126, 126, 126)) {
        flush()
        let fByte = fb
        var code: [Substring] = []
        i += 1
        while i < count, !hasUTF8Prefix3(trimSpaces(lines[i]), fByte, fByte, fByte) { code.append(lines[i]); i += 1 }
        add(.code(code.joined(separator: "\n")))
      } else if fb == 35, let h = parseHeading(line) {
        flush(); add(.heading(h.level, inline(h.text)))
      } else if (fb == 45 || fb == 42 || fb == 95), isRule(trimmed) {
        flush(); add(.rule)
      } else if containsByte(trimmed, 124), i + 1 < count, isTableRule(lines[i + 1]) {
        flush()
        let head = cells(line).map(inline)
        var rows: [[MDRich]] = []
        i += 2
        while i < count, containsByte(lines[i], 124), !trimSpaces(lines[i]).isEmpty {
          rows.append(cells(lines[i]).map(inline))
          i += 1
        }
        add(.table(head: head, rows: rows))
        continue
      } else if fb == 62, depth < 4 {
        flush()
        // What is quoted is Markdown too: a heading, a list or a table inside a quote is drawn as one.
        var q: [Substring] = []
        while i < count {
          let lt = trimSpaces(lines[i])
          guard firstByte(lt) == 62 else { break }
          var t = lt.dropFirst()
          if firstByte(t) == 32 { t = t.dropFirst() }
          if !hasUTF8Prefix2(trimSpaces(t), 91, 33) { q.append(t) }
          i += 1
        }
        let qJoined = q.joined(separator: "\n")
        out += blocks(qJoined, quoted: true, depth: depth + 1, hasLT: hasLT)
        continue
      } else if (fb == 45 || fb == 42 || fb == 43 || isAsciiDigit(fb)), let li = parseListItem(line) {
        flush()
        var bodySub = li.rest
        var done: Bool?
        let bu = bodySub.utf8
        if bu.count >= 4 {
          let i0 = bu.startIndex, i1 = bu.index(after: i0), i2 = bu.index(after: i1), i3 = bu.index(after: i2)
          if bu[i0] == 91 && bu[i2] == 93 && bu[i3] == 32 {
            if bu[i1] == 32 { done = false; bodySub = bodySub[bu.index(after: i3)...] }
            else if bu[i1] == 120 || bu[i1] == 88 { done = true; bodySub = bodySub[bu.index(after: i3)...] }
          }
        }
        // Lines that only continue the item belong to it.
        var bodyStr: String?
        while i + 1 < count, hasUTF8Prefix2(lines[i + 1], 32, 32), parseListItem(lines[i + 1]) == nil {
          let nextTrim = trimSpaces(lines[i + 1])
          if nextTrim.isEmpty || hasUTF8Prefix3(nextTrim, 96, 96, 96) { break }
          if bodyStr == nil { bodyStr = String(bodySub) }
          bodyStr! += " " + nextTrim
          i += 1
        }
        let parsed = bodyStr.map { inline($0[...]) } ?? inline(bodySub)
        add(.item(indent: min(li.indent / 2, 4), mark: li.mark, done: done, text: parsed))
      } else if fb == 104, isAttachmentURL(trimmed) {
        flush(); add(.image(String(trimmed)))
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
        GridRow { ForEach(Array(head.enumerated()), id: \.offset) { Text($0.element.attributed).font(.system(size: Zoom.s * 12, weight: .semibold)) } }
        Rectangle().fill(Color.primary.opacity(0.14)).frame(height: 1)
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
          GridRow { ForEach(Array(row.enumerated()), id: \.offset) { Text($0.element.attributed).font(.system(size: Zoom.s * 12)).fixedSize(horizontal: false, vertical: true) } }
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
    var sig: Int = 0
    var count: Int = -1
    var scale: CGFloat = -1
    var open: ((URL) -> Void)?
    /// Heights already measured for this text, by width. SwiftUI asks again on every scroll step when the text
    /// sits on glass, and measuring a long text each time made a big page scroll at a few frames a second.
    var heights: [Int: CGFloat] = [:]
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

  private static func fingerprint(_ blocks: [MDBlock]) -> Int {
    var h = Hasher()
    h.combine(blocks.count)
    for b in blocks { h.combine(b.sig) }
    return h.finalize()
  }

  func updateNSView(_ v: NSTextView, context: Context) {
    let open = openURL
    context.coordinator.open = { open($0) }
    let s = Zoom.s
    let sig = Self.fingerprint(blocks)
    // Cache hit BEFORE calling Self.build(blocks) — avoids rebuilding NSAttributedString on every SwiftUI pass.
    guard context.coordinator.sig != sig || context.coordinator.count != blocks.count || context.coordinator.scale != s else { return }
    context.coordinator.sig = sig
    context.coordinator.count = blocks.count
    context.coordinator.scale = s
    context.coordinator.heights.removeAll(keepingCapacity: true)
    v.textStorage?.setAttributedString(Self.build(blocks))
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView v: NSTextView, context: Context) -> CGSize? {
    // Measured on its own, without touching the view: SwiftUI asks about several widths before it settles, and the
    // view must keep wrapping at the width it is finally given, not the last one asked about.
    guard let text = v.textStorage else { return nil }
    var w = proposal.width ?? 400
    if !w.isFinite || w < 40 { w = 400 }
    let wk = Int((w * 2).rounded())
    if let h = context.coordinator.heights[wk] { return CGSize(width: w, height: h) }
    let r = text.boundingRect(with: NSSize(width: w, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
    let h = ceil(r.height)
    if context.coordinator.heights.count > 24 { context.coordinator.heights.removeAll(keepingCapacity: true) }
    context.coordinator.heights[wk] = h
    return CGSize(width: w, height: h)
  }

  @MainActor
  private struct Fonts {
    let s: CGFloat
    let body: NSFont
    let bodyBold: NSFont
    let bodyItalic: NSFont
    let bodyBoldItalic: NSFont
    let bodyMono: NSFont
    let h1: NSFont
    let h2: NSFont
    let h3: NSFont
    let h1Mono: NSFont
    let h2Mono: NSFont
    let h3Mono: NSFont

    private static var cached: Fonts?
    static var current: Fonts {
      let s = Zoom.s
      if let c = cached, c.s == s { return c }
      func rounded(_ size: CGFloat) -> NSFont {
        let f = NSFont.systemFont(ofSize: size, weight: .bold)
        return f.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? f
      }
      let body = NSFont.systemFont(ofSize: z(13))
      let fm = NSFontManager.shared
      let bold = fm.convert(body, toHaveTrait: .boldFontMask)
      let italic = fm.convert(body, toHaveTrait: .italicFontMask)
      let boldItalic = fm.convert(bold, toHaveTrait: .italicFontMask)
      let c = Fonts(
        s: s,
        body: body, bodyBold: bold, bodyItalic: italic, bodyBoldItalic: boldItalic,
        bodyMono: .monospacedSystemFont(ofSize: z(13) - 0.5, weight: .medium),
        h1: rounded(z(18)), h2: rounded(z(16)), h3: rounded(z(14)),
        h1Mono: .monospacedSystemFont(ofSize: z(18) - 0.5, weight: .medium),
        h2Mono: .monospacedSystemFont(ofSize: z(16) - 0.5, weight: .medium),
        h3Mono: .monospacedSystemFont(ofSize: z(14) - 0.5, weight: .medium)
      )
      cached = c
      return c
    }
  }

  @MainActor
  static func build(_ blocks: [MDBlock]) -> NSAttributedString {
    let fonts = Fonts.current
    let out = NSMutableAttributedString()
    for (i, b) in blocks.enumerated() {
      let p = NSMutableParagraphStyle()
      p.lineSpacing = z(2.5); p.paragraphSpacing = z(9)
      var font = fonts.body
      var monoFont = fonts.bodyMono
      var isBody = true
      let color: NSColor = b.quoted ? .secondaryLabelColor : .labelColor
      var lead = ""
      var body = MDRich("")
      switch b.kind {
      case .heading(let level, let t):
        isBody = false
        if level == 1 { font = fonts.h1; monoFont = fonts.h1Mono }
        else if level == 2 { font = fonts.h2; monoFont = fonts.h2Mono }
        else { font = fonts.h3; monoFont = fonts.h3Mono }
        body = t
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
      let startLen = out.length
      if !lead.isEmpty {
        out.append(NSAttributedString(string: lead, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
      }
      if body.spans.isEmpty {
        let words = body.plain.contains("\n") ? body.plain.replacingOccurrences(of: "\n", with: "\u{2028}") : body.plain
        out.append(NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: color]))
      } else {
        for sp in body.spans {
          let words = sp.text.contains("\n") ? sp.text.replacingOccurrences(of: "\n", with: "\u{2028}") : sp.text
          var f = font
          var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: color]
          if sp.style != 0 {
            let isCode = sp.style & MDRich.codeMask != 0
            let isBold = sp.style & MDRich.boldMask != 0
            let isItalic = sp.style & MDRich.italicMask != 0
            if isCode {
              f = monoFont
              if isBold { f = NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }
              if isItalic { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
            } else if isBody {
              if isBold && isItalic { f = fonts.bodyBoldItalic }
              else if isBold { f = fonts.bodyBold }
              else if isItalic { f = fonts.bodyItalic }
            } else {
              if isItalic { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
            }
            if sp.style & MDRich.strikeMask != 0 { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
          }
          attrs[.font] = f
          if let l = sp.link, let u = URL(string: l) { attrs[.link] = u }
          out.append(NSAttributedString(string: words, attributes: attrs))
        }
      }
      if i < blocks.count - 1 { out.append(NSAttributedString(string: "\n", attributes: [.font: font])) }
      out.addAttribute(.paragraphStyle, value: p, range: NSRange(location: startLen, length: out.length - startLen))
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

struct PictureLoads {
  private enum Demand { case warming, display, warmed }
  private var requests: [String: Demand] = [:]

  mutating func begin(_ url: String, show: Bool) -> Bool {
    switch requests[url] {
    case .display: return false
    case .warming:
      if show { requests[url] = .display }
      return false
    case .warmed where !show: return false
    case .warmed, nil:
      requests[url] = show ? .display : .warming
      return true
    }
  }

  mutating func needsDecode(_ url: String) -> Bool {
    if requests[url] == .display { return true }
    finish(url)
    return false
  }

  mutating func finish(_ url: String) { requests[url] = .warmed }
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
  private var loads = PictureLoads()
  private var askedThumb: Set<String> = []
  private let dir: URL = {
    let u = Config.supportDir.appendingPathComponent("pictures")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
  }()

  private var order: [String] = []
  private var thumbOrder: [String] = []
  /// Limits concurrent background image decodes to avoid saturating CPU/RAM on 20-image PRs.
  nonisolated private static let decodeSem = DispatchSemaphore(value: 4)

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
    }
    guard !failed.contains(url), loads.begin(url, show: show) else { return }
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
      if !show {
        let requested = await MainActor.run { Pictures.shared.loads.needsDecode(url) }
        guard requested else { return }
      }
      let got = diskFile.flatMap { Self.decodeFromDisk($0, maxPixels: 2400) }
      let gotFilm = film
      await MainActor.run {
        let me = Pictures.shared
        me.loads.finish(url)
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
          if me.stripThumbs[old] == nil { me.askedThumb.remove(old); me.slots[old]?.thumb = nil }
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
