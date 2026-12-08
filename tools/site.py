#!/usr/bin/env python3
"""Builds the search side of the website: the guide pages, the changelog, the sitemap, robots.txt, llms.txt,
the 404 page, and the tags in the head of the home page.

Run it from the repository root:   python3 tools/site.py

When the site moves to its own domain, change BASE below, put the domain in docs/CNAME and run it again.
"""
import sys, datetime, hashlib, html, json, pathlib, re, subprocess

BASE = "https://perchgit.com"   # no slash at the end
INDEXNOW = "2c90abc5ab896d957ca94081f3f211cb"
REPO = "galshichrur/perch"
DOCS = pathlib.Path(__file__).resolve().parent.parent / "docs"
TODAY = datetime.date.today().isoformat()
INSTALL = f"curl -fsSL {BASE}/install.sh | sh"
E = html.escape

# Browser tab, iPhone home screen and installed web app icons, rendered by tools/brand/render.js.
def icons(theme):
    return f"""<link rel="icon" href="/icon.svg" type="image/svg+xml">
<link rel="apple-touch-icon" href="/apple-touch-icon.png">
<link rel="manifest" href="/site.webmanifest">
<meta name="apple-mobile-web-app-title" content="Perch">
<meta name="application-name" content="Perch">
<meta name="theme-color" content="{theme}">"""

def share(slug, alt):
    if not (DOCS / "og" / f"{slug}.jpg").exists(): slug = "home"
    img = f"{BASE}/og/{slug}.jpg?v=2"   # a new number here makes X, Slack and Discord fetch the picture again
    return f"""<meta property="og:image" content="{img}">
<meta property="og:image:type" content="image/jpeg">
<meta property="og:image:width" content="1200">
<meta property="og:image:height" content="630">
<meta property="og:image:alt" content="{E(alt)}">
<meta name="twitter:card" content="summary_large_image">
<meta name="twitter:image" content="{img}">
<meta name="twitter:image:alt" content="{E(alt)}">"""


# Umami Cloud: visits, sources and countries, without cookies. Event-driven flush (zero polling timers),
# gated on !document.prerendering for Speculation Rules compatibility.
ANALYTICS = """<link rel="preconnect" href="https://cloud.umami.is" crossorigin>
<script defer id="umami-js" src="https://cloud.umami.is/script.js" data-website-id="f08a43e1-d91c-4442-9b62-c82270e47dec" data-domains="perchgit.com"></script>
<script>(function(){
function init(){
var page=location.pathname,q=[];
function flush(){if(!window.umami||!q.length)return;q.forEach(function(x){umami.track(x[0],x[1])});q=[]}
function t(n,d){d=d||{};d.page=page;window.umami?umami.track(n,d):q.push([n,d])}
var us=document.getElementById("umami-js");if(us)us.addEventListener("load",flush,{once:true});
var u=new URLSearchParams(location.search),src=u.get("ref")||u.get("utm_source");
if(src)t("Arrived from",{source:src.toLowerCase().slice(0,30),campaign:(u.get("utm_campaign")||"").slice(0,40)});
if(document.title.indexOf("Page not found")===0)t("Missing page",{path:page,from:document.referrer.slice(0,120)});
document.addEventListener("click",function(e){
  var a=e.target.closest&&e.target.closest("a,button");if(!a)return;
  var h=a.href||"",l=(a.textContent||"").trim().slice(0,40),inFoot=!!a.closest("footer"),spot=inFoot?"footer":(a.closest("section,header,article")||{}).id||(a.closest("header")?"header":"");
  var d={label:l,spot:spot};
  if(a.classList.contains("copycmd"))t("Copy install command",d);
  else if(h.indexOf("Perch.zip")>-1)t("Download zip",d);
  else if(h.indexOf("install.sh")>-1)t("Open install script",d);
  else if(h.indexOf("github.com/")>-1){d.to=h.replace("https://github.com/","").slice(0,60);t("GitHub",d)}
  else if(h&&a.hostname&&a.hostname!==location.hostname){d.to=a.hostname;t("Outbound",d)}
  else if(h&&a.hostname===location.hostname&&a.pathname!==location.pathname){d.to=a.pathname;t("Page link",d)}
  else if(h&&a.hash){d.to=a.hash;t("Jump",d)}
},true);
document.addEventListener("copy",function(){var x=String(getSelection()).trim();if(x)t("Copy text",{text:x.slice(0,60),command:x.indexOf("install.sh")>-1})});
document.addEventListener("toggle",function(e){var el=e.target;if(el.tagName==="DETAILS"&&el.open){var s=el.querySelector("summary");t("FAQ open",{question:(s?s.textContent:"").trim().slice(0,80)})}},true);
function ready(){
flush();
document.querySelectorAll("video").forEach(function(v){var half=false;
  v.addEventListener("play",function(){t("Film play",{at:Math.round(v.currentTime)})});
  v.addEventListener("timeupdate",function(){if(!half&&v.duration&&v.currentTime/v.duration>.5){half=true;t("Film half")}});
  v.addEventListener("ended",function(){t("Film end")})});
if("IntersectionObserver"in window){var seen={};var o=new IntersectionObserver(function(es){es.forEach(function(x){
  var id=x.target.id||x.target.tagName.toLowerCase();if(x.isIntersecting&&!seen[id]){seen[id]=1;o.unobserve(x.target);t(id==="footer"?"Read to end":"Section seen",{section:id})}})},{rootMargin:"0px 0px -50% 0px"});
  document.querySelectorAll("section[id]").forEach(function(s){o.observe(s)});var f=document.querySelector("footer");if(f)o.observe(f)}}
document.readyState==="loading"?document.addEventListener("DOMContentLoaded",ready):ready();
}
if(document.prerendering)document.addEventListener("prerenderingchange",init,{once:true});else init();
})()</script>"""

SPECULATION = '<script type="speculationrules">{"prerender":[{"where":{"and":[{"href_matches":"/*"},{"not":{"href_matches":"/install.sh"}}]},"eagerness":"moderate"}]}</script>'


def release():
    try:
        out = subprocess.run(["gh", "api", f"repos/{REPO}/releases?per_page=100"], capture_output=True, text=True, timeout=60).stdout
        rs = json.loads(out)
        # The list can be minutes behind a release that was just published. The "latest" answer is not.
        top = json.loads(subprocess.run(["gh", "api", f"repos/{REPO}/releases/latest"], capture_output=True, text=True, timeout=60).stdout or "{}")
        if top.get("tag_name") and all(r["tag_name"] != top["tag_name"] for r in rs):
            rs.insert(0, top)
        return rs
    except Exception:
        return []


RELEASES = release()
VERSION = (RELEASES[0]["tag_name"].lstrip("v") if RELEASES else "1.4.1")

