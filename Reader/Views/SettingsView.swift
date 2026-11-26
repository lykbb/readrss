import SwiftUI

struct SettingsView: View {
    @AppStorage("appearance") private var appearance = AppearancePreference.system.rawValue
    @AppStorage("readingFont") private var readingFont = ReadingFontStyle.serif.rawValue
    @AppStorage("readingSize") private var readingSize = ReadingSize.medium.rawValue
    @AppStorage("showExcerpt") private var showExcerpt = true

    var body: some View {
        TabView {
            Tab("通用", systemImage: "gearshape") {
                general
            }
            Tab("阅读", systemImage: "textformat") {
                reading
            }
            Tab("模型", systemImage: "cpu") {
                model
            }
        }
        .frame(width: 520, height: 340)
    }

    private var general: some View {
        Form {
            Picker("外观", selection: $appearance) {
                ForEach(AppearancePreference.allCases) { item in
                    Text(item.title).tag(item.rawValue)
                }
            }
            Section {
                Toggle("启动时刷新订阅源", isOn: .constant(false))
                    .disabled(true)
                Picker("定时刷新", selection: .constant("manual")) {
                    Text("仅手动").tag("manual")
                    Text("每三十分钟").tag("30")
                    Text("每小时").tag("60")
                }
                .disabled(true)
            } footer: {
                Text("订阅刷新将在后续版本提供。当前界面使用模拟数据。")
            }
        }
        .formStyle(.grouped)
        .padding(8)
    }

    private var reading: some View {
        Form {
            Picker("字体", selection: $readingFont) {
                ForEach(ReadingFontStyle.allCases) { item in
                    Text(item.title).tag(item.rawValue)
                }
            }
            Picker("字号", selection: $readingSize) {
                ForEach(ReadingSize.allCases) { item in
                    Text(item.title).tag(item.rawValue)
                }
            }
            Toggle("列表显示摘要", isOn: $showExcerpt)
        }
        .formStyle(.grouped)
        .padding(8)
    }

    private var model: some View {
        Form {
            Section {
                LabeledContent("接口地址") {
                    Text("未配置")
                        .foregroundStyle(.secondary)
                }
                LabeledContent("默认模型") {
                    Text("未配置")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("阅读功能不依赖模型。你可以在后续版本中自行配置，普通订阅与阅读在未配置时同样可用。")
            }
        }
        .formStyle(.grouped)
        .padding(8)
    }
}
