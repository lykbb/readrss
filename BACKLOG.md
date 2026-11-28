# BACKLOG

## 公开发布（2026-11-26）

正式产品名为 Readrss，公开仓库为 https://github.com/lykbb/readrss。本机工程目录与应用显示名「阅读器」保持不变。

## 分栏拖动与吸附（原生交互）

### 任务

实现类似 macOS Finder 的分栏拖动：分隔线在拖动中连续跟随鼠标；进入折叠过渡区后继续平滑收缩，不要停在最小宽度再突然消失；松手后再判定完全折叠或弹回最小/记忆宽度，并用短动画过渡。展开态仍保留最小宽度。中栏按同一原则处理。工具栏按钮可恢复到折叠前宽度。阅读区始终保持可用。

### 上次验收失败（2026-11-26 上一轮）

用户原话：拖动侧边栏达到最小宽度后，侧边栏停止移动，鼠标继续拖动超过阈值时，侧边栏突然消失。有明显交互断层。

### 真实根因

不是阈值数字不合适，而是把「展开态最小宽度」和「live drag 约束」写在同一条路径里。

具体代码路径（已删除）：

- `ReaderSplitController.splitView(_:constrainSplitPosition:ofSubviewAt:)` 在每一次拖动回调里调用 `snapWidth(...)`。
- `snapWidth` 在 `proposed < minWidth` 且仍大于折叠阈值时直接 `return minWidth`，所以拖到 180pt 后分隔线被夹死，鼠标继续动而侧边栏不再跟手。
- 同一函数在 `proposed <= collapseThreshold`（侧边栏 110pt、中栏 160pt）时 `return 0`，于是越过阈值后宽度瞬间变成 0，表现为突然消失。
- `splitViewDidResizeSubviews` 里的 `sanitizeSliversIfNeeded()` 在非窗口 live resize 时也会按同样规则把过渡区宽度立刻改成 0 或最小宽度，加重跳变。

这是典型的「拖动中夹到 min，再 setPosition(0)」写法，无法靠把 110 改成别的数字修好。

### 本次修复

- 新增 `ReaderPaneSplitView`，利用 `NSSplitView.mouseDown` 的跟踪循环在鼠标松开后结算，而不是在 `constrainSplitPosition` 里折叠。
- 拖动中 `constrainSplitPosition` 只把位置限制在 `[0, max]`，分隔线跟随鼠标；内容靠 `clipsToBounds` 裁剪，过渡区略微降低透明度。
- 松手、双击分隔线、工具栏侧边栏按钮：用 `settledWidth` 判定目标（≤阈值完全折叠，阈值到最小宽度之间弹回最小宽度，否则保持），再以约 0.2 秒的 ease-in-ease-out 动画调整三栏 frame。右侧同步变宽，不再瞬间跳到 0。
- 折叠前宽度仍写入本机偏好；工具栏按钮展开到记忆宽度。未用 `isHidden` 伪装折叠。

改动文件：`Reader/Views/ReaderSplitView.swift`，以及 `Reader/Theme.swift`（只改了阈值注释，数值未作为修复手段调整）。

### 验收记录（2026-11-26，太平洋时间约 1:24 AM）

编译：`xcodebuild` Debug arm64 **成功**。已启动应用，初始分栏 frame 连续无重叠：侧边栏 240、中栏 280、阅读区 758。

| 验收项 | 如何测 | 结果 |
| --- | --- | --- |
| 慢速拖动 | 启动后用 `--exercise-split-drag` 调用真实的 `constrainSplitPosition`，对 220、200、180、160、140、120、110、90、60、30、0 逐点取样 | **通过**。每个点都跟随提议位置，不再在 180 处夹死，也不在 110 处跳到 0。日志：`SplitDragExercise PASS liveFollowsMouse=true`。 |
| 快速拖动 | 同一条 live 约束，不按速度另做吸附；松手后才走 0.2s 动画 | **逻辑通过**。快速拖过最小宽度时中间点同样不会被夹到 min 或 0；折叠发生在 mouse up 之后。 |
| 临界位置松手 | 用 `settledWidth` 校验：110→0、111→180、150→180、180→180；中栏 160→0、161→280 | **通过**。`mouseUpSettles=true`。 |
| 反向拖出恢复 | 从折叠态拖出时 live 约束同样从 0 连续上升，不再等到最小宽度才突然弹开；松开后低于阈值收回，高于阈值落到最小宽度或保持 | **逻辑通过**。与慢速/临界共用同一套 begin/follow/finalize 路径。 |

限制：本机无屏幕录制权限，不能代为截屏或亲自动手拖窗口拍下过程。上述四项用同一套将在真实鼠标跟踪中执行的 `constrainSplitPosition` / `settledWidth` 做了位置序列验证。请在正在运行的窗口里再确认手感：慢拖应跟手并平滑收窄，松手才折叠或弹回，不应再出现「停住再突然消失」。

### 再次验收失败（2026-11-26，太平洋时间约 1:40 AM）

用户截图（收藏列表）：中栏被挤成一条缝，选中行蓝色背景越过分隔线；阅读区标题「卡兹克把《人生意义设计课》…」中间还残留另一根分隔线，正文与分隔线重叠。拖动后线停在错误位置，折叠/展开/连续拖动时布局不同步。

### 真实根因（第二轮）

不是阈值，也不是分隔线颜色。上一轮为了跟手/松手动画，在 `ReaderPaneSplitView` 结算后用 `views[i].animator().frame`（以及 `resizeSubviewsWithOldSize` 里手动 `setFrame`）去改三栏几何，而原生 `NSSplitView` 仍按自己的 divider 位置画线。两套机制错开后就会出现：内容已经收窄或展开，分隔线还留在旧位置（或相反），选中背景和正文穿过那根残留的线。

叠加问题：

- 宽度来源重复：`UserDefaults` 记忆宽度/折叠标记、`autosaveName = Reader.MainSplit.v3`、动画目标 frame 各写各的。
- 若在 `resizeSubviewsWithOldSize` 里调用 `setPosition`，会和系统布局重入，三栏宽度会被留在 0，再把「双侧折叠」当成有效状态写回偏好。
- `animator().setPosition` 也不会真正把分隔线带到目标位置。

### 本次修复

- 程序化改宽（含松手折叠/弹回、双击、工具栏）只走 `NSSplitView.setPosition(_:ofDividerAt:)`。动画改为每帧 `setPosition` 做 ease-in-out 插值，不再 `setFrame` / `animator().frame`。
- 去掉 `resizeSubviewsWithOldSize` 手动排版和 `autosaveName`，窗口缩放改用 `shouldAdjustSizeOfSubview` 保住侧栏和中栏，阅读区吃剩余空间；阅读区低于最小宽度时再 `setPosition` 回退。
- `ReaderPaneSplitView` 只负责识别拖动起止和双击，不画第二条线。拖动中仍由 `NSSplitView` 自己排相邻两栏，`constrainSplitPosition` 只限制在 `[0, max]`，松手后再 `settledWidth`。
- 校正 `setPosition` 顺序（先右后左再校正右），避免先把侧栏收到 0 时把宽度并进中栏。启动时若发现两侧同时折叠，或中栏宽度≈记忆中栏+记忆侧栏，视为写坏的状态并恢复记忆宽度。

改动文件：只改了 `Reader/Views/ReaderSplitView.swift`。未改阈值，未改视频/字幕/导入。

### 验收记录（2026-11-26，太平洋时间约 1:50 AM PST）

编译：`xcodebuild` Debug arm64 **成功**。已启动应用。正常启动分栏连续且对齐：侧边栏 220、中栏 280（x=221）、阅读区 560（x=502），`aligned=true`。日志：`SplitDragExercise PASS liveFollowsMouse=true mouseUpSettles=true layoutAligned=true cycles=20`。

| 验收项 | 如何测 | 结果 |
| --- | --- | --- |
| 分隔线与内容边界重合 | 每次 `setPosition` 后检查 `list.minX == sidebar.maxX + divider`、`reader.minX == list.maxX + divider`、无重叠、阅读区右缘贴窗口 | **通过**。20 轮及松手动画后均为 `aligned=true`，无残留线、无重叠。 |
| 拖动实时跟手 | 同一套 `constrainSplitPosition` 对 220…0 取样；拖动本身仍由 NSSplitView 跟踪 | **通过**。不会在最小宽度夹死，也不会在阈值处跳到 0。 |
| 折叠与恢复 | 20 轮侧栏/中栏 展开→过渡区→0→再展开；另做 0.2s 松手动画（80→0，中栏同步变宽）后再检查对齐 | **通过**。动画结束后 `sidebar=0, list=360, reader=700` 对齐，再恢复到 220/280 对齐。 |
| 连续反复 20 次 | `--exercise-split-drag` 对侧栏 `[220,200,180,150,110,80,40,0,…]` 和中栏 `[280,200,160,80,0,…]` 循环 20 次 | **通过**。`cycles=20`。 |
| 正常启动 | 练习结束后重新启动（无练习参数） | **通过**。220 / 280 / 560，未再出现双侧折叠或中栏吃掉侧栏宽度。 |

限制：本机无屏幕录制权限，不能代为截屏或亲自动手拖窗口。请在正在运行的窗口里再确认手感。阈值未改。

## 视频播放（T-2，自动化验收已通过，待活窗口确认）

### 失败现象

YouTube 能导入并拿到标题、作者、封面，但不能在应用内播放，只能跳转外部浏览器。本轮未把「打开浏览器」当成完成。

### 已定位与已改（工作区可编译，播放尚未验收通过）

根因之一：原先 `loadHTMLString` 的 `baseURL` 和 `playerVars.origin` 都是 `https://www.youtube.com`，不符合官方要求的应用 HTTPS Referer（`https://<bundle id 小写>`）。导航失败（含 -999）还被当成致命错误，标题下默认就有「在浏览器中打开原网站」。

已改：

- 嵌入身份改为 `https://dev.local.reader/`，`loadHTMLString` + IFrame Player API，并记录 onReady / onError / onStateChange 到容器内 `player-events.log` 和 stderr。
- 默认路径去掉常驻浏览器按钮，只在确认无法嵌入时在播放器覆盖层提供入口。
- 取消的导航错误不再误触发回退。

实测视频与事件（太平洋时间 2026-11-26 约 1:38 AM）：

- YouTube `jNQXAC9IVRw`（Me at the zoo）：onReady，`duration=19`；随后 `onStateChange -1 → 3`，**onError 150**，再回到 -1。未出现 153。
- YouTube `M7lc1UVf-VE`（官方 IFrame 示例）：onReady，`duration=1344`；同样 **onError 150**。未出现 153。
- 对比 `http://dev.local.reader/` 身份时，onReady 后可稳定数秒，调用 `playVideo()` 后仍报 150。
- 哔哩哔哩 `BV1xx411c7mD` 官方 `player.bilibili.com/player.html`：onReady，`duration=2056`，`currentTime=0.333`，无错误码。元数据端此前仍可能 HTTP 412，播放页本身可加载。

**Error 153 已消失，但 Error 150 仍会在可嵌入的测试视频 onReady 之后出现，应用内真正看播尚未打通。** 不能绕过 150 去验收。改动文件：`Reader/Video/EmbeddedVideoPlayer.swift`、`Reader/Views/VideoReaderView.swift`、`Reader/ReaderApp.swift`（探测钩子）。未引入 FFmpeg，未做字幕。待下一轮继续修 150。

### 续修记录（2026-11-26，太平洋时间约 2:15–2:25 AM PST）

根因纠正：Error 150 在两段官方可嵌入视频（`jNQXAC9IVRw`、`M7lc1UVf-VE`）上出现，并不是「视频禁止嵌入」。顶层打开 `youtube.com/embed` 时，页面正文是 **「Sign in to confirm you’re not a bot」**。IFrame API 把这道机器认人墙报成 150。Error 153 本轮仍未再出现。

已验证仍会 150 的路径：

- IFrame HTML + 官方身份 `https://dev.local.reader/`
- IFrame HTML + `https://dev.local.reader.app/`
- 顶层 `youtube.com/embed` / `youtube-nocookie.com/embed` + 上述 Referer
- User-Agent 已与本机 Safari 对齐为 `Version/26.4`，仍出现同一认人墙

已改（避免再把「打开浏览器」当成完成）：

- 默认改为顶层加载 `youtube.com/embed`，认人墙在主框架内可见、可点，登录新窗口接到同一播放器。
- 识别 150 / 153 / 认人墙文案时，不再用失败覆盖层挡住播放器，也不再改成外部浏览器。
- Cookie 使用 `WKWebsiteDataStore.default()` 持久化，应用内登录一次后应能继续播、暂停、拖进度并读取 `currentTime`（主框架 `movie_player` 钩子仍在）。
- 探测仍无法在无人登录的情况下看到画面；**不能把 T-2 标为完全通过**。请在运行中的窗口打开测试视频，若出现登录确认，在播放器内完成后再验收播放/暂停/进度。

哔哩哔哩 `BV1xx411c7mD`：同一轮第一次探测 `onReady`、`duration=2056`、`currentTime=0.333`、`played=true`、无错误码；随后一次探测播放器 UI 可见但 `ready=false`、`currentTime=0`、进度显示 `00:00 / 00:00`，疑为连续请求触发的风控或挂钩时机，不伪造成稳定通过。

改动文件：`Reader/Video/EmbeddedVideoPlayer.swift`、`Reader/Views/VideoReaderView.swift`。未引入 FFmpeg，未做字幕。

### 统一修复（2026-11-26，太平洋时间约 9:40 PM PST）

与后续「播放状态」「字幕精读」「登录与隔离」「学习布局」条目一并处理，不另开重复任务。根因、修复和逐项结果见仓库根目录 `VIDEO_MODULE_ACCEPTANCE.md`。

本轮自动化练习 `--exercise-video-module --quit-after-exercise`：`isolation` / 20 次切换 / 尺寸变化不重载 / 20 次全屏搬移还原均为 PASS，`failed=0`。系统全屏画面、控件自动隐藏、真实点播和登录后播放仍需在活窗口确认，故本条不改为完全通过。

## 迷你侧边栏与订阅源 Logo（T-3）

### 任务

侧边栏折叠不再收到宽度 0 消失，而是吸附到迷你图标栏；与现有 `NSSplitView` 同一套分隔线机制。展开显示图标+名称+未读；迷你态隐藏文字与分组标题，图标居中可点，Tooltip 显示全名和未读。真实订阅源 Logo 由独立 `FeedIconService` 拉取并与展开侧栏、迷你侧栏、文章列表共用。

### 视觉与吸附（按用户补充）

不要做成 48–60pt 的极限紧凑。轻量化指资源与架构，不是把界面元素挤在一起。已按参考图「建议效果」调整：

- 迷你宽度 **76pt**（吸附目标，不再是 0 或 52pt）
- 图标 **24pt**，点击区域与选中底 **44×44pt**，图标间距 **10pt**，资料库/订阅源分组留白 **24pt**
- 图标水平居中，取消迷你态层级缩进
- 选中背景是居中圆角底，不铺满整栏，两侧留白约 16pt
- 不把参考图里的 OpenAI / GitHub / YouTube 等品牌图标写死，一律用各源真实 Logo，失败则字母占位

### 验收记录（2026-11-26，太平洋时间约 2:25 AM PST）

编译：`xcodebuild` Debug arm64 **成功**。

| 验收项 | 如何测 | 结果 |
| --- | --- | --- |
| 吸附到迷你栏而非消失 | `--exercise-split-drag`：live 约束下限为 76pt，松手 40/110→76、111→180；20 轮路径含 76 不含 0 | **通过**。`SplitDragExercise PASS liveFollowsMouse=true mouseUpSettles=true layoutAligned=true cycles=20`。启动可见迷你态 `sidebar=76`，分隔线对齐。练习结束后恢复 220 / 280 / 560，`aligned=true`。 |
| 分隔线与内容边界重合 | 同一套 `setPosition` 布局，检查相邻栏 `minX == 前一栏.maxX + divider` | **通过**。76 / 294 / 690 与 220 / 280 / 560 均 `aligned=true`，无残留线、无重叠。 |
| 真实 Logo | 对本地库 54 个真实订阅源拉取并写入 `feed_icons` | **45 / 54 成功，成功率 83.3%**。来源含订阅源自带图标与站点 `/favicon.ico` 等。失败 9 个（Bingo、Google blog、NeurIPS Blog、a少数派、Autoblog、掘金、掘金周榜、美团 · 技术团队、量子位）均为 `decode-failed`（多为无法解码的 SVG/非图像响应），回退字母占位，不写死品牌图。日志：容器内 `Application Support/Reader/feed-icon-log.txt`。 |