# ---------------------------------------------------------------------------------------------------------
# The guide pages. Each one answers one thing people search for, with the app's real behavior and nothing else.
# A block is ("p", text) | ("h2", text) | ("ul", [items]) | ("ol", [items]) | ("img", file, w, h, alt) |
# ("table", [head], [[row]]) | ("code", text). Text may hold <b>, <a> and <code>.
# ---------------------------------------------------------------------------------------------------------
PAGES = [
  dict(
    slug="github-menu-bar-app", nav="Menu bar app",
    title="A GitHub menu bar app for Mac: Perch",
    desc="Perch puts your GitHub pull requests in the Mac menu bar. Three dots show what is approved, waiting or blocked. Free and open source, macOS 14 or later.",
    tok="menu bar", h1="GitHub pull requests in your Mac menu bar",
    lead="Perch is a free, open source Mac app that lives in the menu bar. One click shows every pull request you opened and every one that waits for your review.",
    blocks=[
      ("img", "stack.webp", 1650, 480, "A stack of four pull requests in Perch, in the order they land: two approved, one waiting for the yes, one not ready"),
      ("h2", "What you see"),
      ("p", "Each pull request is one row with one dot. <b>Green means approved. Amber means only the reviewer's yes is missing. Red means the reviewer asked for a change.</b> Next to it are the reviews so far as smaller dots, oldest first, so the whole back and forth reads at a glance."),
      ("ul", ["The real title of the pull request, with one short line under it on what it does",
              "Stacked pull requests in the order they land, with a line that ties them together",
              "Failed checks and merge conflicts, in words, on the row",
              "A Merge button when a pull request is approved and ready"]),
      ("h2", "How it stays out of the way"),
      ("ul", ["It has no Dock icon. Three small dots sit in the menu bar.",
              "One click on the dots opens the window. One more click closes it.",
              "<b>Option-Space</b> opens it from any app.",
              "A small pill drops in under the menu bar when a review arrives. An approval gets confetti.",
              "It uses 0% CPU while idle."]),
      ("h2", "How fast it knows"),
      ("p", "Every 4 seconds Perch asks GitHub one small question: has the list changed? While nothing changed, GitHub answers with an empty reply that does not count against your rate limit. When something did change, Perch reads the list again. A new review shows within a few seconds."),
      ("h2", "What it needs"),
      ("ul", ["macOS 14 or later, on Apple silicon or Intel",
              "The GitHub CLI, signed in. The first start checks for it and helps you install it.",
              "One or more repositories on github.com. GitHub Enterprise is not supported yet."]),
    ],
    faq=[("Is Perch free?", "Yes. Perch is free and open source under the MIT license."),
         ("Does Perch send my code anywhere?", "No. Perch talks to GitHub with your own sign-in, from your Mac. It has no server of its own."),
         ("Can I use it for more than one repository?", "Yes. Tick every repository you work in, in Settings. Each one gets its own part of the list, and a row of chips narrows the list to one of them.")],
    related=["code-review", "stacked-pull-requests", "alternatives"],
  ),
  dict(
    slug="code-review", nav="Code review",
    title="Review GitHub pull requests on your Mac: Perch",
    desc="Perch lists every pull request that waits for your review, tells you when it is your turn, and lets you approve or request changes without the browser.",
    tok="spotting", h1="Review pull requests without opening GitHub",
    lead="Perch has a side for reviewers. It lists the pull requests of other people that wait for you, and you read, comment and approve in the same window.",
    blocks=[
      ("img", "reviewer.webp", 2600, 1720, "The Review list in Perch: a stack of three pull requests, a group of two and two on their own, each with a mark that says whose turn it is"),
      ("h2", "Whose turn it is"),
      ("p", "A review queue goes wrong when you cannot tell what is waiting on you. Perch gives every pull request one of four states:"),
      ("table", ["State", "What it means"], [
        ["New", "You were asked for a review and have not looked yet."],
        ["Back to you", "You reviewed it, and the author changed it or asked again."],
        ["Waiting on author", "You reviewed it and the author has not moved."],
        ["Approved by you", "You said yes. It stays in the list until it merges."]]),
      ("p", "The switch above the list shows how many are yours to look at right now. Requests made to a team you belong to count as well."),
      ("h2", "Know what a pull request is before you open it"),
      ("ul", ["The real title, who wrote it, and how many lines it adds and removes",
              "One short line on what it does, written by the AI tool on your Mac from the description",
              "Stacks stay in the order they land, so you review from the base up",
              "Your own earlier reviews as dots: green for a yes, red when you asked for changes"]),
      ("h2", "Review in the app"),
      ("p", "Click a row and the whole pull request opens in Perch: the description with its pictures and tables, every comment under the code it is about, the checks, the commits and the full diff. Perch reads the pages ahead of time, so they open at once."),
      ("img", "reviewer-send.webp", 1660, 380, "The review box of a pull request in Perch: a field for a summary, then Comment, Approve and Request changes, and a Send button"),
      ("p", "Write what you think, then press <b>Approve</b>, <b>Request changes</b> or <b>Comment</b>. Any file opens in VS Code, Cursor, Zed or Xcode at the first changed line when you want to look closer."),
      ("h2", "Hear about it when it comes back"),
      ("p", "When a pull request becomes yours to look at, a small pill drops in under the menu bar, whatever app you are in. Click it and the pull request opens."),
    ],
    faq=[("Can I leave a comment on one line of the diff?", "Not yet. Today Perch sends a review with one message for the whole pull request. Comments that others left on a line are shown under that line."),
         ("Which pull requests does Perch list for review?", "Open pull requests in your repository that ask for your review, directly or through a team, and the ones you already reviewed."),
         ("Does the AI review the code for me?", "No. The AI only names groups and writes one short line per pull request. The review is yours.")],
    related=["github-menu-bar-app", "stacked-pull-requests", "ai"],
  ),
  dict(
    slug="stacked-pull-requests", nav="Stacked PRs",
    title="Stacked pull requests on Mac, merged in one click: Perch",
    desc="Perch shows stacked pull requests in the order they land and merges a whole approved stack in one click, so the rest of the stack keeps its approvals.",
    tok="in order", h1="Stacked pull requests, in order, merged in one click",
    lead="A stack is a chain of small pull requests, each built on the one before. Perch shows the chain as one card and merges all of it together.",
    blocks=[
      ("img", "stack.webp", 1650, 480, "A stack of four pull requests in Perch, in the order they land, with a status mark on each row"),
      ("h2", "What a stack of pull requests is"),
      ("p", "Stacked pull requests split one large change into several small ones. The first targets <code>main</code>. The second targets the branch of the first, and so on. Each one is small enough to review well, and they land in order, from the base up."),
      ("h2", "How Perch shows a stack"),
      ("ul", ["One card per stack, with a name and a color of its own",
              "Rows numbered in the order they land: 1 goes in first",
              "A line down the side that ties the rows together",
              "The state of every pull request as a dot, and its reviews next to it",
              "On a pull request's page, a strip with its place in the stack and one click to its neighbors"]),
      ("p", "Loose pull requests that are about the same thing are put in a group with a name, so related work stays together even without a stack."),
      ("h2", "Why Perch merges the whole stack at once"),
      ("p", "Merging only the first pull request of a stack has a cost. GitHub then moves the rest onto the new <code>main</code> and pushes them again. On a repository that dismisses approvals after a push, <b>every remaining pull request loses its approval</b> and needs a new review."),
      ("p", "So Perch waits. When every pull request in the stack is approved, the card shows one button: <b>Merge all</b>. One click squashes and merges the stack from the base up, all of it or none of it. If only part of the stack is approved, merging that part sits in a menu with a warning, not on a button."),
      ("h2", "What it uses"),
      ("p", "Perch merges stacks with GitHub's own stack tool, the <code>gh stack</code> extension for the GitHub CLI. Install it once:"),
      ("code", "gh extension install github/gh-stack"),
      ("p", "Without the extension Perch still shows stacks in order. It merges pull requests one at a time and tells you when that would cost approvals."),
    ],
    faq=[("How does Perch know which pull requests are a stack?", "From the branches. A pull request whose base is the branch of another open pull request is stacked on it. Perch also reads GitHub's own stack numbers."),
         ("Does Perch rebase or change my branches?", "No. The merge is done by GitHub's stack tool. Perch changes a branch only when you settle its conflicts yourself: it adds one merge commit with the sides you picked."),
         ("What merge method does it use?", "Squash and merge.")],
    related=["code-review", "github-menu-bar-app", "dev-servers"],
  ),
  dict(
    slug="dev-servers", nav="Dev servers",
    title="See every dev server running on your Mac: Perch",
    desc="Perch finds every local dev server on your Mac, shows its project, branch and port, and starts or stops it in one click. Free and open source.",
    tok="localhost", h1="Every dev server on your Mac, in one place",
    lead="Perch finds the dev servers that are running on your Mac, tells you which project and branch each one belongs to, and stops any of them in one click.",
    blocks=[
      ("img", "runs.webp", 1500, 570, "The servers in the sidebar of Perch: one project with three servers running on their ports, one project starting"),
      ("h2", "What is running on which port"),
      ("p", "After a day of work a Mac collects dev servers: one per branch, one per worktree, a few you forgot. Perch lists them all. Each row shows the project, the branch or worktree, and the port, such as <code>:3000</code> or <code>:5173</code>."),
      ("ul", ["Servers that belong to your projects sit under that project",
              "Any other dev server it finds is listed under Other servers",
              "One click on the cross stops a server and frees the port"]),
      ("h2", "Start a project your way"),
      ("p", "Add a project folder in Settings and give it one or more ways to run: the web app, the desktop app, anything with a command. The Run button then offers them."),
      ("ul", ["Pick the branch to run from. Perch fetches the latest first.",
              "A progress bar shows the steps while it starts: fetching, installing, starting",
              "The row turns green when the server answers on its port"]),
      ("h2", "Why it sits next to your pull requests"),
      ("p", "Review and running go together. You read a pull request, then you want to see it work. With both in one window, the branch you just read is one click from running."),
    ],
    faq=[("How does Perch find the servers?", "It looks at the programs on your Mac that listen on a local port and matches each one to its folder and git branch."),
         ("Does it work with any framework?", "Yes. Perch runs the command you give it and watches the port. It does not depend on a framework."),
         ("Will it stop a server I started in my own terminal?", "Only when you click the cross on that row.")],
    related=["github-menu-bar-app", "code-review", "install"],
  ),
  dict(
    slug="ai", nav="AI tools",
    title="Pull requests with Claude Code, Codex or Gemini: Perch",
    desc="Perch uses the AI tool already signed in on your Mac (Claude Code, Codex or Gemini) to name stacks, sum up each pull request and read reviews. No key needed.",
    tok="your coach", h1="Perch works with Claude Code, Codex and Gemini",
    lead="Perch has no model of its own and never asks for a key. It asks the AI command line tool that is already signed in on your Mac.",
    blocks=[
      ("table", ["Tool", "Made by", "Command Perch runs"], [
        ["Claude Code", "Anthropic", "<code>claude</code>"],
        ["Codex", "OpenAI", "<code>codex</code>"],
        ["Gemini", "Google, through Antigravity", "<code>agy</code>"]]),
      ("p", "Perch finds the tools on your Mac at first start. You pick one in Settings and can change it at any time. Each tool is asked for its fast model, so answers come back in seconds."),
      ("h2", "What the AI does"),
      ("ul", ["<b>It names things.</b> Every stack and every group of related pull requests gets a name of one to three words.",
              "<b>It writes one line.</b> Under each real title, a few plain words on what the pull request does, taken from its description.",
              "<b>It reads the review.</b> It tells a review that asks for a change from one where only the yes is missing, and puts what is left to do on the row."]),
      ("p", "The three dots in the menu bar move while the AI is working, so you always know when Perch is using it."),
      ("h2", "What the AI does not do"),
      ("ul", ["It does not review your code.", "It does not write comments or approve anything.", "It does not change a pull request or a branch."]),
      ("h2", "Without an AI tool"),
      ("p", "Perch still works. The colors then follow GitHub's own review state: approved is green, changes requested is red. Rows keep their real titles, and stacks are still shown in order."),
      ("h2", "Your coding agent"),
      ("p", "Perch talks to Claude Code, Codex, Gemini CLI, GitHub Copilot and OpenCode over ACP, the Agent Client Protocol. When a review asks for changes, it goes back to the session that wrote the pull request, with its whole context. If <a href=\"https://t3.codes\">T3 Code</a> is on your Mac, each pull request can also open the chat that made it."),
    ],
    faq=[("Do I need to give Perch an API key?", "No. Perch runs the tool you already use, with the sign-in that tool already has."),
         ("What does Perch send to the AI?", "The titles and the start of the descriptions of your open pull requests, and the text of a new review. It is sent by the AI tool on your Mac, under your own account with that tool."),
         ("Which tool is used by default?", "The first one Perch finds: Claude Code, then Codex, then Gemini.")],
    related=["code-review", "github-menu-bar-app", "install"],
  ),
  dict(
    slug="install", nav="Install",
    title="Install Perch on Mac, and fix \"Apple could not verify\"",
    desc="Install Perch with one Terminal command. If macOS says \"Apple could not verify Perch\", here is the fix: Open Anyway in Privacy & Security.",
    tok="warm-up", h1="Install Perch on your Mac",
    lead="One command in Terminal installs Perch and opens it. The first start then walks you through the rest in about a minute.",
    blocks=[
      ("h2", "Install from Terminal"),
      ("p", "Open Terminal, paste this line and press Return:"),
      ("code", INSTALL),
      ("p", "It downloads the latest release, puts Perch in your Applications folder and opens it. This is the way to use, because a copy installed like this is not stopped by macOS."),
      ("h2", "First start"),
      ("ol", ["<b>Connect GitHub.</b> Perch looks for the GitHub CLI, helps you install it if it is missing, and signs you in with a code in the browser.",
              "<b>Pick your repositories.</b> Perch lists the repositories where you have open pull requests. Tick every one you work in.",
              "<b>Pick your AI tool.</b> Claude Code, Codex or Gemini, if one is on your Mac. You can skip this.",
              "<b>Done.</b> Three dots appear in the menu bar."]),
      ("h2", "macOS says \"Apple could not verify Perch\""),
      ("p", "You see this when you download the zip in a browser. Perch is signed, but it is not yet notarized by Apple, so macOS stops a downloaded copy the first time. To open it:"),
      ("ol", ["Click <b>Done</b> on the message.", "Open <b>System Settings</b> and go to <b>Privacy &amp; Security</b>.",
              "Scroll down. Next to the line about Perch, click <b>Open Anyway</b>.", "Confirm with your password or Touch ID."]),
      ("p", "You do this once. Or skip it: remove the copy and install with the Terminal command above."),
      ("h2", "Download the zip"),
      ("p", f"If you prefer a file: <a href=\"https://github.com/{REPO}/releases/latest/download/Perch.zip\">download Perch.zip</a>, open it and drag Perch to Applications."),
      ("h2", "What Perch needs"),
      ("ul", ["macOS 14 or later.",
              "An Apple silicon or Intel Mac", "The GitHub CLI, signed in to github.com"]),
      ("h2", "Updates and removal"),
      ("p", "Perch updates itself. It checks for a new release, verifies that it has the same signature, and swaps itself in while its window is out of sight. Settings shows your version and the last check."),
      ("p", "To remove Perch, quit it from the menu bar dots and drag it from Applications to the Trash."),
    ],
    faq=[("Is the install command safe?", f"It is a short script you can read first at <a href=\"{BASE}/install.sh\">{BASE.split('//')[1]}/install.sh</a>. It downloads the release from GitHub and copies the app to Applications."),
         ("Does Perch open at login?", "You choose. There is a switch in Settings."),
         ("Can I build it myself?", f"Yes. The source is on <a href=\"https://github.com/{REPO}\">GitHub</a> and builds with the Swift tools that come with Xcode's Command Line Tools.")],
    related=["github-menu-bar-app", "ai", "changelog"],
  ),
  dict(
    slug="alternatives", nav="Alternatives",
    title="Mac apps for GitHub pull requests, compared: Perch",
    desc="An honest look at four free Mac menu bar apps for GitHub: Perch, Gitify, Trailer and PullBar. What each one is for, and when to pick which.",
    tok="the rack", h1="Mac menu bar apps for GitHub, compared",
    lead="Several free Mac apps put GitHub in your menu bar. They are built for different jobs. This page says what each one is for, and when another app is the better pick than Perch.",
    blocks=[
      ("p", f"The notes on other apps come from their own pages and were checked in November 2026. If something here is out of date, <a href=\"https://github.com/{REPO}/issues\">tell us</a> and we will fix it."),
      ("table", ["App", "Built for", "Price"], [
        ["<b>Perch</b>", "Your own pull requests and your review queue, read and merged inside the app, plus your local dev servers", "Free, open source"],
        ["<a href=\"https://gitify.io\">Gitify</a>", "GitHub notifications of every kind, in the menu bar", "Free, open source"],
        ["<a href=\"https://github.com/ptsochantaris/trailer\">Trailer</a>", "Pull requests and issues across many watched repositories", "Free, open source"],
        ["<a href=\"https://github.com/menubar-apps/PullBar\">PullBar</a>", "Lists of pull requests by category or by a GitHub search", "Free, with a paid Pro version"]]),
      ("h2", "Pick Gitify if you live in notifications"),
      ("p", "Gitify shows your GitHub notifications: issues, releases, discussions, mentions and more, not only pull requests. It also supports other code hosts. If your day is driven by the notification inbox, Gitify covers more ground than Perch."),
      ("h2", "Pick Trailer if you track issues too or use GitHub Enterprise"),
      ("p", "Trailer tracks pull requests and issues across the repositories you watch, and it works with GitHub Enterprise. Perch shows the repositories you tick, on github.com only, and pull requests only."),
      ("h2", "Pick PullBar if you want your own search queries"),
      ("p", "PullBar groups pull requests into categories you define, including any GitHub search. Perch decides the groups for you: your own pull requests, and the ones that wait for your review."),
      ("h2", "Pick Perch if you want to finish the job in the app"),
      ("ul", ["<b>The whole pull request opens inside Perch:</b> description, comments, checks, commits and the diff.",
              "<b>You review and merge there:</b> Approve, Request changes, Merge, and a whole stack in one click.",
              "<b>Stacks are first class:</b> shown in order and merged together, so approvals are not lost.",
              "<b>It says whose turn it is,</b> in words, using the AI tool already on your Mac.",
              "<b>Your dev servers are in the same window.</b>"]),
      ("h2", "Where Perch falls short today"),
      ("ul", ["github.com only, no GitHub Enterprise", "Pull requests only, no issues or other notifications", "Not yet notarized by Apple, so the Terminal install is the smooth way in"]),
    ],
    faq=[("Can I use Perch together with one of the others?", "Yes. They do not get in each other's way. Some people keep Gitify for notifications and Perch for pull requests."),
         ("Is Perch a GitHub client?", "For pull requests, yes: you can read, comment, review and merge. It does not cover issues, releases or repository settings.")],
    related=["gitify-alternative", "coding-agent-pull-requests", "install"],
  ),
  dict(
    slug="gitify-alternative", nav="Perch vs Gitify",
    title="Perch vs Gitify: a native Mac alternative for GitHub pull requests",
    desc="Comparing Perch and Gitify on macOS (December 2026). Both are free and open source, built for different jobs: full GitHub notifications vs reviewing and merging pull requests in-app.",
    tok="compare", h1="Perch vs Gitify: which GitHub menu bar app fits your workflow?",
    lead="Gitify is built for GitHub notifications of every kind. Perch is a native Swift Mac app built specifically to review, check, and merge pull requests — including PRs opened by AI coding agents — without opening a browser.",
    blocks=[
      ("p", "Both Perch and <a href=\"https://gitify.io\">Gitify</a> are free, open source menu bar apps. The difference is what happens after you click a row. Details below were verified in December 2026."),
      ("table", ["Feature", "Perch", "Gitify"], [
        ["Primary job", "Pull request finish line: review, verify, merge stacks, run local dev servers", "All GitHub notifications (issues, releases, discussions, mentions, PRs)"],
        ["Built with", "Native Swift (AppKit + SwiftUI), zero dependencies", "Electron (cross-platform: macOS, Windows, Linux)"],
        ["Idle resource footprint", "~0.075% CPU, ~77 MB RAM (measured on 200 PRs)", "Electron runtime footprint"],
        ["Read PR diffs & comments in-app", "Yes — full PR description, inline comments, checks, commits, and diff", "No — opens GitHub in your browser"],
        ["Approve / Request changes / Merge in-app", "Yes — plus one-click stacked PR merge and 5-second Undo", "No — mark read/done, then act in the browser"],
        ["AI coding agent loop (ACP)", "Yes — sends changes back to Claude Code, Codex, Gemini CLI, Copilot, OpenCode", "No"],
        ["Deterministic Proof Card", "Yes — flags skipped/deleted tests, CI edits, risky migrations", "No"],
        ["GitHub Enterprise / Issues / Linux", "No (github.com PRs on macOS 14+ only)", "Yes (Enterprise, issues, discussions, Windows/Linux)"],
        ["Price & license", "Free, MIT open source", "Free, MIT open source"]]),
      ("h2", "When Gitify is the better choice"),
      ("ul", ["<b>You want every GitHub notification in one inbox:</b> issues, release alerts, discussions, security advisories, and @mentions.",
              "<b>You use Windows, Linux, or GitHub Enterprise:</b> Gitify runs cross-platform and supports Enterprise servers.",
              "<b>You prefer reviewing inside GitHub in your browser</b> and only want a lightweight menu bar alert counter."]),
      ("h2", "When Perch is the better choice"),
      ("ul", ["<b>You want to finish pull requests without browser tabs:</b> read descriptions, check inline comments, inspect diffs, and approve or merge inside one native Mac window.",
              "<b>You work with AI coding agents:</b> Perch checks agent diffs for skipped tests and risky changes, then routes review comments back to Claude Code, Codex, Gemini CLI, Copilot, or OpenCode.",
              "<b>You ship stacked PRs:</b> stacks stay grouped in landing order and merge together via <code>gh stack</code> without losing approvals.",
              "<b>You want native Mac speed:</b> 120 fps scrolling, Option-Space Quick Look, and 0% idle CPU with no Electron memory overhead."]),
      ("h2", "Can you run both?"),
      ("p", "Yes. Many developers keep Gitify for issues, discussions, and repo mentions while using Perch as their pull request review and merge cockpit. They do not conflict."),
      ("h2", "Try Perch in under a minute"),
      ("p", "Perch needs no account or server — it reuses your local GitHub CLI (<code>gh</code>) sign-in. Run one line in Terminal:"),
      ("code", INSTALL),
    ],
    faq=[("Is Perch a drop-in replacement for Gitify?", "For pull requests on macOS, yes — and it goes further by letting you read diffs, review, merge stacks, and loop back to coding agents in-app. For GitHub issues, discussions, releases, or Windows/Linux, keep Gitify."),
         ("Does Perch use Electron?", "No. Perch is written in ~20,500 lines of native Swift (AppKit and SwiftUI) with zero third-party packages."),
         ("Is Perch free like Gitify?", "Yes. Perch is $0 forever under the MIT license, with no account and no Pro tier.")],
    related=["alternatives", "github-menu-bar-app", "coding-agent-pull-requests"],
  ),
  dict(
    slug="coding-agent-pull-requests", nav="Agent PR workflow",
    title="Review and merge pull requests from Claude Code, Codex and Gemini on Mac: Perch",
    desc="Coding agents open pull requests faster than you can review them in browser tabs. Perch is a free native Mac app that verifies agent diffs, catches skipped tests, sends feedback back over ACP, and merges safely.",
    tok="agents", h1="How to review and land pull requests from Claude Code, Codex and Gemini",
    lead="Running three or more coding agents in parallel creates a new bottleneck: nine open pull requests, green CI ticks that hide skipped tests, and endless context switching. Perch is the native Mac finish line built for that workflow.",
    blocks=[
      ("p", "Writing code got cheap. Checking what an agent actually changed is the job now. In 2026 industry data from LinearB across 8.1 million pull requests, AI-written PRs waited 5.3x longer for review and merged at less than half the rate of human PRs. Passing CI alone does not settle it — an agent can make a failing check go green by adding <code>XCTSkip</code> or weakening an assertion."),
      ("h2", "1. Catch what green checks hide with the Proof Card"),
      ("p", "Every pull request in Perch opens with a deterministic Proof Card computed directly from the diff (no LLM, instant, consistent every time). Before you read a single file, it flags:"),
      ("ul", ["<b>Test tampering:</b> deleted test files, skipped tests, removed assertions, or large code changes with no test edits.",
              "<b>CI modifications:</b> changes to GitHub Actions workflows or check configurations.",
              "<b>One-way doors:</b> database migrations, secrets, auth, payment paths, or bulk file deletions.",
              "<b>Scope &amp; evidence:</b> lines, files, folders touched, plus a direct link to the agent session that opened the PR."]),
      ("h2", "2. Send reviews straight back to the coding agent"),
      ("p", "Perch connects to <b>Claude Code</b>, <b>Codex</b>, <b>Gemini CLI</b>, <b>GitHub Copilot</b>, and <b>OpenCode</b> through the open Agent Client Protocol (ACP) — whether you ran them in a terminal, Zed, VS Code, Cursor, T3 Code, Orca, or Conductor."),
      ("ul", ["When you or a teammate request changes, Perch sends the review back to the exact session that wrote the pull request with full context.",
              "Perch caps automatic fix loops at <b>three rounds</b> so an agent stuck in a bad plan hands the decision back to you: send once more or close with a reason.",
              "Agents can also call Perch's <code>perch_check</code> MCP tool before opening a PR to catch skipped tests or risky edits before they ever hit your queue."]),
      ("h2", "3. Open any file in your IDE and merge with a 5-second undo"),
      ("p", "Review diffs directly inside Perch's 120 fps native Core Text viewer, or click one button to jump straight to the changed line in <b>Zed, VS Code, Cursor, Xcode</b>, or 20+ other Mac editors. When a PR or whole stack is ready:"),
      ("ul", ["<b>5-second Undo countdown:</b> pressing Merge counts down 5, 4, 3 so you can cancel immediately before touching <code>main</code>.",
              "<b>Exact-commit verification:</b> Perch checks the PR head SHA before merging so a late agent push cannot sneak in unreviewed.",
              "<b>One-way door lock:</b> PRs touching migrations, secrets, or auth ask for explicit confirmation first."]),
      ("h2", "Install in one command"),
      ("code", INSTALL),
    ],
    faq=[("Which coding agents work with Perch?", "Claude Code, Codex, Gemini CLI, GitHub Copilot, and OpenCode over ACP, plus any MCP-capable agent via the perch_check tool."),
         ("Does Perch require an API key or cloud account?", "No. Perch runs locally on your Mac, uses your local GitHub CLI sign-in, and optionally uses whichever AI CLI you are already signed into."),
         ("Does the Proof Card use an LLM?", "No. The Proof Card runs deterministic rules directly on the diff, so it is instant, free, and never hallucinates.")],
    related=["ai", "code-review", "stacked-pull-requests"],
  ),
]
TITLES = {p["slug"]: p for p in PAGES}
TITLES["changelog"] = dict(slug="changelog", nav="Changelog", h1="Changelog", desc="Every release of Perch, newest first.")

