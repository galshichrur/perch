// Renders every share picture, icon and launch picture from cards.html and icon.svg.
//
//   cd tools/brand && npm i --no-save playwright@1.49.1 && npx playwright install chromium
//   node render.js && python3 ico.py
//
// Writes the site pictures (og/, icons) into the perch-landing checkout next to this repository, or SITE if set,
// and the launch kit into brand/.
const { chromium } = require("playwright");
const path = require("path");
const here = __dirname, root = path.join(here, "..", ".."), docs = process.env.SITE || path.join(root, "..", "perch-landing", "site"), kit = path.join(root, "brand");
const file = p => "file://" + path.join(here, p);

const PAGES = {
  home: {},
  "github-menu-bar-app": { kick: "Menu bar app", title: "GitHub pull requests in your Mac menu bar", sub: "Three dots show what is approved, waiting or blocked.", pos: "0 30%" },
  "code-review": { kick: "Code review", title: "Review pull requests without opening GitHub", sub: "The diff, comments and checks, then approve, in one small window.", img: "pr.webp" },
  "stacked-pull-requests": { kick: "Stacked PRs", title: "Stacked pull requests, in order", sub: "Every stack in order, with one Merge all button.", pos: "0 28%" },
  "dev-servers": { kick: "Dev servers", title: "Every dev server on your Mac, in one place", sub: "Start, see and stop your local servers from the same window." },
  ai: { kick: "AI tools", title: "Works with Claude Code, Codex and Gemini", sub: "Your AI tool reads each review and names your stacks. Optional.", img: "reviewer.webp" },
  install: { kick: "Install", title: "Install Perch on your Mac", sub: "One command in Terminal. Free, macOS 14 or later." },
  alternatives: { kick: "Alternatives", title: "Mac menu bar apps for GitHub, compared", sub: "How Perch compares with the other GitHub menu bar apps." },
  changelog: { kick: "Changelog", title: "What is new in Perch", sub: "Every release, newest first." },
};

const jobs = [];
// The site is one landing page now, so only its card is drawn. The other cards stay here for when pages come back.
for (const [slug, p] of Object.entries(PAGES)) if (slug === "home") jobs.push([path.join(docs, "og", slug + ".jpg"), "wide", 1200, 630, p]);
jobs.push(
  [path.join(kit, "github-social-preview.png"), "wide", 1280, 640, {}],
  [path.join(kit, "x-header.png"), "header", 1500, 500, {}],
  [path.join(kit, "post-square.png"), "square", 1080, 1080, {}],
  [path.join(kit, "post-square-dark.png"), "square", 1080, 1080, { night: 1 }],
  [path.join(kit, "story.png"), "story", 1080, 1920, {}],
  [path.join(kit, "avatar.png"), "avatar", 400, 400, {}],
  [path.join(kit, "producthunt-thumbnail.png"), "avatar", 240, 240, {}],
  [path.join(kit, "producthunt-1.png"), "wide", 1270, 760, {}],
  [path.join(kit, "producthunt-2.png"), "wide", 1270, 760, { kick: "Code review", title: "Read and review without the browser", sub: "The diff, comments and checks of every pull request, a click away.", img: "pr.webp" }],
  [path.join(kit, "producthunt-3.png"), "wide", 1270, 760, { kick: "Dev servers", title: "Your dev servers, in the same window", sub: "Start, see and stop every local server on your Mac." }],
);
// Icons: browsers take the rounded icon on a clear background, phones and installed web apps the full tile.
const icons = [
  [path.join(docs, "apple-touch-icon.png"), "tile.svg", 180],
  [path.join(docs, "icon-192.png"), "icon.svg", 192],
  [path.join(docs, "icon-512.png"), "icon.svg", 512],
  [path.join(docs, "icon-maskable-512.png"), "tile.svg", 512],
  [path.join(here, "favicon-16.png"), "favicon.svg", 16],
  [path.join(here, "favicon-32.png"), "favicon.svg", 32],
  [path.join(here, "favicon-48.png"), "favicon.svg", 48],
];

(async () => {
  const b = await chromium.launch();
  for (const [out, card, w, h, p] of jobs) {
    const page = await b.newPage({ viewport: { width: w, height: h } });
    const qs = new URLSearchParams({ card, w, h, ...p });
    await page.goto(file("cards.html") + "?" + qs, { waitUntil: "networkidle" });
    await page.evaluate(() => document.fonts.ready);
    if (p.pos) await page.addStyleTag({ content: `.shot img{object-position:${p.pos}}` });
    await page.waitForTimeout(150);
    require("fs").mkdirSync(path.dirname(out), { recursive: true });
    await page.screenshot({ path: out, type: out.endsWith(".jpg") ? "jpeg" : "png", quality: out.endsWith(".jpg") ? 86 : undefined });
    await page.close();
    console.log("wrote", path.relative(root, out));
  }
  for (const [out, svg, s] of icons) {
    const page = await b.newPage({ viewport: { width: s, height: s } });
    await page.goto(file(svg));
    await page.waitForTimeout(100);
    await page.screenshot({ path: out, omitBackground: true });
    await page.close();
    console.log("wrote", path.relative(root, out));
  }
  require("fs").copyFileSync(path.join(here, "favicon.svg"), path.join(docs, "icon.svg"));
  console.log("wrote", path.join(docs, "icon.svg"));
  await b.close();
})();
