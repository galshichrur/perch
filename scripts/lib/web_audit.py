#!/usr/bin/env python3
"""Static SEO, AEO, payload, HTML/CSS/JSON-LD, and link/asset integrity auditor for docs/."""
import gzip
import json
import os
import pathlib
import re
import sys
from html.parser import HTMLParser
from urllib.parse import urlparse

DOCS = pathlib.Path(sys.argv[1]).resolve()

class PageParser(HTMLParser):
    def __init__(self):
        super().__init__()
        self.title = ""
        self._in_title = False
        self.metas = []
        self.links = []
        self.headings = []
        self._in_h = None
        self._h_buf = []
        self.imgs = []
        self.anchors = []
        self.jsonlds = []
        self._in_ld = False
        self._ld_buf = []
        self.styles = []
        self._in_style = False
        self._style_buf = []
        self.faq_details = 0
        self._in_faq = False
        self._faq_depth = 0
        self.landmarks = set()
        self.ver_texts = []
        self._in_ver = False
        self._ver_buf = []

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if tag in ("header", "nav", "main", "article", "footer"):
            self.landmarks.add(tag)
        if tag == "title":
            self._in_title = True
        elif tag == "meta":
            self.metas.append(a)
        elif tag == "link":
            self.links.append(a)
        elif tag in ("h1", "h2", "h3", "h4", "h5", "h6"):
            self._in_h = int(tag[1])
            self._h_buf = []
        elif tag == "img":
            self.imgs.append(a)
        elif tag == "a":
            self.anchors.append(a)
        elif tag == "script" and a.get("type") == "application/ld+json":
            self._in_ld = True
            self._ld_buf = []
        elif tag == "style":
            self._in_style = True
            self._style_buf = []
        elif tag == "section" and a.get("id") == "faq":
            self._in_faq = True
            self._faq_depth = 1
        elif self._in_faq:
            if tag == "section":
                self._faq_depth += 1
            elif tag == "details":
                self.faq_details += 1
        if "ver" in (a.get("class") or "").split():
            self._in_ver = True
            self._ver_buf = []

    def handle_endtag(self, tag):
        if tag == "title":
            self._in_title = False
        elif tag in ("h1", "h2", "h3", "h4", "h5", "h6") and self._in_h is not None:
            self.headings.append((self._in_h, "".join(self._h_buf).strip()))
            self._in_h = None
        elif tag == "script" and self._in_ld:
            self._in_ld = False
            self.jsonlds.append("".join(self._ld_buf))
        elif tag == "style" and self._in_style:
            self._in_style = False
            self.styles.append("".join(self._style_buf))
        elif tag == "section" and self._in_faq:
            self._faq_depth -= 1
            if self._faq_depth <= 0:
                self._in_faq = False
        if self._in_ver and tag == "span":
            self._in_ver = False
            self.ver_texts.append("".join(self._ver_buf).strip())

    def handle_data(self, data):
        if self._in_title:
            self.title += data
        if self._in_h is not None:
            self._h_buf.append(data)
        if self._in_ld:
            self._ld_buf.append(data)
        if self._in_style:
            self._style_buf.append(data)
        if self._in_ver:
            self._ver_buf.append(data)


def check_css_braces(css):
    # Strip strings & comments, check balanced { }
    s = re.sub(r"/\*[\s\S]*?\*/", "", css)
    s = re.sub(r'"(?:\\.|[^"\\])*"', '""', s)
    s = re.sub(r"'(?:\\.|[^'\\])*'", "''", s)
    depth = 0
    errors = 0
    for ch in s:
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth < 0:
                errors += 1
                depth = 0
    errors += abs(depth)
    return errors


def resolve_local(page_path: pathlib.Path, href: str):
    if not href or href.startswith(("#", "mailto:", "tel:", "javascript:", "data:")):
        return None
    u = urlparse(href)
    if u.scheme in ("http", "https"):
        return None
    p = u.path
    if not p:
        return None
    if p.startswith("/"):
        target = DOCS / p.lstrip("/")
    else:
        target = (page_path.parent / p).resolve()
    if target.is_dir():
        target = target / "index.html"
    return target