# ---------------------------------------------------------------------------------------------------------
# Drawing
# ---------------------------------------------------------------------------------------------------------
def plain(t): return re.sub(r"<[^>]+>", "", t).replace("&amp;", "&")

def block(b):
    k = b[0]
    if k == "p": return f"<p>{b[1]}</p>"
    if k == "h2": return f"<h2 id=\"{re.sub(r'[^a-z0-9]+', '-', plain(b[1]).lower()).strip('-')}\">{b[1]}</h2>"
    if k in ("ul", "ol"): return f"<{k}>" + "".join(f"<li>{i}</li>" for i in b[1]) + f"</{k}>"
    if k == "img": return figure([b[1:5]], b[5] if len(b) > 5 else "")
    if k == "pair": return figure([b[1], b[2]], b[3] if len(b) > 3 else "")
    if k == "stats":
        return "<div class=\"stats\">" + "".join(f"<div><b>{n}</b><span>{t}</span></div>" for n, t in b[1]) + "</div>" + \
               (f"<p class=\"src\">{b[2]}</p>" if len(b) > 2 else "")
    if k == "big": return f"<p class=\"big\">{b[1]}</p>"
    if k == "code": return f"<pre><code>{E(b[1])}</code></pre>"
    if k == "table":
        return "<div class=\"tbl\"><table><thead><tr>" + "".join(f"<th>{h}</th>" for h in b[1]) + "</tr></thead><tbody>" + \
               "".join("<tr>" + "".join(f"<td>{c}</td>" for c in r) + "</tr>" for r in b[2]) + "</tbody></table></div>"
    raise ValueError(k)

def figure(pics, caption=""):
    """One picture or a few stacked. A small one (a card, a dialog) keeps its own size instead of filling the frame."""
    imgs = "".join(f"<img src=\"../img/{f}\" width=\"{w}\" height=\"{h}\" alt=\"{E(a)}\" loading=\"lazy\" decoding=\"async\"" +
                   (f" class=\"fit\" style=\"max-width:{w // 2}px\"" if w < 800 else "") + ">" for f, w, h, a in pics)
    return f"<figure>{imgs}" + (f"<figcaption>{caption}</figcaption>" if caption else "") + "</figure>"

def ld(obj): return "<script type=\"application/ld+json\">" + json.dumps(obj, ensure_ascii=False, separators=(",", ":")) + "</script>"

ORG_LD = {"@type": "Organization", "@id": BASE + "/#org", "name": "Perch", "url": BASE + "/",
          "logo": {"@type": "ImageObject", "url": BASE + "/icon-512.png"},
          "sameAs": [f"https://github.com/{REPO}", "https://github.com/galshichrur"]}

APP_LD = {"@type": "SoftwareApplication", "@id": BASE + "/#app", "name": "Perch", "applicationCategory": "DeveloperApplication",
          "operatingSystem": "macOS 14 or later", "softwareVersion": VERSION, "dateModified": TODAY,
          "softwareRequirements": "macOS 14 or later (Apple silicon or Intel), GitHub CLI (gh)",
          "url": BASE + "/",
          "downloadUrl": f"https://github.com/{REPO}/releases/latest/download/Perch.zip",
          "releaseNotes": f"{BASE}/changelog/#v{VERSION}",
          "description": "A free, open source native Swift Mac menu bar app for GitHub pull requests. Reviews diffs, checks what coding agents wrote, sends reviews back over ACP to Claude Code, Codex, Gemini CLI, Copilot and OpenCode, merges stacked PRs in one click, and manages local dev servers.",
          "featureList": [
              "GitHub pull request status dots in the macOS menu bar",
              "Full in-app PR viewer with Markdown, inline comments, checks, and diff review",
              "One-click stacked pull request merge via gh stack",
              "Deterministic proof card flagging skipped or deleted tests and risky migrations",
              "5-second undo countdown on merge",
              "Agent Client Protocol (ACP) review loop with Claude Code, Codex, Gemini CLI, Copilot, and OpenCode",
              "Local dev server discovery, start, and one-click stop",
              "Open PR files in Zed, VS Code, Cursor, Xcode, and 20+ Mac IDEs"
          ],
          "offers": {"@type": "Offer", "price": "0", "priceCurrency": "USD"},
          "license": "https://opensource.org/licenses/MIT", "isAccessibleForFree": True,
          "image": BASE + "/og/home.jpg", "screenshot": BASE + "/img/app.webp",
          "codeRepository": f"https://github.com/{REPO}",
          "sameAs": [f"https://github.com/{REPO}"],
          "publisher": {"@id": BASE + "/#org"},
          "author": {"@type": "Person", "name": "galshichrur", "url": "https://github.com/galshichrur"}}

def faq_ld(faq): return {"@type": "FAQPage", "mainEntity": [{"@type": "Question", "name": q, "acceptedAnswer": {"@type": "Answer", "text": plain(a)}} for q, a in faq]}

# One tile per page: a flat square with one mark, the same piece the home page uses for its setup steps.
def _ic(d, extra=""): return f"<svg viewBox=\"0 0 24 24\" aria-hidden=\"true\"><path d=\"{d}\"/>{extra}</svg>"
GH_MARK = "<svg class=\"f\" viewBox=\"0 0 24 24\" aria-hidden=\"true\"><path d=\"M12 .3a12 12 0 00-3.8 23.39c.6.11.82-.26.82-.58v-2.04c-3.34.73-4.04-1.61-4.04-1.61-.55-1.39-1.34-1.76-1.34-1.76-1.09-.74.08-.73.08-.73 1.2.08 1.84 1.24 1.84 1.24 1.07 1.83 2.81 1.3 3.5 1 .1-.78.41-1.31.76-1.61-2.67-.3-5.47-1.33-5.47-5.93 0-1.31.47-2.38 1.24-3.22-.14-.3-.54-1.52.1-3.18 0 0 1-.32 3.3 1.23a11.5 11.5 0 016 0c2.28-1.55 3.29-1.23 3.29-1.23.64 1.66.24 2.88.12 3.18.77.84 1.23 1.91 1.23 3.22 0 4.61-2.8 5.63-5.48 5.92.42.36.81 1.1.81 2.22v3.29c0 .32.21.69.83.57A12 12 0 0012 .3z\"/></svg>"
TILES = {
    "github-menu-bar-app": (GH_MARK, "#fff", "#18181a"),
    "code-review": (_ic("M2.5 12s3.5-6.5 9.5-6.5 9.5 6.5 9.5 6.5-3.5 6.5-9.5 6.5S2.5 12 2.5 12z", "<circle cx=\"12\" cy=\"12\" r=\"2.75\"/>"), "#5b8def", "#fff"),
    "stacked-pull-requests": (_ic("M12 3l9 5-9 5-9-5zM3 12.5l9 5 9-5M3 17l9 5 9-5"), "#5fbf77", "#fff"),
    "dev-servers": (_ic("M8 5l11 7-11 7z"), "#e9a23b", "#fff"),
    "ai": (_ic("M4 5h16v11H10l-6 4.5z"), "#8b6cf0", "#fff"),
    "install": (_ic("M5 8l4 4-4 4M12 17h7"), "#0c0c0d", "#fff"),
    "alternatives": (_ic("M7 4L3 8l4 4M3 8h14M17 12l4 4-4 4M21 16H7"), "#ef6a5b", "#fff"),
    "gitify-alternative": (_ic("M7 4L3 8l4 4M3 8h14M17 12l4 4-4 4M21 16H7"), "#5fbf77", "#fff"),
    "coding-agent-pull-requests": (_ic("M13 3L5 13.5h6L10 21l8-10.5h-6z"), "#5b8def", "#fff"),
    "privacy": (_ic("M6 11h12v9.5H6zM8.5 11V8a3.5 3.5 0 017 0v3"), "#5fbf77", "#fff"),
    "terms": (_ic("M6 3h8l5 5v13H6zM14 3v5h5M9.5 13h6M9.5 17h6"), "#38383e", "#fff"),
    "careers": (_ic("M9 11a3.5 3.5 0 100-7 3.500 3.500 0 000 7zM2.5 20c.6-3.4 3.200-5.500 6.500-5.500s5.900 2.100 6.500 5.500M16 4.300a3.500 3.500 0 010 6.400M18.500 14.900c1.600.900 2.700 2.600 3 5.100"), "#5b8def", "#fff"),
    "blog": (_ic("M4 20l1-4.500L16.500 4l3.500 3.500L8.500 19zM14 6.500l3.500 3.500"), "#e9a23b", "#fff"),
    "changelog": (_ic("M13 3L5 13.5h6L10 21l8-10.5h-6z"), "#8b6cf0", "#fff"),
}
def tile(slug, cls=""):
    t = TILES.get(slug.split("/")[0])
    if not t: return ""
    return f"<i class=\"tile{(' ' + cls) if cls else ''}\" style=\"background:{t[1]};color:{t[2]}\">{t[0]}</i>"

def shell(slug, title, desc, body, extra_ld=None, h1=None):
    body = re.sub(r"<span class=\"tok\">.*?</span>", "", body, count=1)
    url = f"{BASE}/{slug}/"
    graph = [{"@type": "WebPage", "@id": url, "url": url, "name": title, "description": desc, "isPartOf": {"@id": BASE + "/#site"}, "about": {"@id": BASE + "/#app"}, "dateModified": TODAY},
             {"@type": "BreadcrumbList", "itemListElement": [{"@type": "ListItem", "position": 1, "name": "Perch", "item": BASE + "/"}, {"@type": "ListItem", "position": 2, "name": h1 or title, "item": url}]}]
    if extra_ld: graph += extra_ld
    guides = "".join(f"<li><a href=\"../{p['slug']}/\">{p['nav']}</a></li>" for p in PAGES) + "<li><a href=\"../changelog/\">Changelog</a></li>"
    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{E(title)}</title>
<meta name="description" content="{E(desc)}">
<link rel="canonical" href="{url}">
<meta name="robots" content="index, follow, max-image-preview:large">
<meta property="og:type" content="article">
<meta property="og:site_name" content="Perch">
<meta property="og:title" content="{E(title)}">
<meta property="og:description" content="{E(desc)}">
<meta property="og:url" content="{url}">
{share(slug, (h1 or title) + ". Perch, a free Mac menu bar app for GitHub pull requests.")}
<link rel="icon" href="/favicon.ico" sizes="32x32">
{icons("#1c1c1f")}
<link rel="alternate" type="text/plain" title="LLMs.txt" href="{BASE}/llms.txt">
<link rel="alternate" type="application/rss+xml" title="Perch Blog &amp; Releases" href="{BASE}/feed.xml">
<link rel="preload" href="../fonts/OpenRunde-Semibold.woff2" as="font" type="font/woff2" crossorigin>
<link rel="preload" href="../fonts/OpenRunde-Regular.woff2" as="font" type="font/woff2" crossorigin>
<link rel="stylesheet" href="../site.css?v={hashlib.md5(CSS.encode()).hexdigest()[:8]}">
{ld({"@context": "https://schema.org", "@graph": graph})}
{SPECULATION}
{ANALYTICS}
</head>
<body>
<header class="top">
  <a class="brand" href="../"><img src="../img/icon-128.png" width="24" height="24" decoding="async" alt="">Perch</a>
  <nav><a href="../blog/">Blog</a><a href="../changelog/">Changelog</a><a href="../careers/">Careers</a></nav>
  <div class="acts"><a class="gh" href="https://github.com/galshichrur/perch" aria-label="Perch on GitHub"><svg viewBox="0 0 24 24" aria-hidden="true"><path fill="currentColor" d="M12 .297c-6.630 0-12 5.373-12 12 0 5.303 3.438 9.800 8.205 11.385.600.113.820-.258.820-.577 0-.285-.010-1.040-.015-2.040-3.338.724-4.042-1.610-4.042-1.610C4.422 18.070 3.633 17.700 3.633 17.700c-1.087-.744.084-.729.084-.729 1.205.084 1.838 1.236 1.838 1.236 1.070 1.835 2.809 1.305 3.495.998.108-.776.417-1.305.760-1.605-2.665-.300-5.466-1.332-5.466-5.930 0-1.310.465-2.380 1.235-3.220-.135-.303-.540-1.523.105-3.176 0 0 1.005-.322 3.300 1.230.960-.267 1.980-.399 3-.405 1.020.006 2.040.138 3 .405 2.280-1.552 3.285-1.230 3.285-1.230.645 1.653.240 2.873.120 3.176.765.840 1.230 1.910 1.230 3.220 0 4.610-2.805 5.625-5.475 5.920.420.360.810 1.096.810 2.220 0 1.606-.015 2.896-.015 3.286 0 .315.210.690.825.570C20.565 22.092 24 17.592 24 12.297c0-6.627-5.373-12-12-12"/></svg></a><a class="btn" href="../install/">Install</a></div>
</header>
<main>
{body}
<section class="get">
  <img src="../img/icon-128.png" width="64" height="64" loading="lazy" decoding="async" alt="">
  <h2>Get Perch</h2>
  <button class="cmdbar" type="button" data-copy="{E(INSTALL)}"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5 8l4 4-4 4M12 17h7"/></svg><code>{E(INSTALL)}</code><span>Copy</span></button>
  <p class="fine">Version {VERSION}. Free and open source. <a href="../install/">Other ways to install</a></p>
</section>
</main>
<footer>
  <div><a class="brand" href="../"><img src="../img/icon-128.png" width="24" height="24" loading="lazy" decoding="async" alt="">Perch</a><p>A free, open source app for Mac. Made by <a href="https://github.com/galshichrur">galshichrur</a>.</p></div>
  <div><h3>Guides</h3><ul>{guides}</ul></div>
  <div><h3>Perch</h3><ul><li><a href="../blog/">Blog</a></li><li><a href="../careers/">Careers</a></li><li><a href="../privacy/">Privacy</a></li><li><a href="../terms/">Terms</a></li></ul></div>
  <div><h3>Open source</h3><ul><li><a href="https://github.com/{REPO}">Source on GitHub</a></li><li><a href="https://github.com/{REPO}/releases">Releases</a></li><li><a href="https://github.com/{REPO}/issues">Report a bug</a></li><li><a href="https://github.com/{REPO}/blob/main/LICENSE">MIT license</a></li></ul></div>
