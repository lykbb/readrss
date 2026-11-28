# 阅读器近期问题统一修复与验收

日期：2026-11-28，太平洋时间约 12:17 AM（America/Los_Angeles）  
工程：`/Users/lyk/Project/macos-ai-reader`  
回退基线（仅本地，未推送）：`df628b0ab3aafe825da352328fbb40aaa80e9f81`（Baseline: list layout, typography, image TextKit, RSS scheduler, and video.）  
`origin/main` 仍为 `d3de500`。本轮改动叠在该基线之上，尚未提交，也未推送。  
版本：`MARKETING_VERSION` 0.1，`CURRENT_PROJECT_VERSION` 1，未改 v0.1.0。  
未改列表行高（摘要 74 点 / 简洁 56 点）和工具栏未读入口。未引入大型第三方依赖，未做无关重构。

本轮 Debug 已成功写入项目 `.derivedData`。当前活窗口为该二进制的唯一实例：PID **78418**，启动于 2026-11-28 12:11:49 AM Pacific。验收后半段不再操作该窗口（不点击、不拖动、不切换文章、不截屏），因此凡必须看画面才能下结论的项目，一律标为 **未验证**。编译成功不等于验收通过。

---

## 1. 图片渲染

**根因**

- 正文图下出现远超 12–16 点的大片空白（t374u，与换文章滚动位置无关）：`RemoteImageAttachmentCell.cellFrame` 把 `y` 设成了 `lineFrag.origin.y`（文本容器坐标）。TextKit 1 的排版器把该返回值当作相对于提议行框的局部坐标，于是把图片在文中的纵向位置加进了行高。图本身仍画在正确位置，但图下会留下大约等于前文高度的空白；图越靠后，空白越大。这不是空段落，也不是位图像素里的白边。栏宽被当成 2 倍像素宽、以及图片段落叠加「段后 6 点 + 段前 12–16 点」，仍可能额外放大间距，已在本轮前面处理。
- 裁切、压扁、遮挡文字：t366u / t368u 已定位并修复 TextKit 2 混用和行高锁定。先前把 `cellFrame` 改成容器坐标 `y = lineFrag.origin.y`，是为了避免 `y = 0` 在错误坐标系下把图绘到容器顶部盖住上文；在当前 TextKit 1 路径上，排版器交给 `draw(withFrame:)` 的已是容器坐标，局部 `y = 0` 不会盖住上文，却能避免行高膨胀。
- 图片过小、失败：仍沿用 `ArticleImageMetrics.fitted`（宽度取真实像素宽与栏宽的较小值，高度跟比例，不放大、不裁切、不拉伸）。失败仍可点击重试；本轮未改超时与重试策略本身。

**修改位置**

- `ArticleImageMetrics.sanitizedColumnWidth` / `fitted`、`FittingTextView.setFrameSize`、`RemoteImageAttachmentCell.cellFrame`（`Reader/Views/ArticleReaderView.swift`）
- `ReadingTypography.imageParagraphStyle`（`Reader/Theme.swift`）：段后间距改为 0，只保留段前 `imageBlockSpacing`（12–16 点）
- 保留 TextKit 1 的 `FittingTextView`、`relayoutImages`，以及 t368u 解锁的图片行高；`cellFrame` 改回相对于提议行框的局部坐标（`y = 0`）

**修复**

- 栏宽一律按点计算；若宽度明显超过栏宽上限且接近 `backingScaleFactor` 倍，则收回为点宽，并再夹到 `readerMaxWidth`。
- 连续图片只保留 12–16 点段前距，不再叠段后距。
- `cellFrame` 的 `y` 不再使用 `lineFrag.origin.y`。离屏 TextKit 1 对照实验确认：局部 `y = 0` 时，`draw(withFrame:)` 仍在正确的容器位置绘制，占位升高后也不会盖住上文；行高只含图片高度与段前距。
- 不重新引入已撤销的 `sizeThatFits`、`attachment.bounds` 同步或 `layoutRevision` 重挂载。
- 增加 `ArticleImageMetrics.selfCheck()`：用 8 段前文加一张 499×267 附件，断言行高不会把文档 y 加进去。

