<p align="center">
  <img src="docs/assets/readrss-icon.png" width="128" height="128" alt="Readrss icon">
</p>

# Readrss

A native, open-source, local-first, BYOK macOS reading app for RSS, web articles, and video.

<p align="center">
  <img src="docs/assets/readrss-reading.png" alt="Readrss in the three-pane reading view, with the Today list and an article open">
</p>

## What it is

Readrss is a personal reading app for the Mac. It keeps your library on the machine in front of you, uses a system-native three-pane layout, and does not require an account. You can subscribe to RSS, Atom, and JSON feeds, import an OPML file, read cleaned article text or the original webpage in the same pane, and import YouTube or Bilibili links for in-app playback.

Ordinary reading works without configuring a model. When you want help with video captions, you can bring your own OpenAI-compatible API key; it is stored in the Keychain.

The in-app display name is 「阅读器」. The Xcode target and bundle identifier remain `Reader` and `dev.local.Reader`.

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

- A Mac running **macOS 15** or later
- **Xcode** to build from source (developed with Xcode 26.6 and Swift 6.3.3)

## Build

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

---

# 中文

<p align="center">
  <img src="docs/assets/readrss-icon.png" width="128" height="128" alt="Readrss 图标">
</p>

**Readrss** 是一款开源的 macOS 原生阅读应用：本地优先、用户自备模型（BYOK），用于订阅源、网页文章和视频阅读。

<p align="center">
  <img src="docs/assets/readrss-reading.png" alt="Readrss 三栏阅读界面：今日列表与正文">
</p>

## 它是什么

Readrss 把资料库放在本机，使用系统原生的三栏界面，也不要求注册账号。你可以订阅 RSS、Atom 与 JSON Feed，导入 OPML，阅读清理后的正文，或在同一窗格打开原始网页，也可以导入 YouTube、哔哩哔哩链接并在应用内播放。

普通阅读不依赖模型。若要翻译视频字幕，可以自行配置 OpenAI 兼容接口；密钥写入钥匙串，不会进版本库。

应用内显示名仍是「阅读器」。Xcode target 与 bundle id 仍为 `Reader`、`dev.local.Reader`。

## 为什么做它

[`docs/PRD.md`](docs/PRD.md) 与 [`AGENTS.md`](AGENTS.md) 将它定位为本地优先、用户自备模型的开源个人阅读与知识工具。面向已经在用订阅阅读器、希望把「读」（以及随后的「记」）留在自己电脑上的人：打开要快，看起来像系统应用，资料由自己掌握，而不是再注册一个内容账号。

同一批文档里的长期目标，是把订阅源、网页文章、视频以及后续其他资料，放进同一个原生应用里完成获取、深度阅读、按需的模型辅助理解，以及把读过的内容留下来。

## 和其他阅读器有何不同

以下都是已经做在应用里的能力，而不是规划：

- **原生，而不是套壳。** 使用 Swift、SwiftUI，必要时使用 AppKit。不是 Electron、Tauri，也不是把网页界面嵌成主界面。
- **本地优先。** 订阅源、文章、视频和字幕存在本机 SQLite 资料库。无强制注册、无遥测、无广告。模型是可选项。
- **为长文准备的排版。** 界面与阅读字体分开。默认主题是无衬线加苹方，衬线主题使用 Charter 与宋体-简。字号、行距等可在设置中调整，正文顶部可显示来源品牌。
- **桌面原生的布局。** 三栏窗口，分隔线可像访达一样连续拖动；侧边栏可收成迷你图标栏；并提供今天、未读、收藏等智能列表。
- **在窗格内看原文。** 点击文章标题即在阅读区打开原始网页，再返回解析正文。菜单仍可在外部浏览器打开。
- **订阅源与文件夹管理。** 可添加订阅（粘贴网站地址时会尝试发现源）、整理文件夹、拖拽排序，并导入 OPML。列表可在「简洁」与「摘要」模式之间切换，不必重新拉取。
- **视频学习布局。** 导入 YouTube 或哔哩哔哩链接后，使用官方嵌入播放器。可选择居中阅读、左右精读，或隐藏周围界面的专注模式。
- **YouTube 字幕精读（阶段一）。** 播放器下方保留时间戳：可导入 SRT / VTT，搜索和复制，点击字幕跳转，也可通过自备的 OpenAI 兼容接口翻译。自动获取 YouTube 字幕只是尽力而为，而且常常不可用，因为 YouTube 限制非官方下载；应用不会伪造播放器校验，也不附带下载器。可靠的做法仍是手动导入。哔哩哔哩字幕目前仅支持导入。频道订阅和 X / Twitter 尚未实现。

## 运行环境

- **macOS 15** 或更高版本
- 从源码编译需要 **Xcode**（开发时使用 Xcode 26.6 与 Swift 6.3.3）

## 编译

用 Xcode 打开 `Reader.xcodeproj`，选择 **Reader** scheme，在本机运行。

命令行：

```bash
xcodebuild -project Reader.xcodeproj -scheme Reader -configuration Debug \
  -derivedDataPath .derivedData -destination 'platform=macOS,arch=arm64' build
open .derivedData/Build/Products/Debug/Reader.app
```

启动后，从侧边栏添加订阅源或导入 OPML。模型和 YouTube 相关选项在设置窗口中配置；密钥不会写入仓库。