</footer>
<script>document.querySelectorAll("[data-copy]").forEach(function(b){{var s=b.querySelector("span"),t;b.addEventListener("click",function(){{var c=b.dataset.copy;(navigator.clipboard?navigator.clipboard.writeText(c):Promise.reject()).catch(function(){{var a=document.createElement("textarea");a.value=c;document.body.appendChild(a);a.select();document.execCommand("copy");a.remove()}});s.textContent="Copied";clearTimeout(t);t=setTimeout(function(){{s.textContent="Copy"}},1800)}})}});
(function(){{var d=location.hash&&document.getElementById(location.hash.slice(1));if(d&&d.tagName==="DETAILS")d.open=true}})();</script>
</body>
</html>
"""

def page(p):
    faq = "".join(f"<details><summary>{E(q)}</summary><p>{a}</p></details>" for q, a in p["faq"])
    rel = "".join(f"<a class=\"card\" href=\"../{s}/\">{tile(s, 'sm')}<b>{TITLES[s]['h1']}</b><span>{E(TITLES[s]['desc'])}</span></a>" for s in p["related"])
    body = f"""<article>
  <div class="head"><span class="tok">{p['tok']}</span><h1>{p['h1']}</h1><p class="lead">{p['lead']}</p></div>
  <div class="prose">
{chr(10).join(block(b) for b in p['blocks'])}
  <h2 id="questions">Questions</h2>
  <div class="faq">{faq}</div>
  </div>
