# 整体架构审查

- 审查范围：`/Users/lyk/Project/macos-ai-reader`（应用 `Reader`，界面名「阅读器」，bundle id `dev.local.Reader`）
- 审查日期：2026-11-26，时区 America/Los_Angeles（PST）
- 方法：通读当前源码、目录、Git 历史与现有文档；只读检查正式资料库；在 `/Users/lyk/.grokbot/review-t332` 中用 SQLite 备份做隔离容量测试（测完已删除）。本轮不修改业务代码，不重构，不推送。
- 结论详尽程度以「当前文件或当场测量」为准。推测处标明「潜在风险」或「待验证」。性能数字见 [PERFORMANCE_REPORT.md](PERFORMANCE_REPORT.md)。

## 1. 项目快照（审查当时）

| 项 | 证据 |
| --- | --- |
| 宿主 | Apple M5 Pro，arm64，macOS 26.4（25E246），Xcode 26.6（17F113），Swift 6.3.3 |
| 源码规模 | `Reader/` 下 30 个 Swift 文件，合计 11,454 行 |
| 最大文件 | `AppState.swift` 1025、`LibraryStore.swift` 973、`ReaderSplitView.swift` 934、`SidebarView.swift` 889、`EmbeddedVideoPlayer.swift` 887 |
| 依赖 | 无 SPM / CocoaPods / Carthage。只用系统框架：Foundation、AppKit、SwiftUI、WebKit、SQLite3、CryptoKit、UniformTypeIdentifiers |
| Debug 安装包 | `.derivedData/Build/Products/Debug/Reader.app` 约 6.6 MB（可执行文件 5.9 MB，Resources 712 KB）。Release 包体积未验证 |
| Git | 仅 `main`，3 次提交，无 remote。HEAD `e51e3ca`（2026-11-26 00:09:19 -0800，「导入 NetNewsWire 订阅源并拉取真实文章」）。其后几乎全部功能仍在工作区未提交 |
| 许可证 / 测试 / CI | 无 `LICENSE*`，无测试 target，无 `.github/workflows` |
| 正式资料库（只读） | 容器路径 `~/Library/Containers/dev.local.Reader/Data/Library/Application Support/Reader/library.sqlite`，22,392,832 字节；2 个文件夹、54 个订阅源、4,806 篇文章与同等数量正文、2 条视频、54 条图标记录；图片缓存 197 个文件 / 52,424,002 字节（上限 250 MB）；站点图标 45 个文件 / 1,008,113 字节 |

文档与代码不同步是当前最明显的「架构认知债务」：根目录 `README.md`、`AGENTS.md` 的阶段门禁、`docs/ARCHITECTURE.md` 仍写「A 阶段、模拟数据、尚未接入真实订阅与数据库」。实际代码早已超过该阶段：本地 SQLite、真实 RSS、订阅管理、视频播放、原文 WKWebView、图片磁盘缓存、联动分栏等均已存在。`docs/PROGRESS.md` 较接近现实，但文章数仍写 4,731，与审查时的 4,806 不一致。`BACKLOG.md` 记录了近期交互修复，本身未纳入 Git。

## 2. 目录与模块

```
macos-ai-reader/
  Reader.xcodeproj/          手写工程，无 Package.swift
  Reader/
    ReaderApp.swift          入口、菜单、截图用 SnapshotSidebar
    AppState.swift           会话级状态与几乎全部用户操作
    Theme.swift              分栏尺寸、排版 token、颜色
    Models/                  Article / Feed / Folder / MockData
    Persistence/             Database / LibraryStore / StableID
    Feeds/                   刷新、解析、HTML 正文、图标、OPML、导入
    Video/                   链接识别、VideoStore、播放会话与 WK 播放器
    Views/                   三栏、侧栏、列表、阅读区、原文会话、设置、对话框
    Resources/               内置 OPML 等
    Assets.xcassets/         应用图标
  docs/                      PRD / ARCHITECTURE / DESIGN / ROADMAP / PROGRESS
  docs/review/               本轮审查文档（本目录）
  BACKLOG.md                 近期任务与验收记录（未跟踪）
  AGENTS.md / README.md
```

