import Foundation

struct OPMLDocument {
    var folders: [Folder]
    var feeds: [Feed]
}

enum OPMLParser {
    static func parse(data: Data) throws -> OPMLDocument {
        let xml = XMLParser(data: data)
        let delegate = Delegate()
        xml.delegate = delegate
        xml.shouldProcessNamespaces = false
        guard xml.parse() else {
            throw FeedError.parse("无法解析订阅列表")
        }
        return OPMLDocument(folders: delegate.folders, feeds: delegate.feeds)
    }

    static func parseBundledNetNewsWire() throws -> OPMLDocument {
        guard let url = Bundle.main.url(forResource: "NetNewsWire", withExtension: "opml") else {
            throw FeedError.parse("找不到内置的订阅列表")
        }
        return try parse(data: try Data(contentsOf: url))
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var folders: [Folder] = []
        var feeds: [Feed] = []
        private var stack: [Item] = []
        private var folderSort = 0

        private struct Item {
            var isFolder: Bool
            var folder: Folder?
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String] = [:]) {
            guard elementName.lowercased() == "outline" else { return }
            let xmlURL = (attributes["xmlUrl"] ?? attributes["xmlurl"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let title = attributes["title"] ?? attributes["text"] ?? "未命名订阅"
            if xmlURL.isEmpty {
                folderSort += 1
                let folder = Folder(
                    id: StableID.uuid("folder", title),
                    name: title,
                    sortIndex: folderSort
                )
                folders.append(folder)
                stack.append(Item(isFolder: true, folder: folder))
            } else {
                let color = StableID.mutedColor(from: xmlURL)
                let parentID = stack.reversed().first(where: { $0.isFolder })?.folder?.id
                let feed = Feed(
                    id: StableID.uuid("feed", xmlURL),
                    folderID: parentID,
                    title: title,
                    feedURL: xmlURL,
                    siteURL: attributes["htmlUrl"] ?? attributes["htmlurl"] ?? "",
                    monogram: StableID.monogram(for: title),
                    colorRed: color.0,
                    colorGreen: color.1,
                    colorBlue: color.2
                )
                feeds.append(feed)
                stack.append(Item(isFolder: false, folder: nil))
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            guard elementName.lowercased() == "outline" else { return }
            if !stack.isEmpty {
                stack.removeLast()
            }
        }
    }
}

enum FeedError: LocalizedError {
    case parse(String)
    case network(String)
    case http(Int)
    case notAFeed
    case empty
    case cancelled

    var errorDescription: String? {
        switch self {
        case .parse(let message), .network(let message):
            message
        case .http(let code):
            "服务器返回 \(code)"
        case .notAFeed:
            "响应不是订阅源"
        case .empty:
            "响应是空的"
        case .cancelled:
            "已取消"
        }
    }
}
