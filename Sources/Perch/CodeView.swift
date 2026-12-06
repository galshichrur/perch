// The code of a diff, drawn by Core Text. A SwiftUI view per line made a big pull request lay out thousands of views
// as it scrolled. Here a run of lines is one view: its lines are laid out once for a width and kept, and drawing only
// paints the rows inside the rectangle that needs it, so scrolling costs almost nothing.
import AppKit
import SwiftUI

/// The sizes the code is drawn at, for the current text size.
struct CodeMetrics {
  let s: CGFloat
  let font: NSFont
  let small: NSFont
  let charWidth: CGFloat  // advance of one ASCII monospace glyph
  let line: CGFloat       // one visual line of code
  let ascent: CGFloat
  let pad: CGFloat        // above and below each row
  let num: CGFloat        // a line number column
  let one: CGFloat        // the single line number column of a file read whole
  let sign: CGFloat       // the + or − column
  let halfSign: CGFloat
  let trail: CGFloat
  let hunk: CGFloat       // the "@@" row

  private static var cached: CodeMetrics?
  static var current: CodeMetrics {
    if let c = cached, c.s == Zoom.s { return c }
    let s = Zoom.s
    let font = NSFont.monospacedSystemFont(ofSize: s * 11.5, weight: .regular)
    let sample = CTLineCreateWithAttributedString(NSAttributedString(string: "0", attributes: [kCTFontAttributeName as NSAttributedString.Key: font]))
    let cw = CGFloat(CTLineGetTypographicBounds(sample, nil, nil, nil))
    let m = CodeMetrics(s: s, font: font, small: .monospacedSystemFont(ofSize: s * 10.5, weight: .regular),
                        charWidth: max(cw, 4),
                        line: ceil(font.ascender - font.descender + font.leading), ascent: font.ascender,
                        pad: z(1.5), num: z(36), one: z(44), sign: z(18), halfSign: z(16), trail: z(8), hunk: z(22))
    cached = m
    return m
  }
}

/// A run of diff lines, or of side by side pairs, and how they lay out at the last width they were drawn at.
/// It lives as long as the file's drawn lines do, so a run scrolled back into view is not laid out again.
final class CodeChunk {
  let lines: [DiffLine]  // one column
  let pairs: [Pair]      // side by side
  let split: Bool
  let one: Bool          // a file read whole: one line number column
  var count: Int { split ? pairs.count : lines.count }

  init(lines: [DiffLine] = [], pairs: [Pair] = [], split: Bool, one: Bool = false) {
    self.lines = lines; self.pairs = pairs; self.split = split; self.one = one
  }

  /// One row as laid out: where it starts, how tall it is, and its text broken into the visual lines it wraps to.
  struct Row {
    var y: CGFloat
    var h: CGFloat
    var a: [CTLine] = []  // the text, or the left half
    var b: [CTLine] = []  // the right half
    var numA: CTLine?
    var numAW: CGFloat = 0
    var numB: CTLine?
    var numBW: CGFloat = 0
    var hasBackA: Bool = false
    var hasBackB: Bool = false
  }

  private var key: (w: CGFloat, s: CGFloat, dark: Bool) = (-1, -1, false)
  private var rows: [Row] = []

