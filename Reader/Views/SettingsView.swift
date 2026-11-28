import SwiftUI

struct SettingsView: View {
    @AppStorage("appearance") private var appearance = AppearancePreference.system.rawValue
    @AppStorage(ArticleListDisplayMode.defaultsKey) private var listDisplayModeRaw = ArticleListDisplayMode.compact.rawValue
    @AppStorage("readingTheme") private var readingTheme = ReadingTheme.sans.rawValue
    @AppStorage("readingCJKFont") private var readingCJKFont = ReadingCJKFont.pingfang.rawValue
    @AppStorage("readingBodyPointSize") private var readingBodySize = Double(ReadingTokens.defaultBodySize)
    @AppStorage("readingBodyLineHeight") private var readingLineHeight = Double(ReadingTokens.defaultLineHeight)
    @AppStorage("readingParagraphSpacing") private var readingParagraphSpacing = Double(ReadingTokens.defaultParagraphSpacing)
    @AppStorage("readingMaxWidth") private var readingMaxWidth = Double(ReadingTokens.defaultMaxWidth)
    @Bindable private var refreshPreferences = RefreshPreferences.shared

    private var typography: ReadingTypography {
        ReadingTypography.current(
            themeRaw: readingTheme,
            cjkRaw: readingCJKFont,
            bodySize: readingBodySize,
            lineHeight: readingLineHeight,
            paragraphSpacing: readingParagraphSpacing,
            maxWidth: readingMaxWidth
        )
    }

    var body: some View {
        TabView {
            Tab("通用", systemImage: "gearshape") {
                general
            }
            Tab("外观", systemImage: "paintbrush") {
                appearanceSettings
            }
            Tab("阅读", systemImage: "textformat") {
                reading
            }
            Tab("模型", systemImage: "cpu") {
                model
            }
            Tab("YouTube", systemImage: "play.rectangle") {
                youtube
            }
        }
        .frame(width: 560, height: 560)
    }

