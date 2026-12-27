import Foundation

/// Messages between the phone app and the Apple Watch app over WatchConnectivity, as plist dictionaries.
enum WatchHandoff {

    static let version = 1

    enum Message: Equatable {
        /// Phone → watch: the watch's own session (from `POST /api/auth/device-session`) and settings.
        case session(accessToken: String, refreshToken: String, backendURL: String, displayUnit: String, dataSource: String)
        /// Phone → watch: the user signed out; drop tokens and cached data.
        case signedOut
        /// Phone → watch: the settings the watch must keep current, the server address above all.
        case settings(displayUnit: String, backendURL: String)
        /// Watch → phone: the watch has no working session.
        case requestSession

        func encode() -> [String: Any] {
            var d: [String: Any] = ["v": WatchHandoff.version]
            switch self {
            case let .session(access, refresh, url, unit, source):
                d["kind"] = "session"
                d["accessToken"] = access
                d["refreshToken"] = refresh
                d["backendURL"] = url
                d["displayUnit"] = unit
                d["dataSource"] = source
            case .signedOut:
                d["kind"] = "signedOut"
            case let .settings(unit, url):
                d["kind"] = "settings"
                d["displayUnit"] = unit
                d["backendURL"] = url
            case .requestSession:
                d["kind"] = "requestSession"
            }
            return d
        }

        /// Nil for an unknown kind or a message missing a field.
        static func decode(_ d: [String: Any]) -> Message? {
            switch d["kind"] as? String {
            case "session":
                guard let access = d["accessToken"] as? String, let refresh = d["refreshToken"] as? String,
                      let url = d["backendURL"] as? String, let unit = d["displayUnit"] as? String,
                      let source = d["dataSource"] as? String else { return nil }
                return .session(accessToken: access, refreshToken: refresh, backendURL: url,
                                displayUnit: unit, dataSource: source)
            case "signedOut":
                return .signedOut
            case "settings":
                guard let unit = d["displayUnit"] as? String, let url = d["backendURL"] as? String else { return nil }
                return .settings(displayUnit: unit, backendURL: url)
            case "requestSession":
                return .requestSession
            default:
                return nil
            }
        }
    }
}

/// Ends a device's session on the server (`POST /api/auth/logout`), so that signing out stops its
/// tokens working and does not only remove them from the device.
enum SessionRevoker {
    typealias Send = (URLRequest) async -> (Data, Int)?

    private struct Tokens: Decodable {
        let accessToken: String
        let refreshToken: String
    }

    static func revoke(accessToken: String, refreshToken: String, baseURL: String,
                       send: Send = SessionRevoker.network) async {
        func post(_ path: String, _ body: [String: String]) async -> (Data, Int)? {
            guard let url = URL(string: baseURL + path) else { return nil }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 15
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONEncoder().encode(body)
            return await send(request)
        }
        let first = await post("/api/auth/logout", ["accessToken": accessToken, "refreshToken": refreshToken])
        // The server refuses an access token past its hour, so renew and sign that pair out instead.
        guard first?.1 == 400,
              let renewed = await post("/api/auth/refresh", ["refreshToken": refreshToken]),
              let tokens = try? JSONDecoder().decode(Tokens.self, from: renewed.0) else { return }
        _ = await post("/api/auth/logout", ["accessToken": tokens.accessToken, "refreshToken": tokens.refreshToken])
    }

    static func network(_ request: URLRequest) async -> (Data, Int)? {
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let code = (response as? HTTPURLResponse)?.statusCode else { return nil }
        return (data, code)
    }
}