  func layout(_ width: CGFloat, dark: Bool) -> [Row] {
    let m = CodeMetrics.current
    if key.w == width, key.s == m.s, key.dark == dark { return rows }
    key = (width, m.s, dark)
    var out: [Row] = []
    out.reserveCapacity(count)
    var y: CGFloat = 0
    let paint = CodePaint(dark: dark, m: m)
    if split {
      let half = (width - 1) / 2
      let tw = half - m.num - m.halfSign - z(6)
      for p in pairs {
        if let l = p.left, l.kind == 3 {
          out.append(Row(y: y, h: m.hunk, a: [paint.hunk(l.text)])); y += m.hunk; continue
        }
        let a = p.left.map { wrap(paint.text($0), text: $0.text, tw, m) } ?? []
        let b = p.right.map { wrap(paint.text($0), text: $0.text, tw, m) } ?? []
        let h = CGFloat(max(1, a.count, b.count)) * m.line + 2 * m.pad
        let na = p.left.flatMap { paint.number($0.old) }
        let nb = p.right.flatMap { paint.number($0.new) }
        out.append(Row(y: y, h: h, a: a, b: b, numA: na?.0, numAW: na?.1 ?? 0, numB: nb?.0, numBW: nb?.1 ?? 0,
                       hasBackA: p.left?.mark != nil, hasBackB: p.right?.mark != nil))
        y += h
      }
    } else {
      let tw = width - (one ? m.one : 2 * m.num) - m.sign - m.trail
      for l in lines {
        if l.kind == 3 { out.append(Row(y: y, h: m.hunk, a: [paint.hunk(l.text)])); y += m.hunk; continue }
        let a = wrap(paint.text(l), text: l.text, tw, m)
        let h = CGFloat(max(1, a.count)) * m.line + 2 * m.pad
        let na = one ? nil : paint.number(l.old)
        let nb = paint.number(l.new)
        out.append(Row(y: y, h: h, a: a, numA: na?.0, numAW: na?.1 ?? 0, numB: nb?.0, numBW: nb?.1 ?? 0,
                       hasBackA: l.mark != nil))
        y += h
      }
    }
    rows = out
    return out
  }

  /// How tall the rows in a range are at a width.
  func height(_ r: Range<Int>, width: CGFloat, dark: Bool) -> CGFloat {
    let rows = layout(width, dark: dark)
    guard !r.isEmpty, r.upperBound <= rows.count else { return 0 }
    return rows[r.upperBound - 1].y + rows[r.upperBound - 1].h - rows[r.lowerBound].y
  }

  /// Breaks a line's text into the visual lines it takes at a width. Fast-paths ASCII single-line strings without typographic bounds traversal.
  private func wrap(_ s: NSAttributedString, text: String, _ w: CGFloat, _ m: CodeMetrics) -> [CTLine] {
    guard s.length > 0 else { return [] }
    let whole = CTLineCreateWithAttributedString(s)
    // Monospace ASCII fast path: if character count * charWidth fits comfortably, skip CoreText bounds check.
    let utf8Count = text.utf8.count
    if utf8Count == s.length, CGFloat(utf8Count) * m.charWidth <= w - 2 { return [whole] }
    if CTLineGetTypographicBounds(whole, nil, nil, nil) <= Double(w) { return [whole] }
    let ts = CTTypesetterCreateWithAttributedString(s)
    var out: [CTLine] = []
    var i = 0
    while i < s.length {
      let n = max(1, CTTypesetterSuggestLineBreak(ts, i, Double(max(w, 24))))
      out.append(CTTypesetterCreateLine(ts, CFRange(location: i, length: n)))
      i += n
    }
    return out
  }
}

/// Pre-resolved CGColors and cached CoreText glyphs/line numbers per appearance & zoom scale.
/// Eliminates all per-row NSColor bridging and CTLine allocation during draw(_:) and scroll layout.
struct CodePalette {
  let dark: Bool
  let label: CGColor
  let secondary: CGColor
  let tertiary: CGColor
  let syntax: [CGColor]
  let green: CGColor
  let red: CGColor
  let greenBg: CGColor
  let redBg: CGColor
  let greenWordBg: CGColor
  let redWordBg: CGColor
  let pickedBg: CGColor
  let wellBg: CGColor
  let emptyBg: CGColor
  let hunkBg: CGColor
  let divider: CGColor

  private static let looks = [NSAppearance(named: .aqua), NSAppearance(named: .darkAqua)]
  private static var cached: [Bool: CodePalette] = [:]

