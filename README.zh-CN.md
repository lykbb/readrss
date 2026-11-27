<p align="center">
  <img src="docs/assets/readrss-icon.png" width="128" height="128" alt="Readrss 图标">
</p>

# Readrss

开源的 macOS 原生阅读应用：本地优先、用户自备模型（BYOK），用于订阅源、网页文章和视频阅读。

**[English README](README.md)**

<p align="center">
  <img src="docs/assets/readrss-reading.png" alt="Readrss 三栏阅读界面：今日列表与正文">
</p>

## 下载与安装

预编译的磁盘映像在 [v0.1.0 发布页](https://github.com/lykbb/readrss/releases/tag/v0.1.0)。下载 `Readrss-0.1.0.dmg`，打开后把 **Readrss** 拖到「应用程序」文件夹即可。

该应用是通用二进制（同时支持 Apple 芯片与 Intel），需要 **macOS 15** 或更高版本。应用内显示名仍是「阅读器」。

这是第一个公开发布包，**未经 Developer ID 签名，也未经公证**。打包所用的电脑上没有可用的签名证书，因此应用只有临时的 ad-hoc 签名。macOS 的门禁（Gatekeeper）很可能会提示无法检查是否包含恶意软件。这并不表示该下载已获得 Apple 签名。

打开方法：

1. 把 Readrss 拖到「应用程序」（或其他你选择的文件夹）。
2. 在 Finder 中按住 Control 单击（或右键单击）应用，选择「打开」，再确认一次。
3. 如果系统仍然拒绝，可在「终端」里清除隔离属性，然后再用「打开」试一次：

```bash
xattr -cr /Applications/Readrss.app
```

也可以按下文从源码自行编译。

## 它是什么

Readrss 把资料库放在本机，使用系统原生的三栏界面，也不要求注册账号。你可以订阅 RSS、Atom 与 JSON Feed，导入 OPML，阅读清理后的正文，或在同一窗格打开原始网页，也可以导入 YouTube、哔哩哔哩链接并在应用内播放。

普通阅读不依赖模型。若要翻译视频字幕，可以自行配置 OpenAI 兼容接口；密钥写入钥匙串，不会进版本库。

Xcode target 与 bundle id 仍为 `Reader`、`dev.local.Reader`。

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

- 运行预编译应用：需要 **macOS 15** 或更高版本的 Mac（Apple 芯片或 Intel 均可）
- 从源码编译：需要 **Xcode**（开发时使用 Xcode 26.6 与 Swift 6.3.3）

## 从源码编译

用 Xcode 打开 `Reader.xcodeproj`，选择 **Reader** scheme，在本机运行。

命令行：

```bash
xcodebuild -project Reader.xcodeproj -scheme Reader -configuration Debug \
  -derivedDataPath .derivedData -destination 'platform=macOS,arch=arm64' build
open .derivedData/Build/Products/Debug/Reader.app
```

启动后，从侧边栏添加订阅源或导入 OPML。模型和 YouTube 相关选项在设置窗口中配置；密钥不会写入仓库。

## 文档

- [产品说明](docs/PRD.md)
- [架构说明](docs/ARCHITECTURE.md)
- [设计规范](docs/DESIGN.md)
- [路线图](docs/ROADMAP.md)
- [开发进度](docs/PROGRESS.md)
- [工作记录](BACKLOG.md)
- [代理协作说明](AGENTS.md)

部分规划文档仍使用应用内名称「阅读器」，内容也可能落后于上文已经实现的能力。若有出入，以正在运行的应用和 `BACKLOG.md` 为准。
