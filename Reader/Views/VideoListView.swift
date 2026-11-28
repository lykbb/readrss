import AppKit
import SwiftUI

struct LibraryListPane: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if case .smart(.videos) = appState.selection {
            VideoListView()
        } else {
            ArticleListView()
        }
    }
}

struct VideoListView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text("全部视频")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                let total = appState.visibleVideos.count
                if total > 0 {
                    Text("\(total) 个视频")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            if appState.visibleVideos.isEmpty {
                EmptyPane(message: appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "还没有导入视频。用 ⌘⇧V 粘贴 YouTube 或哔哩哔哩链接。"
                    : "未找到相关视频")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(appState.visibleVideos) { video in
                            VideoRow(video: video, isSelected: video.id == appState.selectedVideoID)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    appState.selectedVideoID = video.id
                                }
                                .contextMenu {
                                    Button("在浏览器中打开") {
                                        appState.openVideoOriginal(id: video.id)
                                    }
                                    Button("复制链接") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(video.canonicalURL, forType: .string)
                                    }
                                }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .textBackgroundColor))
    }
}

struct VideoRow: View {
    let video: VideoItem
    let isSelected: Bool
    @Environment(\.controlActiveState) private var controlActiveState

    private var inverted: Bool {
        isSelected && controlActiveState != .inactive
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            thumbnail
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(video.sourceLabel)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(inverted ? Color.white.opacity(0.9) : Color.secondary)
                    Text(video.durationText)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(inverted ? Color.white.opacity(0.9) : Color.secondary)
                }
                Text(video.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(inverted ? Color.white : Color.primary)
                    .lineLimit(2)
                    .truncationMode(.tail)
                Text(video.author.isEmpty ? "已导入 · 在线播放" : "\(video.author)  ·  已导入 · 在线播放")
                    .font(.system(size: 11))
                    .foregroundStyle(inverted ? Color.white.opacity(0.8) : Color.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: ReaderTheme.listRowCorner, style: .continuous)
                .fill(isSelected ? Color.accentColor : Color.clear)
        }
    }

    private var thumbnail: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.secondary.opacity(isSelected ? 0.25 : 0.12))
            if !video.thumbnailURL.isEmpty {
                VideoThumbnail(url: video.thumbnailURL, referer: video.canonicalURL)
            }
            Image(systemName: "play.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(radius: 2)
        }
        .frame(width: 96, height: 54)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}


struct VideoThumbnail: View {
    let url: String
    let referer: String
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else {
                Color.clear
            }
        }
        .task(id: url) {
            guard let remote = URL(string: url) else { return }
            if let cached = ImageFetcher.shared.memoryCached(remote) {
                image = cached
                return
            }
            image = try? await ImageFetcher.shared.image(for: remote, referer: referer)
        }
    }
}
