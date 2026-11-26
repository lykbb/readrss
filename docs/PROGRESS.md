# 开发进度

## 当前阶段

已把用户 NetNewsWire 里的订阅源导入阅读器，并拉到真实文章。应用可编译、可启动，退出后再打开仍显示本地库。请直接看正在运行的窗口，确认图是同一套界面的离屏渲染。

工作名：目录 `macos-ai-reader`，工程与 target 为 `Reader`，界面显示「阅读器」。这是临时工作名，正式品牌名待定。

## NetNewsWire 导入结果

- 数据来源（只读，未改 NNW 的库或设置）：`/Users/lyk/Library/Containers/com.ranchero.NetNewsWire-Evergreen/Data/Library/Application Support/NetNewsWire/Accounts/2_iCloud/Subscriptions.opml`
- 「On My Mac」账户的订阅列表是空的；未读取约 1.48 GB 的 NNW 文章库，文章都是阅读器自己按订阅地址拉取的。
- 从上述 OPML 读到 **2 个分组**（「02 硬核文章」「其他」）和 **54 个订阅源**（其中 45 个未分组）。列表已内置为 `Reader/Resources/NetNewsWire.opml`，首次启动按订阅地址导入，避免重复。
- **成功刷新 52 个源，写入 4731 篇文章**（标题、来源、时间、正文或摘要均为真实内容，不是模拟数据）。
- **失败 2 个，源本身返回 404，未编造内容：**
  - Bingo：`https://8080-agq5bebl27maabdxw5qenc5s3i.instabox.tech/bingo.xml`（服务器返回 404）
  - Owen：`https://clip.owenyoung.com/feed.xml`（服务器返回 404）
- 侧边栏显示真实订阅名和分组；刷新失败的源会留下错误标记，不会从列表里丢掉。
- 拉取并发 6、单源超时约 20 秒，并支持取消；界面在主线程刷新进度，避免卡死。

## 持久化

- 使用本机系统 SQLite 3（WAL），没有引入 GRDB，以免在未核对本机 Xcode 26 / Swift 6.3 兼容性之前写死第三方版本。
- 库文件在应用容器：`~/Library/Containers/dev.local.Reader/Data/Library/Application Support/Reader/library.sqlite`
- 已保存分组、订阅源、文章、正文，以及已读 / 收藏 / 稍后阅读状态。再次启动会先显示缓存，工具栏刷新才会重新请求网络。

## 编译与启动

- `xcodebuild` 编译通过，已关掉旧进程并重新启动 `Reader.app`。
- 确认图已更新（2560×1600，2 倍图）：
  - `/Users/lyk/Project/macos-ai-reader/docs/mocks/reader-light.png`
  - `/Users/lyk/Project/macos-ai-reader/docs/mocks/reader-dark.png`
- 本机系统截屏仍无屏幕录制权限，无法直接拍窗口。这两张图用同一套真实界面和当前本地库做离屏渲染。请以正在运行的应用为准。

## 已知问题

- Bingo、Owen 两个源的地址已失效（404），侧边栏仍保留，并显示错误原因。
- 个别源在 NetNewsWire 里的标题极长（如盖世汽车把简介写进了标题）。
- 54 个源全部出现在侧边栏，文件夹尚不能折叠，列表会比较长。
- 部分站点偶发超时或非订阅源响应；已修复因 UTF-8 截断把合法 RSS 误判为「不是订阅源」的问题。部分源允许 `http://`，已在 Info.plist 放开 ATS。
- 应用图标仍是系统占位。
- 中栏选中态在窗口失去焦点时，文字颜色仍按强调色选中来反白。
- 确认图里的侧边栏和中栏是截取可见区域，不是可滚动的系统 List。

## 明确未做（不要当成已经完成）

- 条件刷新（ETag / Last-Modified）虽已预留字段，但尚未启用
- 订阅列表导出、手动添加/编辑/取消订阅
- 网页正文抓取与离线缓存（目前只用订阅源里的正文或摘要）
- 全文检索
- 模型接口、云同步、视频字幕、第三方笔记导出

## 建议确认的视觉取舍

1. 中栏选中行使用系统强调色整行铺底（靠近 NetNewsWire），而不是备忘录那种浅灰圆角。
2. 阅读区默认使用系统衬线字体；可在设置中改为系统字体。
3. 未读圆点跟随系统强调色；品牌暖橙只出现在侧边栏底部的小圆点，不当选中色。

## 后续调整

- 阅读区文章改为从窗格顶部开始排列，不再在右栏里垂直居中。原因是 `ScrollView` 未撑满分栏高度，系统分栏把整块内容居中。已在 `ArticleReaderView` 中为滚动视图补上顶部对齐和撑满高度。
- 已用 NetNewsWire 的真实订阅列表替换 A 阶段模拟数据（「少数派」等不再作为默认内容）。
