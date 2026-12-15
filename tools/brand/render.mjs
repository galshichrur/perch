// Draws every share picture from cards.html. Needs Playwright: run it from a folder that has it installed,
//   node tools/brand/render.mjs [only-this-name]
// Link cards go to og/ in the perch-landing checkout next to this repository, or SITE if set (1200 by 630, what X, Slack, Discord and iMessage show). The rest go to the folder given
// in KIT (profile header, avatar, square posts, the repository's social picture), default tools/brand/kit.
import { chromium } from "playwright";
import { fileURLToPath, pathToFileURL } from "node:url";
import path from "node:path";
import fs from "node:fs";

const here = path.dirname(fileURLToPath(import.meta.url)), root = path.resolve(here, "../..");
const page = pathToFileURL(path.join(here, "cards.html")).href;
const site = process.env.SITE || path.join(root, "..", "perch-landing", "site");
const kit = process.env.KIT || path.join(here, "kit");

// name, title, sub, picture, then where the window sits: width, left, top (in 1200-card pixels)
const cards = [
  ["home", "Every pull request is one dot.", "GitHub pull requests in your Mac menu bar.", "app.webp"],
  ["github-menu-bar-app", "GitHub pull requests in your Mac menu bar", "Green means merge. Free and open source.", "app.webp"],
  ["code-review", "Review pull requests without the browser", "The comments, the diff and your verdict in one window.", "pr.webp", 1180, -196, 40],
  ["stacked-pull-requests", "Merge a whole stack in one click", "Stacked pull requests, in the order they land.", "app.webp", 1300, 44, 56],
  ["dev-servers", "Every dev server on your Mac, in one place", "Project, branch and port. Start or stop in one click.", "app.webp", 1900, 60, -760],
  ["ai", "Bring your own AI. It never asks for a key.", "Works with Claude Code, Codex and Gemini.", "app.webp"],
  ["install", "Install Perch with one command", "Free and open source. macOS 14 or later.", "app.webp"],
  ["alternatives", "Mac menu bar apps for GitHub, compared", "Perch, Gitify, Trailer and PullBar. An honest look.", "reviewer.webp"],
  ["changelog", "What is new in Perch", "Every release, newest first.", "app.webp"],
  ["blog", "Notes on building Perch", "Pull requests, coding agents and one small Mac app.", "reviewer.webp"],
  ["blog/why-i-built-perch", "Why I built Perch", "Agents open pull requests faster than a person can follow them.", "app.webp"],
  ["blog/out-of-stealth", "Perch is now out of stealth", "I built it for myself and told nobody. Until now.", "app.webp"],
  ["blog/how-to-build-with-agents", "How to build with AI agents, the short version", "Five rules the people who build these tools agree on.", "app.webp"],
  ["blog/perch-1-6", "Perch 1.6", "An app, a quick look and a sheet under the menu bar.", "app.webp"],
  ["blog/green-is-not-proof", "The checks were green. It was still wrong.", "Perch 2.0.2 reads what a green check hides.", "proof-card.webp", 600, 36, 150],
];
// name, layout, width, height, title, sub, picture, window
const extra = [
  ["x-header", "header", 1500, 500, "Every pull request is one dot.", "GitHub pull requests in your Mac menu bar.", "app.webp", 1000, 1215, 105],
  ["avatar", "avatar", 800, 800],
  ["github-social-preview", "wide", 1280, 640, "Every pull request is one dot.", "GitHub pull requests in your Mac menu bar.", "app.webp"],
  ["square-home", "square", 1080, 1080, "Every pull request is one dot.", "GitHub pull requests in your Mac menu bar. Free and open source.", "app.webp", 1000, 44, 44],
  ["square-review", "square", 1080, 1080, "Review pull requests without the browser", "The comments, the diff and your verdict in one window.", "pr.webp", 1000, -164, 36],
  ["square-stack", "square", 1080, 1080, "Merge a whole stack in one click", "Stacked pull requests, in the order they land.", "app.webp", 1250, 44, 44],
];

const only = process.argv[2];
const b = await chromium.launch(process.env.CHROME ? { executablePath: process.env.CHROME } : {});  // CHROME: a browser of your own, when Playwright has not downloaded one
async function draw(file, layout, w, h, title, sub, img, iw, ix, iy, jpg) {
  const u = new URL(page);
  for (const [k, v] of Object.entries({ card: layout, w, h, title, sub, img, iw, ix, iy })) if (v !== undefined) u.searchParams.set(k, v);
  const p = await b.newPage({ viewport: { width: w, height: h }, deviceScaleFactor: jpg ? 1 : 2 });
  await p.goto(u.href, { waitUntil: "networkidle" });
  await p.evaluate(() => document.fonts.ready);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  await p.screenshot(jpg ? { path: file, type: "jpeg", quality: 90 } : { path: file });
  await p.close();
  console.log(path.relative(root, file));
}
// The site is one landing page now, so only the home card is drawn. The other cards stay here for when pages come back.
for (const [name, title, sub, img, iw, ix, iy] of cards) if (name === "home" && (!only || only === name))
  await draw(path.join(site, "og", name + ".jpg"), "wide", 1200, 630, title, sub, img, iw, ix, iy, true);
for (const [name, layout, w, h, title, sub, img, iw, ix, iy] of extra) if (!only || only === name)
  await draw(path.join(kit, name + ".png"), layout, w, h, title, sub, img, iw, ix, iy, false);
await b.close();