没有独立的 domain / use-case 层，也没有 Swift Package 切分。这与当前规模（约 1.1 万行、个人维护）是相称的，本身不是问题。问题在于「会话状态 + 仓储 + 视图」三层之间的边界已经被 `AppState` 撑破。

## 3. 真实系统结构与数据流

当前实际结构（不是 `docs/ARCHITECTURE.md` 里的目标图）可以看成四段：

1. **界面层**：SwiftUI 主导（`ContentView`、`SidebarView`、`ArticleListView`、`SettingsView` 等），关键路径用 AppKit 承载——`ReaderPaneSplitView` / `ReaderSplitController`（`Reader/Views/ReaderSplitView.swift`）、`SidebarEmptyMenuView` 空白右键命中、`NSAlert` 对话框、阅读区 `NSTextView`、原文与视频的 `WKWebView`。
2. **会话层**：`AppState`（`@MainActor @Observable`）持有 folders / feeds / articles / videos、选择、搜索、刷新进度，并把侧栏计数、可见列表放在内存里重建。几乎所有菜单命令都进这里。
3. **仓储层**：`LibraryStore` + `Database.shared`。SQLite WAL，串行队列 `dev.local.Reader.database`。文章元数据与正文分离（`articles` / `article_contents`）。读写接口是手写 SQL，没有 ORM。
4. **外部内容层**：`FeedRefreshService`（并发上限 6，`URLSessionConfiguration.ephemeral`）拉取 RSS/Atom；`HTMLContent` 把 HTML 收成最多 80 个块；`ImageSession`（`Components.swift`）按 LRU 把正文图写到 `ArticleImages/`，上限 250 MB；`OriginalPageSession` 与 `VideoPlayerSession` 各自复用一个 `WKWebView`，共用 `WKWebsiteDataStore.default()`，原文另用独立 `WKProcessPool`。

主数据流：

- **启动**：`AppState.bootstrap()`。若 `!store.hasFeeds` 才导入内置 OPML；若 `needsRefresh || articles.isEmpty` 才刷新订阅。用户库已有 54 源 / 4,806 篇，因此常规启动不会批量刷新，但总会调用 `prefetchFeedIcons()`。随后 `reloadFromStore()` → `LibraryStore.loadSnapshot()` → `loadArticles()` 一次读出全部文章元数据（不含 `body_json`），在主 actor 上建索引、未读计数和可见列表。
- **阅读**：选中文章后按需 `LibraryStore` 取正文；排版由 `ReaderTheme` / `ReadingTypography` 与 `ArticleReaderView` 的 `NSTextView` 负责。图片走 `ImageSession`。点击标题在窗格内打开原文：`OriginalPageSession` 在 `didCommit` 前保留正文。
- **刷新**：工具栏或源菜单触发 `FeedRefreshService.refresh`；`upsert` 以 `UNIQUE(feed_id, unique_key)` 去重；成功后再 `reloadFromStore()` 全量重载元数据。
- **退订 / 删文件夹**：默认保留收藏与稍后阅读；若存在带 `article_id` 的未知表（为未来划线/笔记预留），也会保留相关文章。无保留资产时删除该源。

`StableID` 用命名空间 UUID 给 feed / article / video 生成稳定 id，同一源内 `ON CONFLICT(feed_id, unique_key)` 更新而不是插入。跨源没有全局文章身份：审查时发现 90 个 `unique_key` 出现在两个不同 `feed_id` 下，它们会在「全部文章」中各显示一次。这是当前模型的结果，不是测量误差。

## 4. 模块职责与耦合