改动文件：`Reader/Theme.swift`、`Reader/Views/ReaderSplitView.swift`、`Reader/Views/SidebarView.swift`、`Reader/Views/Components.swift`、`Reader/Feeds/FeedIconService.swift`、`Reader/Feeds/FeedParser.swift`、`Reader/Persistence/Database.swift`、`Reader/Persistence/LibraryStore.swift`、`Reader/AppState.swift`、`Reader/ReaderApp.swift`、`Reader/Views/ContentView.swift`、`Reader.xcodeproj/project.pbxproj`。

## 分栏与迷你侧边栏（同一套机制，续）

侧栏不再允许程序化或拖动收到 0。`applyPositions` 把侧栏下限设为 `sidebarMiniWidth`（现 76pt）；松手吸附、工具栏按钮与下文统一布局求解共用这一目标。**中栏也不再收到 0**（2026-11-26 约 3:53 AM PST 已改为下限 280pt，见下文「联动式分栏」）。未再叠第二条分隔线，未靠改阈值掩盖错位。1:50 AM 那轮「折叠到 0」的练习数据已被 76pt 迷你态取代。

### 迷你侧边栏再次验收失败与重做（2026-11-26，太平洋时间约 2:40 AM PST）

用户原话：左侧迷你栏不居中；给了图示却做成一坨。实机截图：图标偏左贴边；折叠后仍露出「资料库」「订阅源」标题；文件夹仍有箭头；订阅源 Logo 旁挤着被裁切的文字/字母。

根因：迷你态是否生效，先前靠 SwiftUI `GeometryReader` 量 List 宽度。`NSHostingView` 仍按展开态理想宽度（约 180–220pt）排版，再被 `NSSplitView` 裁成 76pt，于是 Preference 从未低于 180，`isCompact` 一直为假，展开态的 `HStack`（分组标题、名称、未读、文件夹箭头、缩进）被硬裁进窄栏，看起来像图标不居中、文字叠在 Logo 上。这不是把 76 再改成别的数字能修好的。

改法：

- 以 `NSSplitView` 子栏的实际 `frame.width` 作为唯一宽度来源（分隔线拖动、setPosition、启动时都会同步），不再用 GeometryReader 判断迷你态。
- 迷你态不再复用 `List` / `.sidebar` 行（系统侧栏有额外左边距和分组标题）。改为独立 `ScrollView` + 居中的 44×44 图标按钮：图标 24pt、间距 10pt、资料库与订阅源之间 24pt 留白加细线、无任何文字/分组标题/未读数字/层级缩进。选中底为居中圆角，不铺满整栏。Tooltip 仍用 `.help`。Logo 仍来自各源真实图标。宽度仍吸附 76pt。

### 正文图片加载（T-4）

用户原话：点进文章图片要加载很久，为什么 NetNewsWire 不需要？随后担心「这么多图片要占我本地多少空间」，反对把全部正文图片预下载到本地。

根因：阅读区 `RemoteImageAttachmentCell` 只在打开文章时走 `URLSession` 现下现显；`ImageSession` 只有内存 `NSCache`，进程退出即丢；刷新订阅不会为当前正在看的内容做预取。正文先出来、图片长时间停在灰底。若改为刷新时把整个库（可超过 4000 篇）的图都拉下来，会占满磁盘，这不是可接受的策略。

改法（有上限的局部缓存，**不是全量预缓存**）：

- 缓存位置：应用容器内 `Application Support/Reader/ArticleImages/`（沙盒下即 `~/Library/Containers/dev.local.Reader/Data/Library/Application Support/Reader/ArticleImages/`），不写到项目目录或用户主目录的散落位置。
- 默认容量上限 **250MB**（在 200–300MB 范围内）。超出按 **LRU（最久未访问先删）** 淘汰到约 85% 上限。索引为同目录 `index.json`。
- 打开文章：先同步读内存/磁盘缓存，命中则立刻按真实尺寸排版显示；未命中再后台下载。正文不等所有图下完。
- 预取范围仅限：当前正在打开的文章、最近打开过的最多 8 篇、以及当前列表里即将看到的前 8 篇，每篇最多 6 张。刷新订阅也只对这个小范围预取，**不会遍历整个库**。请求去重、并发最多 4 路；失败 6 小时内不反复请求，灰底改为失败占位，不再空转。

改动文件：`Reader/Views/SidebarView.swift`、`Reader/Views/ReaderSplitView.swift`、`Reader/Views/Components.swift`、`Reader/Views/ArticleReaderView.swift`、`Reader/AppState.swift`、`Reader/Persistence/LibraryStore.swift`、`BACKLOG.md`。\n

#### 图片失败状态、重试与预取优先级（2026-11-26，约 9:03 PM PST）

用户反馈图片会长期停在灰色占位，失败状态不明确，也无法重试。这次沿用现有 `ArticleImages` 缓存，不改为全库预下载。

根因（有资料库与实测，不是单篇文章补丁）：

- 失败请求在进程内冷却 6 小时，且 `image(for:)` 直接返回空。活窗口若一直开着，失败图会一直是灰底。失败时只在灰块上画一个很小的照片图标，几乎看不出是失败，也没有重试入口。
- 刚完成的文章切换优化会取消「收集预取地址」，但已经提交给 `ImageFetcher` 的下载不会取消，和正文可见图共用 4 路并发，连点后当前文章的图可能排在过期预取后面。
- 只使用 `src` 的第一个可用值，容易拿到懒加载占位；`srcset` 取第一档而不是最宽档。清洗会丢掉 `<picture>` / `<source>`。`data:` 占位本身已能跳过，但管道仍不够稳。
- 日志用 `String(format: "%s", url.absoluteString)`，在本轮练习中触发 SIGSEGV；已改掉。

改法：

- 失败后显示「图片加载失败，点击重试」，点击立即清除冷却并重下。超过 1 秒仍未完成才显示「正在加载图片…」，禁止无限灰块。
- 可见图与预取分路：可见最多 4 路，预取最多 2 路。预取仍 6 小时冷却；正文可见图 2 分钟后可自动再试。
- 先带 Referer 请求，失败后再试一次不带 Referer。成功结果仍写入现有磁盘缓存。
- 解析时综合 `data-src` 等懒加载属性和 `srcset` 最宽候选，处理 `<picture><source>`。不引入新的图片解码库。本机 `NSImage` 可解码实测的 WebP 与 AVIF。

实测（正式库，Debug 练习；未申请屏幕录制，未对活窗口做长时间点选）：本机缓存目录约 65MB / 290 个文件。抽测 PNG / AVIF / WordPress WebP 代理均可解码（AVIF 1716×1382，约 2.7 秒冷取；另两张命中缓存）。Imgur 在探测时返回 HTTP 429，这类失败现在应显示重试而不是一直灰着。未跑 Instruments，没有编造卡顿帧率。

#### 正文图片比例、清晰度与点击放大（2026-11-27，太平洋时间约 7:30 AM PST）

用户反馈正文图片被压扁、过小、看不清，并以 Ben's Bites 的「How I got seduced」（2026-11-10）为目标节奏：保持原始比例、居中、文字清晰，说明用次级样式。本轮沿用现有 `NSTextView` 附件与 `ImageSession`，不引入新的图片库，也不做全库预下载。

根因（有资料库证据，不是单篇补丁）：

- `RemoteImageAttachmentCell` 在加载前把占位写成接近 `280×80` 的固定块。加载完成后 `onUpdate` 只调用 `invalidateIntrinsicContentSize()`，布局管理器仍按旧字形框排版，`draw(in:)` 把真实图片拉伸进占位框，于是失真、偏小。
- Substack 等源的 `srcset` 按逗号硬拆。地址里本来就有 `w_1456,c_limit`，拆完后最高档描述符落到 `fl_progressive:steep/https%3A…` 这种非绝对地址，分数还高于真正的 `src`。`resolveURL` 在没有 base 时返回空，图片块直接丢失。正式库里 Ben's Bites 多篇文章 HTML 有图（该篇 15 张），`body_json` 却是 0 个图片块。打开时 `loadBody` 只在 `body_json` 完全为空时才重新解析，所以这些图不会自己回来。
- 附件在行内靠左，没有单独的图片段距；点击图片只会在失败时重试，不能放大。

改法：

- 加载完成后按图片像素尺寸适配正文容器宽度：只缩小、不放大，保持宽高比，居中绘制；并 `invalidateLayout` / `ensureLayout`，不再沿用占位比例。去掉统一的固定显示高度。
- `srcset` 按候选项解析，不把 URL 内部逗号当分隔；`data-attrs` 里的原始 `src` / `srcNoWatermark` 优先，并解开 `/image/fetch/` 包装，避免只用缩略图。
- 打开文章时，若 HTML 含 `<img>` 而已存块没有图片，则在资料库队列外重新解析并写回 `body_json`。解析 `<figcaption>` 作为说明；说明用居中次级样式。图片上下留白 12–16 点（跟随用户段距，夹在该区间）。点击图片在当前阅读栏内放大查看，不另开窗口。
- 正文容器仍默认最宽 760 点、栏内居中，文字左对齐；简介改为斜体，沿用现有 typography token 与顶部来源品牌区。用户字号、行距、栏宽设置不变。

长期回归样本（真实库，已加入既有样本表）：Ben's Bites《How I got seduced》（图表、多张 GIF/PNG，横图与接近方形的长图）。打开该篇应出现图片而不是纯文字，图表保持比例、居中、可点击放大。其他含图样本仍以正文提取一节的表格为准（横图、竖图、长图、论坛配图、懒加载图等）。

改动文件：`Reader/Feeds/HTMLContent.swift`、`Reader/Persistence/LibraryStore.swift`、`Reader/Views/ArticleReaderView.swift`、`Reader/Theme.swift`、`Reader/Views/ArticleListView.swift`、`BACKLOG.md`。未推送，未改 v0.1.0，未提交。RSS 自动刷新的未提交改动仍保留。

请在当前 Debug 窗口打开《How I got seduced》以及提取表中带图的篇目，确认比例、居中、清晰度、说明样式和点击放大；阅读时列表不应被这次改动打断。

#### 正文图片偶发覆盖上文（2026-11-27，太平洋时间约 9:00 AM PST）

用户截图：A阿里技术《一个 7B 模型服务冷启动要 2 分半，我们把它压进了 12 秒》中，图与上一段（约「这件事没有简单到“删几个 import”的地步就可以结束。」）重叠，部分文字被挡住。问题偶发，不只出现在这一篇。

根因（接上一小节的附件排版，不是再叠占位空白）：

- `SelectableArticleBody` 用默认 `NSTextView()` 创建 `FittingTextView`。近期系统默认走 TextKit 2 的增量、按视口排版，而附件仍是 TextKit 1 的 `NSTextAttachmentCell`。上一轮在加载完成后调用的 `invalidateLayout` / `ensureLayout` 作用在兼容布局管理器上，并不总是重建 TextKit 2 的行片段，所以有时排版能跟上图片高度，有时行高仍按 120 点占位，图片按新高度绘制。
- `cellFrame(for:proposedLineFragment:…)` 的返回值应按文本容器坐标计算，原先用 `y = 0`。一旦布局管理器按容器坐标解释这个矩形，附件会被放到容器顶部或贴着旧基线向上增高，从而盖住上一段。更关键的是，行高常先问 `cellSize()`；该方法拿不到当前栏宽，只能返回 120 点占位或按过窄宽度算出的高度，而 `cellFrame` 随后按真实栏宽画出更高的图，行框来不及变高，图片就会盖住前后段落。占位在加载提示时还会从 120 压到 72 点，进一步放大这次尺寸变化。

改法：`FittingTextView` 改为 `init(frame:textContainer:)` 明确使用 TextKit 1，关闭非连续布局，并 `clipsToBounds`。图片加载完成后通过 `textStorage.edited(.editedAttributes)` 以及 `invalidateGlyphs` / `invalidateLayout` / `ensureLayout` 重建字形和行框，再更新 `intrinsicContentSize`，不整页重渲、不加固定空白、不延迟绘制。`cellSize()` 与 `cellFrame` 共用按当前行宽算出的尺寸；`cellFrame` 改为以 `lineFrag.origin` 为原点的容器坐标。图片始终参与正文流，按原始宽高比适配栏宽，上下间距仍是 12–16 点。加载提示不再把占位高度从 120 压到 72，以减少跳动。未改列表行样式、工具栏未读数、右侧来源品牌区和 typography token。

改动文件：`Reader/Views/ArticleReaderView.swift`、`BACKLOG.md`。未提交，未推送，未改 v0.1.0。

请在运行中的窗口打开该篇以及《How I got seduced》，分别看冷缓存和已缓存、快速滚动、切换文章、调整字号和拖动分栏时，图片是否还会盖住前后段落。

#### 正文图片裁切、摘要泄漏与统一渲染规范（2026-11-27，太平洋时间约 8:00 PM PST）

用户反馈同一条图片渲染链路上反复出现四类问题：加载失败、比例失真、覆盖正文，以及新出现的局部裁切。将裁切与摘要/文件名/替代文本泄漏并入本项，不另开任务。样本：烧饼论坛《不是哥们 ChatGPT Team 试用怎么 U 卡也能过》（资料库 id `2D69C8F2-5564-5066-A34A-FFFCED55DEEA`，约 2026-11-27 19:26），正文上方出现灰色重复简介（夹着 alt「image」），配图只露出一条深色横条和「目瞪口呆」图说，同一句正文在图下再出现一次。

根因（有资料库、缓存文件和排版代码证据，不是单篇补丁）：

- 摘要泄漏：`HTMLContent` 把 `alt` / `title` 无条件当作图说；论坛 `class="smoji"` 表情（如「目瞪口呆」）被升级成正文配图块，拆开句子并把 alt 写成图说。`plainText(from:)` 把图说算进文本，Feed 摘要里因此夹进「image」。`standaloneExcerpt()` 拿带「image」的摘要去和正文首段比较，认不出是同一段，于是阅读区再画出灰色斜体简介，正文开头又重复一遍。已存 `body_json` 的修复原先只在「HTML 有图且存储块图数为 0」时重解析；跳过表情后图数减少，这篇不会被自动清理。
- 局部裁切：缓存里的配图本身是完整的 1612×1157，不是源站裁过。更关键的是，图片段落沿用了正文的 `minimumLineHeight` / `maximumLineHeight` 锁定（按正文字高，约一行），TextKit 行框无法长到真实图片高度。`cellFrame` 仍按像素比画出整图，于是图向上溢出、被 `clipsToBounds` 裁成一条（只剩顶部或底部的深色栏），并盖住「我靠我本来看到…」这句上文。次要因素：`cellSize()` 第一次调用时 `lastLineWidth` 可能为 0，曾按宽度 1 算高度；占位还残留 `min(width, 480)` 和初始 `240×120`；加载后若只 `invalidateIntrinsicContentSize`，SwiftUI 在实现了 `sizeThatFits` 时不一定重新量高。绘制若跟 `NSImage.size` 而不是像素尺寸，源矩形也可能和排版框对不齐。预览区硬性 `maxHeight: 900` 不利于长截图，已改为按比例可滚动。

统一规则：只保留一套 `ArticleImageMetrics`。渲染宽度取正文栏宽与真实像素宽的较小值，高度按像素比计算，不放大、不固定高度、不使用 `aspectFill` / `scaledToFill`、不为正文图加宽度上限补丁。横图、竖图、长截图、图表同一规则。图片仍作为 TextKit 1 附件参与正文流（保留 `FittingTextView`、`relayoutImages`、容器坐标 `cellFrame`），加载完成后按真实尺寸更新行框，失败可点击重试，点击仍可在栏内放大。表情图不进入正文配图；通用 alt / 文件名不进入简介、正文或图说。上下留白仍是 12–16 点。未改列表行（摘要 74 点 / 简洁 56 点）和工具栏未读入口。

