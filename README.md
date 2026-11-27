<p align="center">
  <img src="docs/assets/readrss-icon.png" width="128" height="128" alt="Readrss icon">
</p>

# Readrss

A native, open-source, local-first, BYOK macOS reading app for RSS, web articles, and video.

**[简体中文说明](README.zh-CN.md)**

<p align="center">
  <img src="docs/assets/readrss-reading.png" alt="Readrss in the three-pane reading view, with the Today list and an article open">
</p>

## Download

A prebuilt disk image is available in the [v0.1.0 release](https://github.com/lykbb/readrss/releases/tag/v0.1.0). Download `Readrss-0.1.0.dmg`, open it, and drag **Readrss** into Applications.

The app is a universal binary (Apple Silicon and Intel) for **macOS 15** or later. The in-app display name is 「阅读器」.

This first package is **not Developer ID signed or notarized**. There was no signing certificate on the machine that built it, so the app has only an ad-hoc signature. macOS Gatekeeper will likely warn that the app cannot be checked for malware. That does not mean the download is signed by Apple.

To open it:

1. Drag Readrss to Applications (or another folder you prefer).
2. In Finder, Control-click (or right-click) the app, choose **Open**, and confirm.
3. If macOS still refuses, clear the quarantine flag in Terminal, then use **Open** again:

```bash
xattr -cr /Applications/Readrss.app
```

You can also [build from source](#build-from-source) if you would rather compile it yourself.

## What it is

Readrss is a personal reading app for the Mac. It keeps your library on the machine in front of you, uses a system-native three-pane layout, and does not require an account. You can subscribe to RSS, Atom, and JSON feeds, import an OPML file, read cleaned article text or the original webpage in the same pane, and import YouTube or Bilibili links for in-app playback.

Ordinary reading works without configuring a model. When you want help with video captions, you can bring your own OpenAI-compatible API key; it is stored in the Keychain.

The Xcode target and bundle identifier remain `Reader` and `dev.local.Reader`.

## Why it exists

The product brief in [`docs/PRD.md`](docs/PRD.md) and the collaboration notes in [`AGENTS.md`](AGENTS.md) describe Readrss as a local-first, user-configured-model, open-source personal reading and knowledge tool. It is meant for people who already use a feed reader and want reading — and, later, notes — to stay on their own computer: a fast app that feels like a system utility, with data that remains under the user’s control, rather than another content account.

The longer aim, recorded in the same documents, is to bring feeds, web articles, video, and (later) other materials into one native place for gathering, close reading, optional model-assisted understanding, and keeping what you have read.

## How it differs

These are capabilities that already exist in the app, not a roadmap:

- **Native, not a shell.** Built with Swift, SwiftUI, and AppKit. It is not an Electron, Tauri, or web-wrapped UI.
- **Local first.** Subscriptions, articles, videos, and captions are stored in a local SQLite library. There is no forced sign-up, telemetry, or advertising. A model is optional.
- **Typography for long-form reading.** Interface chrome uses system fonts; the reading pane has its own type system. The default theme is a sans-serif body with PingFang SC for Chinese; a serif theme uses Charter with Songti. Size, line height, and related reading settings are adjustable, and the article header can show the source’s mark.
- **A desktop-native layout.** A three-pane window with Finder-like continuous split dragging, a compact mini icon sidebar, and smart lists such as Today, Unread, and Starred.
- **In-pane original webpage.** Click the article title to open the original page in the reading pane, then return to the extracted article. The menu can still open the page in an external browser.
- **Feed and folder management.** Add a feed (including by pasting a site URL and attempting discovery), organize folders, drag to reorder, and import OPML. List rows can switch between compact and excerpt modes without refetching.
- **Video study layouts.** Import a YouTube or Bilibili link and play it with the official embedded player. Choose a centered reading layout, a side-by-side close-reading layout, or a focus mode that hides the surrounding chrome while you watch.
- **YouTube caption close-reading (Phase 1).** Beneath the player, cues keep their timestamps: you can import SRT or VTT, search and copy text, click a line to seek, and optionally translate through a BYOK OpenAI-compatible endpoint. Automatic retrieval of YouTube captions is best-effort and often unavailable, because YouTube restricts unofficial caption access; the app does not spoof player checks or bundle a downloader. Manual import remains the reliable path. Bilibili captions are import-only at this stage. Channel subscriptions and X / Twitter support are not built yet.

## Requirements

- To run the prebuilt app: a Mac with **macOS 15** or later (Apple Silicon or Intel)
- To build from source: **Xcode** (developed with Xcode 26.6 and Swift 6.3.3)

## Build from source

Open `Reader.xcodeproj` in Xcode, select the **Reader** scheme, and run it on your Mac.

From the command line:

```bash
xcodebuild -project Reader.xcodeproj -scheme Reader -configuration Debug \
  -derivedDataPath .derivedData -destination 'platform=macOS,arch=arm64' build
open .derivedData/Build/Products/Debug/Reader.app
```

After launch, add a feed or import an OPML file from the sidebar. Optional model and YouTube client settings live in the Settings window; API keys are not stored in the repository.

## Documentation

- [Product brief](docs/PRD.md)
- [Architecture](docs/ARCHITECTURE.md)
- [Design notes](docs/DESIGN.md)
- [Roadmap](docs/ROADMAP.md)
- [Progress notes](docs/PROGRESS.md)
- [Working backlog](BACKLOG.md)
- [Agent collaboration notes](AGENTS.md)

Some planning documents still use the in-app name 「阅读器」 and may lag behind the features listed above. When they disagree, the running app and `BACKLOG.md` are the more current record.