  static func forLook(dark: Bool) -> CodePalette {
    if let hit = cached[dark] { return hit }
    func rgbCG(_ v: UInt32) -> CGColor {
      CGColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
    var label = NSColor.labelColor.cgColor
    var secondary = NSColor.secondaryLabelColor.cgColor
    var tertiary = NSColor.tertiaryLabelColor.cgColor
    var green = NSColor.systemGreen.cgColor
    var red = NSColor.systemRed.cgColor
    var greenBg = green
    var redBg = red
    var greenWordBg = green
    var redWordBg = red
    var pickedBg = NSColor.controlAccentColor.cgColor
    var wellBg = NSColor.clear.cgColor
    var emptyBg = NSColor.clear.cgColor
    var hunkBg = NSColor.clear.cgColor
    var divider = NSColor.clear.cgColor
    looks[dark ? 1 : 0]?.performAsCurrentDrawingAppearance {
      label = NSColor.labelColor.cgColor
      secondary = NSColor.secondaryLabelColor.cgColor
      tertiary = NSColor.tertiaryLabelColor.cgColor
      let g = NSColor(Status.approved.color)
      let r = NSColor(Status.blocked.color)
      green = g.cgColor
      red = r.cgColor
      greenBg = g.withAlphaComponent(0.15).cgColor
      redBg = r.withAlphaComponent(0.15).cgColor
      greenWordBg = g.withAlphaComponent(0.38).cgColor
      redWordBg = r.withAlphaComponent(0.38).cgColor
      pickedBg = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
      wellBg = NSColor(Tone.well).cgColor
      emptyBg = NSColor.labelColor.withAlphaComponent(0.04).cgColor
      hunkBg = NSColor.labelColor.withAlphaComponent(0.05).cgColor
      divider = NSColor.labelColor.withAlphaComponent(0.08).cgColor
    }
    let syn = Syntax.rgb.map { dark ? rgbCG($0.dark) : rgbCG($0.light) }
    let pal = CodePalette(
      dark: dark, label: label, secondary: secondary, tertiary: tertiary, syntax: syn,
      green: green, red: red, greenBg: greenBg, redBg: redBg,
      greenWordBg: greenWordBg, redWordBg: redWordBg,
      pickedBg: pickedBg, wellBg: wellBg, emptyBg: emptyBg, hunkBg: hunkBg, divider: divider
    )
    cached[dark] = pal
    return pal
  }
}

/// The colors and attributed text of the code, for the light look or the dark one.
struct CodePaint {
  static let back = NSAttributedString.Key("PerchCodeBack")
  let dark: Bool
  let m: CodeMetrics
  let pal: CodePalette

  init(dark: Bool, m: CodeMetrics) {
    self.dark = dark
    self.m = m
    self.pal = CodePalette.forLook(dark: dark)
  }

  /// Cached gutter signs (+ / −) and line numbers per (zoomScale, dark) to eliminate allocations across files.
  private final class GlyphCache {
    let s: CGFloat
    let dark: Bool
    let plus: (CTLine, CGFloat)
    let minus: (CTLine, CGFloat)
    var numbers: [Int: (CTLine, CGFloat)] = [:]
    let numAttrs: [NSAttributedString.Key: Any]

    init(s: CGFloat, dark: Bool, m: CodeMetrics, pal: CodePalette) {
      self.s = s
      self.dark = dark
      let pLine = CTLineCreateWithAttributedString(NSAttributedString(string: "+", attributes: [
        kCTFontAttributeName as NSAttributedString.Key: m.font, kCTForegroundColorAttributeName as NSAttributedString.Key: pal.green
      ]))
      let mLine = CTLineCreateWithAttributedString(NSAttributedString(string: "−", attributes: [
        kCTFontAttributeName as NSAttributedString.Key: m.font, kCTForegroundColorAttributeName as NSAttributedString.Key: pal.red
      ]))
      self.plus = (pLine, CGFloat(CTLineGetTypographicBounds(pLine, nil, nil, nil)))
      self.minus = (mLine, CGFloat(CTLineGetTypographicBounds(mLine, nil, nil, nil)))
      self.numAttrs = [
        kCTFontAttributeName as NSAttributedString.Key: m.font,
        kCTForegroundColorAttributeName as NSAttributedString.Key: pal.tertiary
      ]
    }