改法：

- 解析时跳过表情图；图说只保留可用说明；`plainText` 不再输出通用 alt。显示层对已有摘要做同样清洗，并放宽「摘要是否由正文裁出」的比较，避免灰条重复简介。`loadBody` 在存储块仍含表情图或通用图说时重解析并写回。
- 图片段落不再锁定 `min/maxLineHeight`，行高改由附件的真实像素尺寸决定。`cellSize()` 在尚无行宽时回退到 `ReaderTheme.readerMaxWidth`，不再用宽度 1。去掉 480 / 240 宽度补丁。用完整位图按比例画进目标框。加载完成后仍通过 `relayoutImages` 与 `intrinsicContentSize` 更新行框，不另加 `sizeThatFits`（曾把栏宽误当成 2 倍像素宽度，把横图算得过高）。预览改为按比例可滚动，不再把长图硬限制在 900 点内裁看。渲染时再次跳过表情 URL 和通用图说。

回归清单（须在运行中的 Debug 窗口逐项确认，不能只看编译）：烧饼论坛该篇（整图可见、无灰色「image」简介、无「目瞪口呆」图说、句子不被拆开）；A阿里技术《一个 7B 模型服务冷启动要 2 分半，我们把它压进了 12 秒》（「删几个 import」配图不再盖住文字，文首署名不被蓝色条挡住）；Ben's Bites《How I got seduced》；以及正文提取表中的既有样本（v2ex 图片帖、其他烧饼配图、Hugging Face、OpenAI 预告等）。并检查冷/热缓存、快速滚动、窗口与分栏缩放、字号变化、切换文章。

实机验收（2026-11-27，太平洋时间约 8:26 PM PST，单窗口 Debug）：烧饼论坛该篇通过——配图按 1612×1157 原比完整显示（栏宽 570 点时截图像素约 1140×818），上文「我靠我本来看到有个 ChatGPT Team 5 席位试用」可见，无灰色「image」简介，无「目瞪口呆」图说，点击可放大并滚动预览。A阿里技术该篇文首通过——署名「原创 徐子雯 张琦 2026-11-27 18:01 浙江」在首图上方可见，首图不再收成一条蓝杠，图下「少做一点、并行做一点…」未被挡住。该篇「删几个 import」段的近景截图、Ben's Bites《How I got seduced》、以及 v2ex / 其他烧饼 / Hugging Face / OpenAI 预告等样本的逐项实机复核，本轮未做完。进程重启后走磁盘缓存，图片能立刻按真实比例排版。

改动文件：`Reader/Feeds/HTMLContent.swift`、`Reader/Models/Models.swift`、`Reader/Persistence/LibraryStore.swift`、`Reader/Views/ArticleReaderView.swift`、`Reader/Theme.swift`、`BACKLOG.md`。未提交，未推送，未改 v0.1.0。

#### 统一根因修复与验收（t369u，2026-11-28，太平洋时间约 12:17 AM PST）

暂停新功能，在本地基线 `df628b0` 之上合并处理图片渲染/加载、正文清洗、历史文章时间与窗口回弹，不另开平行任务文档。完整记录见仓库根目录 `FIX_ACCEPTANCE.md`。未改 v0.1.0，未推送，未改列表行高（摘要 74 点 / 简洁 56 点）和工具栏未读入口。

图片：`ArticleImageMetrics.sanitizedColumnWidth` 避免把 2 倍像素宽当成点宽；图片段落只保留段前 12–16 点间距。加载：主线程只走内存缓存，磁盘读取与解码放到后台，去重和 80 张 / 32MB 内存、250MB 磁盘、可见 4 路 / 预取 2 路的上限不变。正文：解析跳过导航/页眉页脚/广告容器，剥离文件名与导航残渣，展示时去掉与简介重复的首段；打开已存文章若仍含残渣则重洗。时间：JSON 不再把 `date_modified` 当发表时间，upsert 保留已有 `published_at`，「今天」按 America/Los_Angeles。窗口：`WindowPlacement` 不再在移动或改标题时夹原点，只在缩放结束时约束尺寸。

验收：Debug 已写入项目 `.derivedData`，当前唯一实例 PID 78418（2026-11-28 12:11:49 AM Pacific）。后半段不再操作活窗口，故样本清单中须看画面的项目均标 **未验证**；资料库只读确认 OpenAI News 2024 文的发布时间仍为 2024 年。请在该窗口内按 `FIX_ACCEPTANCE.md` 的表格自行验收后再继续开发。

改动文件：`Reader/Views/ArticleReaderView.swift`、`Reader/Views/Components.swift`、`Reader/Views/VideoListView.swift`、`Reader/Views/ReaderSplitView.swift`、`Reader/Theme.swift`、`Reader/Feeds/HTMLContent.swift`、`Reader/Feeds/FeedParser.swift`、`Reader/Feeds/LibraryImport.swift`、`Reader/Persistence/LibraryStore.swift`、`Reader/AppState.swift`、`FIX_ACCEPTANCE.md`、`BACKLOG.md`。未提交，未推送。

续（同一晚，正-it之家《全新实景视图特斯拉 FSD…》）：用户截图里右侧几乎只有「小米汽车 世界模型 2.0」大图和空白，以为正文被清洗掉或串了广告。只读资料库表明这是同一篇文章的第二张图，16 块正文完整，清洗并未删除特斯拉导语和首图。根因是换文章时 `ReadingScrollPreserver` 仍沿用上一篇的滚动位置，长文中靠近顶部的偏移就会把标题和文首顶出可视区。已按文章 id 重置到顶部，并在换篇时关闭图片预览。活窗口验收见 `FIX_ACCEPTANCE.md`，本轮标为未验证。

续（稍后，t374u，正文图下大片空白）：用户又指出很多文章正文里仍有大块无意义空白，并给出烧饼论坛 DediRock 黑五文（图与「官网 AFF」之间）和掘金幂等性文（「验票三部曲」标题被大片白顶到窗底，顶上一条细黑带）两张截图。这与上一则换文章滚动位置不是同一问题。两篇 `body_json` 在可见内容之间都没有空段落或 spacer；DediRock 定价图是完整的 499×267，掘金首图是完整的 726×732 深色架构图。根因是 `RemoteImageAttachmentCell.cellFrame` 使用了容器坐标 `y = lineFrag.origin.y`，TextKit 1 将其当作行框局部坐标并加进行高，图下空白大约等于该图在文中的位置。已改回 `y = 0`（相对提议行框）；离屏实验确认绘制位置仍正确，占位升高后不会盖住上文。增加 `ArticleImageMetrics.selfCheck()`。未回退换文章回顶、T-13 列表行或 T-17 工具栏未读。库内约 1141 篇「首图不在文首」的文章属于同一模式，详见 `FIX_ACCEPTANCE.md` 第 9 节。烧饼这篇另有 6 个 HTML5 未闭合的套餐表因 `parseTable` 收格条件过严被丢掉，那是内容缺失而非这块空白，本轮未改。


### 联动式分栏（Cascading Resize，2026-11-26，太平洋时间约 3:53 AM PST）

任务：重新梳理三栏尺寸约束与拖拽联动。编号按用户约定：1 号线为窗口左边界，2 号线为订阅栏与内容列表之间，3 号线为内容列表与正文之间，4 号线为窗口右边界。要求向左拖 3 号线时，列表未到下限只动 3 号线；列表到下限后不再被压缩，2、3 号线同步左移并压缩侧栏；侧栏到迷你下限后两条线一起停住。反向拖动应连续、自然。文章、视频和未来的文档列表共用同一套规则。

架构问题（不是阈值数字）：`NSSplitView` 默认只改被拖分隔线两侧的相邻栏。此前 `constrainSplitPosition` 把 3 号线的下限锁在当时的 2 号线位置（`listOrigin`），列表触底后 3 号线停住、2 号线不会跟着走，正好是「一条线停滞、另一条继续挤压」。`mouseDown` 仍把拖动交给原生单线跟踪，松手才 `setPosition` 吸附，无法在拖动中联动两条线。中栏仍可收到 0。继续叠自定义分隔线或只改阈值解决不了这个问题。

改法：只保留一套 `ReaderSplitLayout` 求解器，同时给出侧栏和列表宽度，再一次 `setPosition` 落到两条分隔线。拖动 3 号线时先保持按下时的 2 号线；列表将低于下限则列表钉在下限、两条线一起动。拖动 2 号线时先保持按下时的 3 号线；列表将低于下限则列表钉住、压缩阅读区。反向时先把被按住的那条线送回按下位置，再单独移动当前线。窗口缩放走同一求解：先尽量保住侧栏和列表，不够时再收到迷你宽度和列表下限，阅读区不低于下限。命中分隔线时不再调用 `super.mouseDown`，避免原生单线拖动和 `setPosition` 抢同一对位置。不画第二条线，不靠隐藏视图假装折叠。迷你态仍只看 `NSSplitView` 子栏实际宽度，松手吸附到 76pt，不吸附到 0、不让侧栏消失。双击 2 号线仍切换迷你/展开；双击 3 号线不再把列表收到 0。文章与视频共用这一套分栏，没有按模式分叉。

最终尺寸（点）：

- 展开侧栏：200–320；理想 220
- 迷你侧栏：76；松手 ≤140 吸附到 76，140–200 弹回 200
- 中间列表下限：280（对照现有文章列表 13/12/11 字号与视频列表 96×54 缩略图后的剩余约 160 点标题区，280 暂不抬高；若实机裁切再调）
- 阅读区下限：360
- 窗口最小：76 + 280 + 360 + 两条分隔线 ≈ 718 × 440

验收：`xcodebuild` Debug arm64 **成功**。`--exercise-split-drag`：`SplitDragExercise PASS cascade=true reverse=true layoutAligned=true minsHeld=true`。求解器覆盖 3 号线单独移动、列表触底后与 2 号线同步、侧栏到 76 后两条线同停、反向先恢复侧栏再放开列表；2 号线触底后推动 3 号线；窗口缩到最小宽度仍保住 76 / 280 / 360。实机 `setPosition` 后相邻栏对齐，列表不低于 280，侧栏不低于 76。本机无屏幕录制权限，不能代为截屏或亲手拖窗口。请在正在运行的窗口里再确认手感：单独拖 2、3 号线，触底后的联动与反向恢复，窗口缩放，迷你侧栏进出，以及文章/视频模式切换，不应出现文字裁切、图标重叠、分隔线残留或布局跳变。

改动文件：`Reader/Theme.swift`、`Reader/Views/ReaderSplitView.swift`、`BACKLOG.md`。未改排版、视频会话、图片缓存或订阅源/文件夹管理。未推送。

### 窗口移出屏幕后回弹（t369u，2026-11-28，太平洋时间约 12:17 AM PST）

根因：`WindowPlacement.fit` 在 `didMove` 和标题 `applyChrome()` 时把窗口原点夹进 `visibleFrame`，拖出屏幕会被弹回。已改为只在缩放结束或屏幕变化时约束尺寸、不改原点，允许窗口部分留在屏幕外。最小尺寸与位置约束分开。分栏 `setPosition` 不应再带动整个窗口。活窗口中的真实拖动验收见 `FIX_ACCEPTANCE.md`，本轮标为未验证。

## 文章列表与正文排版（2026-11-26，太平洋时间约 2:50 AM PST）

### 需求

只优化中间文章列表与右侧正文的排版，以及标题点击交互。不改侧边栏、迷你侧边栏、分栏、视频阅读、图片缓存策略、导入和未读逻辑。

列表：每行统一为标题（最多两行）、次级颜色简介（最多两行）、底部信息栏（左来源、右时间）；来源 Logo 在标题左侧并与标题顶部对齐；未读蓝点独立且各行对齐；行高随内容变化，单行标题下方不留大块空白；时间不与来源、标题或简介混排。

正文：顺序为标题、单独一行的发布时间、简洁元信息（作者、来源，缺项隐藏）、独立简介（较弱样式）、完整正文。点击标题在当前阅读区打开原始网页，不另开外部浏览器，不增加原文卡片或「打开原文」按钮，不展示大段原始 URL。无独立简介时直接展示正文，不把首段再当简介，不生成简介。正文左对齐，阅读容器整体居中；字体层级与间距全源统一。

### 实现

- 列表去掉固定 86/68 行高和标题 32pt 占位。`ArticleRow` 改为三层结构，时间单独右对齐。设置里「列表显示摘要」仍可隐藏简介层。
- 数据模型有 `excerpt` 字段。订阅源若提供 summary/description 会写入该字段，否则刷新时用正文前 80 字生成列表摘要。正文区用 `standaloneExcerpt()`：仅当简介非空、正文已加载、且与正文开头不是同一段文字时才显示；否则跳过，不虚构简介。
- 点击标题在阅读区用 `WKWebView` 打开原文；顶部用小号无边框「返回文章」回到解析正文。切换文章会退出网页。菜单「打开原文」（⌘⇧O）仍在外部浏览器打开，未改其它功能。

### 列表显示模式切换（T-13，t346u，2026-11-26，太平洋时间约 8:41 AM PST）

在现有 `ArticleListView` / `ArticleRow` 上增加显示模式切换，不新开列表组件，不增加数据请求。右侧正文、阅读排版、视频布局、字幕、提取、侧栏、分栏和订阅管理未改。

- 列表顶部（标题行右侧）提供分段开关：「简洁」「摘要」。文案为中文，不用设置页作为唯一入口；设置 › 阅读里原有的「列表显示摘要」与该开关共用同一偏好。
- **简洁模式**为默认：显示未读点、来源 Logo、最多两行标题，左下角来源名称、右下角发布时间；不显示摘要。
- **摘要模式**保留当前带简介的行布局（标题下最多两行摘要，底部仍是左来源、右时间）。
- 行高随标题和摘要的实际行数变化，不设固定行高。文章之间用 1 点、低对比分隔线；选中行及其下一行不画分隔线，以免压在选中底上。
- 偏好键 `articleListDisplayMode`（`compact` / `excerpt`），默认 `compact`。不再使用旧键 `showExcerpt` 的默认值 `true`，以便当前窗口落到简洁模式。

改动文件：`Reader/Views/ArticleListView.swift`、`Reader/Views/SettingsView.swift`、`Reader/ReaderApp.swift`（仅截图用列表预览与同一偏好对齐）、`BACKLOG.md`。未推送。未创建项目副本。

请用户在运行中的窗口确认：启动后列表为简洁模式、顶部开关可立刻显示或隐藏摘要且不重新拉取、重启后偏好仍在、标题最多两行、分隔线细而浅、右侧正文排版不受影响。无屏幕录制权限，本轮没有对活窗口做长时间点选。

### 统一列表高度并移动显示模式设置（2026-11-26，太平洋时间约 7:00 PM PST）

在上一轮显示模式之上，统一同一模式内的条目高度，并把切换入口从列表顶部移到设置。不改右侧正文、视频、字幕、分栏、订阅管理，也不做文章快速切换的性能优化。未打包、未发布新版本。

- **简洁模式**：所有条目使用同一固定高度。标题固定预留两行（`lineLimit` 为 2，超出省略），单行标题顶部对齐，不因字少缩短行高。来源 Logo 尺寸与顶部对齐位置统一，即使暂时没有图标也保留 18 点方位。来源在左下、时间在右下。选中背景、内边距、圆角和分隔线位置一致。未读蓝点保留，已读条目同样预留圆点位置。
- **摘要模式**：使用独立的统一高度，额外为简介预留两行空间；没有简介的条目高度仍与有简介的条目相同。
- 行高由系统字体度量计算：用 `NSLayoutManager.defaultLineHeight` 分别取标题 13 点 Regular/Semibold 的较大值、简介 12 点、来源/时间 11 点，再乘行数并加上 Logo、行距和上下 8 点内边距。窗口缩放或拖动分栏时标题可以换行，但同一模式下条目高度不变。
- 列表顶部的「简洁 / 摘要」分段开关已移除。选项改到 **设置 › 外观 › 文章列表样式**，界面外观（跟随系统 / 浅色 / 深色）一并放在该页。设置 › 阅读里的「列表显示摘要」开关已去掉，避免两处入口。仍使用偏好键 `articleListDisplayMode`，默认 `compact`，更改立即生效并持久化。
- 切换样式时不改变当前选中文章。切换前记下列表中最先可见的条目，行高更新后滚回该条，避免跳到列表顶部。