**清楚的部分**：`Database` 只管连接、WAL、建表和列迁移；`FeedParser` / `HTMLContent` / `OPMLParser` 是相对纯的解析器；`ReadingTypography` 把行高、段距、中英差异收在 `Theme.swift`；分栏数值在 `ReaderTheme`（侧栏展开 200–320、迷你 76、列表 280、阅读区 360）。这些方向是健康的。

**过高耦合**：

- `AppState` 同时是启动器、导入器、订阅管理器、刷新协调器、搜索器、选择状态和计数器。1025 行里混着 UI 对话入口与 SQL 之后的内存投影。视图几乎都直接依赖它。新增「AI 侧栏」或「全文检索」若继续往这里堆，会进一步膨胀。
- `LibraryStore`（973 行）已经承担快照、upsert、退订保留资产、文件夹树、视频进度等，但仍被 `AppState.reloadFromStore()` 当成「一次倒进内存」的来源，仓储的分页能力没有被用起来（实际上也还没有分页接口）。
- `ReaderSplitView.swift`（934 行）把布局求解（`ReaderSplitLayout`）、`NSSplitView` 子类、拖动手势、窗口最小尺寸、练习开关、启动校正写在同一文件。求解器本身边界清晰，文件级别则偏重。
- `EmbeddedVideoPlayer.swift`（887 行）包含播放器、导航日志、探针、`--exercise` 相关类型，与 `VideoPlayerSession` 拆分后仍偏厚。

**UI / 业务 / 数据混用**：业务规则（退订保留收藏、可见列表过滤、智能列表计数）主要在 `AppState` 与 `LibraryStore` 两处。搜索是对内存数组的过滤（`rebuildVisible()`），不是查询。这在 4,806 篇时可以工作，但把「当前屏幕需要什么」和「库里有什么」绑死了。

## 5. 重复实现、补丁、死代码、依赖

已确认的重复或双源状态：

- **窗口最小尺寸双源**：`ContentView.swift` 第 23 行 `.frame(minWidth: 900, minHeight: 560)`，与 `ReaderTheme.windowMinWidth`（迷你侧栏 76 + 列表 280 + 阅读区 360 + 两根分隔线 ≈ 718）及 `windowMinHeight` 440 不一致。`ReaderSplitView.applyWindowMinimum` 会再写 `window.minSize` / `contentMinSize`。这是多套约束，不是单一事实来源。
- **分栏宽度记忆**：`UserDefaults` 中的侧栏/列表宽度与折叠标记由 `ReaderSplitView` 管理；系统 `autosaveName` 已在先前修复中去掉。当前求解器是统一的 `ReaderSplitLayout`，比早期「手动 setFrame + 系统 divider」双轨要干净，但仍带有启动时校正「双侧同时折叠或中栏宽度≈记忆侧栏+中栏」这类补丁分支。
- **订阅 etag 未使用**：`feeds.etag` / `last_modified` 有列，编辑源时会被置 `NULL`（`LibraryStore.swift` 约第 674 行），但 `FeedRefreshService.request` 不发送 `If-None-Match` / `If-Modified-Since`。会话还是 ephemeral，源每次全量下载。若以后只加请求头、不处理 HTTP 304（空 body），现有 `request` 会把空数据当成失败（`if data.isEmpty { throw FeedError.empty }`，且成功状态码是 `200..<400`，304 会走进成功再因空 body 失败）。
- **死代码（可在后续安全删除，本轮未删）**：`Reader/Models/MockData.swift`（327 行）仍编进 target，生产启动路径不再引用；`OpenOriginalButton`（`Components.swift`）无调用点；`SnapshotSidebar` 仅用于截图工具链（`ReaderApp.swift`）。
- **无效大型依赖**：未发现。没有第三方库。

历史补丁特征是真实的，但集中在分栏、迷你侧栏、原文白屏、右键命中这些反复验收失败的交互上，而且多轮之后已经收敛到较清晰的机制（统一求解器、`setPosition`、单实例 WebView）。这是「补丁驱动留下的局部复杂度」，还不是整仓架构崩溃。详见 [TECHNICAL_DEBT.md](TECHNICAL_DEBT.md) 与 [REVIEW_SUMMARY.md](REVIEW_SUMMARY.md)。

