<p align="center"><img src="docs/img/icon-128.png" width="96" alt="Perch"></p>
<h1 align="center">Perch</h1>
<p align="center">Your pull requests and local dev servers in one quiet Mac window.<br>
<a href="https://perchgit.com">Website</a> · <a href="https://github.com/galshichrur/perch/releases/latest/download/Perch.zip">Download for Mac</a></p>

<p align="center"><img src="docs/img/app.webp" width="560" alt="The Perch window"></p>

## Install

```sh
curl -fsSL https://perchgit.com/install.sh | sh
```

Paste that in Terminal. It downloads Perch, puts it in Applications and opens it.

You can also download [Perch.zip](https://github.com/galshichrur/perch/releases/latest/download/Perch.zip). macOS stops a downloaded copy with "Apple could not verify Perch", because Perch is not yet notarized by Apple. If you see that, click Done, open System Settings, go to Privacy & Security, scroll down and click Open Anyway.

Free and open source. macOS 14 or later, Apple silicon and Intel. The first start walks you through the setup in about a minute.

## What it does

- **Every pull request is a dot.** Green is approved, amber needs only the reviewer's yes, red is not ready. Stacks are shown in order and related PRs in named groups.
- **Read a PR without opening GitHub.** A click opens it in the window: description, comments, reviews, checks, commits and the diff. Pages are read ahead, so they open at once.
- **Pull request links open in Perch.** Off by default. Turn it on in Settings, and a link to one of your pull requests, from Slack or anywhere on your Mac, opens in Perch. Every other link goes on to your browser.
- **Review in the app.** Every pull request that waits for your review, in one list. Comment on a line, approve or ask for changes without the browser.
- **One click.** Merge a pull request or a whole approved stack, send a PR to Slack for review, or open a file in your editor.
- **News on your screen.** When a reviewer approves or asks for changes, a small pill tells you, whatever app you are in.
- **Local runs.** Start a project in several ways, pick a branch, and see every dev server that runs on your Mac, whoever started it.
- **Light.** A native app. It uses no CPU while idle and stops polling when its window is hidden.

## What it needs

- [GitHub CLI](https://cli.github.com), signed in. The welcome screen helps with both.
- Optional: [Claude Code](https://claude.com/claude-code), Codex or Gemini, whichever is signed in on your Mac. With one of them, Perch reads each review to decide between amber and red, and gives stacks and PRs short names. Without one, Perch uses GitHub's own review state.
- Optional: a Slack token, to send links as you. Settings shows how to get one.
- Optional: [T3 Code](https://t3.codes). If you write your pull requests with agents there, Perch shows a chat button on each pull request and opens the chat that made it. It reads T3 Code's records on your Mac and changes nothing.

## Your data

Everything stays on your Mac. Perch talks to GitHub with your own sign-in and to nothing else.

| What | Where |
|---|---|
| Settings | The app's preferences (`dev.perch.Perch`) |
| Saved pages, pictures and run logs | `~/Library/Application Support/Perch` |
| Open at login | `~/Library/LaunchAgents/dev.perch.Perch.plist` |

## Build it yourself

You need the Xcode Command Line Tools (`xcode-select --install`). Xcode itself is not needed.

```sh
git clone https://github.com/galshichrur/perch.git
cd perch
./build.sh            # makes dist/Perch.app and dist/Perch.zip
./build.sh install    # also puts it in ~/Applications and starts it
```

To try it with made-up data and nothing connected:

```sh
dist/Perch.app/Contents/MacOS/Perch --demo
```

## How the code is laid out

Perch is written in Swift with SwiftUI and AppKit, as one Swift package with no dependencies.

| File | What is in it |
|---|---|
| `Sources/Perch/PRModel.swift` | Reading pull requests, their state, grouping, merging, Slack |
| `Sources/Perch/PRViews.swift` | The list: rows, review dots, group cards |
| `Sources/Perch/GitHub.swift` | Reading whole PR pages ahead of time and keeping them |
| `Sources/Perch/Detail.swift` | The PR page: conversation, commits, checks, files |
| `Sources/Perch/Markdown.swift` | Drawing GitHub's Markdown without a web view |
| `Sources/Perch/RunModel.swift`, `RunViews.swift`, `Scan.swift` | Local runs and finding dev servers |
| `Sources/Perch/Onboarding.swift`, `Setup.swift` | The welcome and Settings |
| `Sources/Perch/Herald.swift`, `Viewer.swift` | News on the screen, and the picture and video viewer |
| `Sources/Perch/T3.swift` | The link to T3 Code chats |
| `Sources/Perch/Updater.swift` | Updating itself from the latest release |
| `docs/` | The website |

## Contributing

Issues and pull requests are welcome. Keep changes small, and say in the PR what you checked and how.

## License

[MIT](LICENSE). Made by [galshichrur](https://github.com/galshichrur).