    private var appearanceSettings: some View {
        Form {
            Section {
                Picker("外观", selection: $appearance) {
                    ForEach(AppearancePreference.allCases) { item in
                        Text(item.title).tag(item.rawValue)
                    }
                }
                Picker("文章列表样式", selection: $listDisplayModeRaw) {
                    ForEach(ArticleListDisplayMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
            } footer: {
                Text("简洁模式显示标题、来源和发布时间；摘要模式额外显示一行简介。标题与简介均单行显示，超出部分以省略号截断。同一模式下所有条目高度保持一致。切换样式后行高会重新计算，不会保留另一模式的占位空间。默认使用简洁模式。")
            }
        }
        .formStyle(.grouped)
        .padding(8)
    }

    private var general: some View {
        Form {
            Section {
                Toggle("自动刷新订阅源", isOn: $refreshPreferences.autoRefreshEnabled)
                Picker("刷新间隔", selection: $refreshPreferences.intervalMinutes) {
                    ForEach(RefreshIntervalOption.allCases) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                }
                .disabled(!refreshPreferences.autoRefreshEnabled)
            } footer: {
                Text("开启后会在启动时检查更新，并在运行期间按间隔刷新。从睡眠中唤醒、网络恢复或重新回到前台时，若距离上次成功刷新已超过间隔，也会检查更新。可随时用「刷新」手动更新。")
            }
            Section {
                LabeledContent("上次成功刷新", value: refreshPreferences.lastSuccessText)
                LabeledContent("失败状态", value: refreshPreferences.failureText)
            } footer: {
                Text("失败的订阅源会逐渐拉长重试间隔，避免反复请求。手动刷新会立即再试。未变化的订阅源会使用条件请求，避免重复下载。")
            }
        }
        .formStyle(.grouped)
        .padding(8)
        .onChange(of: refreshPreferences.autoRefreshEnabled) { _, _ in
            FeedRefreshScheduler.shared.reschedule()
        }
        .onChange(of: refreshPreferences.intervalMinutes) { _, _ in
            FeedRefreshScheduler.shared.reschedule()
        }
    }

    private var reading: some View {
        Form {
            ReadingAppearanceForm()

            Section("预览") {
                VStack(alignment: .leading, spacing: typography.paragraphSpacing) {
                    Text("有限的实验能证明网络如何计算")
                        .font(typography.titleFont)
                        .lineSpacing(typography.swiftUITitleLineSpacing)
                    Text("2026年11月25日 21:00")
                        .font(typography.metaFont)
                        .foregroundStyle(.secondary)
                    Text("作者  ·  来源名称")
                        .font(typography.metaFont)
                        .foregroundStyle(.secondary)
                    Text("这是一段独立简介，样式略弱于正文。The excerpt stays lighter than the body.")
                        .font(typography.excerptFont)
                        .foregroundStyle(.secondary)
                        .lineSpacing(typography.swiftUIBodyLineSpacing)
                    Text("正文示例：阅读是为了在文字里慢慢走。The rain in Spain falls mainly on the plain. 中英文混排时应层次清楚，行距自然紧凑，不要过量留白。")
                        .font(typography.bodyFont)
                        .lineSpacing(typography.swiftUIBodyLineSpacing)
                }
                .padding(.vertical, 4)
            }

        }
        .formStyle(.grouped)
        .padding(8)
        .onAppear {
            ReadingTypographyMigration.applyIfNeeded()
        }
    }

    private var model: some View {
        ModelSettingsView()
    }

    private var youtube: some View {
        YouTubeSettingsView()
    }
}

private struct ModelSettingsView: View {
    @Bindable private var store = ModelCredentialStore.shared
    @State private var keyDraft = ""
    @State private var status = ""

    var body: some View {
        Form {
            Section {
                TextField("https://api.openai.com 或完整的 /v1/chat/completions 地址", text: $store.endpoint, prompt: Text("接口地址"))
                TextField("例如 gpt-4o-mini", text: $store.modelName, prompt: Text("模型名称"))
                SecureField(store.hasKey ? "已保存在钥匙串，输入新密钥可替换" : "API Key", text: $keyDraft)
                HStack {
                    Button("保存") { save() }
                    Button("清除密钥", role: .destructive) { clearKey() }
                        .disabled(!store.hasKey)
                    Spacer()
                    Text(store.hasKey ? "密钥已保存在钥匙串" : "尚未保存密钥")
                        .foregroundStyle(.secondary)
                        .font(.system(size: 12))
                }
                if !status.isEmpty {
                    Text(status)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("阅读和看视频都不依赖模型。未配置时仍可获取或导入英文字幕，并以原文阅读。只有译文和双语对照需要你自己的接口。请填写 OpenAI 兼容的 HTTP 地址（站点根路径或 /v1/chat/completions），模型名称，以及 API Key。密钥只写入本机钥匙串，不会放进用户偏好或日志。")
            }
        }
        .formStyle(.grouped)
        .padding(8)
    }

    private func save() {
        store.saveEndpointAndModel()
        let trimmed = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if !trimmed.isEmpty {
                try store.saveKey(trimmed)
                keyDraft = ""
            }
            if store.hasKey && store.normalizedEndpoint() != nil && !store.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                status = "已保存。字幕翻译将使用此接口。"
            } else if store.hasKey {
                status = "密钥已保存。还需要填写接口地址和模型名称。"
            } else {
                status = "已保存接口设置。尚未填写密钥，因此不能翻译。"
            }
        } catch {
            status = error.localizedDescription
        }
    }

    private func clearKey() {
        do {
            try store.deleteKey()
            keyDraft = ""
            status = "已从钥匙串移除密钥。原文和导入字幕仍可使用。"
        } catch {
            status = error.localizedDescription
        }
    }
}

private struct YouTubeSettingsView: View {
    @Bindable private var auth = YouTubeAPIAuthStore.shared