## 6. 新功能有没有破坏原架构

原架构（A 阶段文档）是「SwiftUI 三栏 + AppState + MockData」。后来的真实数据层、视频、原文查看并没有引入第二种状态框架或第二种数据库。破坏主要是文档契约，而不是运行时出现两套平行系统。

真正的架构压力来自：

- 继续把新能力放进 `AppState` 与若干超长视图文件；
- 全量内存快照成为默契，新增功能（搜索、智能列表、未读点）都建立在「articles 已经在内存里」上，日后改分页会牵动很多调用点；
- 交互修复过程中一度出现双轨布局（已在联动分栏一轮收束），说明这部分仍然易碎，改动需要回归，而仓库里几乎没有自动测试。

## 7. 是否适合个人长期维护

以 1.1 万行、系统框架、单一 target 而论，**个人维护是可行的**，不需要拆框架或重写。前提是补上目前缺失的工程底座：提交并保留历史、许可证、把文档改到与代码一致、给仓储和分栏求解器加最小测试。否则「能跑」和「能长期独自维护」不是一回事——工作区一旦丢失，公开的 Git 历史只回到导入订阅的那一次提交，其后全部功能都没有版本记录。

## 8. UI 与原生交互

审查重点是此前反复出问题的模块，结论基于当前源码，而不是已删除的旧实现。

**三栏与拖动。** `ReaderSplitLayout` 是唯一的宽度求解器；程序化改宽走 `NSSplitView.setPosition`；`ReaderPaneSplitView` 在分隔线命中时不调用 `super.mouseDown`，在鼠标松开后再 `settledWidth`（迷你侧栏吸附 76，而不是收到 0）。窗口缩小是联动式：先压阅读区，到底后再压展开侧栏，侧栏到 76 后停止。这与早期「拖动中夹到 min 再瞬间变 0」「手动 setFrame 与系统 divider 错位」已经不是同一套代码。残留风险：文件大、练习代码与生产代码同居、以及上一节的窗口最小宽度双源。列表滚动与分栏拖动的帧率本轮未用 Instruments 实测，标为未验证。

**迷你侧栏与状态恢复。** 迷你宽度 76 来自真实子视图宽度，而不是 `GeometryReader` 估算。展开/迷你与记忆宽度写入 `UserDefaults`。启动时有坏状态校正。本轮未再做手势验收。

**Focus ring、选中、右键。** 列表选中与焦点环的视觉问题在既往轮次已改；本轮只读代码，未重新做 UI 验收。侧栏右键：行菜单挂在行上，Section 父级 `.contextMenu` 已在 T-6 去掉；空白区域由 `SidebarEmptyMenuView` 做 AppKit 命中测试。这是对 SwiftUI `List` 上下文菜单冒泡的针对性修补，合理，但依赖命中测试的细节，回归应覆盖「行 / 迷你图标 / 空白」。

**文章与视频列表。** 自适应布局与排版 token 已收到 `ReaderTheme`。列表数据源仍是内存中的 `visibleArticles` / `visibleVideos`，没有窗口化查询。4,806 篇下的滚动手感未测量。

**SwiftUI + AppKit。** 混用集中在分栏、命中测试、阅读排版和 WebView 宿主，属于 macOS 上的常见必要混用，不是为了绕过系统而另起一套控件库。风险在于：自定义 `mouseDown` 与系统分隔线跟踪、SwiftUI `contextMenu` 与 AppKit 命中、以及 `NSViewRepresentable` 的 `updateNSView` 重复加载（原文白屏的根因之一，已在 `OriginalPageSession` 中改为会话复用、宿主只负责 attach）。