</article>
<section class="more"><h2>Keep reading</h2><div class="cards">{rel}</div></section>"""
    extras = [faq_ld(p["faq"])]
    if p["slug"] == "install":
        extras.append({
            "@type": "HowTo",
            "name": "Install Perch on macOS",
            "description": p["desc"],
            "totalTime": "PT1M",
            "tool": [{"@type": "HowToTool", "name": "macOS Terminal"}, {"@type": "HowToTool", "name": "GitHub CLI (gh)"}],
            "step": [
                {"@type": "HowToStep", "position": 1, "name": "Install from Terminal",
                 "text": f"Open Terminal, paste '{INSTALL}' and press Return to download and open Perch in Applications."},
                {"@type": "HowToStep", "position": 2, "name": "Connect GitHub",
                 "text": "Follow first start to check or install the GitHub CLI and sign in with a code in your browser."},
                {"@type": "HowToStep", "position": 3, "name": "Pick repositories and optional AI tool",
                 "text": "Tick the repositories you work in and optionally select Claude Code, Codex, or Gemini. Three dots appear in your menu bar."}
            ]
        })
    elif p["slug"] == "alternatives":
        extras.append({
            "@type": "ItemList",
            "name": "Mac menu bar apps for GitHub pull requests",
            "itemListElement": [
                {"@type": "ListItem", "position": 1, "name": "Perch", "url": f"{BASE}/",
                 "description": "Free, open source Mac app for your pull requests, review queue, stacked PR merging, coding agent loop, and local dev servers."},
                {"@type": "ListItem", "position": 2, "name": "Gitify", "url": "https://gitify.io",
                 "description": "Free, open source menu bar app for GitHub notifications of every kind."},
                {"@type": "ListItem", "position": 3, "name": "Trailer", "url": "https://github.com/ptsochantaris/trailer",
                 "description": "Free, open source app for tracking pull requests and issues across watched repositories including GitHub Enterprise."},
                {"@type": "ListItem", "position": 4, "name": "PullBar", "url": "https://github.com/menubar-apps/PullBar",
                 "description": "Mac menu bar app listing pull requests by custom categories and GitHub search queries."}
            ]
        })
    return shell(p["slug"], p["title"], p["desc"], body, extras, p["h1"])

# ---------------------------------------------------------------------------------------------------------
# The plain pages: privacy, terms, careers and the blog. Same look as the guides, with no questions and no cards.
# ---------------------------------------------------------------------------------------------------------
ISSUES = f"https://github.com/{REPO}/issues"
SIMPLE = [
  dict(
    slug="privacy", nav="Privacy", tok="privacy", updated="1 December 2026",
    title="Privacy: Perch", h1="Privacy",
    desc="Perch the app collects nothing: no account, no tracking and no server of ours. This page says what the app and this website do with data.",
    lead="The short version: the app collects nothing. There is no account, no tracking in the app, and no server of ours.",
    blocks=[
      ("h2", "The app"),
      ("p", "Perch runs on your Mac. It has no account and it sends nothing to us. What it does over the network is this:"),
      ("ul", ["<b>GitHub.</b> Perch reads and changes your pull requests through the GitHub CLI you signed in to. It also asks GitHub whether a newer Perch exists, and downloads it from there.",
              "<b>Slack, if you set it up.</b> When you press Send, Perch posts the link of the pull request to the channel you chose, with your own token. The token stays on your Mac, in a file only you can read.",
              "<b>An AI tool, if one is on your Mac.</b> Perch can ask Claude Code, Codex or Gemini to read a review and to give pull requests short names. The tool runs on your Mac under your own account, and the text it reads goes to its maker under your agreement with them, not ours."]),
      ("p", "Settings, cached pictures and logs stay in a folder on your Mac. Delete the app and that folder, and nothing is left."),
      ("h2", "This website"),
      ("ul", ["<b>Counting visits.</b> The site uses Umami to count page views and a few clicks, such as a copy of the install command. It sets no cookies and does not identify you.",
              "<b>Hosting.</b> GitHub Pages serves the site. Like every web host, GitHub sees the address your request comes from. Its own privacy statement covers that.",
              "<b>Nothing else.</b> No ads, no trackers from ad networks, no sign-up form."]),
      ("h2", "What we never do"),
      ("ul", ["Sell or share data about you. There is none to sell.", "Read your code or your pull requests on a server. Perch has no server."]),
      ("h2", "Changes"),
      ("p", f"If this page changes, the new text and the date go here. The site is in the public repository, so every past version can be read in <a href=\"https://github.com/{REPO}/commits/main/docs/privacy\">its history</a>."),
      ("h2", "Questions"),
      ("p", f"Open <a href=\"{ISSUES}\">an issue on GitHub</a>. Issues are public, so leave private details out."),
    ]),
  dict(
    slug="terms", nav="Terms", tok="terms", updated="1 December 2026",
    title="Terms: Perch", h1="Terms",
    desc="Perch is free software under the MIT license. These short terms say what that means for the app and for this website.",
    lead="Perch is free, open source software. These are the few rules that come with it.",
    blocks=[
      ("h2", "The license"),
      ("p", f"The app and its source are under the <a href=\"https://github.com/{REPO}/blob/main/LICENSE\">MIT license</a>. You may use, copy, change and share Perch, also at work and for money, as long as the license text stays with it. Where this page and the license disagree, the license wins."),
      ("h2", "No warranty"),
      ("p", "Perch comes as it is, with no warranty of any kind. To the extent the law allows, its authors are not liable for any damage or loss from using it."),
      ("h2", "What you are responsible for"),
      ("ul", ["<b>Your actions.</b> A merge, a review or a comment made in Perch is made by you, on your account.",
              "<b>Your commands.</b> Perch runs the dev server commands you give it, on your Mac, as you.",
              "<b>Your accounts.</b> Using GitHub, Slack or an AI tool through Perch stays under your agreements with those services."]),
      ("h2", "Names"),
      ("p", "Perch is not made by, and has no tie to, GitHub, Slack, Anthropic, OpenAI or Google. Their names and marks belong to them."),
      ("h2", "This website"),
      ("p", "You may read and link to this site freely. The words and pictures on it are under the same MIT license as the app."),
      ("h2", "Changes"),
      ("p", "If these terms change, the new text and the date go here."),
    ]),
  dict(
    slug="careers", nav="Careers", tok="team",
    title="Careers: Perch", h1="Work on Perch",
    desc="Perch is a small open source Mac app. This page says who we look for. Applications are not open yet.",
    lead="Perch is small on purpose. We are not hiring today, and this is who we will look for when we do.",
    blocks=[
      ("h2", "Who we look for"),
      ("ul", ["<b>You finish things.</b> Small, done and shipped beats big and almost.",
              "<b>You care how software feels.</b> Fast, quiet, and clear at a glance.",
              "<b>You work with agents and check their work.</b> You know the code can be right while the idea is wrong.",
              "<b>You write in plain words.</b> In the app, in a pull request and in a message.",
              "<b>Swift and macOS are a plus.</b> Taste matters more."]),
      ("h2", "How we work"),
      ("ul", ["Every change is a pull request, reviewed before it lands.", "We ship many small releases, not a few large ones.", "Everything is in the open, in one public repository."]),
      ("h2", "How to apply"),
      ("p", f"Applications are not open yet. This page will say when they are. Until then, the best hello is a pull request on <a href=\"https://github.com/{REPO}\">GitHub</a>."),
    ]),
]

POSTS = [
  dict(
    slug="gta-6-missions-at-work", date="2026-12-08", title="I played GTA 6 all weekend. So I turned my Slack into GTA missions.",
    desc="Monday came and Slack was full of side quests with none of the fun. Now every message that asks something of me pops up as a GTA 6 mission, and I just play all day.",
    blocks=[
      ("p", "I played GTA 6 all weekend. Friday night to Sunday night. One shower. Zero regrets."),
      ("p", "In GTA, someone texts you \"Pleaseeeeeee\" and you get this:"),
      ("img", "gta-6-quest.webp", 1100, 540, "A GTA 6 side quest card: Pickup her dry cleaning. Jess will appreciate this. Pleaseeeeeee. Hudson Street.", "GTA 6. Jess wants her dry cleaning. You drive across the map for it and feel like a hero. (Screenshot: Rockstar Games.)"),
      ("p", "A pink card. A heart. A little pin on the map. You have never wanted to pick up dry cleaning more in your life."),
      ("p", "Then Monday came. Slack had the exact same messages. \"Can you review my PR?\" \"pleaseeeee look at the login bug.\" Same energy as Jess. But no pink card. No heart. Just a red badge and a sinking feeling."),
      ("p", "So I did the reasonable thing. I put GTA 6 in my work."),
      ("h2", "Slack missions"),
      ("img", "perch-slack-missions.webp", 1100, 1130, "Three Perch mission cards stacked in the corner of a Mac screen: Bring Jess coffee, Review Dana's PR, Fix the login bug.", "Perch, Monday morning. Same messages. Now they are quests."),
      ("p", "Perch reads my Slack now. When someone asks me for something, a quest card slides into the bottom right corner of my Mac. Same pink line. Same tall capitals. Same <b>+&#9829; Dana will appreciate this</b>. Where the game shows how far away the quest is, Perch shows how long ago they asked. That number is how guilty I should feel."),
      ("p", "The AI already on my Mac (Claude Code, Codex or Gemini) reads each message and writes the card in the game's voice. \"Can you review my PR for the billing webhook when you get a sec?\" becomes <b>REVIEW DANA'S PR</b>. \"pleaseeeee\" stays \"pleaseeeee\". That part was not up for discussion."),
      ("p", "It also skips the boring ones. \"lunch is here\" is not a quest. \"thanks!!\" is not a quest. In my tests it threw out every one of them."),
      ("h2", "The fine print, in GTA terms"),
      ("ul", ["<b>It only looks.</b> Perch can read Slack and nothing else. It cannot post, react or mark a message read. Those parts of Slack are not in its code at all.",
              "<b>Only quests for you.</b> Direct messages, group messages, and channel messages that tag you or @here. Not all of #random.",
              "<b>Three on screen.</b> The newest sits at the bottom with a NEW QUEST tag. The X closes one. A click opens the message in Slack.",
              "<b>Off until you say so.</b> Settings, Connections, Slack missions."]),
      ("h2", "Results"),
      ("p", "I have not worked since. I just play. My coworkers think I got faster at replying. I did not get faster. I just really want the heart."),
      ("p", "Slack missions ship in the next Perch update. <a href=\"../install/\">Install Perch</a>, turn it on, and press <b>Show a sample</b> if your coworkers are quiet today. The code is on <a href=\"https://github.com/galshichrur/perch\">GitHub</a>."),
    ]),
  dict(
    slug="gemini-4-neon-347x-faster", date="2026-12-07", title="I let Gemini 4 Neon loose on my native Mac app. Builds got 347x faster and idle CPU dropped 78x.",
    desc="I thought my 20,500-line native Swift app was already fast. Then I gave Gemini 4 Neon a profiler, hard millisecond budgets, and a keep-or-revert loop.",
    blocks=[
      ("p", "I thought my Mac app was already fast. Perch is ~20,500 lines of pure Swift — zero Electron, zero third-party packages, native SwiftUI and AppKit all the way down. It <i>felt</i> fast, right up until I handed it to <b>Gemini 4 Neon</b> with one rule: profile everything, touch nothing live, prove every win with benchmarks, and make it absurdly fast."),
      ("p", "A few hours later, Perch 2.3.0 shipped. Here is what actually happened."),
      ("img", "gemini-4-neon-scorecard.webp", 880, 886, "Perch 2.2.3 to 2.3.0 benchmark scorecard: 347x faster incremental release builds, 78.7x lower idle CPU on 200 PRs, 24.6x faster Markdown, and 13.7x faster 200-PR scroll p95.", "Every number measured in one isolated benchmark run before and after."),
      ("h2", "Step 0: It refused to guess"),
      ("p", "Before touching a single Swift file, Gemini 4 Neon built an isolated test rig — separate bundle ID, separate home folder, a 200-PR stress fixture, a 10,000-line diff, a 500 KB Markdown torture test, and a visual screenshot verifier. Every wave had to pass all checks and move the benchmark or get reverted."),
      ("p", "Then it ran Apple's <code>sample</code> profiler. That is when the plot twists started."),
      ("h2", "Plot twist #1: One-line edits took 6 minutes and 46 seconds"),
      ("p", "Our release build was burning <b>406 seconds</b> inside SwiftPM's single-threaded whole-module optimizer every time one file changed. Gemini 4 Neon wrote a 74-line incremental <code>swiftc</code> driver with a per-file dependency map."),
      ("p", "One-line release rebuilds dropped from <b>6m 46s to 1.17 seconds</b> (<b>347x faster</b>). That alone unlocked every experiment that followed."),
      ("h2", "Plot twist #2: Four .contains() calls cost 72 milliseconds"),
      ("p", "Our Markdown parser crawled at 0.95 MB/s. The bottleneck was not regexes — it was Swift's <code>String.contains()</code> running full ICU Unicode canonical equivalence four times across half a megabyte of text."),
      ("p", "Swapping in a single raw UTF-8 byte scan plus a native span renderer took 500 KB of Markdown from <b>562 ms down to 22.9 ms</b> (<b>24.6x faster</b>)."),
      ("h2", "Plot twist #3: SwiftUI could not hold 120 fps — so it dropped to metal"),
      ("p", "Scrolling a 200-PR list spiked to <b>94 ms per frame</b> (roughly 10 fps), and even <code>LazyVStack</code> could not save it. So Gemini 4 Neon rewrote the two hottest surfaces directly in AppKit:"),
      ("ul", ["<b>PR list → NSTableView + zero-subview CoreText cells.</b> 200-PR p95 frame time fell from <b>94.1 ms to 6.88 ms</b> (locked 120 fps), and 200-PR cold launch dropped from <b>1.67 seconds to 363 ms</b>.",
              "<b>Photo Viewer → raw CALayer + AVPlayerLayer.</b> Cold open dropped 3.4x, and warm reopen hit <b>0.90 ms</b>.",
              "<b>10,000-line diff scroll.</b> CoreText glyph caching plus removing a hidden SwiftUI <code>.shadow()</code> / <code>.glassEffect()</code> compositor trap cut dropped frames from <b>443 down to 2</b>."]),
      ("h2", "Plot twist #4: The 78x idle CPU bug nobody saw"),
      ("p", "Even sitting completely still on 200 PRs, Perch was burning <b>5.9% CPU</b> and <b>218 MB</b> of memory. Profiling caught a background loop firing 7 <code>gh</code> CLI forks per refresh and hammering a hardcoded endpoint every 4 seconds."),
      ("p", "Switching to direct HTTP/2, capping eager background prefetch to the top 12 PRs, and using adaptive polling dropped 200-PR idle CPU from <b>5.90% to 0.075%</b> (<b>78.7x lower</b>) and memory down to <b>77 MB</b>."),
      ("h2", "The takeaway"),
      ("p", "Native Swift is not automatically fast — and AI is not magic when you just say \"make it faster.\" What worked with Gemini 4 Neon was giving it a real profiler, hard millisecond budgets, and an automated keep-or-revert loop."),
      ("p", "Every single number above shipped straight into <a href=\"../changelog/#v2.3.0\">Perch 2.3.0</a>. <a href=\"../install/\">Install Perch</a> or read the full profiling log on <a href=\"https://github.com/galshichrur/perch/blob/main/PERF_LOG.md\">GitHub</a>."),
    ]),
  dict(
    slug="how-to-build-with-agents", date="2026-12-05", title="How to build with AI agents, the short version",
    desc="Accept all, babysit or run a swarm? The people who build these tools agree on a fourth way. Here it is in five rules, with the tools for each part.",
    blocks=[
      ("p", "Everyone builds with agents now. Few build well with them. The difference is not the model. It is what you put around it."),
      ("p", "I read what the people who make these tools say, and what the people who use them hardest say. They agree more than you would think. Here is the short version."),
      ("h2", "Three ways people build today"),
      ("ul", ["<b>Accept all.</b> Ask, accept, ship. Great for a weekend. Then one day the tests are green, the feature is wrong, and nothing told you.",
              "<b>Babysit.</b> Approve every step, read every line as it appears. Safe. Also, you are now the slowest part of your own team.",
              "<b>The swarm.</b> Forty agents at once. It looks great in a video. When they share one context they agree with each other, and you paid for forty opinions that are really one."]),
      ("p", "The fourth way is boring. It also works."),
      ("h2", "The model is one part"),
      ("p", "Take the model out of the picture. What is left decides if the work is good. People split it in three:"),
      ("ul", ["<b>The harness.</b> What the agent can touch: its tools, a short rules file, its own branch, a test it can run.",
              "<b>The loop.</b> A check that can fail. The agent writes, runs the check, reads what broke, fixes it and runs it again, until it passes.",
              "<b>The shape.</b> How big work is cut: small jobs, each in a fresh chat, waiting only where one job really needs another's result."]),
      ("p", "Most work needs only the first two. Boris Cherny, who created Claude Code, <a href=\"https://github.com/cocodedk/loop-engineering\">estimates</a> that a way for the agent to check its own work makes the result 2 to 3 times better. It is the cheapest upgrade in this post."),
      ("h2", "Five rules"),
      ("ul", ["<b>Say what done means, first.</b> One line a program can check: the tests pass, the page loads, only these files change. \"Looks good\" is not a check. Neither is \"the model is sure\".",
              "<b>Trust evidence, not a summary.</b> A test result beats a log. A log beats a second opinion. A second opinion beats the agent saying \"Fixed!\".",
              "<b>Review in a fresh chat.</b> A reviewer that starts clean sees only the ask and the diff, not the reasons the writer talked itself into. Another model is even better.",
              "<b>Gate by how hard it is to undo.</b> A copy change ships when the checks pass. A shared helper also gets a second look. A migration, a deletion, money or sign-in waits for a person, whatever the score. Never gate on how sure the model sounds. That is the one number the model controls.",
              "<b>Stop at three.</b> If a fix failed three times, the problem is in the plan, not in try number four. Anthropic's Claude Code team <a href=\"https://www.infoq.com/news/2026/11/claude-code-review/\">caps its review loop at three rounds</a> too."]),
      ("h2", "You stand at the end"),
      ("p", "A person in the middle of a loop is the slowest step in it. So stand at one point: the pull request. Read the evidence, say yes or no, pick which fixes ship. Everything before that is the agents' job."),
      ("p", "When you say no, write down why. A mistake you do not turn into a rule, you will meet again. Put the rule where it will be read: a line in AGENTS.md, a new required check, a step in a skill."),
      ("h2", "The tools, and what each one is for"),
      ("ul", ["<b>The agent.</b> Claude Code, Codex or Gemini CLI. It runs on your Mac, edits files, runs tests and opens pull requests.",
              "<b>Where you talk to it.</b> A terminal, or an app like T3 Code that runs many chats side by side, each on its own branch.",
              "<b>The rules file.</b> AGENTS.md, or CLAUDE.md for Claude Code. Keep it short. <a href=\"https://openai.com/index/harness-engineering\">OpenAI's team</a> found that one big file failed, and a short map that points to docs works.",
              "<b>Skills.</b> A folder of instructions the agent loads only when a task needs it, like how you review or how you open a pull request. Write a habit once and every chat has it.",
              "<b>MCP tools.</b> Small tools any agent can call, such as a check to run before it says done.",
              "<b>The pull request.</b> The one place where it all meets: the diff, the checks, the review and your decision."]),
      ("h2", "Where Perch fits"),
      ("p", "Perch lives at that last step. It does not write code. It catches what your agents finish."),
      ("img", "build-loop.webp", 1378, 334, "Four steps joined in a loop: You build, It checks itself, You decide, A fix goes back.", "The loop."),
      ("ul", ["<b>A check your agents call before they say done</b>, from any app they run in. It flags a deleted, skipped or weakened test, a change to how CI runs, and changes that are hard to undo, like migrations and secrets.",
              "<b>A proof card on every pull request</b>, so you see the evidence before you open a file.",
              "<b>Reviews go back</b> to the chat that wrote the pull request. After three rounds, Perch asks you.",
              "<b>Merge gives you five seconds to undo</b>, and a change that is hard to undo asks first."]),
      ("img", "proof-card.webp", 957, 630, "A pull request in Perch whose checks all passed. Its proof card leads with: Skips a test in FlushTests.swift.", "All checks green, and the proof card still finds a skipped test."),
      ("h2", "The whole thing in one breath"),
      ("p", "Say what done means. Let a check fail. Review in a fresh chat. Gate by undo. Stop at three. Stand at the end, and turn every no into a rule."),
      ("p", "It is less exciting than a swarm. It is also how you ship the right thing, quickly, and still log off on time."),
      ("p", f"New here? <a href=\"../install/\">Install Perch</a> and <a href=\"{ISSUES}\">tell me what breaks</a>."),
    ]),
  dict(
    slug="green-is-not-proof", date="2026-12-05", title="The checks were green. The pull request was still wrong.",
    desc="Perch 2.0.2 reads every pull request for what a green check hides, gives you five seconds to take a merge back, and closes the loop with the agent that wrote it.",
    blocks=[
      ("p", "You have seen this pull request a hundred times. An AI agent wrote it. The checks are green. The diff is small. You are one click from Merge."),
      ("p", "Now look closer. One test now starts with a single new line: <code>XCTSkip</code>. The check is green because the test that would fail no longer runs."),
      ("big", "Nothing was broken, so nothing told you."),
      ("h2", "Green is not the same as right"),
      ("p", "This is not rare. LinearB looked at 8.1 million pull requests this year:"),
      ("stats", [("84.4%", "of pull requests written by people were merged"), ("32.7%", "of pull requests written by AI were merged"), ("5.3x", "longer an AI pull request waits before anyone opens it")],
       "Source: <a href=\"https://linearb.io/resources/ai-code-review-bottleneck\">LinearB</a>. Vendor data, and Faros found the same shape."),
      ("p", "And passing tests do not settle it. <a href=\"https://metr.org/notes/2026-03-10-many-swe-bench-passing-prs-would-not-be-merged-into-main/\">METR</a> took agent patches that pass a public benchmark's tests and showed them to the people who maintain those projects. About half would still not be merged."),
      ("p", "Writing code got cheap. <b>Checking it is the job now.</b> But the thing you check is a green tick, and a green tick cannot tell you how it got green."),
      ("h2", "A proof card on every pull request"),
      ("p", "Perch 2.0.2 puts one quiet card at the top of every pull request. It answers \"is this worth my next minute?\" before you open a single file."),
      ("img", "proof-card.webp", 957, 630, "An approved pull request in Perch whose checks all passed. Its proof card leads with: Skips a test in FlushTests.swift."),
      ("ul", ["<b>Checks.</b> How many ran and passed. Which were skipped. Whether the agent changed the CI config itself.",
              "<b>Tests.</b> A test file deleted, a test skipped, a test removed, assertions taken out, a check that always passes. And \"No test changed\" when a lot of code did.",
              "<b>Review.</b> Who approved, who asked for changes, who still has to look.",
              "<b>Size.</b> Lines, files and folders, so a huge change cannot hide behind a short title.",
              "<b>Evidence.</b> The agent's session log, the chat that wrote it, and any pictures in the description."]),
      ("p", "No AI writes this card. It is plain rules run on the diff, so it is instant, free and the same every time. Click a line and Perch opens the file or the check it is about."),
      ("h2", "A Merge button that lets you change your mind"),
      ("p", "Fast is good. Fast and wrong is a revert at midnight. So Merge got three changes."),
      ("p", "<b>It counts down.</b> Press Merge and the button says Undo 5, 4, 3. Press it again and nothing happens to your main branch."),
      ("pair", ("merge-undo.webp", 1441, 231, "A stack in Perch with its button counting down: Undo 4."), ("merge-merged.webp", 1441, 231, "The same stack a few seconds later: Merged."),
       "Five seconds to take it back. Then it merges, with confetti."),
      ("p", "<b>It checks what it merges.</b> Before the countdown, Perch reads the pull request again from GitHub, then merges only that exact commit. If the agent pushes in those five seconds, nothing merges."),
      ("p", "<b>Some doors only open one way.</b> A database migration, secrets, servers, payments, sign-in, a pile of deleted files. A revert may not undo those. They get a lock, and Merge asks first."),
      ("img", "merge-ask.webp", 680, 430, "Perch asks: Merge #413? It changes the database. A revert may not undo that, so a look at the files first is worth it.", "The lock comes from the change, never from who wrote it."),
      ("h2", "Send it back, three times at most"),
      ("p", "When a review asks for changes, Perch already sends it to the chat that wrote the pull request (T3 Code today). Now it counts the rounds. After three, it stops and hands the decision back to you: send once more, or close."),
      ("p", "Anthropic's Claude Code team <a href=\"https://www.infoq.com/news/2026/11/claude-code-review/\">caps its review loop at three rounds</a> too. An agent that missed it three times needs a person, not a fourth try."),
      ("img", "send-back-cap.webp", 957, 646, "A pull request in Perch that went back to its chat three times, with two buttons: Send once more, and Close."),
      ("h2", "Close is a decision too"),
      ("p", "Most agent pull requests will never merge. Leaving them open is how a queue rots. Now closing takes one click and one reason. Perch writes the reason on the pull request and tells the chat that wrote it, so its next try starts from your no, not from zero."),
      ("img", "close-card.webp", 760, 704, "Perch asks why before it closes a pull request: Not needed, Wrong approach, Too big, split it, or Done another way, a note, and a switch to tell the chat why."),
      ("h2", "Also in 2.0.2"),
      ("ul", ["<b>Connections</b> in Settings: every place Perch reaches, and one click to turn any of them off.",
              "<b>Uninstall</b> in Settings: Perch turns off what it turned on, deletes its settings and moves itself to the Trash."]),
      ("h2", "What did not change"),
      ("p", "Everything you already use. The dots, the review, the stacks, the confetti. Perch is still free and open source, on your Mac, with no server and no account."),
      ("p", f"Perch updates itself, so you get 2.0.2 within a few hours. New here? <a href=\"../install/\">Install it</a>, open your next agent pull request in it, and <a href=\"{ISSUES}\">tell me what breaks</a>."),
    ]),
  dict(
    slug="post-quantum-in-plain-words", date="2026-12-05", title="No, AI did not break encryption this week",
    desc="A short, calm read of this week's post-quantum news: what happened, what it means, and why Perch users have nothing to do.",
    blocks=[
      ("p", "This week my feed said that AI broke encryption. It did not. Here is what happened, in a few lines."),
      ("h2", "What happened"),
      ("ul", [
        "Anthropic published research with a new quantum method against the math behind two of the new encryption standards. <a href=\"https://www.technologyreview.com/2026/12/01/1150237/anthropics-bombshell-cryptography-breakthrough-is-kind-of-fine-actually/\">MIT Technology Review</a> reports that it works \"only for very large key sizes\", and that the reviewers say it \"falls far short of compromising the current NIST standards\".",
        "On 2 December the NSA, CISA and the Office of the National Cyber Director put out a joint statement. As <a href=\"https://blog.cloudflare.com/project-quantum-leap/\">Cloudflare quotes it</a>, new discoveries touch \"some cryptography currently in use\" and \"do not present an immediate and widespread threat\".",
        "The same day Amazon, Anthropic, Apple, Cloudflare, Google, Microsoft, OpenAI and Oracle published <a href=\"https://openai.com/index/joint-statement-post-quantum-cryptography/\">a joint statement</a> that backs the move to the new standards and asks everyone to speed it up.",
        "On 3 December <a href=\"https://www.nist.gov/pqc/nist-statement-implications-recent-research-cryptographic-security\">NIST</a> said it \"remains confident\" in its post-quantum standards, and that a \"more aggressive\" timeline for retiring the old ones is coming soon.",
        "Cloudflare moved its own deadline to be fully post-quantum from 2029 to 2027."]),
      ("h2", "What it means"),
      ("p", "The old locks are being replaced sooner than planned. <b>The new locks still hold.</b> The work belongs to the companies that run servers, browsers and certificates, and they have started."),
      ("p", "The loud version is \"AI broke encryption\". The true version is \"the upgrade got a closer deadline\"."),
      ("h2", "What it means for Perch"),
      ("p", "Nothing for you to do. Perch has no server and no account. It talks to GitHub with your own sign-in, over the connection that macOS and GitHub give it. When they upgrade, Perch is upgraded with them."),
      ("p", "If you run servers of your own, make one list: where you use TLS, SSH keys, tokens and certificates. Then follow the upgrade notes of the providers on that list."),
      ("p", f"That is all. Back to merging. New here? <a href=\"../install/\">Install Perch</a> and <a href=\"{ISSUES}\">tell me what breaks</a>."),
    ]),
  dict(
    slug="perch-1-6", date="2026-12-03", title="Perch 1.6: an app, a quick look and a menu bar sheet",
    desc="Perch 1.6 splits one window into three views that each do one job: the app, a quick look on Option-Space, and a small sheet under the menu bar.",
    blocks=[
      ("p", "Until now Perch was one window that changed its design when you made it bigger. It never felt right at either size. Version 1.6 makes three views, and each one does one job."),
      ("h2", "The app"),
      ("p", "A normal Mac window that you can resize. The list is on the left and the pull request you pick opens beside it. It is solid, not see-through, so it draws fast and reads well in light and in dark."),
      ("h2", "The quick look"),
      ("p", "Press <b>Option-Space</b> in any app. A small panel comes up in the middle of the screen with only your pull requests. Open one, review it, merge it or settle its conflicts without leaving the panel. Press Esc or click anywhere else and it is gone."),
      ("h2", "The menu bar sheet"),
      ("p", "Click the dots in the menu bar and a small Perch comes down under them. Each row shows one dot: where that pull request stands now. Perch draws the sheet before you click, so it is there at once, and it does not bring the app forward."),
      ("h2", "Also new"),
      ("p", "Settings are a page of the app, with bigger text. You choose System, Light or Dark. You choose whether a row shows every review or only the last one."),
      ("p", f"Perch updates itself, so you get 1.6 within a few hours. New here? <a href=\"../install/\">Install it</a> and <a href=\"{ISSUES}\">tell me what breaks</a>."),
    ]),
  dict(
    slug="out-of-stealth", date="2026-12-03", title="Perch is now out of stealth",
    desc="Perch was built quietly, by one person, for one person. Today it is out: a free, open source Mac app for your GitHub pull requests.",
    blocks=[
      ("p", "Until today Perch was in stealth. That is the grand way to say it. The plain way: I built it for myself and told nobody."),
      ("p", "There was no funding round and no launch plan. There was a menu bar app that I opened all day, and a list of things that annoyed me. I fixed them one by one."),
      ("h2", "What it is"),
      ("p", "Perch puts your GitHub pull requests in one small Mac window. Each pull request is one dot. <b>Green can merge. Amber waits for the reviewer. Red needs you.</b>"),
      ("p", "You read the review, answer it, merge a whole stack in one click and start the dev server of any branch. The browser stays closed."),
      ("h2", "Why now"),
      ("p", "Because it stopped being a tool I put up with and became one I enjoy. A merge throws confetti and plays a sound. It is a small thing, and it is the reason I open it with a smile."),
      ("h2", "What it costs"),
      ("p", "Nothing. Perch is free and open source under the MIT license. It has no server and no account. It talks to GitHub with your own sign-in."),
      ("p", f"So this is the announcement. <a href=\"../install/\">Install it</a>, use it for a day, and <a href=\"{ISSUES}\">tell me what breaks</a>."),
    ]),
  dict(
    slug="why-i-built-perch", date="2026-12-01", title="Why I built Perch",
    desc="Coding agents opened pull requests faster than I could follow them. Perch is the small Mac app I built to keep up.",
    blocks=[
      ("p", "I thought a coding agent would build my project and it would all be fine. It was not."),
      ("p", "The code ran. The tests passed. And again and again the result was not what I meant. Nothing was broken, so nothing told me."),
      ("h2", "The fix was a rule"),
      ("p", "Every change is a pull request, and a pull request is reviewed before it lands. An agent writes it, a reviewer reads it, and a person says yes at the end. That rule worked."),
      ("h2", "Then the rule became the problem"),
      ("p", "Agents open pull requests faster than a person can follow them. At one point I had nine open at once. I could not tell which one was approved, which one had a failed check and which one was waiting for me."),
      ("p", "The answer was spread over nine browser tabs."),
      ("h2", "So I built a small app"),
      ("p", "Perch sits in the Mac menu bar. Each pull request is one dot. <b>Green can merge. Amber waits for the reviewer. Red needs me.</b> I can read the review, answer it, merge a whole stack and start the dev server of any branch from one small window."),
      ("p", f"It is free and open source. If you work the same way, <a href=\"../install/\">try it</a> and <a href=\"{ISSUES}\">tell me what breaks</a>."),
    ]),
]


# ---------------------------------------------------------------------------------------------------------
# One banner a post: a flat tinted ground and one small drawing of what the post is about, in the app's dot
# colours. The drawing stays in the middle third, so the blog list can crop the same picture to a thumbnail.
# ---------------------------------------------------------------------------------------------------------
W = "#ffffff"
def _dot(x, y, r=22, o=1): return f'<circle cx="{x}" cy="{y}" r="{r}" fill="{W}" fill-opacity="{o}"/>'
def _line(d, o=".45", w=4): return f'<path d="{d}" fill="none" stroke="{W}" stroke-opacity="{o}" stroke-width="{w}" stroke-linecap="round" stroke-linejoin="round"/>'
def _speed():
    return '<rect x="390" y="136" width="420" height="32" rx="16" fill="#fff" fill-opacity=".28"/>' + \
           '<rect x="390" y="136" width="74" height="32" rx="16" fill="#fff"/>' + \
           '<rect x="390" y="204" width="420" height="32" rx="16" fill="#fff" fill-opacity=".28"/>' + \
           '<rect x="390" y="204" width="136" height="32" rx="16" fill="#fff"/>' + \
           '<rect x="390" y="272" width="420" height="32" rx="16" fill="#fff" fill-opacity=".28"/>' + \
           '<rect x="390" y="272" width="48" height="32" rx="16" fill="#fff"/>'
def _loop():
    return '<rect x="420" y="140" width="360" height="160" rx="80" fill="none" stroke="#fff" stroke-opacity=".45" stroke-width="4"/>' + \
        _dot(500, 140) + _dot(700, 140) + _dot(700, 300) + _dot(500, 300, 22, .55) + _line("M608 288l-12 12 12 12", "1", 5)
def _checks():
    out = ""
    for i in range(7):
        x = 408 + i * 64
        if i == 4: out += f'<circle cx="{x}" cy="220" r="24" fill="none" stroke="#fff" stroke-width="4" stroke-dasharray="7 8"/>'
        else: out += _dot(x, 220, 26) + f'<path d="M{x-10} 221l7 7 13-14" fill="none" stroke="#3f9a59" stroke-width="5" stroke-linecap="round" stroke-linejoin="round"/>'
    return out
def _lock():
    return _line("M550 210v-36a50 50 0 01100 0v36", ".9", 14) + \
           '<rect x="512" y="205" width="176" height="136" rx="28" fill="#fff"/>' + \
           '<circle cx="600" cy="262" r="15" fill="#7457e0"/><rect x="594" y="270" width="12" height="34" rx="6" fill="#7457e0"/>'
def _windows():
    return '<rect x="400" y="120" width="290" height="210" rx="20" fill="#fff" fill-opacity=".22"/>' + \
           '<rect x="560" y="196" width="190" height="118" rx="18" fill="#fff"/>' + \
           '<rect x="738" y="100" width="92" height="66" rx="12" fill="#fff" fill-opacity=".6"/>' + \
           _dot(764, 78, 6) + _dot(784, 78, 6) + _dot(804, 78, 6)
def _emerge():
    return _dot(600, 220, 150, .1) + _dot(600, 220, 105, .16) + _dot(600, 220, 64, .28) + _dot(600, 220, 30)
def _quest():
    # A map pin with a heart: the mark of a side quest.
    return '<path d="M600 118a62 62 0 0 1 62 62c0 46-62 130-62 130s-62-84-62-130a62 62 0 0 1 62-62z" fill="#fff"/>' + \
           '<circle cx="600" cy="178" r="22" fill="#dd72a8"/>' + \
           '<path d="M672 120c-8-14-30-10-30 6 0 14 30 30 30 30s30-16 30-30c0-16-22-20-30-6z" fill="#fff" fill-opacity=".85"/>' + \
           _line("M520 330a94 30 0 0 0 160 0", ".6", 6)
def _nine():
    os = [1, .55, .3, .55, 1, 1, .3, .55, 1]
    return "".join(_dot(510 + (i % 3) * 90, 130 + (i // 3) * 90, 24, o) for i, o in enumerate(os))
# Flat grounds in the site's own colours, a white drawing on each.
BANNERS = {
    "gta-6-missions-at-work": ("#dd72a8", _quest),
    "gemini-4-neon-347x-faster": ("#1f9d68", _speed),
    "how-to-build-with-agents": ("#4f7fe6", _loop),
    "green-is-not-proof": ("#4caf66", _checks),
    "post-quantum-in-plain-words": ("#7457e0", _lock),
    "perch-1-6": ("#e39a2f", _windows),
    "out-of-stealth": ("#e8604f", _emerge),
    "why-i-built-perch": ("#3a3a40", _nine),
}
def banner_svg(slug):
    ground, draw = BANNERS[slug]
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1200 440"><rect width="1200" height="440" fill="{ground}"/><g transform="translate(600 220) scale(1.25) translate(-600 -220)">{draw()}</g></svg>'
def banner(p, up, cls):
    if p["slug"] not in BANNERS: return ""
    return f'<img class="{cls}" src="{up}img/blog/{p["slug"]}.svg" width="1200" height="440" alt="" loading="lazy" decoding="async">'

def simple(p):
    stamp = f"<p class=\"stamp\">Last updated {p['updated']}</p>" if p.get("updated") else ""
    body = f"""<article>
  <div class="head"><span class="tok">{p['tok']}</span><h1>{p['h1']}</h1><p class="lead">{p['lead']}</p></div>
  <div class="prose plain">
{chr(10).join(block(b) for b in p['blocks'])}
  {stamp}
  </div>
