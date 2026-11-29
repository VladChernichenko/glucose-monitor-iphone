import Foundation

/// The newest chat history page, kept on device as the server sent it so the chat opens at once and the
/// network page replaces it when it arrives. One file, not backed up, cleared on sign-out.
enum ChatHistoryCache {
    static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("chat-history-v1.json")
    }

    static func load(from url: URL = fileURL) -> [BackendAPI.ChatMessageDTO]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? GlucoseMonitorAPI.jsonDecoder().decode([BackendAPI.ChatMessageDTO].self, from: data)
    }

    /// `data` is the raw body of `GET /api/assistant/messages` for the newest page.
    static func save(_ data: Data, to url: URL = fileURL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var target = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try target.setResourceValues(values)
        } catch {
            // A cache miss only means the next open waits for the network.
        }
    }

    static func clear(at url: URL = fileURL) {
        try? FileManager.default.removeItem(at: url)
    }
}
