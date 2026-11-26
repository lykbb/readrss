import SwiftUI

struct UnreadDot: View {
    var isUnread: Bool
    var inverted: Bool = false

    var body: some View {
        Circle()
            .fill(isUnread ? (inverted ? Color.white : Color.accentColor) : Color.clear)
            .frame(width: ReaderTheme.unreadDot, height: ReaderTheme.unreadDot)
    }
}

struct SourceBadge: View {
    let feed: Feed

    var body: some View {
        Text(feed.monogram)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: ReaderTheme.sourceBadge, height: ReaderTheme.sourceBadge)
            .background(
                feed.badgeColor,
                in: RoundedRectangle(cornerRadius: ReaderTheme.sourceBadgeCorner, style: .continuous)
            )
            .accessibilityLabel(feed.title)
    }
}

struct MockCoverView: View {
    let cover: MockCover

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: ReaderTheme.coverCorner, style: .continuous)
                    .fill(cover.color)
                Image(systemName: cover.symbolName)
                    .font(.system(size: 44, weight: .regular))
                    .foregroundStyle(.white.opacity(0.9))
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(16 / 9, contentMode: .fit)
            Text(cover.caption)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }
}

struct EmptyPane: View {
    let message: String

    var body: some View {
        Text(message)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ReadingModeControl: View {
    var body: some View {
        HStack(spacing: 0) {
            chip("原文", selected: true, enabled: true)
            chip("译文", selected: false, enabled: false)
            chip("双语", selected: false, enabled: false)
        }
        .padding(2)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .help("译文与双语阅读将在后续版本提供")
    }

    private func chip(_ title: String, selected: Bool, enabled: Bool) -> some View {
        Text(title)
            .font(.system(size: 11, weight: selected ? .semibold : .regular))
            .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.7))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                }
            }
            .opacity(enabled ? 1 : 0.7)
    }
}


struct ArticleImageBlock: View {
    let url: String
    let caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let imageURL = URL(string: url) {
                AsyncImage(url: imageURL) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    case .failure:
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.secondary.opacity(0.12))
                            .frame(maxWidth: .infinity, minHeight: 80)
                            .overlay {
                                Image(systemName: "photo")
                                    .foregroundStyle(.secondary)
                            }
                    default:
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: 80)
                    }
                }
            }
            if !caption.isEmpty {
                Text(caption)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct SnapshotImageBlock: View {
    let caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.secondary.opacity(0.12))
                .frame(maxWidth: .infinity, minHeight: 90)
                .overlay {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                }
            if !caption.isEmpty {
                Text(caption)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
