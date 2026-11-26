# 阅读器

临时工作名：工程与应用 target 称为 `Reader`，界面显示为「阅读器」。正式品牌名尚未确定。

这是一款面向个人使用的开源 macOS 原生阅读器，定位为本地优先、用户自备模型、无强制账号。当前只完成 A 阶段：原生三栏界面与模拟数据，用于确认视觉和交互方向。尚未接入真实订阅、数据库、正文抓取或模型。

## 打开工程

在本机用 Xcode 打开：

```
/Users/lyk/Project/macos-ai-reader/Reader.xcodeproj
```

最低系统版本为 macOS 15。开发时使用的环境为 Xcode 26.6 与 Swift 6.3.3。

命令行编译：

```
xcodebuild -project Reader.xcodeproj -scheme Reader -configuration Debug \
  -derivedDataPath .derivedData -destination 'platform=macOS,arch=arm64' build
```

## 文档

- [产品说明](docs/PRD.md)
- [架构说明](docs/ARCHITECTURE.md)
- [设计规范](docs/DESIGN.md)
- [路线图](docs/ROADMAP.md)
- [开发进度](docs/PROGRESS.md)
- [代理协作说明](AGENTS.md)

A 阶段界面截图在 `docs/mocks/`。竞品参考图在 `docs/references/`。