    var body: some View {
        Form {
            Section {
                Text("播放验证、数据接口授权和字幕权限是三件不同的事，不要混为一谈。")
                    .foregroundStyle(.secondary)
            }

            Section {
                Text("若观看时出现机器人确认或需要账户验证，请使用视频页的「登录 YouTube 账户」。登录在独立窗口中完成，不会占用嵌入播放器。取消后会回到原来的播放界面。这只针对播放，不能用来获取任意视频的字幕。")
                    .foregroundStyle(.secondary)
            } header: {
                Text("播放验证")
            }

            Section {
                TextField("桌面应用的客户端 ID", text: $auth.clientID)
                HStack {
                    Button("保存客户端 ID") { auth.saveClientID() }
                    Button("开始授权") { auth.startAuthorization() }
                        .disabled(!auth.hasClientID || auth.isAuthorizing)
                    Button("取消授权") { auth.cancelAuthorization() }
                        .disabled(!auth.isAuthorizing)
                    Button("清除令牌", role: .destructive) { auth.clearTokens() }
                        .disabled(!auth.hasTokens)
                }
                Text(auth.hasTokens ? "本机已有接口令牌（尚未用真实视频验证下载）。" : (auth.hasClientID ? "已填写客户端 ID，尚未完成授权验收。" : "尚未填写客户端 ID。"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                if !auth.statusMessage.isEmpty {
                    Text(auth.statusMessage)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("数据接口授权（仅用于你自己的字幕）")
            } footer: {
                Text("此授权遵循 Google 官方桌面应用方式：系统浏览器、本机回环地址，以及 PKCE。不要把客户端密钥放进本应用或代码仓库。官方字幕下载接口只能下载你自己上传或有权编辑的字幕，不能解锁任意公开视频的字幕。在你提供客户端 ID 并亲自完成授权之前，此路径标记为未接通、未验证。")
            }

            Section {
                Text("自动获取公开视频字幕经常会失败。登录播放账户或完成数据接口授权，都还没有被验证为可以读取任意视频的字幕。可靠的做法是导入 SRT、VTT 或带时间戳的字幕文本。")
                    .foregroundStyle(.secondary)
            } header: {
                Text("字幕获取")
            }
        }
        .formStyle(.grouped)
        .padding(8)
    }
}


struct ReadingAppearanceForm: View {
    @AppStorage("readingTheme") private var readingTheme = ReadingTheme.sans.rawValue
    @AppStorage("readingCJKFont") private var readingCJKFont = ReadingCJKFont.pingfang.rawValue
    @AppStorage("readingBodyPointSize") private var readingBodySize = Double(ReadingTokens.defaultBodySize)
    @AppStorage("readingBodyLineHeight") private var readingLineHeight = Double(ReadingTokens.defaultLineHeight)
    @AppStorage("readingParagraphSpacing") private var readingParagraphSpacing = Double(ReadingTokens.defaultParagraphSpacing)
    @AppStorage("readingMaxWidth") private var readingMaxWidth = Double(ReadingTokens.defaultMaxWidth)

    var body: some View {
        Section {
            Picker("阅读主题", selection: $readingTheme) {
                ForEach(ReadingTheme.allCases) { item in
                    Text(item.title).tag(item.rawValue)
                }
            }
            Picker("中文字体", selection: $readingCJKFont) {
                ForEach(ReadingCJKFont.allCases) { item in
                    Text(item.title).tag(item.rawValue)
                }
            }
            typographySlider(
                title: "正文字号",
                value: $readingBodySize,
                range: Double(ReadingTokens.minBodySize)...Double(ReadingTokens.maxBodySize),
                step: 1,
                format: { "\(Int($0.rounded())) 点" }
            )
            typographySlider(
                title: "行高",
                value: $readingLineHeight,
                range: Double(ReadingTokens.minLineHeight)...Double(ReadingTokens.maxLineHeight),
                step: 0.05,
                format: { String(format: "%.2f 倍", $0) }
            )
            typographySlider(
                title: "段落间距",
                value: $readingParagraphSpacing,
                range: Double(ReadingTokens.minParagraphSpacing)...Double(ReadingTokens.maxParagraphSpacing),
                step: 1,
                format: { "\(Int($0.rounded())) 点" }
            )
            typographySlider(
                title: "阅读宽度",
                value: $readingMaxWidth,
                range: Double(ReadingTokens.minMaxWidth)...Double(ReadingTokens.maxMaxWidth),
                step: 10,
                format: { "\(Int($0.rounded())) 点" }
            )
        } footer: {
            Text("侧栏、列表和工具栏仍用系统字体。默认主题为无衬线加苹方，衬线主题（Charter 与宋体-简）仍可选用。正文默认 15 点 Regular，标题约 25 点 Semibold，行高 1.5 倍，段距 12 点，栏宽 760 点。时间、作者和来源始终为 12 点系统无衬线字体。快捷键、显示菜单和阅读工具栏的 Aa 共用这些设置。")
        }
    }

    private func typographySlider(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        format: @escaping (Double) -> String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value.wrappedValue))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: value, in: range, step: step)
        }
    }
}

struct ReadingAppearanceButton: View {
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Text("Aa")
                .font(.system(size: 13, weight: .semibold))
                .frame(minWidth: 22)
        }
        .help("阅读外观")
        .accessibilityLabel("阅读外观")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            Form {
                ReadingAppearanceForm()
            }
            .formStyle(.grouped)
            .frame(width: 340)
            .padding(.bottom, 8)
        }
    }
}