**实机结果：未验证**（样本画廊、比例、遮挡、长截图、以及下面两篇问题样例须在活窗口中查看）。  
资料库只读核对：Autoblog《2026-lexus-is-350-17》的 `body_json` 为 1 段文字 + 3 张连续图片，中间没有空段落。图下大空白的主因是 `cellFrame` 行高膨胀；栏宽消毒仍然保留。  
性能：无新的实测耗时。

---

## 2. 图片加载性能

**根因**

- `ImageSession.cached(_:)` 在未命中内存时，会在调用线程同步读磁盘并 `NSImage(data:)` 解码。单元格初始化走主线程，重开已缓存的文章仍可能卡在解码上。
- 下载任务里的解码也可能落在协作线程（有时仍接近主线程），和可见请求挤在一起。

**修改位置**

- `ImageSession.memoryCached` / `hasDiskCache` / `loadDiskCachedAsync` / `decodeImage` / `image(for:)` / `prefetch` / `scheduledDownload`（`Reader/Views/Components.swift`）
- `RemoteImageAttachmentCell` 初始化改为只查内存缓存（`ArticleReaderView.swift`）
- `VideoThumbnail`、练习探针同步改为内存或「内存 + 是否已有磁盘记录」，不再在主路径同步解码（`VideoListView.swift`、`AppState.swift`）

**修复**

- 正文仍先显示，图片异步加载。
- 主线程热路径只读内存缓存；磁盘读取与解码放到 `Task.detached`。
- 同一 URL 的磁盘命中与网络下载仍走 `inflight` 去重。
- 缓存上限未加大：内存 80 张 / 32MB，磁盘 250MB LRU；可见最多 4 路，预取最多 2 路。已有磁盘缓存的地址不再进入预取下载。不靠全库预加载或无限内存换速度。

**实机结果：未验证**（冷缓存、热缓存、腾讯技术工程的加载速度与失败重试，须在活窗口中确认）。  
性能：本轮没有采集新的毫秒数据，不能填写具体加速数字。

---

## 3. 正文提取与清洗

**根因**

- 简介与正文重复：阅读区在「独立简介」与正文首段相同时本应隐藏简介；若比较失败，两者会同时出现。本轮在已显示简介时再丢掉与简介重复的正文首段。
- 文件名、导航、无关字段进入正文：解析未跳过 `nav` / `header` / `footer` / 广告类容器；`looksLikeChromeText` 词表过短；文件名桩只覆盖 `image.png` 这类通用名，论坛附件如 `20261128_155326.webp` 会变成图说或段落。
- 已存 `body_json` 不会自动重洗，只打开新抓取的 HTML 不够，例如 AIHOT 篇仍残留「返回」「来源」等。
- 纯图片帖的完整度判断此前已按「有图则完整」处理，本轮未改判定方向，也未用 AI 改写原文。

**修改位置**

- `HTMLContent.looksLikeChromeElement` / `looksLikeNavigationStub` / `shouldDropAsBodyResidue` / `looksLikeMediaFilenameStub` / `strippingGenericImageLabels` / `droppingLeadingExcerpt` / `strippingBodyResidue` / `storedBlocksNeedCleanup`（`Reader/Feeds/HTMLContent.swift`）
- `LibraryStore.loadBody` 在存储块含表情/通用图说/导航残渣时重解析并写回（`LibraryStore.swift`）
- 阅读区展示前再做残渣剥离与首段去重（`ArticleReaderView.swift`）

**修复**

- 解析时跳过 `nav`、`header`、`footer`、`button`、`form`，以及带广告/分享/推荐等 class 的子树。
- 丢掉导航残句、通用或独立附件文件名、明确的页脚话术（如「欢迎留言一起参与讨论」「跳转微信打开」）。
- 若阅读区正在显示独立简介，则去掉与之重复的正文首段。
- 打开已存文章时，若块里仍有上述残渣，则用 `content_html` 重洗并写回。展示层也会再滤一遍。保留代码块、表格、论坛结构和真实正文，不做 AI 补写。