    func number(_ n: Int) -> (CTLine, CGFloat) {
      if let hit = numbers[n] { return hit }
      let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(n), attributes: numAttrs))
      let w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
      if n <= 4096 {
        if numbers.count > 4096 { numbers.removeAll(keepingCapacity: true) }
        numbers[n] = (line, w)
      }
      return (line, w)
    }
  }

  private static var caches: [Bool: GlyphCache] = [:]
  private static func cache(m: CodeMetrics, dark: Bool, pal: CodePalette) -> GlyphCache {
    if let c = caches[dark], c.s == m.s { return c }
    let c = GlyphCache(s: m.s, dark: dark, m: m, pal: pal)
    caches[dark] = c
    return c
  }

  static func signGlyph(added: Bool, m: CodeMetrics, dark: Bool) -> (CTLine, CGFloat) {
    let c = cache(m: m, dark: dark, pal: CodePalette.forLook(dark: dark))
    return added ? c.plus : c.minus
  }

  func text(_ l: DiffLine) -> NSAttributedString {
    let base: [NSAttributedString.Key: Any] = [
      kCTFontAttributeName as NSAttributedString.Key: m.font,
      kCTForegroundColorAttributeName as NSAttributedString.Key: pal.label
    ]
    if l.spans.isEmpty && l.mark == nil {
      return NSAttributedString(string: l.text, attributes: base)
    }
    let out = NSMutableAttributedString(string: l.text, attributes: base)
    let total = out.length
    let fgKey = kCTForegroundColorAttributeName as NSAttributedString.Key
    for sp in l.spans {
      guard sp.start >= 0, sp.start + sp.len <= total, Int(sp.kind) < pal.syntax.count else { continue }
      out.addAttribute(fgKey, value: pal.syntax[Int(sp.kind)], range: NSRange(location: sp.start, length: sp.len))
    }
    if let mk = l.mark, mk.start >= 0, mk.start + mk.len <= total {
      out.addAttribute(CodePaint.back, value: mk.added ? pal.greenWordBg : pal.redWordBg, range: NSRange(location: mk.start, length: mk.len))
    }
    return out
  }

  func hunk(_ s: String) -> CTLine {
    CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [
      kCTFontAttributeName as NSAttributedString.Key: m.small,
      kCTForegroundColorAttributeName as NSAttributedString.Key: pal.secondary
    ]))
  }

  func number(_ n: Int) -> (CTLine, CGFloat)? {
    guard n > 0 else { return nil }
    return Self.cache(m: m, dark: dark, pal: pal).number(n)
  }
}

/// One run of code on screen. Pointing at a line shows the + that opens a comment on it, as before.
final class CodeView: NSView {
  var chunk: CodeChunk?
  var range: Range<Int> = 0..<0
  var picked: Set<Int> = []                      // row index × 2, + 1 for the right half
  var comment: ((Int, String, Bool) -> Void)?    // row index in the chunk, side, shift held
  private var hover: (row: Int, side: String)?

  override var isFlipped: Bool { true }
  override var isOpaque: Bool { false }