html_files = sorted(f for f in DOCS.rglob("*.html") if "video" not in f.relative_to(DOCS).parts)
issues = []
broken_links = []
broken_imgs = []
css_errors = 0
jsonld_errors = 0
heading_skips = []
missing_img_dims = 0
total_imgs = 0
schema_types = set()
pages_with_canonical = 0
pages_with_desc = 0
pages_with_og = 0
pages_with_twitter = 0
pages_with_h1 = 0
pages_with_llms_link = 0
home_faq_visible = 0
home_faq_schema = 0
home_ver_stale = 0
home_css_bytes = 0
home_html_bytes = 0
home_html_gz = 0
home_preloads = 0
home_has_wall_preload = False
home_has_font_preloads = 0

# Detect current version from build.sh
build_sh = (DOCS.parent / "build.sh").read_text()
m_ver = re.search(r'VERSION="\$\{VERSION:-([0-9.]+)\}"', build_sh)
expected_ver = m_ver.group(1) if m_ver else "2.3.0"

for f in html_files:
    raw = f.read_text(encoding="utf-8", errors="replace")
    rel = str(f.relative_to(DOCS))
    p = PageParser()
    p.feed(raw)

    if rel == "index.html":
        home_html_bytes = len(raw.encode("utf-8"))
        home_html_gz = len(gzip.compress(raw.encode("utf-8"), compresslevel=9))
        home_css_bytes = sum(len(s.encode("utf-8")) for s in p.styles)
        home_faq_visible = p.faq_details
        for vt in p.ver_texts:
            if expected_ver not in vt:
                home_ver_stale += 1
        for lk in p.links:
            if lk.get("rel") == "preload":
                home_preloads += 1
                if "wall.webp" in (lk.get("href") or ""):
                    home_has_wall_preload = True
                if lk.get("as") == "font":
                    home_has_font_preloads += 1

    # CSS brace balance
    for st in p.styles:
        c = check_css_braces(st)
        if c:
            css_errors += c
            issues.append(f"CSS syntax brace error ({c}) in {rel}")

    # Meta checks (skip 404 for canonical/noindex)
    is_404 = rel == "404.html"
    if not is_404:
        if any(l.get("rel") == "canonical" and l.get("href") for l in p.links):
            pages_with_canonical += 1
        if any(m.get("name") == "description" and len(m.get("content", "")) >= 40 for m in p.metas):
            pages_with_desc += 1
        if any(m.get("property") == "og:title" for m in p.metas) and any(m.get("property") == "og:image" for m in p.metas):
            pages_with_og += 1
        if any(m.get("name") == "twitter:card" for m in p.metas):
            pages_with_twitter += 1
        if any(l.get("rel") == "alternate" and "llms" in (l.get("href") or "") for l in p.links):
            pages_with_llms_link += 1

    h1s = [h for lvl, h in p.headings if lvl == 1]
    if len(h1s) == 1:
        pages_with_h1 += 1
    else:
        issues.append(f"{rel}: expected 1 h1, found {len(h1s)}")

    # Heading hierarchy skip check (e.g. h2 -> h5)
    prev_lvl = 0
    for lvl, txt in p.headings:
        if prev_lvl > 0 and lvl > prev_lvl + 1:
            heading_skips.append(f"{rel}: h{prev_lvl}->h{lvl} ({txt[:30]})")
        prev_lvl = lvl

    # JSON-LD check
    for raw_ld in p.jsonlds:
        try:
            obj = json.loads(raw_ld)
            nodes = obj.get("@graph", [obj])
            for node in nodes:
                if isinstance(node, dict) and "@type" in node:
                    t = node["@type"]
                    if isinstance(t, list):
                        schema_types.update(t)
                    else:
                        schema_types.add(t)
                    if rel == "index.html" and t == "FAQPage":
                        home_faq_schema = len(node.get("mainEntity", []))
        except Exception as e:
            jsonld_errors += 1
            issues.append(f"Invalid JSON-LD in {rel}: {e}")

    # Images
    for im in p.imgs:
        total_imgs += 1
        src = im.get("src", "")
        if not im.get("width") or not im.get("height"):
            missing_img_dims += 1
        t = resolve_local(f, src)
        if t is not None and not t.exists():
            broken_imgs.append(f"{rel} -> {src}")

    # Internal links
    for anc in p.anchors:
        href = anc.get("href", "")
        t = resolve_local(f, href)
        if t is not None and not t.exists():
            broken_links.append(f"{rel} -> {href}")