**实机结果：未验证**（AIHOT 清洗、烧饼 ChatGPT Team 篇须在活窗口确认）。  
说明：禁止再操作窗口之前，曾留下一张活窗口截图（文件名带 chatgpt，实际画面是烧饼论坛《换地方换地方。》）：文首「今天快 2 万步了！」可见，下方两张 WebP 配图完整显示，图说位置未见 `20261128_155326.webp` 文件名。这只覆盖该篇首屏，不能代替整份样本清单。

---

## 4. RSS 历史文章与时间排序

**根因**

- JSON 订阅曾用 `firstNonEmpty(date_published, date_modified)` 作为发布时间，更新时间可能冒充首次发表时间。
- 入库语句 `published_at=COALESCE(excluded.published_at, articles.published_at)` 会在新值非空时覆盖已有发布时间，旧文重新抓取后可能被当成新发表。
- 网页导入曾把 `og:updated_time` 当作发表时间。
- 「今天」原先用 `Calendar.current`，产品要求按 America/Los_Angeles 的自然日。无时区的日期串也未固定按洛杉矶时区解释。

**修改位置**

- `FeedParser` JSON 的 `publishedAt`、`FeedDate.parse`（`Reader/Feeds/FeedParser.swift`）
- 两处 upsert 的 `published_at`（`LibraryStore.swift`）
- `LibraryImport` 的发表时间元数据（`LibraryImport.swift`）
- `ReaderCalendar`、`DisplayDate`（`Theme.swift`）、`AppState` 的「今天」过滤与计数

**修复**

- 发布时间只取真正的 published 字段，不再用 `date_modified` 或 `og:updated_time` 顶替。
- 已有 `published_at` 一律保留，只在旧值为空时才补。
- 「今天」与列表/阅读时间格式使用洛杉矶日历。无时区的日期、日期时间按洛杉矶时区解析。
- 默认排序仍是原始发布时间倒序。未删除任何历史文章、收藏或笔记。

**实机结果**

- 资料库只读核对：**通过**。OpenAI News 的 2024-12 文章 `published_at` 仍为 2024 年，入库时间在 2026-11-26；这些条目不会落入 2026-11-28 的发表日窗口。2026-11-28 当天（洛杉矶）按 `published_at` 计为 0 篇，当天入库 57 篇中有旧文，按设计不应出现在「今天」。
- 活窗口里的「今天」列表、默认排序观感、自动刷新过程：**未验证**（未再打开或刷新界面）。

**性能**：无新的刷新耗时数据。

---

## 5. 窗口管理

**根因**

- `WindowPlacement.fit` 在 `didMove`、尺寸变化和标题 `applyChrome()`（切换文章也会走到）时，把窗口原点夹进 `visibleFrame`。用户把窗口拖出屏幕后会被立刻弹回。最小尺寸约束和位置约束绑在一起，分栏吸附若间接触发 `setFrame`，也可能带动整个窗口。

**修改位置**

- `WindowChromeView.applyChrome` / `startObserving`、`WindowPlacement.constrainSizeIfNeeded`（`Reader/Views/ReaderSplitView.swift`）

**修复**

- 不再监听 `didMove`，改标题时不再调用 `fit`。
- 只在缩放结束或屏幕参数变化时检查尺寸，且只改 `frame.size`，不改原点。
- 允许窗口部分留在屏幕外，最小尺寸与位置互不干涉。内部 `setPosition` 分栏逻辑未改成移动整个窗口。

**实机结果：未验证**（禁止操作鼠标后，未再请用户把窗口拖出屏幕）。代码上已去掉回弹路径。本轮更早时曾用脚本把原点设到 -180 并停留约 1 秒，窗口没有被夹回可见区域；那不是真实的鼠标拖动，不能代替手感验收。