  // VoiceOver reads a run as the code it shows, one line after another, as it read the rows of text before.
  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
  /// The + of each line, for VoiceOver: "Comment on line 12".
  override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
    guard let chunk, comment != nil, range.upperBound <= chunk.count else { return nil }
    var out: [NSAccessibilityCustomAction] = []
    func add(_ row: Int, _ side: String, _ l: DiffLine?) {
      guard let l, l.kind < 3 else { return }
      let n = side == "LEFT" ? l.old : l.new
      guard n > 0 else { return }
      out.append(NSAccessibilityCustomAction(name: (side == "LEFT" && chunk.split ? "Comment on old line " : "Comment on line ") + String(n)) { [weak self] in
        self?.comment?(row, side, false); return true
      })
    }
    for i in range {
      if chunk.split { add(i, "LEFT", chunk.pairs[i].left); add(i, "RIGHT", chunk.pairs[i].right) }
      else { let l = chunk.lines[i]; add(i, l.kind == 2 ? "LEFT" : "RIGHT", l) }
    }
    return out
  }

  override func accessibilityValue() -> Any? {
    guard let chunk, range.upperBound <= chunk.count else { return nil }
    func say(_ l: DiffLine?, _ n: Int) -> String? {
      guard let l, l.kind < 3 else { return l?.text }
      return (l.kind == 1 ? "added " : l.kind == 2 ? "removed " : "") + (n > 0 ? "line \(n): " : "") + l.text
    }
    return range.compactMap { i -> String? in
      if chunk.split { return [say(chunk.pairs[i].left, chunk.pairs[i].left?.old ?? 0), say(chunk.pairs[i].right, chunk.pairs[i].right?.new ?? 0)].compactMap { $0 }.joined(separator: ", ") }
      let l = chunk.lines[i]
      return say(l, l.kind == 2 ? l.old : l.new)
    }.joined(separator: "\n")
  }
  private var dark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

  override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    if comment != nil { addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)) }
  }

  private func rows() -> [CodeChunk.Row] { chunk?.layout(bounds.width, dark: dark) ?? [] }

  /// The row and side under a point, with the row's top measured from this view's top.
  private func hit(_ p: NSPoint) -> (row: Int, side: String)? {
    guard let chunk else { return nil }
    let rs = rows()
    guard range.upperBound <= rs.count, !range.isEmpty else { return nil }
    let y0 = rs[range.lowerBound].y
    for i in range where p.y >= rs[i].y - y0 && p.y < rs[i].y - y0 + rs[i].h {
      if chunk.split {
        let right = p.x > bounds.width / 2
        let l = right ? chunk.pairs[i].right : chunk.pairs[i].left
        guard let l, l.kind < 3, (right ? l.new : l.old) > 0 else { return nil }
        return (i, right ? "RIGHT" : "LEFT")
      }
      let l = chunk.lines[i]
      guard l.kind < 3 else { return nil }
      return (i, l.kind == 2 ? "LEFT" : "RIGHT")
    }
    return nil
  }

  private func plusRect(_ h: (row: Int, side: String)) -> NSRect? {
    let rs = rows()
    guard range.contains(h.row), h.row < rs.count else { return nil }
    let m = CodeMetrics.current
    let size = z(17)
    let x = (chunk?.split == true && h.side == "RIGHT" ? (bounds.width - 1) / 2 + 1 : 0) + z(3)
    let y = rs[h.row].y - rs[range.lowerBound].y + m.pad + (m.line - size) / 2
    return NSRect(x: x, y: y, width: size, height: size)
  }

  private func setHover(_ h: (row: Int, side: String)?) {
    if h?.row == hover?.row, h?.side == hover?.side { return }
    for old in [hover, h].compactMap({ $0 }) { if let r = plusRect(old) { setNeedsDisplay(r.insetBy(dx: -2, dy: -2)) } }
    hover = h
    toolTip = h == nil ? nil : "Comment on this line. Shift-click a second line for a range."
  }

  /// A view SwiftUI hands a different run must not keep the + of the run it drew before.
  func forgetHover() { hover = nil; toolTip = nil }

  override func mouseMoved(with e: NSEvent) { setHover(hit(convert(e.locationInWindow, from: nil))) }
  override func mouseEntered(with e: NSEvent) { setHover(hit(convert(e.locationInWindow, from: nil))) }
  override func mouseExited(with e: NSEvent) { setHover(nil) }
  override func mouseDown(with e: NSEvent) {
    let p = convert(e.locationInWindow, from: nil)
    if let h = hover, let r = plusRect(h), r.insetBy(dx: -3, dy: -3).contains(p) {
      comment?(h.row, h.side, e.modifierFlags.contains(.shift))
    } else {
      super.mouseDown(with: e)
    }
  }

  override func draw(_ dirty: NSRect) {
    guard let chunk, let ctx = NSGraphicsContext.current?.cgContext else { return }
    let isDark = dark
    let rs = chunk.layout(bounds.width, dark: isDark)
    guard range.upperBound <= rs.count, !range.isEmpty else { return }
    let m = CodeMetrics.current
    let pal = CodePalette.forLook(dark: isDark)
    let y0 = rs[range.lowerBound].y
    ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

    // Binary search first visible row in `range` whose bottom > dirty.minY
    var lo = range.lowerBound, hi = range.upperBound
    while lo < hi {
      let mid = (lo + hi) >> 1
      if rs[mid].y - y0 + rs[mid].h <= dirty.minY { lo = mid + 1 } else { hi = mid }
    }
    let plusSign = CodePaint.signGlyph(added: true, m: m, dark: isDark)
    let minusSign = CodePaint.signGlyph(added: false, m: m, dark: isDark)

    for i in lo..<range.upperBound {
      let r = rs[i]
      let top = r.y - y0
      if top >= dirty.maxY { break }
      let rowRect = CGRect(x: 0, y: top, width: bounds.width, height: r.h)
      if chunk.split {
        let p = chunk.pairs[i]
        if let l = p.left, l.kind == 3 { hunkRow(ctx, r, rowRect, m, pal); continue }
        let half = (bounds.width - 1) / 2
        side(ctx, r.a, r.numA, r.numAW, r.hasBackA, p.left, left: true, x: 0, w: half, top: top, h: r.h, m: m, pal: pal,
             sign: minusSign, picked: picked.contains(i * 2))
        ctx.setFillColor(pal.divider)
        ctx.fill(CGRect(x: half, y: top, width: 1, height: r.h))
        side(ctx, r.b, r.numB, r.numBW, r.hasBackB, p.right, left: false, x: half + 1, w: bounds.width - half - 1, top: top, h: r.h, m: m, pal: pal,
             sign: plusSign, picked: picked.contains(i * 2 + 1))
      } else {
        let l = chunk.lines[i]
        if l.kind == 3 { hunkRow(ctx, r, rowRect, m, pal); continue }
        let changed = l.kind == 1 || l.kind == 2
        let isPicked = picked.contains(i * 2) || picked.contains(i * 2 + 1)
        ctx.setFillColor(isPicked ? pal.pickedBg : l.kind == 1 ? pal.greenBg : l.kind == 2 ? pal.redBg : pal.wellBg)
        ctx.fill(rowRect)
        if changed {
          ctx.setFillColor(l.kind == 1 ? pal.green : pal.red)
          ctx.fill(CGRect(x: 0, y: top, width: z(3), height: r.h))
        }
        let base = top + m.pad + m.ascent
        var x: CGFloat = 0
        if !chunk.one { number(ctx, r.numA, w: r.numAW, right: x + m.num, base: base); x += m.num }
        let numW = chunk.one ? m.one : m.num
        number(ctx, r.numB, w: r.numBW, right: x + numW, base: base); x += numW
        if changed {
          let sg = l.kind == 1 ? plusSign : minusSign
          ctx.textPosition = CGPoint(x: x + m.sign / 2 - sg.1 / 2, y: base)
          CTLineDraw(sg.0, ctx)
        }
        x += m.sign
        text(ctx, r.a, hasBack: r.hasBackA, x: x, top: top, m: m)
      }
    }
    if let h = hover, let pr = plusRect(h), pr.intersects(dirty) { plus(pr) }
  }

  private func side(_ ctx: CGContext, _ lines: [CTLine], _ num: CTLine?, _ numW: CGFloat, _ hasBack: Bool, _ l: DiffLine?,
                    left: Bool, x: CGFloat, w: CGFloat, top: CGFloat, h: CGFloat,
                    m: CodeMetrics, pal: CodePalette, sign: (CTLine, CGFloat), picked: Bool) {
    let changed = l.map { left ? $0.kind == 2 : $0.kind == 1 } ?? false
    ctx.setFillColor(picked ? pal.pickedBg : l == nil ? pal.emptyBg : changed ? (left ? pal.redBg : pal.greenBg) : pal.wellBg)
    ctx.fill(CGRect(x: x, y: top, width: w, height: h))
    guard l != nil else { return }
    let base = top + m.pad + m.ascent
    number(ctx, num, w: numW, right: x + m.num, base: base)
    if changed {
      ctx.textPosition = CGPoint(x: x + m.num + m.halfSign / 2 - sign.1 / 2, y: base)
      CTLineDraw(sign.0, ctx)
    }
    text(ctx, lines, hasBack: hasBack, x: x + m.num + m.halfSign, top: top, m: m)
  }

  private func hunkRow(_ ctx: CGContext, _ r: CodeChunk.Row, _ rect: CGRect, _ m: CodeMetrics, _ pal: CodePalette) {
    ctx.setFillColor(pal.hunkBg)
    ctx.fill(rect)
    guard let line = r.a.first else { return }
    ctx.saveGState()
    ctx.clip(to: rect.insetBy(dx: z(10), dy: 0))
    let asc = m.small.ascender, desc = -m.small.descender
    ctx.textPosition = CGPoint(x: z(10), y: rect.minY + (rect.height - asc - desc) / 2 + asc)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
  }

  private func text(_ ctx: CGContext, _ lines: [CTLine], hasBack: Bool, x: CGFloat, top: CGFloat, m: CodeMetrics) {
    for (k, line) in lines.enumerated() {
      let lineTop = top + m.pad + CGFloat(k) * m.line
      if hasBack {
        // The changed words of a changed line: a soft block behind them, as the line's runs say.
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
          let attrs = CTRunGetAttributes(run) as NSDictionary
          guard let c = attrs[CodePaint.back] else { continue }
          let sr = CTRunGetStringRange(run)
          let a = CTLineGetOffsetForStringIndex(line, sr.location, nil), b = CTLineGetOffsetForStringIndex(line, sr.location + sr.length, nil)
          ctx.setFillColor(c as! CGColor)
          ctx.fill(CGRect(x: x + a, y: lineTop, width: b - a, height: m.line))
        }
      }
      ctx.textPosition = CGPoint(x: x, y: lineTop + m.ascent)
      CTLineDraw(line, ctx)
    }
  }

  private func number(_ ctx: CGContext, _ line: CTLine?, w: CGFloat, right: CGFloat, base: CGFloat) {
    guard let line else { return }
    ctx.textPosition = CGPoint(x: right - w, y: base)
    CTLineDraw(line, ctx)
  }

  /// The small blue + at the start of the line under the pointer.
  private func plus(_ r: NSRect) {
    NSColor.controlAccentColor.setFill()
    NSBezierPath(roundedRect: r, xRadius: z(5), yRadius: z(5)).fill()
    let p = NSBezierPath()
    let c = NSPoint(x: r.midX, y: r.midY), k = r.width * 0.26
    p.move(to: NSPoint(x: c.x - k, y: c.y)); p.line(to: NSPoint(x: c.x + k, y: c.y))
    p.move(to: NSPoint(x: c.x, y: c.y - k)); p.line(to: NSPoint(x: c.x, y: c.y + k))
    p.lineWidth = max(1.5, r.width * 0.13); p.lineCapStyle = .round
    NSColor.white.setStroke(); p.stroke()
  }
}