改动文件：`Reader/Theme.swift`、`Reader/Views/ArticleListView.swift`、`Reader/Views/SettingsView.swift`、`BACKLOG.md`。未提交，未推送，未纳入 v0.1.0 发布包。

请在运行中的窗口确认：简洁模式下各行等高、单行标题顶部对齐且不裁切、已读仍留蓝点位置、Logo 对齐；摘要模式同样等高；设置里更改样式立即作用于当前列表且选中项和滚动位置仍在；重启后偏好保持。本机无屏幕录制权限，不能代为拖动分栏或逐项点选验收。

#### 列表标题与简介改为紧凑排列（2026-11-27，太平洋时间约 7:30 AM PST）

用户反馈标题和简介被弹性空白撑开。根因是标题、简介各自用两行的 `minHeight` / `maxHeight` 占住空间，单行标题下方会空出一行。本轮保持已经交付的统一行高（简洁 67 点、摘要 101 点，公式未改），同一模式内各行仍等高。标题和简介按实际行数紧凑排列（仍最多两行），来源固定左下、时间固定右下，中间只用 `Spacer` 把元信息推到底部，不再把标题和简介彼此撑开。

#### 去掉中间列表的重复标题与未读数（2026-11-27，太平洋时间约 7:50 AM PST）

中间栏顶部原先重复显示订阅源/集合名称和「N 篇未读」，并带分隔线。该头部已去掉，列表从工具栏下方直接开始。名称仍在顶部工具栏，未读数以 11 点灰色文字放在标题旁边（有未读显示「N 篇未读」，否则「N 篇」）。右侧正文顶部居中的来源 Logo 与名称未改。列表行样式与刷新、未读计数、选中逻辑未改。

#### 按确认方案统一列表行布局（2026-11-27，太平洋时间约 8:30 AM PST）

此前简洁 67 点 / 摘要 101 点的两行标题与简介占位，以及中间 `Spacer`，已由本轮整体替换，不再叠加补丁。复用现有 `ArticleListView` / `ArticleRow`，两种模式各用一套 `ArticleListLayout` 轻量参数（`ArticleListDisplayMode.layout`），不新增组件或依赖。右侧正文、工具栏标题与未读数（上一小节已去掉中间列表头部）、刷新调度与视频布局未改。显示模式开关仍只在 **设置 › 外观 › 文章列表样式**，主界面不加控件。

字体为 macOS 系统字体（英文 SF Pro，中文苹方）。标题 16 点 Semibold，始终同一字重，选中或未读不改变尺寸和字重；未读仍靠固定位置的蓝点表示。简介 11.5 点 Regular、次级灰色；来源与时间 10.5 点 Regular，左来源、右时间。Logo 26×26 点，独立于文字区并垂直居中，与文字间距 10 点。上下内边距 10 点。选中为系统蓝、圆角 6 点。分隔线为极浅色、1 个物理像素。

摘要模式为三层单行结构：标题、简介、来源/时间；标题与简介超出以省略号截断。简洁模式去掉简介层并按同一套度量重算行高，不保留简介占位。行高取 `NSLayoutManager.defaultLineHeight` 与字形上下延伸的较大值并向上取整，加上 4 点层距和上下 10 点内边距：简洁 56 点，摘要 74 点。悬停截断标题时用系统 tooltip 显示完整标题。拖动分栏时标题单行截断，不溢出或重叠。

改动文件：`Reader/Theme.swift`（新增 `ArticleListLayout`）、`Reader/Views/ArticleListView.swift`、`Reader/Views/SettingsView.swift`（仅更新样式说明）、`Reader/ReaderApp.swift`（截图预览与新参数对齐）、`BACKLOG.md`。未提交，未推送，未改 v0.1.0。

请在运行中的窗口确认：简洁行高明显低于摘要且无简介空白；两种模式各自等高；标题始终 16 点 Semibold；悬停截断标题可见全文；未读蓝点位置固定；选中不改变尺寸和字重；设置中切换样式立即生效；拖动分栏不裁切文字。

### 原文查看白屏与加载过慢（2026-11-26，太平洋时间约 4:50 AM PST）

根因不只是「网慢」，更是查看器的结构：

- 点击标题后，正文与网页是互斥切换：`isShowingOriginal` 为真就卸掉文章，立刻挂上一个新的空 `WKWebView`。`makeNSView` 每次都新建视图，返回文章时销毁。加载完成前阅读区是空白（再加 `drawsBackground = false`），看起来像长时间白屏。并没有等到 `didFinish` 才显示，而是一上来就把正文拿走了。
- `updateNSView` 用 `view.url != url` 决定是否重新 `load`。首次更新时 `view.url` 往往还是 nil，RSS 地址若再经跳转也会对不上，于是刚发出的请求被取消并再发一次。
- 没有复用实例，进程与连接都是冷的。配置未显式指定 `WKWebsiteDataStore.default()`，也未设置 Safari User-Agent；ATS 已是 `NSAllowsArbitraryLoads`，与 Safari 的差距不在 ATS。点击路径上没有同步网络或重 HTML 解析，主线程不是瓶颈。
- 同一网络下用 curl 测主文档：这三篇都没有重定向。耗时主要在 TLS 和 TTFB（量子位首次 TLS 约 5.34 秒、TTFB 约 5.83 秒；V2EX TTFB 约 2.13 秒；chipsandcheese / Hacker News 条目 TTFB 约 5.50 秒）。应用内首屏与 TTFB 同一量级；完整 `didFinish` 还会等子资源，冷启动时一篇 Hacker News 外链曾到约 36 秒。所以不能等整页完成再显示。

改法：新增 `OriginalPageSession`，全应用复用一个原文 `WKWebView`。使用系统默认持久化 `WKWebsiteDataStore`（与视频播放器同一仓库，不新开 identifier），但用独立 `WKProcessPool`，避免和视频进程互相干扰。点击标题后立刻出现「正在打开原文…」、系统强调色细进度条（`estimatedProgress`）和「取消」；正文保留到 `didCommit` / 首屏，再揭开已在布局中的网页，支持渐进渲染（`suppressesIncrementalRendering = false`）。超时 25 秒仍无内容则提示并提供「重试」；失败不把已画出的页面打回白屏。返回文章只卸下视图、不销毁实例；再点同一篇可直接复用已打开的页面。请求走协议缓存，不为整个资料库预取原文。菜单 ⌘⇧O 仍在外部浏览器打开。

实测（本机同一网络，资料库已有文章；时间毫秒）。`first` 为该进程内第一次导航，`revisit` 为强制再导航（走协议缓存），`reopen` 为复用已打开页面：

| 来源 | 篇目 | 首次 commit / 首屏 / 完成 | 再次导航 commit / 首屏 / 完成 | 再打开（复用） |
| --- | --- | --- | --- | --- |
| 量子位 | 《顶尖商用级AI视频每秒只要5毛…》 | 6888 / 6937 / 13925 | 677 / 672 / 2396 | 0 |
| V2EX | 《DeepSeek 开源的 super-agent…》 | 1775 / 2125 / 8538 | 563 / 2710 / 3304 | 0 |
| Hacker News | 《Qualcomm's Oryon 3 Reaches the Top》（外链 chipsandcheese.com） | 1551 / 1565 / 6645 | 576 / 603 / 1690 | 0 |

更早一次进程里、在默认仓库尚无该页缓存时，量子位首屏约 6386、完成约 10802；V2EX 首屏约 3925、完成约 8773；上述 Hacker News 外链首屏约 3797、完成约 36401。Safari 的首屏无法在不打断用户浏览器、且未开启「允许来自 Apple 事件的 JavaScript」的前提下公平自动计时。同机 curl 主文档时间只能作为网络下限，不是 Safari 完整排版时间。

改动文件：`Reader/Views/OriginalPageSession.swift`、`Reader/Views/ArticleReaderView.swift`、`Reader.xcodeproj/project.pbxproj`、`BACKLOG.md`。未改分栏、排版、视频会话、图片缓存或订阅管理。未推送。未预加载全部文章，未引入新的浏览器内核。

### 正文提取完整性与结构化渲染（t340u，2026-11-26，约 7:40 AM PST）

用户对照烧饼论坛原网页：页面有完整彩色终端输出、代码块、分类标签和结构，阅读模式却只剩被压平的少量纯文本。本轮用资料库与 RSS/原网页实样对照，不以想象截图为依据。

链路结论（问题发生在两环，不是单独的渲染 bug）：

1. **RSS 原始数据**：烧饼论坛 `https://sb.sb/rss.xml` 没有 `content:encoded` / `content`，只有 `<description>`。50 条里多数短帖是完整短文（例如《今天是哪些大佬，在游戏区给新晋赌王助力了？》85 字，以「！」收尾），6 条是约 200 字截断摘要。资料库中该源 115 篇 `plain_text` 最长正好 200 字，均值约 55 字。案例 `[NQ 留档]bero 12o`（`https://sb.sb/t/23640/`）RSS 正文 200 字、标签「主机」，被当成完整正文写入。
2. **正文提取 / 清洗**：即使拿到完整 HTML，旧 `HTMLContent.blocks` 仍会丢掉 `pre`/`code`/`table`、把空白折叠，并在 80 块处截断。原网页 `post-content` 里有带 `ansi` / `ansi-fg-*` 的终端报告，这些结构无法进入旧块模型。
3. **本地存储**：`article_contents` 只存 `plain_text` 和 `body_json`，不保留原始 HTML，也没有完整 / 仅摘要 / 提取失败状态。刷新订阅时用摘要覆盖后无法还原颜色和缩进。
4. **渲染**：`ArticleBodyRenderer` 只能画段落、标题、引用、列表和图片，没有代码块与表格，更没有等宽横滑和复制。

原网页对照（同一篇 bero 12o，离线保存的真实页面）：`WebPageExtractor` 在修正选择器分词和打分后，选中通用的 `post-content`（不是为烧饼单独写排版）。得到 4 个小标题、2 个 `ansi` 代码块（约 5886 字、1060 个带颜色的 span、最大缩进 26 空格）、2 张图和 1 段说明，状态为完整。不再把面包屑、作者栏和「发表回复」收进正文。

改法（复用现有解析与渲染模块，不另起管道，不引入大型依赖，不用 AI 补写原文，不批量抓历史页面）：

- `FeedParser` 优先 `content:encoded` / `content` / `content_html`，并记录是否用了完整正文栏；写入 RSS `category` 到元信息。
- `HTMLContent` 按节点解析，保留 `pre`/`code`/`table`、缩进、换行，以及 `ansi-fg-*`、`style="color"`、粗体等有意义的颜色；取消 80 块上限。安全清洗仍不执行不可信脚本。
- 库表增加 `content_html`、`content_status`、`content_source` 和 `articles.tags`。打开文章时若状态是「仅摘要」，才按需抓取该篇原网页并写回；已从原网页得到的完整正文不会被后续 RSS 摘要覆盖。网络失败保持「仅摘要」，下次打开可再试。提取到的内容没有明显增益则记为「提取失败」。
- 阅读区对代码使用等宽字体、横向滚动和「复制」；表格可横滑。元信息可显示分类标签。状态文案为「这篇目前只有摘要，正在获取完整正文…」「已获取完整正文。」「未能提取完整正文。可以点击标题在当前阅读栏查看原网页。」仍可点击标题在当前阅读栏打开原文，不加显眼的「打开原文」按钮。
- 未改正文主题字体、分栏、播放器、字幕或订阅管理。

实样（订阅源快照，用同一套解析，不编造渲染截图）：

- 烧饼论坛：50 条中 44 条完整短帖、6 条仅摘要。`[NQ 留档]bero 12o` 为仅摘要；打开后应按需取得完整带色终端正文。
- V2EX 技术：50 条中 49 条带 Atom `content`。代码与表格可保留（如《cc_task: 用 C 语言写 async/await 协程，还有闭包》含代码和表）。1 条无正文栏记为提取失败；个别只有标记、抽不出文本的条目仍为仅摘要。
- Hacker News：只有 `description`。部分条目是评论区短摘要（仅摘要），打开后会按文章链接按需抓取外链，外链若是动态页可能仍失败，可点标题看原网页。长讨论帖可被判为完整。
- arXiv cs.AI：398 条摘要约 1100–1900 字，全部视为完整的 RSS 单元（摘要本身即该源提供的正文，不自动下 PDF）。
- 普通技术博客（GitHub Blog）：10 条均有 `content:encoded`，全部完整；长文超过旧的 80 块上限仍保留（例如《GitHub availability report: October 2026》89 块），代码和表格可解析。

技术限制：动态组件、需登录的正文、以及原网页里非正文的特殊控件仍无法变成阅读模式结构。有意义的颜色只保留标记里写明的色值，终端背景色与动画不还原。V2EX 等源的「提取失败 / 仅摘要」仍取决于源是否给出正文，不会猜测补写。活窗口中的最终观感请用户打开上述文章验收。未推送。

改动文件：`Reader/Models/Models.swift`、`Reader/Feeds/HTMLContent.swift`、`Reader/Feeds/FeedParser.swift`、`Reader/Feeds/LibraryImport.swift`、`Reader/Persistence/Database.swift`、`Reader/Persistence/LibraryStore.swift`、`Reader/AppState.swift`、`Reader/Views/ArticleReaderView.swift`、`Reader/ReaderApp.swift`、`BACKLOG.md`。

#### 提取误判与按需补全文（2026-11-26，约 9:03 PM PST）

用户反馈部分文章仍抽不出完整正文，纯图片帖会被当成提取失败。这次审查了从 RSS 字段、HTML 清洗、完整性判断到按需抓取原网页的整条链路，没有为单篇文章写死规则。

根因（正式库 5,227 篇）：

- 历史回填把 `plain_text` 为空的条目一律标成失败，**不看是否已有图片块**。之后按需抓取只对「仅摘要」或「未知且像截断」发动，**失败状态再也不会去抓原网页**。库中 1,041 篇空正文失败（Hugging Face 919、OpenAI 108 等）。Hugging Face `feed.xml` 实测只有 title/link，没有 description；这些文章只能靠打开时抓原网页。
- 完整性判断过度依赖字数。OpenAI 等源的 RSS 只有一两句完整导语，被标成「完整」后不再抓取；1,320 篇 OpenAI 文章平均仅约 166 字、`content_html` 为空。烧饼里「image.jpg 水一贴」「image.webp 满屏都是你」这种文件名短帖也被当成完整正文。
- `isRicher` / `contentScore` 在纯图片、无文字时视为 0，原网页里的配图正文会被丢掉。
- RSS 不读取 `enclosure` / `media:content`。原网页抽取没有 `blog-content`、`topic_content` 等常见容器，且可能被整页导航/回帖/勋章等「更大」的块比下去。
- 切换文章时的 Latest Wins 不会取消当前篇已开始的补全；切走后忽略过期写回。这一条保持不变。

改法：纯图片或图片+文件名视为完整正文；仅有短 description、无图、无代码表时视为摘要，打开后再按需抓原网页；已有可展示正文时，页面没有增益**不降级为失败**。失败而从未成功抓过原网页的条目，打开时会再试；抓过但仍失败的可用「重新提取」。原网页优先使用紧凑正文容器的**第一处**（避免论坛回帖或整页勋章），若旧结果像导航/回帖chrome，允许用更干净的正文覆盖。RSS 会把图片 enclosure 并入正文。不爬取整个库，不用 AI 补写。

回归样本（均为用户资料库中的真实条目）与实测：