**性能**：无变化可报。

---

## 6. 样本与交叉项

| 项目 | 结果 | 说明 |
| --- | --- | --- |
| Autoblog 连续图片大空白 | 未验证 | 库内无空段落，布局须看活窗口 |
| 烧饼论坛《不是哥们 ChatGPT Team 试用怎么 U 卡也能过》 | 未验证 | 本轮未在禁止操作后打开该篇；t368u 曾记录整图通过 |
| 烧饼论坛附件 / WebP / 纯图片帖《换地方换地方。》 | 未验证 | 仅有禁止操作前的首屏截图作参考，见上；未滚动核对第二张图全文 |
| 腾讯技术工程：加载速度与失败重试 | 未验证 | |
| 阿里技术「删几个 import」近景 | 未验证 | t368u 只通过了文首，近景仍缺 |
| Ben's Bites《How I got seduced》比例与图表 | 未验证 | |
| AIHOT 正文清洗 | 未验证 | 打开时会走重洗与展示过滤，画面未看 |
| OpenAI News 历史文章的入库时间 | 通过 | 只读资料库：2024 发表时间保留 |
| 默认按发布时间倒序 | 未验证 | 排序代码未改，未看活列表 |
| 「今天」只含洛杉矶当日发表 | 未验证 | 过滤代码已改，且库内当日发表为 0；未看活列表 |
| 窗口拖出屏幕不回弹 | 未验证 | 见第 5 节 |
| 冷 / 热缓存、快速切换、连续滚动、字号、窗口缩放、分栏拖动 | 未验证 | |

参考截图（禁止再操作窗口之前已落到预览目录，文件名与画面不完全一致，请以画面为准）：

- `/workspace/readrss-preview/reader-after-shaobing-chatgpt.png`（实为《换地方换地方。》首屏）
- `/workspace/readrss-preview/reader-after-search-try2.png`（同上）
- `/workspace/readrss-preview/reader-after-window-offscreen.png`（脚本移出屏幕时的窗口，不是鼠标拖动）

---

## 7. 回归：IT之家《全新实景视图特斯拉 FSD…》（2026-11-28，约 12:45 AM Pacific）

用户反馈：在「今天」选中正-it之家《全新实景视图特斯拉 FSD…》（列表时间 今天 00:08）后，右侧滚动条靠近顶部，几乎看不到标题和来源品牌，也没有正文，只剩一张带 IT之家水印的「小米汽车 世界模型 2.0」大图，图下有大块空白。画面题材和列表标题对不上。

**根因（资料库与代码，不是清洗过度）**

- 资料库 id `B6A3D26A-65D5-5B55-A076-538299E261FA`，地址 `https://www.ithome.com/1/033/919.htm`，`published_at` 为 2026-11-28 00:08:21 PST。完整标题是「全新实景视图特斯拉 FSD v15 不再独有，小米汽车世界模型 2.0 实时渲染能力公开」。小米配图是该文第二张图，不是广告或串文。
- 已存 `body_json` 共 16 块，状态 `complete` / `rss`：先是特斯拉 FSD v15 导语和实景视图配图（1440×810，车舱画面），然后才是小米世界模型 2.0 的文字与海报（1328×748）。t369u 的导航/文件名清洗没有删掉这些段落。
- 标题和来源品牌在 `articlePane` 里位于正文 `ScrollView` 顶部，不参与 HTML 清洗，不会被「去掉与简介重复的首段」删掉。
- 真正的问题是 `ReadingScrollPreserver` 只按排版 `token` 记住滚动位置，换文章时不回到顶部。这篇后续还有竖图（约 720×1124、803×1118），全文很长；上一篇哪怕只留下中等偏移，标题、导语和第一张特斯拉图也会被顶出可视区，滚动条却仍靠近顶部。图下空白是尚未滚到的后文，不是空容器。换文章时图片预览也没有关掉。

**修改位置**