/// A run of code in the page. SwiftUI asks it how tall it is at the page's width, and it answers from the kept layout.
struct CodeBlock: NSViewRepresentable {
  let chunk: CodeChunk
  let range: Range<Int>
  var picked: Set<Int> = []
  var comment: ((Int, String, Bool) -> Void)? = nil

  func makeNSView(context: Context) -> CodeView { CodeView() }

  func updateNSView(_ v: CodeView, context: Context) {
    let changed = v.chunk !== chunk || v.range != range || v.picked != picked
    let hadComment = v.comment != nil
    if v.chunk !== chunk || v.range != range { v.forgetHover() }
    v.chunk = chunk; v.range = range; v.picked = picked; v.comment = comment
    if hadComment != (comment != nil) { v.updateTrackingAreas() }
    if changed { v.needsDisplay = true }
  }

  func sizeThatFits(_ p: ProposedViewSize, nsView v: CodeView, context: Context) -> CGSize? {
    guard let w = p.width, w.isFinite, w > 0 else { return nil }
    let dark = v.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    return CGSize(width: w, height: chunk.height(range, width: w, dark: dark))
  }
}

/// A file's drawn lines cut into runs of code and the fold rows between them. Each change starts a run, so the keys
/// that step from change to change land on a run's top, and no run is longer than a screen or so.
enum CodeBlocks {
  enum Kind { case fold(DiffLine), code(CodeChunk) }
  struct Block: Identifiable { let id: String; let kind: Kind }
  static let most = 80
  /// A run inside a change stays bounded, while avoiding excessive NSView churn on 10k-line diffs.
  static let change = 48

