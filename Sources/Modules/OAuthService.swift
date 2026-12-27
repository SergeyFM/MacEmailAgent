// OAuthService.swift — refresh-token exchange for SASL XOAUTH2 (OAuth2
// sprint, v0.6.0). One POST per token per expiry window, cached in memory;
// the access token itself is never persisted (settings keep the refresh
// token only). Used by SyncEngine (IMAP AUTHENTICATE XOAUTH2) and
// SendingService (SMTP AUTH XOAUTH2).

import Foundation

final class OAuthService: @unchecked Sendable {
    let log: LogStore
    private let session: URLSession
    private var cache: [String: (token: String, expiry: Date)] = [:]

    init(log: LogStore) {
        self.log = log
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        session = URLSession(configuration: config)
    }

    /// Access token for an account, refreshing when missing or near expiry
    /// (60 s safety margin). Throws with a readable reason on bad response.
    func token(for acc: AccountSettings) async throws -> String {
        let key = "\(acc.id)|\(acc.oauth2ClientID)"
        if let hit = cache[key], hit.expiry > Date().addingTimeInterval(60) {
            return hit.token
        }
        guard !acc.oauth2TokenURL.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw OAuthError("no token URL configured for account \(acc.id)")
        }
        guard let url = URL(string: acc.oauth2TokenURL) else {
            throw OAuthError("invalid token URL '\(acc.oauth2TokenURL)' for account \(acc.id)")
        }
        var fields: [String: String] = [
            "grant_type": "refresh_token",
            "refresh_token": acc.oauth2RefreshToken,
            "client_id": acc.oauth2ClientID,
            "client_secret": acc.oauth2ClientSecret,
        ]
        if !acc.oauth2Scope.trimmingCharacters(in: .whitespaces).isEmpty {
            fields["scope"] = acc.oauth2Scope
        }
        let body = fields
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? $0.value)" }
            .joined(separator: "&")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.utf8)

        let (data, response) = try await withCheckedThrowingContinuation {
            (cont: CheckedContinuation<(Data, URLResponse), Error>) in
            let task = session.dataTask(with: request) { d, r, e in
                if let e { cont.resume(throwing: e) }
                else { cont.resume(returning: (d ?? Data(), r ?? URLResponse())) }
            }
            task.resume()
        }
        _ = response
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw OAuthError("token endpoint returned non-JSON (\(data.count) bytes) for \(acc.id)")
        }
        guard let token = json["access_token"] as? String, !token.isEmpty else {
            let desc = (json["error_description"] as? String) ?? (json["error"] as? String) ?? "?"
            throw OAuthError("token endpoint: \(desc)")
        }
        let expiresIn = (json["expires_in"] as? Int) ?? 3600
        cache[key] = (token, Date().addingTimeInterval(TimeInterval(expiresIn)))
        log.append(category: "oauth2",
                   message: "oauth2: access token refreshed for \(acc.username) (expires in \(expiresIn)s)")
        return token
    }

    /// Test seam: number of live cache entries (smoke asserts caching).
    var cachedCount: Int { cache.count }
}

struct OAuthError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}