**窗口缩放、深浅色、键盘。** 深浅色跟随系统，未发现自绘的第二套色板去覆盖选中色（品牌暖橙色仍限制为小标记，符合既定视觉方向）。键盘快捷键分布在 `ReaderApp` 菜单。窗口最小尺寸冲突见上。未做完整键盘可达性审计，标为未验证。

与 NetNewsWire 开源分栏实现对照时（仅作参考，不作为产品主张，也未拷贝其代码）：成熟阅读器同样把分栏交给 `NSSplitView` 的位置机制，而不是在 SwiftUI 里用手势重做一条分隔线。当前代码在经历双轨失败后已经回到 `setPosition`，方向正确。不建议再引入第三套布局状态去「对齐」某个外部项目。

## 9. 内容渲染与 WebView

四条内容路径：

| 路径 | 实现 | 实例策略 |
| --- | --- | --- |
| RSS / 本地正文 | `ArticleReaderView` + `NSTextView`，排版走 `ReadingTypography` | 无 WKWebView |
| 原文 | `OriginalPageSession` + `OriginalPageHost` | 全应用复用一个 WKWebView；返回文章时卸下、不销毁；同一篇再打开可直接复用 |
| 视频 | `VideoPlayerSession` + `EmbeddedVideoPlayer` | 全应用复用一个播放器 WebView；离开暂停并记进度；闲置 15 分钟后释放视图，Cookie 留在默认仓库 |
| 全文抽取 | `HTMLContent`，块上限 80 | 解析阶段截断，静默发生 |

**生命周期。** 当前设计已经避免「每次进原文 / 切视频就新建并销毁 WebView」（这是上一轮白屏和「像重新登录」的根因）。启动后若未打开原文或视频，本轮测量未发现可归属于本应用的 WebKit 子进程；打开原文后的旧进程上曾观测到 GPU / Networking / WebContent 三个 XPC（见性能报告）。未验证长时间来回切换是否泄漏。

**原网页快慢。** 根因已在代码与既有实测中定位：先前是卸掉正文 + 新建空 WebView + `updateNSView` 双请求 + 冷进程；网络侧 TLS/TTFB 是下限。当前实现保留正文到 `didCommit`、进度条、取消/超时/重试、协议缓存。既有计时（同机、正式库 URL，2026-11-26 约 4:43–4:53 AM PST）仍可作为最近一次测量引用，详见性能报告。本轮未对 Safari 首屏做对等自动计时（未验证）。

**HTML 抽取。** 会去掉 `script` / `style` / `noscript`；`<br>` 现为段内 U+2028。`HTMLContent.swift` 第 125–126 行在块数超过 80 时 `prefix(80)`，长文可能被静默截断。这是已确认的正确性缺陷。

**图片。** `ImageSession`：内存上限约 80 张，磁盘 250 MB LRU，并发 4，邻近预取前后各 8 张（不是全库预取）。当前磁盘占用约 52.4 MB / 197 文件。命中率未验证。

**排版。** 阅读区字体、字号、行距、段距由 `ReaderTheme` / `ReadingTypography` 统一管理（英文适中 1.48、中文 1.60，钉住 min/max line height）。列表与正文的 UI 字体已分开。方向健康，建议保持，不要再平行加一套 CSS。

**视频状态。** 离开暂停、进度写入 SQLite、同一条目复用 WebView、`WKWebsiteDataStore.default()` 保留登录 Cookie。应用不保存密码。离开后的实际内存释放本轮未再测，标为未验证；实现路径已在源码中确认。

**统一内容接口。** 现在是「原生正文渲染器 + 两个独立 WK 会话」，没有抽象的 `ContentRenderer` 协议。以当前类型数量，这是合适的，不必先做一层过度封装。若将来加 PDF / Markdown / TXT，更合理的是增加独立渲染器，并让会话层（而不是 `AppState` 巨石）持有「当前打开的内容」。不要为了统一而把 `NSTextView` 和 `WKWebView` 塞进同一个类型。