- `ArticleReaderView.onChange(of: article.id)`：换文章时关掉图片预览。
- `ReadingScrollPreserver` 增加 `resetKey`（文章 id）。换文章时 `scrollToTop()`；同一篇只改字号等排版时，仍按比例保留阅读位置。

**修复后预期**：重新选中该篇时，应从来源品牌和完整标题开始，先看到特斯拉导语和车舱配图，再往下才是小米世界模型 2.0。正文不会被清洗掉。

**实机结果：未验证**（未再操作活窗口）。须在换过其他文章后再点开该篇，确认从标题开始，且滚动条在顶部。

**性能**：无新的实测数据。

---

## 9. 回归：正文图下大片空白（t374u / 2026-11-28，约 1:10 AM Pacific）

用户指出「还有很多很多」大块无意义空白，并给出两张正文内部空白的截图（不是换文章滚动位置问题）。

**样例 A：烧饼论坛《DediRock 黑五 VPS 优惠…》**

- id `792841E3-E84E-58B4-91BC-F44FF8B07FBB`，url https://sb.sb/t/24134/
- `body_json` 在「如果你正在寻找低价美国 VPS…」之后是唯一一张图（imgproxy / 原图 499×267，完整定价截图，位图本身没有大块透明或白边），紧接着就是「DediRock 官网 AFF：https://dedirock.com/」。中间没有空段落、spacer、iframe 或失败占位。
- 图前已有 4 段文字，足以把行高多加出数百点，看起来就像图和 AFF 之间空了一大截。

**样例 B：掘金《别让你的 RAG 平台…幂等性架构的自我修养》**

- id `AF96312A-77F1-5705-8E8B-7C88D007C7BA`，url https://juejin.cn/post/7713039104954433586，列表时间约 00:43。
- 标题「二、第一重修养：门面层的“验票三部曲”」的前一块是 726×732 的深色架构图（几乎满幅深色，不是白边图，也不是加载失败）。`body_json` 里图与标题相邻，没有空块。
- 图前已有导语、列表和第一节，行高被加上这段前文的高度。滚到标题附近时，视口顶部往往只剩这张深色图的底边（一条细黑带），下面是大片白，标题被顶到窗底。这与「预留了超高图框但没画上」的观感一致，其实是行框被撑高，图仍画在该行的上半。

**不是提取过度清洗。** 两篇正文块完整。烧饼这篇 HTML 里另有 6 个未闭合标签的套餐 `<table>`，当前 `parseTable` 只在遇到 `</td>`/`</tr>` 时才收格，导致这些表被丢掉；那是内容缺失，不是图下这块空白的原因，本轮未改解析。

**同一模式的其他库内样本**（第一张图不在文首，修复前图下空白会随前文变长）：库内约 1141 篇。较深的例子包括掘金《华为前端项目实操搭建指南》`13A0C5C6-89E8-5AF3-A5AA-98500080BD3C`（首图在第 125 块）、Ben's Bites 多篇长文、虎嗅《以利他之名，EA织网二十年》`C684E259-0113-548D-938F-1FCA24581E0B`。先前已列的 Autoblog 画廊、烧饼论坛、阿里技术、Ben's Bites《How I got seduced》也可顺手看图下间距。

**实机结果：未验证**（未操作活窗口打开这两篇）。离屏 TextKit 排版与出图实验已复现并核对修复。

---

## 8. 运行中的窗口

- 唯一 Debug 进程：PID **90170**（已替换此前的 85355，以载入正文图下行高修复）
- 启动时间：2026-11-28 1:15:41 AM Pacific
- 路径：`/Users/lyk/Project/macos-ai-reader/.derivedData/Build/Products/Debug/Reader.app`
- 启动后未点击、未移动、未选中文章。请在该窗口中打开烧饼论坛 DediRock 文和掘金「验票三部曲」文，确认图下只剩 12–16 点间距、没有大片空白；也可先换一篇再回到正-it之家特斯拉文，确认仍从标题开始。