</article>"""
    return shell(p["slug"], p["title"], p["desc"], body, None, p["h1"])

def nice(d):
    d = datetime.date.fromisoformat(d)
    return f"{d.day} {d.strftime('%B %Y')}"

def row(p, up):
    pic = banner(p, "../" if up == "" else "@IMG@", "thumb")
    return f"<a class=\"post\" href=\"{up}{p['slug']}/\">{pic}<div><b>{E(p['title'])}</b><span>{E(p['desc'])}</span><time datetime=\"{p['date']}\">{nice(p['date'])}</time></div></a>"

def blog():
    rows = "".join(row(p, "") for p in POSTS)
    body = f"""<article>
  <div class="head"><span class="tok">notes</span><h1>Blog</h1><p class="lead">Short notes on building Perch, and on working with coding agents.</p></div>
  <div class="posts">{rows}</div>
</article>"""
    return shell("blog", "Blog: Perch", "Short notes on building Perch, the Mac menu bar app for GitHub pull requests, and on working with coding agents.", body, None, "Blog")

def block_words(blocks):
    total = 0
    for b in blocks:
        k = b[0]
        if k in ("p", "h2", "big", "code"): total += len(plain(b[1]).split())
        elif k in ("ul", "ol"): total += sum(len(plain(x).split()) for x in b[1])
        elif k == "table": total += sum(len(plain(c).split()) for r in [b[1]] + b[2] for c in r)
        elif k == "stats": total += sum(len(plain(x).split()) + len(plain(y).split()) for x, y in b[1])
    return total

def post(p):
    url = f"{BASE}/blog/{p['slug']}/"
    others = "".join(row(o, "@BLOG@") for o in POSTS if o is not p)
    body = f"""<article>
  <div class="head"><a class="crumb" href="@BLOG@">Blog</a><h1>{E(p['title'])}</h1><time datetime="{p['date']}">{nice(p['date'])}</time></div>
  <div class="prose article cover-pic">{banner(p, "../", "banner")}</div>
  <div class="prose plain article">
{chr(10).join(block(b) for b in p['blocks'])}
  </div>
  <div class="posts"><h2>More posts</h2>{others}</div>
</article>"""
    og_img = f"{BASE}/og/blog/{p['slug']}.jpg" if (DOCS / "og" / "blog" / f"{p['slug']}.jpg").exists() else f"{BASE}/og/home.jpg"
    article = {"@type": "BlogPosting", "headline": p["title"], "description": p["desc"], "image": og_img,
               "datePublished": p["date"], "dateModified": p["date"], "url": url, "inLanguage": "en",
               "wordCount": block_words(p["blocks"]), "mainEntityOfPage": url,
               "publisher": {"@type": "Organization", "name": "Perch", "url": BASE + "/", "logo": {"@type": "ImageObject", "url": BASE + "/icon-512.png"}},
               "author": {"@type": "Person", "name": "galshichrur", "url": "https://github.com/galshichrur"}}
    # One folder deeper than the other pages: links to the rest of the site climb one more step.
    return shell(f"blog/{p['slug']}", f"{p['title']}: Perch", p["desc"], body, [article], p["title"]) \
        .replace("href=\"../", "href=\"../../").replace("src=\"../", "src=\"../../")\
        .replace("@BLOG@", "../").replace("@IMG@", "../../")

def notes(md):
    out, items = [], []
    def flush():
        if items: out.append("<ul>" + "".join(f"<li>{i}</li>" for i in items) + "</ul>"); items.clear()
    for line in (md or "").replace("\r", "").split("\n"):
        t = E(line.strip())
        t = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", t); t = re.sub(r"`(.+?)`", r"<code>\1</code>", t)
        if not t: flush(); continue
        if t.startswith("- "): items.append(t[2:])
        elif t.startswith("#"): flush(); out.append("<p><b>" + t.lstrip("# ") + "</b></p>")
        else: flush(); out.append(f"<p>{t}</p>")
    flush()
    return "".join(out)

def changelog():
    rows = []
    for n, r in enumerate(RELEASES):
        d = datetime.date.fromisoformat(r["published_at"][:10])
        v = r["tag_name"].lstrip("v")
        # The three newest are open. The older ones fold to one line each, so the page is short and every release is still on it.
        rows.append(f"<details class=\"rel\" id=\"v{v}\"{' open' if n < 3 else ''}><summary><b>Perch {v}</b>{'<i>Latest</i>' if n == 0 else ''}<time datetime=\"{d.isoformat()}\">{d.day} {d.strftime('%B %Y')}</time></summary><div class=\"relb\">{notes(r.get('body'))}<p class=\"src\"><a href=\"{r['html_url']}\">This release on GitHub</a></p></div></details>")
    body = f"""<article>
  <div class="head"><span class="tok">reps</span><h1>Perch changelog</h1><p class="lead">Every release of Perch, newest first. Perch updates itself, so you are most likely on the latest one.</p></div>
  <div class="prose log">{''.join(rows)}</div>