**安全边界。** 见下一节摘要；细节在债务清单。原文与视频的 `decidePolicyFor` 均为无条件 `.allow`（`OriginalPageSession.swift` 约第 443–445 行，`EmbeddedVideoPlayer.swift` 多处）。脚本桥 `originalPage` 只接收 paint 计时；`player` 只接收进度/状态并写入本地日志。当前桥不会启动系统命令。但这不是完整的内容安全策略。

## 10. 数据与持久化

- **模式**：`folders`、`feeds`、`articles`、`article_contents`、`feed_icons`、`videos`。索引：`articles_feed_published`、`articles_published`，以及 feed_url / `(feed_id, unique_key)` / videos 的唯一约束。没有未读、收藏、稍后阅读的索引。没有 FTS。
- **事务与线程**：`Database` 在专用队列上 `sync` 执行；从 `@MainActor` 调用时，主线程会等待整次快照完成。4,806 篇的 SQL 本身是毫秒级；10 万篇全表元数据查询约 100 ms（隔离库，见性能报告），再加上 Swift 侧映射，存在可感知卡顿的潜在风险。
- **迁移**：`CREATE TABLE IF NOT EXISTS` + `ALTER TABLE ADD COLUMN`（`sort_index`、`unsubscribed`、`parent_id`）。**没有 `user_version`**，也没有正向/回滚迁移表。`PRAGMA foreign_keys=ON`，但建表语句里没有 `FOREIGN KEY` 子句，因此该开关几乎不起作用。
- **正文与状态**：正文在 `article_contents`；已读/收藏/稍后在 `articles` 列上；视频进度在 `videos`。没有划线、笔记表。退订逻辑会扫描「带 `article_id` 的未知表」以便未来保留，这是前瞻性的，但当前并无这些表，也没有测试锁住该行为。
- **重复与缓存增长**：同源 `unique_key` 重复为 0；跨源 90 个 key 重复。图片缓存有 250 MB 上限与 LRU，不是无限增长。订阅刷新使用 ephemeral 会话，HTTP 缓存不会帮 RSS 省流量。
- **完整性**：退订默认保留收藏/稍后；删文件夹默认保留订阅源。没有外键，删除路径完全靠应用 SQL。若普通功能改表或漏写清理，孤儿正文是可能的（潜在风险，未在本轮复现丢失）。
- **崩溃恢复**：WAL 本身提供进程崩溃后的页级恢复。没有应用级「上次导入未完成」的修复器。本轮未做故意杀进程的恢复实验（未验证）。
- **备份/恢复**：应用内不存在。正式库亦无自动副本。这是用户资产保护上的明显缺口。
- **未来 iCloud 同步（只评估）**：当前是单机沙盒 SQLite，没有 CloudKit / 事务日志 / 设备时钟策略。`StableID` 与 `(feed_id, unique_key)` 可作为起点，但跨源重复、已读状态、图片缓存和 WebKit Cookie 都不在同一同步模型里。现在不要为 iCloud 改存储格式；若要做，应先有导出备份和模式版本。
- **收藏与未来笔记**：退订路径是谨慎的。脆弱点不在「已经写了删除收藏」，而在「没有模式版本、没有备份、没有测试、几乎全在未提交工作区」。普通功能开发仍有误伤用户资产的风险，必须在后续重构纪律中把收藏/已读/（未来）划线当作不可随意迁移的资产。

## 11. 安全与隐私（摘要）