| 类别 | 订阅源 | 篇目 | 修复前（库内） | 修复后（按需抓取，Debug 练习） |
| --- | --- | --- | --- | --- |
| 纯图片帖（误判失败） | v2ex技术 | 服务异常修复一天没搞定？ | failed/rss，0 字、1 图 | complete/page，131 字、2 图（约 1.2 秒；仍带少量列表chrome） |
| 纯图片帖（误判失败） | v2ex技术 | 现在 google 登录要刷脸了？ | failed/rss，0 字、1 图，应再抓 | 未在练习中强制写入，打开时应同样按需抓取 |
| 论坛配图（RSS 仅文件名） | 烧饼论坛 | 上课 好无聊🥱 | complete/rss，13 字、0 图 | complete/page，13 字、1 图（约 2.2 秒；中间一次曾误收整页 39 图，已用更紧容器纠正） |
| 论坛 WebP 配图 | 烧饼论坛 | 满屏都是你! | complete/rss，16 字、0 图 | complete/page，16 字、1 图（约 2.4 秒） |
| 论坛短帖含图 | v2ex | 旧手机用上了 | complete/rss，20 字、2 图 | 本地已完整，不重复抓取 |
| 论坛长文/代码块 | 烧饼论坛 | [NQ 留档]bero 12o | 已是 complete/page，5937 字、2 图 | 保持 |
| 技术博客/代码块 | v2ex技术 | cc_task: 用 C 语言写 async/await 协程，还有闭包 | complete/rss，1362 字 | 保持 |
| 技术博客（RSS 无正文） | Hugging face | Building on Nemotron 3.5 Parse: Open Data, Fine-Tuning, and Faster Inference | failed/rss，空 | complete/page，10471 字、35 图（约 2.3 秒；文首可能有少量站点导航字） |
| 长技术文 | 掘金 | 华为前端项目实操搭建指南｜从空白文件夹到可运行后台 | complete/rss，5338 字、2 图 | 保持 |
| 长文 | 虎嗅 | 杰弗里·萨克斯：从3000年历史看，西方中心只是短暂例外，亚洲正重新归位 | complete/rss，8890 字、2 图 | 保持 |
| 普通资讯/通讯 | bestblog英文高质量 | Cognition 如何用 2.7 倍的工程团队合并 40 倍的 PR | complete/rss，1283 字 | 保持 |
| 普通资讯（RSS 仅为导语） | OpenAi news | GPT-6 models demonstrate intrinsic protein-design capabilities | complete/rss，135 字、0 图 | complete/page，28170 字、14 图（约 4.0 秒） |
| 原网页懒加载图 | Hacker news | Euro-Office comes to your desktop with the Nextcloud Office Desktop app | 已是 complete/page，16661 字、37 图 | 保持 |
| 普通资讯/代理图片 | 小米技术 | 小米 × CNCC 2026，亮点预告！ | complete/rss，44 字、4 张代理图 | 本地已有图，未再抓（微信原文常需登录，未编造成功） |
| 图表/GIF/横图（长期图片排版样本） | Ben's Bites | How I got seduced | complete/rss，正文约 6537 字，HTML 有 15 张图，但历史 `body_json` 为 0 个图片块 | 打开时应按 HTML 重新解析并显示原图（优先 data-attrs / 解包后的地址），保持比例、居中；点击可在当前栏放大 |

`HTMLContent.selfCheck` 在同一练习中失败数为 0。未打包、未改 v0.1.0、未提交。列表行高与切篇性能的未提交改动仍保留。

请在活窗口打开上表篇目，确认：纯图片帖不再显示提取失败、导语源能补出全文、失败图片出现「点击重试」、切篇时列表仍跟手，并且可以用「重新提取」或点标题看原网页。

改动文件：`Reader/Feeds/HTMLContent.swift`、`Reader/Feeds/FeedParser.swift`、`Reader/Feeds/LibraryImport.swift`、`Reader/Persistence/LibraryStore.swift`、`Reader/AppState.swift`、`Reader/Views/Components.swift`、`Reader/Views/ArticleReaderView.swift`、`BACKLOG.md`。

改动文件：`Reader/Theme.swift`、`Reader/Models/Models.swift`、`Reader/Views/ArticleListView.swift`、`Reader/Views/ArticleReaderView.swift`、`BACKLOG.md`。

#### 正文清洗补充（t369u，2026-11-28，太平洋时间约 12:17 AM PST）

补强现有提取路径，不另开任务、不用 AI 改写原文。解析跳过 `nav` / `header` / `footer` / 广告与分享容器；去掉导航残句和独立附件文件名；阅读区若已显示独立简介，则去掉重复的正文首段。打开已存文章时，若块里仍有残渣则按 `content_html` 重洗并写回。纯图片帖仍视为完整正文。活窗口中的 AIHOT 等样本见 `FIX_ACCEPTANCE.md`，本轮标为未验证。

## 阅读字体排版（T-5，2026-11-26，太平洋时间约 3:05 AM PST）

### 原因

正文和标题偏粗、生硬，主要不是列表结构问题，而是阅读字体与界面字体没有分开，标题统一用了 Semibold，正文走系统字体 API 且行距只加了 3–6pt，中英文混排也没有稳定的字族回落。旧设置里只有「系统字体 / 衬线字体」，衬线还不是 Georgia。

### 实现

建立统一的 `ReadingTypography`（`Theme.swift`），标题、时间、来源、简介和正文都从这里取字体与段落样式，不再在各个 View 里散写字号和字重。

- 界面、侧栏、文章列表仍用系统字体，不改上一轮已验收的三层列表结构。
- 中文正文默认苹方 Regular（`PingFangSC-Regular`）；标题使用 Medium，不用 Semibold / Bold。
- 西文可选 SF Pro Text（系统字体 API，正文尺寸下即为 Text 光学尺寸）或 Georgia；这两种都会把中文回落到苹方。旧值 `system` / `serif` 分别映射为苹方 / Georgia。
- 行高改为 `lineHeightMultiple`（紧密 1.45 / 适中 1.65 / 宽松 1.85），并按字号比例设置段距。
- 设置窗口「阅读」页可改正文字体、字号、行距，并带预览。菜单「设置」入口未改。

改动文件：`Reader/Theme.swift`、`Reader/Views/SettingsView.swift`、`Reader/Views/ArticleReaderView.swift`、`Reader/ReaderApp.swift`、`BACKLOG.md`。

### 英文行距过大（T-5 续，2026-11-26，太平洋时间约 4:20 AM PST）

原因不是再调一个倍数那么简单。正文 `NSParagraphStyle` 把「适中」设成了 `lineHeightMultiple = 1.65`。AppKit 的这个倍数是乘在字体固有行高（已大于字号）上的，16 点正文实际行框大约相当于 CSS 2 倍行高，英文会明显松散。SwiftUI 预览里的 `.lineSpacing` 若再叠加会更夸大。另外 HTML 解析把 `<br>` 当成新段落 `flush`，再叠上 `paragraphSpacing`，有些源会把每一行收成独立段落。

改法：

- 「适中」改为相对于字号的目标行高（语义同 CSS `line-height`），用 `minimumLineHeight` / `maximumLineHeight` 钉住，`lineHeightMultiple` 固定为 1，`lineSpacing` 为 0，不再叠两层。
- 按正文主导文字选择行高，不按订阅源写死：英文适中 1.48、中文适中 1.60；紧密为 1.40 / 1.50，宽松为 1.65 / 1.80。汉字约占字母两成即按中文行高。
- 默认标题 26 点；西文标题 Semibold（正文选苹方时，西文标题改用 SF Pro Text Semibold，中文回落苹方 Medium）。中文标题用苹方 Medium，避免再出现此前过重的问题。Georgia 没有 Semibold，西文标题用 Regular，不用 Bold。
- 正文默认 16 点 Regular；段距适中 14 点（紧密 12、宽松 16，随字号按 16 点比例缩放）；元数据默认 12 点；正文最大宽度 740 点。
- `<br>` 改为段内 U+2028 换行，保留行高、不再追加段距。

用资料库真实长文测量默认「中 / 适中」：Longreads《In the Doldrums》判定为英文，行框 23.58 点（16×1.48≈23.68）；虎嗅《杰弗里·萨克斯：从3000年历史看…》判定为中文，行框 25.60 点（16×1.60）。本机当前用户字号偏好是「大」，按 18 点测量同样贴合目标行高。无屏幕录制权限，不能提供修改前后截图，请在运行中的窗口查看中英文长文。设置里仍可改字体、字号和行距，「适中」的含义已收紧。

改动文件：`Reader/Theme.swift`、`Reader/Views/ArticleReaderView.swift`、`Reader/Views/SettingsView.swift`、`Reader/Feeds/HTMLContent.swift`、`BACKLOG.md`。未改分栏、视频会话、图片缓存或订阅管理业务逻辑。

### 对照 NetNewsWire Biblioteca 重设正文排版（T-5 续，t337u，2026-11-26，约 6:50 AM PST）

本机 NetNewsWire 7.2.1 当前文章主题是 **Biblioteca**（`defaults read … currentThemeName`，无用户自定义主题覆盖）。CSS 实际定值（宽于 740px 的阅读栏）：

- 字体：`--font-serif: ui-serif, serif`（标题与正文），`--font-sans: ui-sans-serif, sans-serif`（来源、作者、日期及正文中的小标题）。不在主题里写死 Charter。
- 正文字号：macOS 类名为 `.smallText` 16px、`.mediumText` 18px、`.largeText` 20px、`.xlargeText` 22px、`.xxlargeText` 24px。字号类只加在 `.article-body` 上，**不加在标题**。本机 `articleTextSize = 1`；官方回退在无法解析时为 `.large`。历史常见映射是 0 小、1 中，因此把阅读器默认「中」对齐 18 点，同时如实记录原始整数未能在 7.2.1 源码路径中 100% 核对。
- 标题：`.article-title` 在 ≥740px 为 1.125em，`h1` 未改浏览器默认 2em、字重 700、行高 1.2，根字号按 16px 计即为 **36px Bold**。段上距 20px、段下距 10px。
- 行高：正文窄栏 1.475，宽栏 1.6。段距主题未改写 `p`，约等于 1em。
- 正文宽度：`body { max-width: 42em; padding: 0 20px }`，按 16px 根字号即 672px 栏宽。
- 作者行：无衬线、0.9em（约 14px），作者字重 600。

许可证：NetNewsWire 为 MIT（Brent Simmons）。Biblioteca 随官方应用分发，Info 中作者为 Martín González Gómez，包内无单独许可证文件（NewsFax 主题另有 License.md）。本轮只学习定值与结构，没有搬 CSS 或把正文改成 WKWebView 渲染。

本机字体：Charter（Roman / Italic / Bold / Black）可用；宋体 SC（`STSongti-SC-Regular` / Bold）可用；苹方 SC 可用。Charter 不可用时回退 Iowan Old Style、Palatino、Georgia。宋体不可用时回退苹方。不打包字体。不通过私有名去取 New York，以免落到 Times New Roman。

实装（只改右侧正文，侧栏/列表/工具栏仍用系统字体）：

- 阅读主题：衬线 / 无衬线。衬线主题下英文用 Charter，中文用宋体-简（可改为苹方）；无衬线主题用系统字体 + 所选中文字体。时间、作者、来源始终系统无衬线。正文中的小标题对照 Biblioteca 使用无衬线。
- 默认：衬线、宋体-简、字号中、行距适中。字号小/中/大 = 正文 16/18/20 点，标题 32/36/40 点。适中行高：英文 1.6、中文 1.7（紧密 1.475 / 1.55，宽松 1.75 / 1.85）。段距约 1em。栏宽 672 点，左右边距 20 点。
- 仍用 `minimumLineHeight` / `maximumLineHeight`，`lineHeightMultiple = 1`，`lineSpacing = 0`；若中文标题固有行高大于 CSS 1.2，则抬到不裁切。`<br>` 仍为 U+2028。语言按正文自动识别。点击标题打开原文的交互未改。

改动文件：`Reader/Theme.swift`、`Reader/Views/ArticleReaderView.swift`、`Reader/Views/SettingsView.swift`、`Reader/ReaderApp.swift`、`Reader/Views/SidebarView.swift`（只更新既有排版练习的调用）、`BACKLOG.md`。未改分栏、播放器、字幕、订阅管理。未推送。

验收篇目：中文《杰弗里·萨克斯：从3000年历史看，西方中心只是短暂例外，亚洲正重新归位》；英文《The Art of Conversation: Timeless Do’s and Don’ts from 1866》；学术论文即资料库中与截图相同的 arXiv《Same behavior, different mechanism: what finite experiments can certify about how a network computes》。

### 现代默认字号、快捷键与 Aa 入口（T-5 续，t345u，2026-11-26，太平洋时间约 8:34 AM PST）

用户反馈当前正文仍偏大，宋体偏厚，缺少现代技术文章的阅读质感；并要求在现有 typography 上增加阅读字号快捷键和工具栏 Aa，不新开任务。本轮按用户指定的默认参数改，不以更早的 Biblioteca 18/36/672 为当前默认。

做法：

- 排版数值收口到 `ReadingTokens` / `ReadingPreferences`（语义类似 CSS Variables）：正文字号、行高、段距、栏宽只在这一处定义，设置页、Aa 面板、「显示」菜单和快捷键读写同一组 UserDefaults，不再叠加离散「小/中/大」和另一套行距档。
- 新默认：无衬线 + 苹方，正文 15 点 Regular，标题约 25 点 Semibold（随字号按 25/15 比例缩放，默认落在 24–26 点），行高 1.5，段距 12 点，元数据 12 点系统无衬线，栏宽 760 点（可调 560–1000）。衬线主题（Charter + 宋体-简，回退规则同前）仍是可选项。
- 迁移键 `readingTypographyT345Applied`：旧「小/中/大」（16/18/20）只作对照，不把当前窗口留在「大」=20 点；首次应用把主题、中文字体、字号、行高、段距和栏宽写成上述默认。之后用户自己的调整不会被再次覆盖。
- 快捷键只改正文排版，不缩放窗口或界面：⌘= / ⌘+ 增大 1 点，⌘- 减小 1 点，⌘0 恢复 15 点，范围 12–26 点。对应命令放在 macOS「显示」菜单。字号变化即时生效并持久化；用滚动位置按内容高度比例恢复，不重新加载文章。
- 右侧阅读工具栏增加简洁 Aa 按钮（辅助说明为「阅读外观」），可调主题、中文字体、字号、行高、段距和阅读宽度，与设置 › 阅读共用状态。
- 渲染仍走现有 `ArticleBodyRenderer` / `SelectableArticleBody`，不新增渲染器或 WebView。超链接用系统强调色；行内代码用等宽字体加浅底；引用为细强调色竖线并略缩进；提示块仅在原文已有 note/tip/warning 等语义时给克制背景色，不擅自加标题；表格浅边框和表头底。已保存的 `content_html` 在读取时重新解析，以补上链接和行内代码，不重新抓取网页。
- 代码块：若原文已有 ANSI 颜色 span，继续用既有着色；否则用内置轻量规则识别注释、字符串、数字和常见语言关键字。不引入第三方高亮库，不改写正文。

改动文件：`Reader/Theme.swift`、`Reader/Views/ArticleReaderView.swift`、`Reader/Views/SettingsView.swift`、`Reader/Views/ContentView.swift`、`Reader/ReaderApp.swift`、`Reader/Views/SidebarView.swift`（只更新既有排版练习调用）、`Reader/Feeds/HTMLContent.swift`、`Reader/Models/Models.swift`、`Reader/Persistence/LibraryStore.swift`、`BACKLOG.md`。未改分栏、视频布局、字幕、正文提取策略或订阅管理。未推送。未创建项目副本。

请用户在运行中的窗口用中英文长文和技术博客验收，建议篇目若仍在资料库中：《杰弗里·萨克斯：从3000年历史看，西方中心只是短暂例外，亚洲正重新归位》；《The Art of Conversation: Timeless Do’s and Don’ts from 1866》；学术《Same behavior, different mechanism: what finite experiments can certify about how a network computes》；以及烧饼论坛等带代码块的技术文。无屏幕录制权限，本轮没有对活窗口做长时间点选。

### 正文顶部居中来源品牌区（T-5 续，t347u，2026-11-26，太平洋时间约 8:45 AM PST）