# Check site.css too
site_css = DOCS / "site.css"
site_css_bytes = site_css.stat().st_size if site_css.exists() else 0
site_css_gz = len(gzip.compress(site_css.read_bytes(), compresslevel=9)) if site_css.exists() else 0
if site_css.exists():
    c = check_css_braces(site_css.read_text())
    if c:
        css_errors += c
        issues.append(f"CSS syntax brace error ({c}) in site.css")

# AEO / Crawl files
robots_txt = (DOCS / "robots.txt").read_text() if (DOCS / "robots.txt").exists() else ""
llms_txt = (DOCS / "llms.txt").read_text() if (DOCS / "llms.txt").exists() else ""
llms_full_exists = (DOCS / "llms-full.txt").exists()
llms_full_bytes = (DOCS / "llms-full.txt").stat().st_size if llms_full_exists else 0
feed_xml_exists = (DOCS / "feed.xml").exists()
sitemap_txt = (DOCS / "sitemap.xml").read_text() if (DOCS / "sitemap.xml").exists() else ""
sitemap_urls = re.findall(r"<loc>(.*?)</loc>", sitemap_txt)
ai_bots_allowed = all(bot in robots_txt for bot in ["GPTBot", "OAI-SearchBot", "ClaudeBot", "PerplexityBot"])

# Check SoftwareApplication richness on homepage
home_raw = (DOCS / "index.html").read_text()
has_feature_list = '"featureList"' in home_raw
has_howto = "HowTo" in schema_types
has_org_or_sameas = '"sameAs"' in home_raw

# Compute deterministic SEO + AEO score (out of 100)
non404 = max(1, len(html_files) - 1)
seo_score = 0
seo_score += 10 if pages_with_canonical == non404 else int(10 * pages_with_canonical / non404)
seo_score += 10 if pages_with_desc == non404 else int(10 * pages_with_desc / non404)
seo_score += 10 if pages_with_og == non404 and pages_with_twitter == non404 else 5
seo_score += 8 if pages_with_h1 == len(html_files) else 4
seo_score += 7 if not heading_skips else 0
seo_score += 8 if not broken_links and not broken_imgs else 0
seo_score += 7 if css_errors == 0 and jsonld_errors == 0 else 0
seo_score += 5 if missing_img_dims == 0 else 2
seo_score += 5 if home_ver_stale == 0 else 0
# AEO & Rich Schema (30 points)
seo_score += 6 if home_faq_schema >= home_faq_visible and home_faq_visible > 0 else 2
seo_score += 6 if llms_full_exists and llms_full_bytes > 4000 else 0
seo_score += 5 if ai_bots_allowed else 0
seo_score += 4 if has_feature_list else 0
seo_score += 3 if has_howto else 0
seo_score += 3 if feed_xml_exists else 0
seo_score += 3 if pages_with_llms_link >= non404 else 0

out = {
    "pages_total": len(html_files),
    "home_html_bytes": home_html_bytes,
    "home_html_gz_bytes": home_html_gz,
    "home_css_bytes": home_css_bytes,
    "site_css_bytes": site_css_bytes,
    "site_css_gz_bytes": site_css_gz,
    "home_preloads": home_preloads,
    "home_font_preloads": home_has_font_preloads,
    "home_wall_preload": home_has_wall_preload,
    "home_ver_stale": home_ver_stale,
    "home_faq_visible": home_faq_visible,
    "home_faq_schema": home_faq_schema,
    "css_syntax_errors": css_errors,
    "jsonld_errors": jsonld_errors,
    "heading_skips_count": len(heading_skips),
    "heading_skips": heading_skips[:10],
    "broken_links": broken_links,
    "broken_imgs": broken_imgs,
    "missing_img_dims": missing_img_dims,
    "total_imgs": total_imgs,
    "schema_types": sorted(schema_types),
    "has_feature_list": has_feature_list,
    "has_howto": has_howto,
    "ai_bots_allowed": ai_bots_allowed,
    "llms_txt_bytes": len(llms_txt.encode("utf-8")),
    "llms_full_exists": llms_full_exists,
    "llms_full_bytes": llms_full_bytes,
    "feed_xml_exists": feed_xml_exists,
    "pages_with_llms_link": pages_with_llms_link,
    "sitemap_urls": len(sitemap_urls),
    "seo_aeo_score": seo_score,
    "issues": issues[:20],
}
print(json.dumps(out, indent=2))