- 沙盒已开启：`app-sandbox`、`network.client`、`files.user-selected.read-write`。ATS 为 `NSAllowsArbitraryLoads`（`Reader/Info.plist`），任意 HTTP 源可被加载，扩大了明文与重定向面。
- 原文/视频导航策略无协议白名单，`javascript:`、`file:` 等未显式拒绝。沙盒会限制任意本地文件，但不能替代导航策略。
- 脚本桥不执行系统命令，但不可信页面可发送消息；播放器 `debug` 路径会把 `origin` / `href` / `referrer` 写入 `player-events.log`。
- 原文与视频共用默认 `WKWebsiteDataStore`，Cookie 会留下网站登录态（这是视频「保持登录」所需），也意味着原文打开的站点与播放器共享持久化数据。独立 `WKProcessPool` 只隔离进程，不隔离 Cookie。
- BYOK 尚未实现，源码中未见 Keychain 封装。将来存 API Key 必须走 Keychain，不得进 UserDefaults 或日志。
- 本轮检索未发现提交中的私钥或 API Key。`FeedIconService.swift` 曾被关键词扫描命中，属于普通网络代码，不是密钥。
- 无遥测、无强制账号、无第三方分析 SDK。启动时 `prefetchFeedIcons()` 会访问站点以更新图标，这是功能需要，不是隐蔽上传。
- 未来本地 CLI / MCP / Agent：当前没有这类入口，也就没有鉴权面。阅读内容通过脚本桥只能影响进度/计时，不能启动进程。真正的风险会在「给 Agent 一个能执行命令或读写任意文件的工具」时出现。评估结论：现有边界不够作为 Agent 安全模型，但也不应在本轮预实现一层过度设计；若以后做，必须把工具权限与阅读内容解析分成两个进程或两个明确授权面。

## 12. 未来扩展（只评估，不实现，不过度设计）

| 规划 | 现状适应性 | 建议 |
| --- | --- | --- |
| AI 阅读侧栏 | 无侧栏模块，三栏求解器可再加一栏，但不要把模型调用写进 `AppState` 巨石 | 独立会话对象 + 可选第四栏；普通阅读不得依赖它 |
| 用户自定义模型 API（BYOK） | 无网络客户端抽象，无 Keychain | 小模块即可，先密钥存储与失败可见，不要先做提供商市场 |
| Codex CLI / Claude Code / Agent | 无 | 先只读导出或本地索引，禁止内容脚本触发命令 |
| 双语与划选问答 | 正文是 `NSTextView`，有选区基础；无划线存储 | 先存储模型，再 UI；不要再把译文做进 HTML 截断逻辑 |
| YouTube / Bilibili 字幕精读 | 播放器会话已稳定复用，无字幕轨道模型 | 在 Video 模块扩，不要回写到文章块 |
| 本地 PDF / Markdown / TXT | 无 | 独立渲染器 + 库内「本地条目」类型，复用列表与收藏，不复用 WK |
| 划线、笔记、被动知识 | 无表；退订已预留 `article_id` | 先模式版本和备份，再加表 |
| 本地全文检索 / 可选 RAG | 无 FTS；搜索只扫内存 | 需要时加 SQLite FTS；RAG 保持可选、本地、关闭后不影响阅读 |
| Markdown 导出 / Notion | 无 | 导出可做成纯函数；Notion 是可选集成，不要做成同步核心 |
| 可选 iCloud 同步 | 见第 10 节 | 现在不做存储格式大改 |

结论：规划中的功能可以用「加模块、不加框架」的方式演进，前提是先把快照式 `AppState` 和模式版本处理好。不需要为尚未开始的功能预建平台。

## 13. 开源质量（摘要）

目录和类型命名大体清楚，中文产品文档与中文界面一致。缺口是：README / AGENTS / ARCHITECTURE 过时；无许可证（公开仓库前这是阻塞项）；无测试与 CI；构建说明在 README 里仍然可用（`xcodebuild` + `.derivedData`）；新手按 README 会以为项目还停留在模拟数据。长期维护成本目前被「未提交的大量工作 + 超长文件 + 无测试」抬高，而不是被第三方依赖抬高。

详细条目、分级与修复建议见 [TECHNICAL_DEBT.md](TECHNICAL_DEBT.md)。分阶段计划见 [REFACTOR_PLAN.md](REFACTOR_PLAN.md)。总回答见 [REVIEW_SUMMARY.md](REVIEW_SUMMARY.md)。