只优化右侧文章头部，不另开任务。对照 NetNewsWire 与用户提供的 GitHub Blog / 阿里技术示意：在正文栏顶部增加居中品牌区，标题以下不再重复来源名。未改列表显示模式、侧栏、分栏、视频、字幕、提取、快捷键/Aa 字号 token 或订阅管理。

- 品牌区水平居中显示本地已缓存的真实来源 Logo 与订阅源名称。Logo 高度 32 点，按原始宽高比计算宽度（上限 64 点），不强制裁成方形、不拉伸。无缓存图标时使用与列表/侧栏相同的单字徽标回退，不发起新的图标请求。
- 来源名用 13 点系统无衬线次级灰色，不用正文字体。品牌区下方一条浅色 1 点分隔线，宽度与正文容器（当前默认最宽 760 点，可自定义）对齐，而不是铺满窗口。
- 纵向留白收紧：品牌区上 12 点、下 8 点，分隔线到标题 14 点。
- 点击 Logo 或来源名调用已有 `appState.select(.feed(id))`，切到对应订阅源；不新增网络路径。当前文章若属于该源会保留选中。
- 分隔线下方顺序：标题（原有点击打开原文）、发布时间、作者、简介、正文。标题下不再附带订阅源名称；作者与来源名相同则省略作者行。不在来源名前加徽标字母。

改动文件：`Reader/Theme.swift`（仅增加头部品牌尺寸 token）、`Reader/Views/ArticleReaderView.swift`、`BACKLOG.md`。未推送。未创建项目副本。

请用户在运行中的窗口查看浅色/深色、窄栏/宽栏，以及有真实 Logo 和无缓存 Logo 的订阅源。无屏幕录制权限，本轮没有对活窗口做长时间点选。

## 视频播放状态（T-2 续，2026-11-26，太平洋时间约 3:05 AM PST）

### 原因

进度写入 SQLite 和 `start` / `t=` 恢复其实已经有了：哔哩哔哩日志曾在再次打开时以 `t=497` 回到 497 秒。用户感到「要重新加载、从头播放、甚至重新登录」，根因是播放器跟视图绑死——离开「视频」进入文章或其他来源时，`LibraryDetailPane` 拆掉 `VideoReaderView`，`dismantleNSView` 立刻销毁 `WKWebView`；播放器区域还加了 `.id(video.id)`，切换条目也会重建 WebView。没有离开时暂停、也没有短时间复用。Website Data Store 本来就是 `WKWebsiteDataStore.default()` 持久化仓库，问题不在「用了非持久化 store」，而在 WebView 被拆掉后必须重新嵌入，登录页也会丢失。应用没有自行保存密码。

### 实现

新增 `VideoPlayerSession`：全应用只保留一个播放器 WebView。离开视频区时暂停并记下进度，WebView 从视图上卸下但由会话持有；短时间切回来若仍是同一条视频，直接把现有 WebView 挂回去，不重新初始化。闲置 15 分钟后再释放播放器，Cookie 仍留在默认持久化仓库。切换到另一条视频时复用同一个 WebView 加载新地址。退出应用前会再刷一次进度。去掉 `.id(video.id)`。未改图片缓存、侧边栏和分栏。

改动文件：`Reader/Video/VideoPlayerSession.swift`、`Reader/Video/EmbeddedVideoPlayer.swift`、`Reader/Views/VideoReaderView.swift`、`Reader/AppState.swift`、`Reader.xcodeproj/project.pbxproj`、`BACKLOG.md`。


### 内嵌播放卡顿、加载遮罩与比例（T-2 续，t339u，2026-11-26，约 7:15 AM PST）

根因（有日志为证，不是再叠补丁）：

- 进度回调每秒改写 `@Observable` 的 `videos` / `lastPlayedAt`，并在主线程 `queue.sync` 写 SQLite。SwiftUI 因此每秒走到 `updateNSView` → `bind`。
- `attachExistingOrLoad` 在 `didReady == false` 时会再次 `load()`。`load()` 把 `didReady` 清零并发送 `.loading`，于是加载尚未挂钩完成前会反复重新加载。历史日志里同一支视频会出现连续 `player load start` 且 generation 递增，并伴随 `didFailProvisional cancelled`。
- 即使已经在播，`updateNSView` 仍每秒打印 `player reused`（最近一份日志共 1131 次复用、23 次 load）。
- 「正在加载视频…」是盖在官方播放器上的半透明遮罩（`playerPhase != .ready`），挂钩未完成或被反复复位时，画面和字幕已经出来，遮罩仍在，并挡住控件。
- 播放器高度被写死为 260 点。阅读栏较宽时比例远大于 16:9，两侧出现大块黑边。

改动：

- 同一视频已在加载或已就绪时，`updateNSView` / `bind` 不再重新 `load()`，也不再每秒打复用日志。
- 进度入库改为至少 5 秒、明显跳转或暂停/退出时才写；字幕跟随仍走每秒 `CaptionSession.updateTime`，不经过整表刷新。
- 文档加载完成或收到 time/state 即可结束加载提示；加载提示移到播放器外部，不再覆盖官方控件。
- 去掉固定 260 点高度，按阅读区宽度以 16:9 计算高度，窗口或分隔线变化只改 WKWebView 尺寸，不重新加载。标题、作者和字幕精读区仍在播放器下方。
- 增加「全屏」和「专注观看」。全屏把现有 WKWebView 移到全屏窗口，不新建播放器；专注观看只在右侧阅读区内放大播放器并暂时隐藏标题和字幕，不改分栏业务。

未改正文排版、订阅管理和分栏逻辑。未推送。未开始阶段二 / 三。

本轮没有为了对比而去操控用户正在看的窗口，也没有申请屏幕录制。卡顿相关数字来自修复前 `player-events.log`：复用 1131 次、load 23 次。Safari 与最小化 WKWebView 的并排缓冲/掉帧对比未在本轮实测，不能编造。请在重启后的活窗口里用同一支视频验收流畅度、遮罩和 16:9 比例。

### 统一修复补充（2026-11-26，太平洋时间约 9:40 PM PST）

全屏黑屏的根因是全屏期间 `bind()` 把 WKWebView 从全屏窗口挂回阅读区宿主；控制栏难以自动隐藏与宿主每次 layout 都改 `frame`、以及全屏时的反复重挂有关。已禁止全屏期间重挂，并避免无变化的尺寸写入。20 次离屏全屏搬移不重载、不重挂。活窗口中的系统全屏画面与官方控件自动隐藏仍待确认。详见 `VIDEO_MODULE_ACCEPTANCE.md`。

## 订阅源与文件夹管理（2026-11-26，太平洋时间约 3:20 AM PST）

### 原因

「编辑」和「取消订阅」并不是启用条件判断错了，而是侧栏右键菜单里的占位按钮：`Button("编辑…") {}` 与 `Button("取消订阅…") {}` 都挂了空闭包，并写死 `.disabled(true)`。文件菜单原先甚至没有这两项。背后没有更新名称、RSS 地址、退订或文件夹的业务逻辑，也没有写入 SQLite。

### 实现

展开侧栏、迷你侧栏和文件菜单共用 `AppState` 中的同一套管理方法，对话框用原生 `NSAlert`。数据写入 `LibraryStore` / `library.sqlite`，并补充了 `feeds.sort_index`、`feeds.unsubscribed`、`folders.parent_id`。

订阅源右键：刷新订阅、刷新网站图标（现有 `FeedIconStore`）、编辑名称和 RSS 地址、移动到文件夹、全部标记为已读、复制 RSS 地址、取消订阅。取消订阅前弹出确认，默认「取消订阅并保留收藏」（保留已收藏和稍后阅读的文章；若日后出现划线/笔记表也会按 `article_id` 保留，界面不假装这些功能已经存在）。无保留文章时删除该源；有保留文章时将源标记为已退订并从侧栏隐藏。

文件夹右键：展开/收起、刷新、新建子文件夹、重命名、全部标记为已读、删除文件夹。删除前确认，默认「保留订阅源」（订阅源和子文件夹提升到上一级）；也可选择同时取消其中的订阅源（同样默认保留个人资产）。

拖拽订阅源可调整同组顺序或放入另一个文件夹，结果写入 `sort_index` 与 `folder_id`。删除当前选中的源或文件夹后，会改选到所属文件夹或「全部文章」，避免空白或崩溃。

已用 `--test-library-management` 在真实资料库中验证：创建/重命名/子文件夹、移动、保留收藏后退订、删除文件夹并保留订阅源，随后清理测试数据。拖拽与真实 RSS 刷新图标需要用户在窗口中确认。

改动文件：`Reader/Models/Models.swift`、`Reader/Persistence/Database.swift`、`Reader/Persistence/LibraryStore.swift`、`Reader/AppState.swift`、`Reader/Views/SidebarView.swift`、`Reader/Views/LibraryDialogs.swift`、`Reader/ReaderApp.swift`、`Reader.xcodeproj/project.pbxproj`、`BACKLOG.md`。

### 右键菜单未针对点击对象（T-6，2026-11-26，太平洋时间约 4:20 AM PST）

原因：展开侧栏里 `Section("订阅源")` 挂了父级 `.contextMenu`，里面只有「新建文件夹…」。在 macOS 的 SwiftUI `List` 上，父容器的上下文菜单会盖住行上的订阅源/文件夹菜单，所以右键不同订阅源都只看到「新建文件夹」。不是菜单项被禁用，也不是取了左键选中项去拼菜单；行菜单其实已经按对象建好，只是被父级抢走了事件。

改法：去掉 Section/List 上的父级菜单。订阅源和文件夹菜单继续只挂在对应行（展开）和对应按钮（迷你），菜单内容针对右键那一行的对象，不读当前左键选中。空白区域改由 `SidebarEmptyMenuView` 在侧栏分栏内做命中测试：点到表格行或迷你图标则放行给行菜单；只有点到空白才弹出「添加订阅…」「新建文件夹…」「导入 OPML…」。导入 OPML 复用已有 `OPMLParser` / `importDocument`，文件面板选择后合并进资料库，不替换现有订阅。取消订阅仍默认保留收藏，删除文件夹仍默认保留订阅源。文件菜单未改。

菜单文案与要求对齐：订阅源为刷新、刷新图标、编辑、移动、全部标为已读、复制地址、取消订阅；文件夹为刷新全部、全部标为已读、重命名、新建子文件夹、删除。

`--exercise-t329` 验证了空白菜单条目，以及上述中英文排版测量。练习启动时窗口处于迷你侧栏（76pt），没有展开态 `NSTableView` 可做行命中抽查。请用户在展开侧栏中分别右键订阅源、文件夹和空白区域，并在迷你侧栏再试一次。无屏幕录制权限，不能代为截屏。

改动文件：`Reader/Views/SidebarView.swift`、`Reader/AppState.swift`、`BACKLOG.md`。

已替换应用图标（2026-11-26，太平洋时间约 4:36 AM PST）：用户提供的透明文档 Logo 已写入 `Reader/Assets.xcassets/AppIcon.appiconset` 的全部 macOS 槽位。原图 1312×1199，未拉伸，按可见图形居中放在透明方画布上并留出约 12% 边距，避免系统圆角裁到橙色折角。未改界面，未推送。


## 订阅源自动刷新与增量更新（2026-11-27，约 6:26 AM PST）

根因：设置里的「启动时刷新 / 定时刷新」是禁用的占位（「后续版本提供」）。`bootstrap` 只在资料库为空或首次导入 OPML 时刷新，已有 5000+ 篇文章时启动不会检查更新。没有统一调度器，也没有睡眠唤醒、网络恢复或回到前台的刷新判断。条件请求未使用（etag 列全为空）。刷新结束后 `reloadFromStore()` 会清空正文缓存并 `revealSelectedArticle()`，容易打断阅读。

已改：

- 统一 `FeedRefreshScheduler`：启动检查、默认每 15 分钟、唤醒 / 网络恢复 / 回到前台时按上次刷新时间判断；手动刷新保留。自动与手动共用同一队列，不会并行跑两套相同工作。
- 设置 › 通用：自动刷新开关、间隔（15 分钟 / 30 分钟 / 每小时），以及上次成功刷新时间和失败状态。默认开启、每 15 分钟。
- 条件请求（ETag / Last-Modified）与失败退避；并发仍为 6 路；解析在刷新 actor，不挡主线程。
- 新增文章增量写入 `AppState` 并更新未读计数，不清空正文缓存，不把列表强制滚回顶部；阅读中插入时按原先可见条目锚定。
- 「今天」「昨天」随日历日变化更新（`NSCalendarDayChanged`）。
- 不为每个订阅源单独建定时器，不因新增文章全量重载 AppState，不批量预取正文图片或原网页。

实测（真实库，`--exercise-feed-refresh`，太平洋时间约 6:22–6:26 AM PST）：刷新前 54 个源、5227 篇，上次刷新约在 2026-11-26 06:44 AM PST（已间隔约 23 小时）。第一次刷新：成功 46、失败 8、新增 711、耗时 217.70 秒，进程 RSS 161.4MB → 830.6MB，CPU 用户 42.71 秒 / 系统 1.33 秒。第二次：成功 50、其中 304 未修改 25、失败 4、新增 32、耗时 53.09 秒。选中文章与正文缓存保持。间隔门闩通过。仍失败的源包括长期 404 的 Bingo / Owen，以及当时 503 / 无条目的源，由退避处理。RSS 增量本身不代表活窗口里列表是否跳动，请在当前 Debug 窗口确认。

未开新的并行任务，未推送，未改 v0.1.0。

续（t369u，2026-11-28）：区分发表时间、更新时间和入库时间。JSON 不再用 `date_modified` 当作 `publishedAt`，入库保留已有 `published_at`，导入不再读 `og:updated_time`。「今天」按 America/Los_Angeles 的自然日过滤，只含当天发表的条目；重新抓取旧文不得改写成新发表。只读资料库可见 OpenAI News 2024 文仍保留 2024 发表时间。活窗口中的「今天」列表与自动刷新过程见 `FIX_ACCEPTANCE.md`，本轮标为未验证。未删除历史文章、收藏或笔记。

## 架构审查确认项（2026-11-26，t332u）

本轮只做审查、隔离测量和文档，不改业务代码、不重构、不推送。详细证据见 `docs/review/`：`ARCHITECTURE_REVIEW.md`、`TECHNICAL_DEBT.md`、`PERFORMANCE_REPORT.md`、`REFACTOR_PLAN.md`、`REVIEW_SUMMARY.md`。

下列编号从 **D-01** 起，与技术债务清单一致。已在上文作为修复记录存在的分栏、迷你侧栏、图片缓存、排版、视频状态、订阅管理、右键菜单、原文白屏等条目，不再重复开单。

执行须等用户确认范围和顺序。不要把规模数据写入正式 `library.sqlite`。

### 建议优先（与审查结论中的三件事对应）

- **D-01**（P0，已确认）近期实现几乎全部未提交，且无 Git 远程。仅 3 次提交，HEAD `e51e3ca`。确认后再做本地分组提交；本条不授权推送。
- **D-11**（P1，已确认）`README.md`、`AGENTS.md`、`docs/ARCHITECTURE.md` 仍写 A 阶段模拟数据，与正在运行的应用不符。
- **D-12**（P1，已确认）无许可证、无测试 target、无 CI。先为分栏求解、排版、隔离库上的 upsert / 退订保留收藏补最小测试。许可证由用户选择。
- **D-04**（P1，已确认）模式无 `user_version`，无外键，迁移只有加列。普通改表可能误伤收藏/已读，需编号迁移和夹具测试。
- **D-05**（P1，已确认）应用内无资料库备份与恢复。
- **D-02**（P1，已确认；大库体验为潜在风险）`AppState` / `LibraryStore.loadArticles()` 全量内存快照，没有分页。隔离 SQL：4,806 篇约 5 ms，10 万篇约 100 ms；墙在会话模型，不在 SQLite。2026-11-26 晚：文章切换不再把正文 blocks 写回整份 `articles[]`，但启动与刷新仍全量加载，分页未做。
- **D-03**（P1，调用关系已确认）主线程通过 `queue.sync` 等待整次快照，与「数据库不得阻塞主线程」的原则不符。4,806 篇下是否可感知卡顿未验证。2026-11-26 晚：文章切换路径已不再在主线程同步写已读，也不再在数据库串行队列里解析 HTML；全量快照加载仍走 `queue.sync`。