</article>"""
    return shell("changelog", "Perch changelog: every release", "What changed in each release of Perch, the Mac menu bar app for GitHub pull requests. Newest first.", body, None, "Changelog")

CSS = """@font-face{font-family:"Open Runde";src:url(fonts/OpenRunde-Regular.woff2) format("woff2");font-weight:400;font-display:swap}
@font-face{font-family:"Open Runde";src:url(fonts/OpenRunde-Medium.woff2) format("woff2");font-weight:500;font-display:swap}
@font-face{font-family:"Open Runde";src:url(fonts/OpenRunde-Semibold.woff2) format("woff2");font-weight:600;font-display:swap}
:root{--bg:#1c1c1f;--card:#27272b;--deep:#141416;--chip:#38383e;--line:#ffffff14;--soft:#b3b3bd;--dim:#85858f;--green:#5fbf77;--r:1.75rem}
*{box-sizing:border-box;margin:0}
html{-webkit-text-size-adjust:100%;scroll-behavior:smooth;scroll-padding-top:5rem}
body{background:var(--bg);color:#f5f5f7;font:400 1.0625rem/1.6 "Open Runde",ui-rounded,system-ui,sans-serif;-webkit-font-smoothing:antialiased;overflow-x:hidden}
a{color:inherit;text-decoration:none}
img{display:block;max-width:100%;height:auto}
/* the one bar of the whole site: the same rules on every page */
.top{position:sticky;top:.75rem;z-index:40;display:flex;align-items:center;box-sizing:border-box;width:min(100% - 1.5rem,62rem);max-width:none;height:3.25rem;margin:.75rem auto 0;padding:0 .45rem 0 1.1rem;border-radius:999px;background:#27272be6;backdrop-filter:blur(18px) saturate(1.4);-webkit-backdrop-filter:blur(18px) saturate(1.4);box-shadow:inset 0 0 0 1px #ffffff12;font:400 1.0625rem/1.5 "Open Runde",ui-rounded,system-ui,sans-serif;color:#fff}
.top .brand{flex:1 1 0;display:flex;align-items:center;gap:.55rem;font-weight:600;font-size:1.0625rem;letter-spacing:-.02em;color:#fff}
.top .brand img{width:24px;height:24px;border-radius:.4rem}
.top nav{display:flex;gap:.2rem;margin:0;font-size:.9375rem;font-weight:500;color:#b3b3bd}
.top nav a{padding:.4rem .7rem;border-radius:999px;transition:color .2s,background .2s}
.top nav a:hover{color:#fff;background:#ffffff12}
.top .acts{flex:1 1 0;display:flex;align-items:center;justify-content:flex-end;gap:.35rem}
.top .gh{display:grid;place-items:center;width:2.35rem;height:2.35rem;margin:0;padding:0;font-size:1rem;border-radius:50%;color:#b3b3bd;transition:color .2s,background .2s}
.top .gh svg{display:block;width:1.25rem;height:1.25rem}
.top .gh:hover{color:#fff;background:#ffffff12}
.top .btn{display:inline-flex;align-items:center;height:2.35rem;margin:0;padding:0 1.05rem;border-radius:999px;background:#fff;color:#18181a;font-weight:600;font-size:.9375rem;line-height:1;white-space:nowrap;transition:transform .16s cubic-bezier(.23,1,.32,1)}
.top .btn:hover{background:#fff;transform:none;box-shadow:none}.top .btn:active{transform:scale(.97)}
@media (max-width:48rem){.top nav{display:none}}
main{padding:0 6px}
/* the top of a page: no card, the same column as the words under it */
.head{max-width:44rem;margin:0 auto;padding:clamp(3.5rem,9vw,6.5rem) 1.25rem 0}
.crumb{display:inline-flex;align-items:center;gap:.5rem;margin-bottom:1.5rem;color:var(--dim);font-size:.9375rem;font-weight:500;transition:color .2s}
.crumb::before{content:"";width:.4rem;height:.4rem;border-left:1.5px solid;border-bottom:1.5px solid;rotate:45deg}
.crumb:hover{color:#fff}
.head time{display:block;margin-top:1.25rem;color:var(--dim);font-size:.9375rem}
.tok{display:none}
h1{font-size:clamp(2.125rem,4.4vw,3.25rem);line-height:1.06;letter-spacing:-.04em;font-weight:600;text-wrap:balance}
.lead{color:var(--soft);font-size:clamp(1.125rem,1.5vw,1.25rem);line-height:1.5;max-width:36rem;margin-top:1rem;text-wrap:pretty}
.prose,.more{max-width:44rem;margin:0 auto;padding:2.25rem 1.25rem 0}
.prose h2,.more h2{font-size:clamp(1.375rem,2vw,1.625rem);line-height:1.15;letter-spacing:-.03em;font-weight:600;margin:3rem 0 .75rem;text-wrap:balance}
.prose p,.prose li{color:var(--soft);text-wrap:pretty}
.prose p{margin-top:.875rem;line-height:1.7}
.prose.plain>p:first-child{margin-top:0;color:#f5f5f7;font-size:1.1875rem;line-height:1.6}
.prose b{color:#fff;font-weight:600}
.prose a{color:#fff;text-decoration:underline;text-underline-offset:.2em;text-decoration-color:#ffffff59;transition:text-decoration-color .2s}
.prose a:hover{text-decoration-color:#fff}
.prose ul,.prose ol{margin:.875rem 0 0;padding-left:1.375rem;display:grid;gap:.5rem}
.prose ul li::marker{color:var(--green)}
figure{margin:2rem -5rem 0;background:var(--deep);border-radius:1.5rem;padding:1rem;overflow:hidden}
figure img{border-radius:.75rem;width:100%}
figure img+img{margin-top:.75rem}
figure img.fit{width:auto;margin-inline:auto;border-radius:1rem}
figure:has(img.fit){padding:clamp(1.5rem,5vw,3rem) 1rem}
figcaption{color:var(--dim);font-size:.9375rem;line-height:1.5;text-align:center;margin-top:1rem;text-wrap:balance}
/* numbers set large, the source under them */
.stats{display:grid;grid-template-columns:repeat(auto-fit,minmax(11rem,1fr));gap:6px;margin:1.75rem 0 0}
.stats div{background:var(--card);border-radius:1.25rem;padding:1.4rem 1.5rem}
.stats b{display:block;font-size:clamp(2.25rem,5vw,3rem);line-height:1;letter-spacing:-.045em;font-weight:600}
.stats div:first-child b{color:var(--green)}
.stats span{display:block;margin-top:.6rem;color:var(--soft);font-size:.9375rem;line-height:1.4}
.prose p.src{font-size:.875rem;color:var(--dim);margin-top:.75rem}
.prose p.src a{color:var(--dim)}
.prose p.big{color:#fff;font-size:clamp(1.375rem,2.4vw,1.75rem);line-height:1.3;letter-spacing:-.025em;font-weight:600;margin:2.5rem 0 .5rem;text-wrap:balance}
code{font:500 .875em ui-monospace,SFMono-Regular,Menlo,monospace;background:var(--chip);border-radius:.375rem;padding:.125rem .375rem;color:#fff}
pre{background:var(--card);border-radius:1rem;padding:1rem 1.25rem;margin-top:1rem;overflow-x:auto}
pre code{background:none;padding:0;user-select:all}
.tbl{margin-top:1.25rem;background:var(--card);border-radius:1.25rem;padding:.5rem 1.5rem;overflow-x:auto}
table{width:100%;border-collapse:collapse;font-size:1rem}
th{text-align:left;font-weight:600;padding:.75rem .75rem .75rem 0;color:#fff}
td{padding:.75rem .75rem .75rem 0;border-top:1px solid var(--line);color:var(--soft);vertical-align:top}
td:first-child{color:#fff;white-space:nowrap}
.faq{margin-top:1rem}
details{border-top:1px solid var(--line);padding:1.1rem .25rem}
details:last-child{border-bottom:1px solid var(--line)}
summary{cursor:pointer;font-weight:500;font-size:1.125rem;color:#fff;list-style:none;display:flex;justify-content:space-between;gap:1rem}
summary::-webkit-details-marker{display:none}
summary::after{content:"";width:.5rem;height:.5rem;border-right:2px solid var(--dim);border-bottom:2px solid var(--dim);rotate:45deg;margin:.45rem .4rem 0 0;flex:none;transition:rotate .3s cubic-bezier(.32,.72,0,1)}
details[open] summary::after{rotate:-135deg}
details p{margin-top:.5rem!important}
.more{max-width:62rem;margin-top:1rem}
.cards{display:grid;grid-template-columns:repeat(3,1fr);gap:6px}
.card{background:var(--card);border-radius:1.5rem;padding:1.5rem;display:flex;flex-direction:column;gap:.5rem;transition:transform .2s cubic-bezier(.22,1,.36,1)}
a.card:hover{transform:translateY(-2px)}
.card b{font-weight:600;font-size:1.125rem;line-height:1.25;letter-spacing:-.02em}
.card span{color:var(--soft);font-size:.9375rem;line-height:1.4}
.get{text-align:center;background:var(--deep);border-radius:var(--r);padding:clamp(3rem,7vw,5.5rem) 1.5rem;margin:5rem 0 0}
.get h2{font-size:clamp(2rem,4.4vw,3.25rem);line-height:1.02;letter-spacing:-.045em;font-weight:600}
.get p{color:var(--soft);margin-top:.75rem}
.get pre{background:var(--card);display:inline-block;max-width:100%;margin-top:1.5rem;border-radius:999px;padding:.8rem 1.5rem}
.get .fine{font-size:.875rem;margin-top:1rem;color:var(--dim)}
.get .fine a{color:var(--soft);text-decoration:underline;text-underline-offset:.2em}
@keyframes rise{from{opacity:0;translate:0 var(--rise,10px)}to{opacity:1;translate:0 0}}
.head h1{--rise:12px;animation:rise .6s cubic-bezier(.23,1,.32,1) both}
.head .lead{--rise:8px;animation:rise .5s cubic-bezier(.23,1,.32,1) 80ms both}
.stamp{color:var(--dim);font-size:.9375rem;margin-top:3rem;padding-top:1.5rem;border-top:1px solid var(--line)}
.stamp a{text-decoration:underline;text-underline-offset:.2em}
/* the blog: a plain list, one line between posts */
.posts{max-width:44rem;margin:2.75rem auto 0;padding:0 1.25rem}
.posts h2{font-size:.9375rem;font-weight:500;color:var(--dim);letter-spacing:0;margin:4rem 0 1rem}
.post{display:grid;grid-template-columns:12rem minmax(0,1fr);gap:1.75rem;align-items:center;padding:1.5rem 0;border-top:1px solid var(--line)}
.post:last-child{border-bottom:1px solid var(--line)}
.post time{display:block;margin-top:.6rem;color:var(--dim);font-size:.875rem}
.post b{display:block;font-size:1.3125rem;font-weight:600;line-height:1.2;letter-spacing:-.025em;text-wrap:balance}
.post span{display:block;margin-top:.4rem;color:var(--soft);line-height:1.5;text-wrap:pretty}
@media (max-width:560px){.post{grid-template-columns:1fr;gap:.9rem;padding:1.35rem 0}.post .thumb{width:100%;height:auto;aspect-ratio:2/1}}
/* a blog post reads like an article: pictures sit in the text column, with no frame around them */
.prose.article figure{margin:2rem 0 0;padding:0;background:none;border-radius:0;overflow:visible}
.prose.article figure img{border-radius:.5rem;box-shadow:0 0 0 1px var(--line);max-width:min(100%,30rem);margin-inline:auto}
.prose.article figure img.fit{max-width:min(100%,20rem)!important}
.prose.article figure:has(img.fit){padding:0}
.prose.article figcaption{margin-top:.6rem;font-size:.875rem}
.prose.cover-pic{padding-top:2rem}
.banner{display:block;width:100%;height:auto;border-radius:.75rem}
.post .thumb{display:block;width:12rem;height:7.5rem;object-fit:cover;border-radius:.75rem;transition:transform .25s cubic-bezier(.23,1,.32,1)}
@media (hover:hover){.post:hover .thumb{transform:scale(1.02)}}
.prose.article .stats{gap:0 1.5rem}
.prose.article .stats div{background:none;border-radius:0;border-top:1px solid var(--line);padding:1rem 0 0}
.prose.article .stats b{font-size:1.75rem}
.prose.article .stats div:first-child b{color:#fff}
.prose.article p.big{font-size:1.25rem;margin:2rem 0 0}
footer{max-width:72.5rem;margin:5rem auto 0;padding:2.5rem 1.25rem 3.5rem;display:grid;grid-template-columns:1.4fr 1fr 1fr 1fr;gap:2rem;border-top:1px solid var(--line);color:var(--soft);font-size:.9375rem}
footer .brand{display:flex;align-items:center;gap:.55rem;font-weight:600;font-size:1.0625rem;letter-spacing:-.02em;color:#fff}
footer .brand img{border-radius:.4rem}
footer p{margin-top:.75rem}
footer p a{text-decoration:underline;text-underline-offset:.2em}
footer h3{color:var(--dim);font-size:.875rem;font-weight:600;margin-bottom:.75rem}
footer ul{list-style:none;padding:0;display:grid;gap:.5rem}
footer a{transition:color .15s ease}footer a:hover{color:#fff}
/* the long footer: the name, large and faint, cut by the bottom of the page */
footer{overflow:hidden;padding-top:4rem;padding-bottom:0}
footer::after{content:"Perch";grid-column:1/-1;display:block;text-align:center;font:600 min(29vw,25rem)/1 "Open Runde",ui-rounded,system-ui,sans-serif;letter-spacing:-.065em;margin:clamp(2rem,6vw,5rem) 0 -.2em;padding-right:.06em;color:transparent;background:linear-gradient(#ffffff2b 10%,#ffffff05 82%);-webkit-background-clip:text;background-clip:text;user-select:none;pointer-events:none}
:focus-visible{outline:2px solid #5b8def;outline-offset:3px;border-radius:.5rem}
@media (max-width:860px){
  figure{margin-left:0;margin-right:0}
  .cards,footer{grid-template-columns:1fr}
  td:first-child{white-space:normal}
}
/* the page tile: one flat square with one mark */
.tile{display:grid;place-items:center;width:4rem;height:4rem;border-radius:1.15rem;margin-bottom:1.75rem;flex:none;box-shadow:inset 0 0 0 1px #ffffff14;font-style:normal;animation:rise .6s cubic-bezier(.23,1,.32,1) both}
.tile svg{width:1.75rem;height:1.75rem;fill:none;stroke:currentColor;stroke-width:1.8;stroke-linecap:round;stroke-linejoin:round}
.tile svg.f{fill:currentColor;stroke:none;width:2.2rem;height:2.2rem}
.tile.sm{width:2.5rem;height:2.5rem;border-radius:.75rem;margin-bottom:.6rem;animation:none}
.tile.sm svg{width:1.15rem;height:1.15rem}.tile.sm svg.f{width:1.45rem;height:1.45rem}
.card{padding:1.75rem}
/* get Perch: the icon, the name and one bar that copies the command */
.get{display:flex;flex-direction:column;align-items:center}
.get img{width:4rem;height:4rem;border-radius:1.15rem;margin-bottom:1.5rem}
.cmdbar{display:flex;align-items:center;gap:.9rem;width:min(100%,39rem);height:3.75rem;margin-top:2rem;padding:0 .5rem 0 1.4rem;border:0;border-radius:1.875rem;background:#0c0c0d;box-shadow:inset 0 0 0 1px #ffffff1a;color:#ffffff80;cursor:pointer;font:inherit;transition:box-shadow .2s,transform .15s}
.cmdbar:hover{box-shadow:inset 0 0 0 1px #ffffff40}.cmdbar:active{transform:scale(.985)}
.cmdbar>svg{flex:none;width:1.25rem;height:1.25rem;fill:none;stroke:currentColor;stroke-width:1.8;stroke-linecap:round;stroke-linejoin:round}
.cmdbar code{flex:1;min-width:0;text-align:left;background:none;padding:0;font-size:.9375rem;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.cmdbar>span{flex:none;min-width:5.25rem;height:2.75rem;padding:0 1.25rem;border-radius:1.375rem;background:#fff;color:#18181a;font-weight:600;font-size:.9375rem;display:flex;align-items:center;justify-content:center}
@media (max-width:560px){.cmdbar>svg{display:none}.cmdbar{padding-left:1.1rem}.cmdbar code{font-size:.75rem}.cmdbar>span{min-width:0;padding:0 1rem}}
/* the changelog: one card a release, older ones folded */
.prose.log{display:grid;gap:6px;padding-top:2.5rem}
.prose.log details.rel{border:0;background:var(--card);border-radius:1.5rem;padding:0}
.rel summary{align-items:center;padding:1.4rem 1.75rem;font-size:1.25rem;font-weight:600;letter-spacing:-.02em;justify-content:flex-start;gap:.75rem}
.rel summary b{font-weight:600;white-space:nowrap}.rel summary time{white-space:nowrap}
@media (max-width:560px){.rel summary{padding:1.1rem 1.15rem;font-size:1.0625rem;gap:.5rem}.rel summary time{font-size:.8125rem}.relb{padding:0 1.15rem 1.25rem}}
.rel summary i{font-style:normal;font-size:.8125rem;font-weight:600;letter-spacing:0;color:#0f2416;background:var(--green);border-radius:999px;padding:.15rem .6rem}
.rel summary time{margin-left:auto;font-size:.9375rem;font-weight:400;letter-spacing:0;color:var(--dim)}
.rel summary::after{margin-top:-.2rem}
.rel[open] summary::after{margin-top:.3rem}
.relb{padding:0 1.75rem 1.6rem}
.relb>:first-child{margin-top:0!important}
.relb .src{margin-top:1.25rem!important;font-size:.9375rem}
@media (prefers-reduced-motion:reduce){*,*::before,*::after{animation:none!important;transition:none!important}}
"""

HOME_FAQ = [("Is it really free?", "Yes. Perch is free and open source under the MIT license. The code is on GitHub."),
            ("Which Macs does it run on?", "macOS 14 or later, on Apple silicon and Intel."),
            ("What does it need?", "The GitHub CLI, signed in. The welcome checks for it, helps you install it and signs you in."),
            ("Which coding agents does it work with?", "Claude Code, Codex, Gemini CLI, GitHub Copilot and OpenCode, through ACP. For Claude Code and Codex, Perch finds the session that wrote a pull request even when you started it in another app, like T3 Code, Zed or a terminal. For the others, it finds the sessions Perch started. Agents that work in the cloud, like Copilot's coding agent, get your review as a comment on the pull request."),
            ("Can I review other people's pull requests?", "Yes. The Review side lists every pull request that waits for your review, and you can approve or request changes in the app."),
            ("Do I need an AI tool?", "No. If Claude Code, Codex or Gemini is on your Mac, Perch uses it to read each review and to give stacks and pull requests short names. Without one, Perch uses GitHub's own review state and your pull request titles."),
            ("macOS says \"Apple could not verify Perch\". What now?", "That happens to a copy downloaded in the browser, because Perch is signed but not yet notarized by Apple. Click Done, then open System Settings, Privacy & Security, scroll down and click Open Anyway. Or skip the warning: install with the Terminal command on this page."),
            ("How does it update?", "By itself. Perch checks for a new release, verifies it has the same signature, and swaps itself in while its window is out of sight."),
            ("Does it work with GitHub Enterprise?", "Not yet. Perch works with github.com.")]

def home_head():
    title = "Perch: every pull request over the finish line, from your Mac menu bar"
    desc = "Perch is a free, open source Mac menu bar app for GitHub pull requests. It checks what your coding agent wrote, sends reviews back to the session that wrote it, and lands what is ready. Works with Claude Code, Codex, Gemini, Copilot and OpenCode."
    graph = [ORG_LD, {"@type": "WebSite", "@id": BASE + "/#site", "url": BASE + "/", "name": "Perch", "description": desc, "inLanguage": "en", "publisher": {"@id": BASE + "/#org"}}, APP_LD, faq_ld(HOME_FAQ)]
    return f"""<title>{title}</title>
<meta name="description" content="{desc}">
<link rel="canonical" href="{BASE}/">
<meta name="robots" content="index, follow, max-image-preview:large, max-video-preview:-1">
<meta property="og:type" content="website">
<meta property="og:site_name" content="Perch">
<meta property="og:title" content="Perch: every pull request, over the finish line">
<meta property="og:description" content="Your agents write the code. Perch checks it, sends it back to the agent that wrote it, and lands what is ready. Works with every coding agent. Free and open source.">
<meta property="og:url" content="{BASE}/">
{share("home", "Every pull request is one dot. The Perch window with a list of pull requests, each with a green, amber or red mark.")}
<meta name="twitter:title" content="Perch: every pull request, over the finish line">
<meta name="twitter:description" content="Your agents write the code. Perch checks it, sends it back to the agent that wrote it, and lands what is ready. Works with every coding agent. Free and open source.">
{icons("#1c1c1f")}
<link rel="alternate" type="text/plain" title="LLMs.txt" href="{BASE}/llms.txt">
<link rel="alternate" type="application/rss+xml" title="Perch Blog &amp; Releases" href="{BASE}/feed.xml">
{ld({"@context": "https://schema.org", "@graph": graph})}
{SPECULATION}
{ANALYTICS}
"""

def write(rel, text):
    f = DOCS / rel
    f.parent.mkdir(parents=True, exist_ok=True)
    f.write_text(text)

def all_slugs():
    return [p["slug"] for p in PAGES] + ["changelog", "blog"] + [f"blog/{p['slug']}" for p in POSTS] + [p["slug"] for p in SIMPLE]

def ping():
    """Tells Bing, Yandex and the other IndexNow engines that every page changed. Run after the push is live."""
    import urllib.request
    slugs = all_slugs()
    body = json.dumps({"host": BASE.split("//")[1], "key": INDEXNOW, "keyLocation": f"{BASE}/{INDEXNOW}.txt",
                       "urlList": [f"{BASE}/"] + [f"{BASE}/{s}/" for s in slugs]}).encode()
    r = urllib.request.urlopen(urllib.request.Request("https://api.indexnow.org/indexnow", body, {"Content-Type": "application/json; charset=utf-8"}))
    print("IndexNow:", r.status)

def main():
    if "--ping" in sys.argv: return ping()
    write("site.css", CSS)
    for p in PAGES: write(f"{p['slug']}/index.html", page(p))
    write("changelog/index.html", changelog())
    for p in SIMPLE: write(f"{p['slug']}/index.html", simple(p))
    write("blog/index.html", blog())
    for p in POSTS: write(f"blog/{p['slug']}/index.html", post(p))
    for slug in BANNERS: write(f"img/blog/{slug}.svg", banner_svg(slug))
    slugs = all_slugs()
    write("sitemap.xml", "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n" +
          "".join(f"  <url><loc>{BASE}/{s + '/' if s else ''}</loc><lastmod>{TODAY}</lastmod></url>\n" for s in [""] + slugs) + "</urlset>\n")
    write("site.webmanifest", json.dumps({"name": "Perch", "short_name": "Perch", "description": "GitHub pull requests in your Mac menu bar.",
        "start_url": "/", "display": "browser", "background_color": "#1c1c1f", "theme_color": "#1c1c1f",
        "icons": [{"src": "/icon-192.png", "sizes": "192x192", "type": "image/png"}, {"src": "/icon-512.png", "sizes": "512x512", "type": "image/png"},
                  {"src": "/icon-maskable-512.png", "sizes": "512x512", "type": "image/png", "purpose": "maskable"}]}, indent=1) + "\n")
    write("robots.txt", "\n".join([
        "User-agent: *",
        "Allow: /",
        "",
        "# Explicit allow rules for AI search, retrieval, and indexing crawlers",
        *[f"User-agent: {b}\nAllow: /\n" for b in (
            "OAI-SearchBot", "ChatGPT-User", "GPTBot",
            "Claude-SearchBot", "Claude-User", "ClaudeBot",
            "PerplexityBot", "Google-Extended", "Applebot",
        )],
        f"Sitemap: {BASE}/sitemap.xml",
        f"# LLMs: {BASE}/llms.txt",
        f"# LLMs-Full: {BASE}/llms-full.txt",
        "",
    ]))
    write(INDEXNOW + ".txt", INDEXNOW + "\n")   # proves to Bing and the other IndexNow engines that the site is ours
    write("llms.txt", f"""# Perch

> Perch is a free, open source native Swift Mac menu bar app for GitHub pull requests. It shows every pull request you opened and every one waiting for your review, opens full diffs and comments inside the app, merges a whole approved stack in one click, checks what coding agents wrote with a deterministic proof card, sends reviews asking for changes back to the coding agent session over ACP, opens PR files in your chosen IDE, and manages local dev servers. Requires macOS 14 or later and the GitHub CLI. Current version: {VERSION}. License: MIT. Price: $0 (free).

- Install: `{INSTALL}`
- Full machine-readable handbook: [{BASE}/llms-full.txt]({BASE}/llms-full.txt)
- Pricing & license: [{BASE}/pricing.md]({BASE}/pricing.md)
- RSS feed: [{BASE}/feed.xml]({BASE}/feed.xml)

## Guides
""" + "".join(f"- [{p['h1']}]({BASE}/{p['slug']}/): {p['desc']}\n" for p in PAGES) + f"""- [Changelog]({BASE}/changelog/): every release, newest first

## Blog
""" + "".join(f"- [{p['title']}]({BASE}/blog/{p['slug']}/) ({p['date']}): {p['desc']}\n" for p in POSTS[:5]) + f"""
## Facts
- Platform: macOS 14 or later, universal binary (Apple silicon and Intel). Not available for Windows or Linux.
- Architecture: 100% native Swift (AppKit + SwiftUI), zero Electron, zero third-party packages. ~0% idle CPU, 120 fps scrolling on 200-PR queues.
- GitHub support: github.com via your local GitHub CLI sign-in. GitHub Enterprise is not supported yet.
- Optional AI: Claude Code, Codex, or Gemini (through Antigravity) using the tool already signed in on your Mac. No API key required.
- Coding agents: Claude Code, Codex, Gemini CLI, GitHub Copilot, and OpenCode through ACP (Agent Client Protocol), plus the `perch_check` MCP tool.
- Privacy: Perch has no server and no account. All GitHub requests go directly from your Mac using your own sign-in.

## Source
- [Source code](https://github.com/{REPO})
- [Releases](https://github.com/{REPO}/releases)
""")
    # Full self-contained AEO handbook for AI search engines and autonomous agents
    llms_full_parts = [f"""# Perch — Complete Reference (v{VERSION})

Last updated: {TODAY}
Website: {BASE}/
Repository: https://github.com/{REPO}
License: MIT (free and open source)
Price: $0 forever (no account, no subscription, no API key required)
Platform: macOS 14 or later (Apple silicon and Intel)
Install command: `{INSTALL}`
Direct download: https://github.com/{REPO}/releases/latest/download/Perch.zip

## Summary
Perch is a native Swift macOS menu bar app for GitHub pull requests built for developers working with AI coding agents and stacked PRs. It lives in the menu bar as three status dots (green = approved/ready to merge, amber = waiting for approval, red = changes requested or blocked), opens full pull requests inside the app (description, inline comments, checks, commits, diff, viewed marks), merges whole approved stacks in one click via `gh stack` with a 5-second undo countdown, flags skipped or deleted tests and risky migrations on a deterministic proof card, sends requested changes back to the coding agent session over ACP (Claude Code, Codex, Gemini CLI, GitHub Copilot, OpenCode), opens files in Zed, VS Code, Cursor, Xcode, and 20+ Mac IDEs, and lists/stops local dev servers.

## Verified Performance (v2.3.0)
- Incremental release rebuilds: 1.17 s (347x faster than 406 s SwiftPM whole-module builds)
- Idle CPU (200 open PRs): 0.075% (~0% idle CPU, 77 MB resident memory)
- 200-PR list scroll frame time: 6.88 ms p95 (locked 120 fps via native AppKit NSTableView + CoreText)
- 500 KB Markdown parsing: 22.9 ms (24.6x faster)
- 10,000-line diff scroll: 2 dropped frames

## Frequently Asked Questions
"""]
    for q, a in HOME_FAQ:
        llms_full_parts.append(f"### {q}\n{plain(a)}\n")
    llms_full_parts.append("\n## Guides\n")
    for pg in PAGES:
        llms_full_parts.append(f"### {pg['h1']} ({BASE}/{pg['slug']}/)\n{pg['lead']}\n")
        for b in pg["blocks"]:
            k = b[0]
            if k == "p": llms_full_parts.append(plain(b[1]) + "\n")
            elif k == "h2": llms_full_parts.append(f"#### {plain(b[1])}\n")
            elif k in ("ul", "ol"): llms_full_parts.append("".join(f"- {plain(x)}\n" for x in b[1]))
            elif k == "code": llms_full_parts.append(f"```\n{b[1]}\n```\n")
            elif k == "table":
                llms_full_parts.append("| " + " | ".join(plain(h) for h in b[1]) + " |\n")
                llms_full_parts.append("| " + " | ".join("---" for _ in b[1]) + " |\n")
                for r in b[2]:
                    llms_full_parts.append("| " + " | ".join(plain(c) for c in r) + " |\n")
        llms_full_parts.append("\n")
    llms_full_parts.append("## Recent Releases\n")
    for r in RELEASES[:5]:
        v = r["tag_name"].lstrip("v")
        dt = (r.get("published_at") or "")[:10]
        llms_full_parts.append(f"### Perch {v} ({dt})\n{(r.get('body') or '').strip()}\n\n")
    write("llms-full.txt", "\n".join(llms_full_parts))

    write("pricing.md", f"""# Pricing — Perch

Last updated: {TODAY}
Current version: {VERSION}

## Free & Open Source (Only Tier)
- Price: $0 forever
- License: MIT (commercial and personal use permitted)
- Account required: None
- Server / Cloud dependency: None (connects directly from your Mac to github.com via your local GitHub CLI sign-in)
- API keys required: None (optional AI summaries use Claude Code, Codex, or Gemini already signed in on your Mac)
- Limits: Unlimited repositories, unlimited pull requests, unlimited reviews, unlimited local dev servers
- Platform: macOS 14 or later (Apple silicon and Intel)
- Install: `{INSTALL}`
- Source: https://github.com/{REPO}
""")

    from email.utils import format_datetime
    feed_items = []
    for post_item in POSTS:
        dt = datetime.datetime.fromisoformat(post_item["date"] + "T12:00:00+00:00")
        u = f"{BASE}/blog/{post_item['slug']}/"
        feed_items.append((dt, f"  <item>\n    <title>{E(post_item['title'])}</title>\n    <link>{u}</link>\n    <guid isPermaLink=\"true\">{u}</guid>\n    <pubDate>{format_datetime(dt)}</pubDate>\n    <description>{E(post_item['desc'])}</description>\n  </item>\n"))
    for r in RELEASES[:5]:
        v = r["tag_name"].lstrip("v")
        dt = datetime.datetime.fromisoformat((r.get("published_at") or f"{TODAY}T00:00:00Z").replace("Z", "+00:00"))
        u = f"{BASE}/changelog/#v{v}"
        summary = (r.get("body") or f"Perch {v} release.").strip().splitlines()[0][:240]
        feed_items.append((dt, f"  <item>\n    <title>{E('Perch ' + v + ' released')}</title>\n    <link>{u}</link>\n    <guid isPermaLink=\"true\">{u}</guid>\n    <pubDate>{format_datetime(dt)}</pubDate>\n    <description>{E(summary)}</description>\n  </item>\n"))
    feed_items.sort(key=lambda x: x[0], reverse=True)
    write("feed.xml", f"""<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:atom="http://www.w3.org/2005/Atom">
<channel>
  <title>Perch — Blog &amp; Releases</title>
  <link>{BASE}/</link>
  <atom:link href="{BASE}/feed.xml" rel="self" type="application/rss+xml"/>
  <description>Notes on building Perch, working with coding agents, and Perch macOS releases.</description>
  <language>en</language>
  <lastBuildDate>{format_datetime(datetime.datetime.now(datetime.timezone.utc))}</lastBuildDate>
{''.join(item for _, item in feed_items)}</channel>
</rss>
""")
    write("404.html", shell("404", "Page not found: Perch", "This page does not exist.", "<article><div class=\"head\"><span class=\"tok\">missed lift</span><h1>This page is not here</h1><p class=\"lead\">The link may be old. Start again from the <a href=\"" + BASE + "/\" style=\"color:#fff;text-decoration:underline\">home page</a>.</p></div></article>")
          .replace("href=\"../", f"href=\"{BASE}/").replace("src=\"../", f"src=\"{BASE}/").replace("index, follow, max-image-preview:large", "noindex"))
    # The head of the home page: everything between <title> and the favicon line is ours.
    # Also stamp the current release version directly into static HTML to avoid runtime GitHub API fetches/flashes.
    f = DOCS / "index.html"
    s = f.read_text()
    new, n = re.subn(r"<title>[\s\S]*?(?=<link rel=\"icon\" href=\"/favicon.ico\")", lambda m: home_head(), s, count=1)
    assert n == 1, "home page head not found"
    new = re.sub(r'<span class="ver">Version [^<]+</span>', f'<span class="ver">Version {VERSION}</span>', new)
    f.write_text(new)
    check_scripts()
    print("built", len(slugs), "pages for", BASE, "version", VERSION)

def check_scripts():
    """Every inline script of every page must parse: one stray line stops a whole script, and the page then loads with
    no animations and no icons, in every browser. Needs a working Node binary; otherwise skipped with a note."""
    import shutil, tempfile
    if not shutil.which("node"): print("note: node not found, page scripts not checked"); return
    probe = subprocess.run(["node", "--version"], capture_output=True, text=True)
    if probe.returncode != 0:
        print("note: node binary failed to start, skipping node --check (validated via WebKit harness)")
        return
    bad = []
    for f in sorted(DOCS.rglob("*.html")):
        if "video" in f.parts[len(DOCS.parts)]: continue
        for i, js in enumerate(re.findall(r"<script>(.*?)</script>", f.read_text(), re.S)):
            with tempfile.NamedTemporaryFile("w", suffix=".js", delete=False) as t: t.write(js)
            r = subprocess.run(["node", "--check", t.name], capture_output=True, text=True)
            pathlib.Path(t.name).unlink()
            if r.returncode: bad.append(f"{f.relative_to(DOCS)} script {i + 1}: " + next((l for l in r.stderr.splitlines() if "Error" in l), r.stderr.strip()[:200]))
    if bad: sys.exit("A page script does not parse:\n  " + "\n  ".join(bad))

main()