  static func cut(_ dr: Drawn, path: String, split: Bool) -> [Block] {
    var out: [Block] = []
    if split {
      var run: [Pair] = [], runId = "", inChange = false
      func flush() { if !run.isEmpty { out.append(Block(id: runId, kind: .code(CodeChunk(pairs: run, split: true)))); run = [] } }
      for p in dr.ensurePairs() {
        if let l = p.left, l.kind == 4 { flush(); inChange = false; out.append(Block(id: "fold:\(path):\(p.id)", kind: .fold(l))); continue }
        let start = dr.starts.contains(p.right?.id ?? 0) || dr.starts.contains(p.left?.id ?? 0)
        let changed = (p.left?.kind ?? 0) == 2 || (p.right?.kind ?? 0) == 1
        if start || run.count >= (inChange ? change : most) || (inChange && !changed) { flush() }
        inChange = changed
        if run.isEmpty {
          runId = start ? "chg:\(path):\(p.left?.kind == 2 ? p.left!.id : p.right?.id ?? p.id)" : "row:\(path):\(p.id)"
        }
        run.append(p)
        if start { flush() }
      }
      flush()
    } else {
      var run: [DiffLine] = [], runId = "", inChange = false
      func flush() { if !run.isEmpty { out.append(Block(id: runId, kind: .code(CodeChunk(lines: run, split: false)))); run = [] } }
      for l in dr.lines {
        if l.kind == 4 { flush(); inChange = false; out.append(Block(id: "fold:\(path):\(l.id)", kind: .fold(l))); continue }
        let start = dr.starts.contains(l.id)
        let changed = l.kind == 1 || l.kind == 2
        if start || run.count >= (inChange ? change : most) || (inChange && !changed) { flush() }
        inChange = changed
        if run.isEmpty { runId = start ? "chg:\(path):\(l.id)" : "row:\(path):\(l.id)" }
        run.append(l)
        // The first line of a change stands alone, so the keys that center a change center that line.
        if start { flush() }
      }
      flush()
    }
    return out
  }

  /// A whole file, read to look around the changes, in runs.
  static func whole(_ lines: [DiffLine]) -> [CodeChunk] {
    stride(from: 0, to: lines.count, by: most).map { CodeChunk(lines: Array(lines[$0..<min(lines.count, $0 + most)]), split: false, one: true) }
  }
}