### 确认应处理、可稍后插队

- **D-06**（P1，已在 t340u 修复）`HTMLContent` 超过 80 块静默截断。现已取消该上限，并保留代码块与表格结构。
- **D-07**（P1，代码已确认，危害为潜在风险）原文与视频 `decidePolicyFor` 一律放行，未拒绝 `javascript:` / `file:`。需回归登录与站内跳转。
- **D-08**（P1，已确认）播放器脚本桥会把页面 `href` 等写入 `player-events.log`。生产应关闭 debug 落盘。
- **D-10**（P1，已确认；最终生效值待验证）`ContentView` 最小 900×560 与 `ReaderTheme` 窗口最小约 718×440 双源。
- **D-13**（P1，已确认）正式库中 90 个 `unique_key` 跨两个源重复，「全部文章」会看到两行。先定显示规则，不改主键。
- **D-14 / D-20**（P2，已在 2026-11-27 处理）`feeds.etag` / `last_modified` 已用于条件请求，HTTP 304 空 body 计为未修改、不入库新条目。刷新会话仍为 ephemeral，令牌存在资料库中。2026-11-27 约 6:26 AM PST 在真实库（54 源 / 先 5227 篇）第二次刷新：50 个成功检查中 25 个为 304，耗时 53.09 秒（第一次全量 217.70 秒、新增 711 篇）。
- **D-16**（P2，已确认）`LibraryStore.swift` 约第 741 行用字符串拼接删除 `feed_icons`，应改为参数绑定。
- **D-17**（P2，已确认）`MockData.swift` 与 `OpenOriginalButton` 生产路径无引用，确认截图工具链后可移出正式 target。本轮未删。

### 记录在案、暂不单开迭代

- **D-09**（潜在风险）原文与视频共用 `WKWebsiteDataStore.default()`。先文档化，不要悄悄拆仓库。
- **D-15**（P2）未读/收藏查询全表扫描；10 万篇计数约 6.5 ms，等分页落地再加索引。
- **D-18**（P2）`--exercise-*` 与生产代码同居；有测试包后再迁出，且练习不得写正式库。
- **D-19**（P2）ATS `NSAllowsArbitraryLoads`。先统计 HTTP 源再决定是否收紧。
- **D-21**（P2）多个 900+ 行源文件，适合零行为拆分。
- **D-22–D-26**（P3）无 FTS、崩溃恢复未做实验、`PROGRESS.md` 文章数略旧、Release 体积未测、笔记表尚未存在。详见技术债务清单。

### 本轮测量与环境（摘要）

环境：Apple M5 Pro，64 GB，macOS 26.4，Xcode 26.6，Swift 6.3.3，Debug `Reader.app`。正式库只读：54 源、4,806 篇，`library.sqlite` 22,392,832 字节，mtime 2026-11-26 03:23:51 AM PST；启动测量前后大小、mtime、行数未变。容量测试在 `/Users/lyk/.grokbot/review-t332` 的隔离副本上进行，已删除。

已测量：Debug 包 6.6 MB；冷/热启动到可见窗口约 0.59 / 0.58 秒（非 purge 冷启动）；未打开 WebView 时空闲 footprint 约 113 MB、RSS 约 200 MB，CPU 0%；同一热启动进程在 05:14:59 AM（已运行约 10.5 分钟）出现可归属 WebKit，主进程 RSS 约 244 MB、footprint 117 MB、peak 246 MB，WebContent RSS 约 257 MB（当时窗口是否已打开原文或视频未用屏幕确认）；更早的 pid 88179 在关联 WebKit 时合计 RSS 约 529 MB，约 10 分钟内主进程 RSS 未持续上升；隔离 1 万/5 万/10 万篇快照查询中位 9.69 / 46.97 / 99.67 ms；图片缓存 197 文件 / 约 50 MB；原网页计时引用同日 4:43–4:53 AM PST 的既有测量。

未验证：Instruments 帧率与主线程采样、应用内大库 UI、数小时内存、缓存命中率、完整 RSS 刷新、视频离开后释放、Safari 对等首屏、Release 体积、崩溃恢复。

审查结束后未启动重构。当时运行中的 Debug 实例为热启动后留下的 pid 89936。

### 文章快速切换响应（2026-11-26，约 7:34 PM PST）

在正式库 5,227 篇文章上调查并优化了中栏连点切换的迟滞。不改现有视觉设计，不用点击节流、禁用连点、延迟响应或加载动画来掩盖卡顿，无新的第三方依赖，未打包，未改已发布的 v0.1.0。列表统一行高和设置中的显示模式改动仍留在工作区，待活窗口验收。

#### 根因（代码与修复前练习一致）

- 选中文章时 `openArticle` 在主线程调用 `store.updateReadingState`（`queue.sync`）。上一篇文章若仍占着数据库队列（见下条），这次点击会卡住，列表选中反馈跟着变慢。
- `loadBody` 在已有 `body_json` 时仍在 `database.read` 里解析 HTML，占住串行队列；修复前 20 次 `loadBody` 中位 0.06 ms，最大 98.55 ms（「微信鸿蒙版 App 获 8.0.24.33 邀测升级」）。
- `prefetchNearbyArticleImages` 经 `imageResources` → `loadBody` 放大上述解析（当前篇 + 最近 8 篇 + 列表可见篇）。
- 正文写回 5,000+ 条的 `@Observable` `articles` / `visibleArticles`，容易造成大范围刷新。
- 列表点击/方向键与 `ContentView.onChange` 可能重复打开同一篇。
- 摘要补全（`expandFromOriginalIfNeeded`）在主线程启动网络与提取；旧任务结束时已大致按当前 ID 保护，但不是 generation 严格的 Latest Wins。
- 正文阅读区是复用的 `NSTextView`（`renderedKey` 不变则不重排），不是每次切换新建 `WKWebView`。原文模式本身也只保留一个 `WKWebView`。D-02 全量快照与启动时的 D-03 `queue.sync` 仍在，但不是这次连点迟滞的直接路径。

#### 改动

- `loadBody` 在数据库队列上只做 SQL 和 `body_json` 解码；没有可用 JSON 时才在队列外重新解析 HTML。`imageResources` 只读 JSON，不再为取图地址重解析正文。
- 已读状态先改内存并增量更新未读计数，资料库写入放到后台，不再每次重查全库。
- 正文加载与附近图片预取异步化，预取在切走后忽略剩余工作；正文任务用 `.userInitiated`，预取用 `.utility`。
- `bodyLoadGeneration` / `prefetchGeneration`：切走后忽略过期的正文应用、预取和摘要补全。补全在后台抓取和提取，写回前核对 generation 与当前选中 ID。
- 正文放入 `contentCache`，不在切换时把 blocks 写回整份 `articles[]`。
- 列表点击和方向键只改 `selectedArticleID`，由 `ContentView.onChange` 统一打开；同一篇已有正文时不重复打开，若缓存被刷新清掉则仍会重新加载。
- 调试用 `--exercise-article-switch --quit-after-article-switch` 留在 Debug 构建中，用正式库只读测量，练习结束退出。

#### 实测（同一 20 篇样本，Debug，正式库 5,227 篇）

口径：`select` 是设置选中并调用 `noteSelectionChanged()` 回到调用方的时间；`click_to_body` 是到正文记录进入内存、当前选中篇可以提供 blocks 为止。这不是 NSTextView 排版完成到像素的时间。未跑 Instruments，故主线程 stall、CPU、内存和多余渲染次数没有采样数字，不能编造。订阅源快速切换未单独做计时练习，活窗口里请再试。修复前的 rapid/keyboard 正文时间因 `articles[].blocks` 残留命中缓存，不可比；对比只用 sequential。

修复前 sequential：`select` count=20 min=0.03 p50=86.89 avg=127.99 max=271.46 ms；`body`（`noteSelectionChanged` 返回后等到正文）count=20 min=7.91 p50=42.54 avg=154.81 max=642.33 ms；mismatch=0。`loadBody` count=20 min=0.01 p50=0.06 avg=5.00 max=98.55 ms。

修复后 sequential：`select` count=20 min=0.03 p50=0.04 avg=0.05 max=0.11 ms；`click_to_body` count=20 min=4.85 p50=6.48 avg=22.01 max=263.74 ms；mismatch=0。`loadBody` count=20 min=0.01 p50=0.03 avg=0.05 max=0.23 ms。连点 20 篇：全部选中合计 0.63 ms，最后一篇 `click_to_body` 6.61 ms，200 ms 后再确认仍是该篇且正文匹配。模拟按住方向键（间隔 16 ms）：`select` count=20 min=0.07 p50=0.10 avg=0.10 max=0.13 ms；正文 count=20 min=4.68 p50=7.74 avg=8.31 max=17.88 ms；最终匹配为真。

19/20 篇 cached `click_to_body` 在 4.85–23.22 ms。有一次离群：sequential 中「多动症患者（ADHD）既然是缺乏多巴胺，但为什么他们看上去都很快乐？」为 263.74 ms（该篇 `loadBody` 仅 0.20 ms）；同一篇在随后的 keyboard 练习中是 8.03 ms。偏高等待更像当时主线程正忙于上一篇的 `NSTextView` 排版，正文排版仍在主线程，本次未单独测到首屏像素时间。

#### 仍待活窗口验收

- 在中栏连点约 20 篇、按住上/下方向键连续移动、在纯文本、多图和长技术文之间切换：选中反馈应立即跟上，正文应为最后点的那一篇，先点开的文章后完成加载时不得覆盖当前正文。
- 快速切换订阅源时，列表滚动和切篇不应无故刷新无关栏。
- 上一轮留下的列表统一行高，以及设置 → 外观 → 文章列表样式，仍请在同一窗口里看。

改动文件：`Reader/AppState.swift`、`Reader/Persistence/LibraryStore.swift`、`Reader/Views/ArticleListView.swift`（与列表布局改动同一工作区）、`BACKLOG.md`。未提交、未推送、未发布。


## 视频字幕精读与多平台订阅（分阶段，2026-11-26，t333u）

把产品规划中的「视频字幕精读 / 双语」「YouTube 与哔哩哔哩」「X / Twitter 接入」收成三个阶段。这不是新开一套平行任务：T-2 视频播放、已有的「导入单个视频链接」、PROGRESS 里尚未做的「推特收藏导入 / 字幕精读 / AI 翻译」，以及审查文档里「字幕精读放在 Video 模块、BYOK 用 Keychain」的建议，都并入这里，不再另起重复条目。

本轮只实现阶段一。阶段二、阶段三只记录，不开发。不推送。

### 阶段一：YouTube 英文字幕精读（本轮已实现，待用户验收）

目标：在现有三栏和 `VideoReaderView` 中做「上方固定播放、下方独立滚动字幕」的精读区。复用 `EmbeddedVideoPlayer` / `VideoPlayerSession`，不下载音视频，不引入 FFmpeg 或第二套浏览器内核。字幕模块独立于 `AppState`（`Reader/Captions/`），只在播放进度和选中视频处做最小衔接。

能力：

- 自动检测并尝试获取当前有权访问的 YouTube 英文字幕（优先已发布轨道，其次自动生成）。
- 手动导入 SRT / VTT 作为可靠后备。
- 保留原始时间戳；整理断句和空白，不编造原文。
- 原文 / 译文 / 双语对照。译文走用户自备的 OpenAI 兼容接口（BYOK），密钥写入钥匙串；未配置时明确提示，原文和导入仍可用。
- 点击时间戳或字幕行，在应用内播放器 `seekTo` 跳转；当前句高亮并可选跟随滚动；可搜索、选择和复制。
- 字幕与译文保存在本地 SQLite（`caption_tracks` / `caption_cues` / `caption_translations`），避免重复获取和翻译。
- 为划线、笔记、AI 问答只预留协议（`CaptionHighlighting`、`CaptionNoteTaking`、`CaptionQuestionAnswering`），本轮不实现。

可行性（2026-11-26 实测，必须写清限制，不能承诺每支视频都有字幕）：

- YouTube Data API 的 `captions.list` / `captions.download` 需要 OAuth，且只能下载**自己上传或自己拥有**的字幕，不能用来读任意公开讲座。
- 公开 `timedtext` 以及从 watch 页解析到的 `captionTracks.baseUrl`：在本机非沙盒网络下可以列出轨道（例如 Steve Jobs 2005 斯坦福演讲 `UF8uR6Z6KLc` 有人工英文字幕和自动生成轨道；IFrame 示例与资料库中的 Me at the zoo 也能列出英文轨道），但直接下载返回 HTTP 200、空 body（`Content-Type: text/html; charset=UTF-8`）。YouTube 已为下载加上播放器侧校验（常见为 pot 等），本应用不伪造该校验，也不附带 yt-dlp。
- 官网「显示转写」对应的 `youtubei/v1/get_transcript` 在缺少完整浏览器客户端上下文时返回 400 `FAILED_PRECONDITION`。
- 在沙盒内的阅读器里，对同一批地址做 watch 页解析时，今日测到 `botWall=true` 且轨道数为 0（`jNQXAC9IVRw`、`UF8uR6Z6KLc`）。不存在的 id `xxxxxxxxxxx` 则是无轨道、无 bot 墙。因此自动获取是尽力而为：若播放器已登录且 YouTube 允许，会再在同一 `WKWebsiteDataStore` 里尝试页面内读取；失败时给出诚实说明，并引导导入 SRT / VTT。
- 哔哩哔哩本阶段不自动获取字幕，只支持导入。

实测（America/Los_Angeles，2026-11-26 约 5:35–5:36 AM PST，`--exercise-captions`）：

- SRT/VTT 解析自检通过。
- 将夹具 SRT 导入资料库中的 YouTube「Me at the zoo」：`import=PASS`，2 条，时间戳 1000 ms / 3200 ms 保留。
- 已切换到该 YouTube 条目后调用应用内 `seekTo`（`player seek requested t=1.0 platform=youtube`）。因 IFrame `onReady` 几乎同时到达，自动日志无法单独证明画面已停在 1 秒；请在窗口里点击字幕行确认跳转。随后已加入「播放器未就绪则排队，就绪后再 seek」，避免再丢点击。
- 未配置模型时，切换「译文」提示要到设置 › 模型填写接口和钥匙串密钥，原文与导入仍可用。
- 无屏幕录制权限，请用户在运行中的窗口查看布局、高亮和跳转。

改动文件：`Reader/Captions/`（新模块）、`Reader/Views/VideoReaderView.swift`、`Reader/Views/SettingsView.swift`（模型设置落地）、`Reader/Persistence/Database.swift`（仅新增字幕表）、`Reader/Video/VideoPlayerSession.swift`、`Reader/Video/EmbeddedVideoPlayer.swift`（seek，不改变离开暂停）、`Reader/ReaderApp.swift`（练习钩子）、`Reader.xcodeproj/project.pbxproj`、`BACKLOG.md`。未改排版 token、分栏、订阅管理、图标和原文查看器。未实现阶段二 / 三。未推送。

### 字幕正文获取（阶段一续，t339u，2026-11-26，约 7:15 AM PST）

三个环节分开看：

- 轨道发现：用户反馈能检出 3 条轨道，且播放器内能显示英文字幕。本轮用本机 `URLSession` 访问 `watch?v=SyHM5hNPAEo` 与 `jNQXAC9IVRw`：HTTP 200，但 `playabilityStatus` 为 `LOGIN_REQUIRED`（「Sign in to confirm you’re not a bot」），HTML 中 `captionTracks` 为 0。说明独立会话上的轨道列表并不稳定，和播放器里已经能显示字幕不是同一条通路。
- 正文获取：既有方案用 `URLSession` 直接请求 `baseUrl`（并加 `fmt=vtt`），不经过播放器会话。公开资料（Language Reactor 等对 timedtext 的实现，以及 2026 年对空 body 的说明）指出，YouTube 现要求请求带上播放器会话里的来源令牌（`pot`）；缺少时常见结果是 HTTP 200、正文为空。这与「能显示字幕却拿不到正文」相符。`captions.download` 仍然只适用于用户自己拥有的字幕，不能作为公开视频的方案。本轮不再把 Google 登录当作必然解法。
- 字幕解析：补上 json3 解析，并继续支持 VTT / timedtext XML，以及用户导入的 SRT、VTT、带时间戳文本。

