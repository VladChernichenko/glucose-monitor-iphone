import Foundation

/// The newest chat history page, kept on device as the server sent it so the chat opens at once and the
/// network page replaces it when it arrives. One file per user, not backed up, cleared on sign-out.
enum ChatHistoryCache {
    static func fileURL(userId: String?) -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let name = userId.map { "chat-history-v1-\($0).json" } ?? "chat-history-v1.json"
        return dir.appendingPathComponent(name)
    }

    static func load(from file: URL? = nil) -> [BackendAPI.ChatMessageDTO]? {
        let url = file ?? fileURL(userId: GlucoseMonitorAPI.storedUserId())
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? GlucoseMonitorAPI.jsonDecoder().decode([BackendAPI.ChatMessageDTO].self, from: data)
    }

    /// `data` is the raw body of `GET /api/assistant/messages` for the newest page.
    static func save(_ data: Data, to file: URL? = nil) {
        let url = file ?? fileURL(userId: GlucoseMonitorAPI.storedUserId())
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

    static func clear(at file: URL? = nil) {
        if let file {
            try? FileManager.default.removeItem(at: file)
            return
        }
        // Every account's file: sign-out has already wiped the tokens that would name the user.
        removeAll(in: fileURL(userId: nil).deletingLastPathComponent())
    }

    static func removeAll(in directory: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix("chat-history-v1") {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}