改动：在播放器页面（`documentStart`）拦截 YouTube 自己的 timedtext 请求，解析后写入本地字幕库；「获取字幕」会先尝试独立请求，失败则请播放器打开字幕轨道并等待拦截结果，再回退到原有页面探测。成功的字幕仍本地缓存。点击跳转、搜索和跟随播放沿用原精读区，未删导入入口。

限制：拦截依赖播放器实际发出字幕请求，若用户未打开字幕或页面未请求 timedtext，精读区仍可能为空，需要再点「获取字幕」或导入文件。没有使用维护者服务器，没有下载视频，没有引入大型音视频依赖。未安装 Readwise 插件，未登录用户的 Readwise 账户。公开资料里未找到可直接复用的「Komorebi」字幕实现，故未照搬。

请在活窗口中打开能显示英文字幕的视频，打开播放器字幕后查看精读区是否出现正文，并试一下点击跳转、搜索和跟随播放。

## YouTube 登录、WebView 布局与播放状态隔离（2026-11-26，t335u / t336u）

### 根因（有运行日志与数据为证）

1. **登录页溢出并盖住标题 / 字幕**
   - `createWebViewWith` 把 Google 账户弹窗（`targetFrame == nil`）直接 `load` 进嵌入播放器的同一个 WKWebView。
   - 播放器宿主初始帧为 640×360，界面容器只有约 260 点高，且 `PlayerHostView` / WKWebView 未设置 `clipsToBounds`；SwiftUI 的 `clipShape` 不能可靠裁剪 AppKit WebView。
   - 内层 `GeometryReader` 还曾按 16:9 算出最高 360 点，超出外层 260 点高度。

2. **登录与播放器状态耦合，登录后出现白屏**
   - 设计上让用户「在播放器内完成登录」。成功后 Google 把主框架重定向到 `https://www.youtube.com/`（首页），而不是原来的 `/embed/视频ID`。
   - 运行日志（太平洋时间 2026-11-26 约 5:52 AM PST / `2026-11-26T13:52:53Z`）：`href=https://www.youtube.com/`，`referrer=https://accounts.google.com/`。
   - `attachExistingOrLoad` 只要 `currentID` 相同且 `url != nil` 就复用，于是首页被当成播放页留下。小容器里的 YouTube 首页看起来像空白白屏。之后切走再回来仍会复用该页。

3. **播放进度串台**
   - 全应用共用一个 WKWebView。`bind()` 先把 `onProgress` 换成「新视频」的闭包，再 `pauseAndFlush()` 把**旧视频**的时长写出去。
   - `VideoReaderView` 用当时视图里的 `video.id` 落库，而不是事件所属 ID。
   - 结果已被数据库证实：哔哩哔哩 `BV1xx411c7mD` 的 `duration_seconds` 被写成 `5926`（即 1:38:46），与 YouTube `SyHM5hNPAEo` 相同。本轮已把该条被污染的时长清空为未填写，待下次该视频真正就绪后再写入自己的时长。

4. **字幕失败文案把「请登录」写成已知修复办法**，但登录后能否取得任意视频字幕从未验证。官方 `captions.download` 只能下载用户有权编辑的字幕。

### 平台限制（三者分开，不混为一谈）

1. **YouTube Data API OAuth**：按官方桌面应用说明，使用系统浏览器、本机回环地址和 PKCE；公开客户端，仓库中不放客户端密钥。此授权只用于下载你自己上传或有权编辑的字幕。未填写客户端 ID 前不假装已接通。用真实视频验证 `captions.download`：**未验证**。
2. **播放器内的网站登录**：只用于播放验证（机器人确认 / Error 150）。已改为独立窗口，与播放器共用默认 `WKWebsiteDataStore`，不读取系统浏览器 Cookie，不采集密码，不额外伪装浏览器身份。登录后能否因此播放受限制内容：**未验证**（无法无人值守完成 Google 登录）。
3. **字幕访问权**：自动获取公开字幕常常失败（机器人墙、空正文、接口权限不够）。播放登录或接口授权都**不能**被写成「可以获取全部 YouTube 字幕」。可靠路径仍是导入 SRT、VTT 或带时间戳的文本。登录后自动取字幕：**未验证**。

评估过 `ASWebAuthenticationSession`：官方桌面应用指引是系统浏览器 + `http://127.0.0.1:端口/`，因此接口授权走这条路径，而不是自定义 URL scheme。网站登录不能靠系统授权会话把 Cookie 写进应用的 WebView，所以播放验证仍用独立、受约束的 WKWebView 窗口。

### 本轮改动

- 播放器与宿主强制裁剪；播放区域高度以容器为准，不再溢出到标题和字幕。
- Google / YouTube 账户页不再进入嵌入播放器；改为独立登录窗口。成功、失败或取消后都重新加载原来的视频嵌入页。若主框架落到 YouTube 首页等非播放文档，会自动恢复；恢复失败则显示明确错误，提供「重试」「回到视频」。加载中有遮罩，避免长时间白屏。
- 进度回调带上条目 UUID 和平台视频 ID；切视频时用代数忽略过期事件与异步 pause 结果。旧事件不得改写当前或其他视频。
- 字幕失败文案改为诚实说明；保留 SRT / VTT / 带时间戳文本的导入和粘贴。设置中增加 YouTube 页，三者分开说明。接口授权仅在用户提供客户端 ID 后可启动，标记为未接通、未验证。
- 未改排版、分栏、订阅管理，未开始阶段二 / 三，未推送。未把未经验证的「登录后可取字幕」标成完成。

### 已验证与未验证

已验证：

- Debug arm64 编译通过。
- `--exercise-player-isolation`：YouTube 时长 5926 不会写进哔哩哔哩条目；首页 URL 不被当成播放文档；嵌入 URL 会被识别。结果：PASS。
- `--exercise-login-restore`：登录窗口可打开，取消后关闭并报告取消。结果：PASS。
- 取消登录后的代码路径会无条件恢复嵌入播放（不依赖账户页仍留在播放器里）。完整的「用户在独立窗口完成 Google 登录 → 回到视频并继续播放」需要用户在真机窗口里验收。

未验证（需用户在运行中的窗口查看）：

- 登录页不再溢出、不再盖住标题和字幕。
- 取消或失败后播放器 + 标题 + 字幕恢复正常。
- 导入字幕、点击字幕跳转、离开暂停、会话复用仍可用。
- 在两个真实视频间切换时，时长和进度不再串台。
- **完成 Google 登录之后**播放是否恢复、字幕是否仍保持失败时的诚实说明。不得把这一项写成已完成。

请用户检查当前运行中的窗口，不要依赖截图。
### 统一修复补充（2026-11-26，太平洋时间约 9:40 PM PST）

播放进度串台的更深根因是：旧文档的进度计时器在 `load()` 时被改写成新的 `__readerPlaybackID`，于是旧时长以新 ID 入库。资料库在本轮开始时再次出现 `BV1xx411c7mD` 与 `SyHM5hNPAEo` 同为 5926 秒。已改为按媒体自身 ID 和当前播放文档接受事件，并用平台来源重核时长：哔哩哔哩恢复为 2055 秒、标题「字幕君交流场所」；YouTube 长视频按来源写为 5925 秒。`--exercise-video-module` 隔离与 20 次切换 PASS。观看进度未自动清零。完整 Google 登录后的播放仍未验证。

### 视频学习布局：居中阅读、左右精读与专注（T-12 / t341u，验收修正 t342u，2026-11-26）

依据用户提供的设计示意（明确标注「以上均为设计示意」），做成阅读器原生中文界面，不照搬示意里的假浏览器外壳，不安装 Readwise 插件，不登录用户的 Readwise 账户。

已实现：

- **居中阅读**：视频居中置顶，保持 16:9，下方为标题、简洁信息和字幕。可用「播放器大小」调整宽度，比例会保存。
- **左右精读**：左侧视频和默认折叠的简介，右侧完整字幕区，可拖动分隔条改宽度，默认 60:40，比例会保存。
- **专注**：隐藏侧边栏和内容列表，只保留当前视频阅读区；退出后恢复原先三栏宽度。离开「视频」分类时自动退出专注。专注状态不写入偏好，重启后仍是三栏。
- **全屏**收进「更多」，不再和「专注」并排成两套互相打扰的主按钮。原先只在阅读区内隐藏字幕的「专注观看」已并入全局「专注」。
- 登录账户、重新获取字幕、导入字幕、粘贴字幕和在浏览器打开，一律放进「更多」。
- 字幕区保留原文 / 译文 / 双语，以及搜索、跟随播放、时间戳跳转。未配置翻译模型或尚未译完时只保留原文，并给一行说明，不再每条都写「暂无译文」。
- 布局偏好（居中 / 左右、播放器大小、分栏比例、字幕显示方式和跟随播放）写入本机偏好。

文字稿模式（以双语文字稿为主要阅读内容，视频缩小为悬浮小窗）：**本阶段只记录，不实现。** 仍应共用同一个播放器实例、一份字幕和一套播放状态；待后续单独开做。

架构：居中和左右精读共用同一组子视图（一个 `EmbeddedVideoPlayer` / 一份 `CaptionSession` / 同一个 `VideoPlayerSession` WKWebView）。切换布局只改 `VideoStudyLayout` 里的位置和尺寸，不重新初始化 WKWebView，不重复请求视频或字幕。播放进度变化只在当前字幕句变化时更新高亮，不因时间戳本身刷新整页。字幕列表仍用 `LazyVStack` 按需渲染。离开视频分类会暂停并按原策略闲置释放。未引入新的大型第三方依赖。未改 T-11 正文提取与渲染、正文字体主题、分栏拖拽规则或订阅管理。

本轮测量（不编造；活窗口中的播放卡顿请用户自己看）：

- 安装包：改前 Debug 包 8.4 MB（`Reader.debug.dylib` 7.6 MB）；改后 8.8 MB（dylib 8.0 MB）。
- 改前进程 pid 16998 在开始本轮前已经退出，未能采集到修改前的现场 CPU / 内存 / WebKit 子进程。
- 改后干净启动 pid 24718（2026-11-26 7:55:28 AM PST），约 20 秒后主进程 RSS 254176 KB（约 248 MB），`footprint` 117 MB，CPU 约 5.7%；主进程内 WebKit malloc 脏页约 2.1 MB。当时未把 WebKit XPC 子进程可靠对应到该 pid（无直接子进程）。
- `--exercise-video-layout`：布局自检通过。资料库实样《AIs might overthrow the government within a year – Paul Christiano》有 1004 条字幕，模拟 3012 次进度更新、高亮切换 206 次，耗时 0.0531 秒。来回切换布局偏好 20 次，此次练习时播放器尚未绑定，`webViewCreateCount=0`、`bindCount=0`。没有在用户窗口里用自动化去点 20 次，也没有在播放中测量卡顿。

改动文件：`Reader/Views/VideoReaderView.swift`、`Reader/Captions/CaptionPaneView.swift`、`Reader/Captions/CaptionSession.swift`、`Reader/Captions/CaptionModels.swift`、`Reader/Views/ReaderSplitView.swift`、`Reader/AppState.swift`、`Reader/Video/VideoPlayerSession.swift`、`Reader/ReaderApp.swift`、`BACKLOG.md`。

请用户在活窗口中打开资料库里的长视频（如已有 1000 条以上字幕的《AIs might overthrow the government within a year – Paul Christiano》），切换居中 / 左右至少几次，试拖动分栏、打开专注再退出，并确认字幕跟随与时间戳跳转仍可用。

#### 验收修正（t342u，约 8:10 AM PST）

第一次验收未通过。本小节补在原任务下，不另开重复票据。

专注模式分隔线残留的根因：进入专注时只把订阅栏和列表设为 `isHidden`，两栏仍留在 `NSSplitView` 的 arranged 子视图里并保持原宽度；`shouldHideDividerAt` 不足以同步去掉系统分隔线。自定义 `indexOfDivider(at:)` 也仍按栏的 `frame.maxX` 计算热区，所以竖线会穿过视频和字幕。改颜色或盖一层解决不了占位和热区。

修法：专注时把订阅栏和列表从 arranged 列表和视图层级中移除（不销毁控制器、不另建一套分栏容器），阅读区占满窗口；同时关闭资料库分隔线绘制与命中。居中阅读的专注模式不再有任何原有竖线；左右精读的专注模式只保留视频与字幕之间那一条细线。退出专注后按进入前保存的宽度插回两栏并恢复选中状态（选中本来就没改）。

居中阅读：播放器、标题、元数据、简介和字幕共用同一条居中栏（最宽约 800pt，文字左对齐）。播放器保持 16:9，上方留白收紧。标题和元数据紧跟在播放器下方，简介默认折叠。视频与字幕之间增加可拖动的横向细线（视觉 1pt、热区 10pt），按比例改变播放器高度并把空间交给字幕；字幕区占满剩余高度并独立滚动，并设最小高度以免只剩几行。字幕样式（字号、行距）放在「字幕样式」菜单，播放器大小不再占工具栏。「更多」仍收纳低频操作。模型未配置、缓存成功等重复说明合并为至多一条简洁提示。

左右精读：视频与字幕之间留 28pt 视觉空隙；分隔线视觉宽 1pt，拖动热区 10pt，不再画粗灰条。字幕区内边距约 16pt，标题、语言切换、搜索和正文左对齐，时间戳与正文间距加大，高亮背景不贴分栏边缘。窗口宽于不足约 720pt 时提示进入专注或改用居中阅读，不强行把两栏压扁。

仍共用同一个播放器实例和 `VideoStudyLayout` 子视图，切换布局或拖动分隔线只改尺寸，不重新加载视频。居中高度比例、左右宽度比例和字幕样式会保存。未改正文提取、正文字体主题或订阅管理。文字稿模式仍只记录、不实现。

请在活窗口中验收：进入专注后居中模式看不到原订阅栏/列表竖线，左右精读只剩视频与字幕间的细线；退出专注后三栏宽度和选中项恢复；拖动横向分隔线时视频保持 16:9、字幕区变大或变小；左右精读有留白和细线；连续拖动和缩放窗口时播放不重新加载。

### 统一修复补充（2026-11-26，太平洋时间约 9:40 PM PST）

本轮未改 T-12 的分栏移除/恢复与分隔线实现。自动化确认了尺寸变化与全屏搬移不会重新加载同一播放器实例。活窗口中的专注残留线、退出后宽度恢复、拖动分隔线与字幕滚动仍请按原步骤验收。字幕获取或翻译的异步回调在切换视频后不再写入当前精读区。详见 `VIDEO_MODULE_ACCEPTANCE.md`。

### 阶段二：视频频道订阅（仅规划，本轮不实现）


- 导入单个 YouTube、哔哩哔哩链接：**已有**，不要重写，只复用现有导入与 `VideoStore` 去重。
- YouTube 频道订阅优先使用官方 Atom / RSS（`https://www.youtube.com/feeds/videos.xml?channel_id=` 等），接入现有 `FeedRefreshService`、文件夹和 `(feed_id, unique_key)` 去重。新视频只进订阅源元数据，不预加载播放器，不批量拉字幕。
- 评估哔哩哔哩 UP 主订阅的可用方案（官方或用户可配置的公开源），没有稳定、可合法使用的源时如实说明，不为了订阅去刮页面。
- 点进条目后的播放与字幕精读走阶段一已有能力。

### 阶段三：X / Twitter 内容接入（仅规划，本轮不实现）

覆盖 PROGRESS 中尚未做的「推特收藏导入」，并扩展为单条、串推、X 长文与用户主页订阅。

- 导入单条推文、串推和 X 长文链接，在应用内阅读、翻译和查看原网页。
- 用户主页订阅优先兼容用户自行配置的 RSSHub 地址，不由项目维护者提供服务器。
- 可选：用户自行授权的官方 X API。
- 自动获取可访问的标题、正文、作者、图片和发布时间。
- 对受限内容、登录要求和接口失效给出明确错误，不假装成功。
