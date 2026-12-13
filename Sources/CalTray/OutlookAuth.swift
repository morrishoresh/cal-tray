import AppKit
import CryptoKit
import Network

enum OutlookError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

/// Microsoft identity platform sign-in for an app registered by the user: authorization code flow with PKCE
/// in the default browser, redirected to a loopback listener. The refresh token is kept in the keychain.
final class OutlookAuth {
    static let scopes = "offline_access openid profile Calendars.Read"
    private static let refreshTokenKey = "outlook.refreshToken"

    var clientID: String {
        get { UserDefaults.standard.string(forKey: "outlookClientID") ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespaces), forKey: "outlookClientID") }
    }
    /// Tenant ID or domain; "organizations" accepts any work or school account.
    var tenant: String {
        get { UserDefaults.standard.string(forKey: "outlookTenant").flatMap { $0.isEmpty ? nil : $0 } ?? "organizations" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespaces), forKey: "outlookTenant") }
    }
    private(set) var username: String? {
        get { UserDefaults.standard.string(forKey: "outlookUsername") }
        set { UserDefaults.standard.set(newValue, forKey: "outlookUsername") }
    }
    private(set) lazy var isSignedIn = Keychain.read(Self.refreshTokenKey) != nil

    private var accessToken: String?
    private var accessTokenExpiry = Date.distantPast
    private var listener: NWListener?

    private var authority: String { "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0" }

    // MARK: - Sign-in

    /// Opens the Microsoft sign-in page in the default browser and completes on the main queue once the
    /// browser is redirected back to the loopback listener and the code is exchanged for tokens.
    func signIn(completion: @escaping (Result<Void, Error>) -> Void) {
        guard !clientID.isEmpty else {
            completion(.failure(OutlookError.message("Enter the application (client) ID first.")))
            return
        }
        listener?.cancel()
        let verifier = Self.randomURLSafe(32)
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let state = Self.randomURLSafe(16)

        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters, on: .any)
        } catch {
            completion(.failure(error))
            return
        }
        self.listener = listener
        var finished = false
        let finish: (Result<Void, Error>) -> Void = { [weak self] result in
            guard !finished else { return }
            finished = true
            self?.listener?.cancel()
            self?.listener = nil
            completion(result)
        }

        listener.stateUpdateHandler = { [weak self] state_ in
            guard let self else { return }
            switch state_ {
            case .ready:
                guard let port = listener.port?.rawValue else { return }
                let redirect = "http://localhost:\(port)"
                var components = URLComponents(string: "\(authority)/authorize")!
                components.queryItems = [
                    URLQueryItem(name: "client_id", value: clientID),
                    URLQueryItem(name: "response_type", value: "code"),
                    URLQueryItem(name: "redirect_uri", value: redirect),
                    URLQueryItem(name: "response_mode", value: "query"),
                    URLQueryItem(name: "scope", value: Self.scopes),
                    URLQueryItem(name: "code_challenge", value: challenge),
                    URLQueryItem(name: "code_challenge_method", value: "S256"),
                    URLQueryItem(name: "state", value: state),
                    URLQueryItem(name: "prompt", value: "select_account"),
                ]
                NSWorkspace.shared.open(components.url!)
            case .failed(let error):
                finish(.failure(error))
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                guard let self, let port = listener.port?.rawValue,
                      let request = data.flatMap({ String(data: $0, encoding: .utf8) }),
                      let path = request.split(separator: " ").dropFirst().first,
                      let query = URLComponents(string: "http://localhost\(path)")?.queryItems,
                      query.contains(where: { $0.name == "code" || $0.name == "error" })
                else {
                    Self.respond(connection, status: "404 Not Found", body: "")
                    return
                }
                let value = { (name: String) in query.first { $0.name == name }?.value }
                if let error = value("error") {
                    Self.respond(connection, status: "200 OK", body: Self.page("Sign-in failed", value("error_description") ?? error))
                    finish(.failure(OutlookError.message(value("error_description") ?? error)))
                    return
                }
                guard value("state") == state, let code = value("code") else {
                    Self.respond(connection, status: "400 Bad Request", body: Self.page("Sign-in failed", "Unexpected response."))
                    finish(.failure(OutlookError.message("Sign-in response did not match the request.")))
                    return
                }
                Self.respond(connection, status: "200 OK",
                             body: Self.page("Signed in to CalTray", "You can close this tab and return to CalTray."))
                Task {
                    do {
                        try await self.requestToken([
                            "grant_type": "authorization_code",
                            "code": code,
                            "redirect_uri": "http://localhost:\(port)",
                            "code_verifier": verifier,
                        ])
                        await MainActor.run { finish(.success(())) }
                    } catch {
                        await MainActor.run { finish(.failure(error)) }
                    }
                }
            }
        }
        listener.start(queue: .main)
    }

    func cancelSignIn() {
        listener?.cancel()
        listener = nil
    }

    func signOut() {
        cancelSignIn()
        Keychain.delete(Self.refreshTokenKey)
        isSignedIn = false
        username = nil
        accessToken = nil
        accessTokenExpiry = .distantPast
    }

    // MARK: - Tokens

    /// A valid access token, refreshed with the stored refresh token when it has expired.
    func validAccessToken() async throws -> String {
        if let accessToken, accessTokenExpiry > Date().addingTimeInterval(60) { return accessToken }
        guard let refreshToken = Keychain.read(Self.refreshTokenKey) else {
            throw OutlookError.message("Not signed in.")
        }
        try await requestToken(["grant_type": "refresh_token", "refresh_token": refreshToken])
        guard let accessToken else { throw OutlookError.message("No access token received.") }
        return accessToken
    }

    private struct TokenResponse: Decodable {
        let access_token: String?
        let expires_in: Int?
        let refresh_token: String?
        let id_token: String?
        let error: String?
        let error_description: String?
    }

    private func requestToken(_ parameters: [String: String]) async throws {
        var request = URLRequest(url: URL(string: "\(authority)/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = parameters
        form["client_id"] = clientID
        form["scope"] = Self.scopes
        request.httpBody = form.map { "\($0.key)=\(Self.formEncode($0.value))" }.joined(separator: "&").data(using: .utf8)
        let (data, _) = try await URLSession.shared.data(for: request)
        let response = try JSONDecoder().decode(TokenResponse.self, from: data)
        guard let token = response.access_token else {
            if response.error == "invalid_grant" {
                await MainActor.run { signOut() }
            }
            let description = response.error_description?.components(separatedBy: "\r\n").first
            throw OutlookError.message(description ?? response.error ?? "Token request failed.")
        }
        await MainActor.run {
            accessToken = token
            accessTokenExpiry = Date().addingTimeInterval(TimeInterval(response.expires_in ?? 3600))
            if let refresh = response.refresh_token {
                Keychain.write(refresh, account: Self.refreshTokenKey)
                isSignedIn = true
            }
            if let name = response.id_token.flatMap(Self.preferredUsername) { username = name }
        }
    }

    // MARK: - Helpers

    private static func respond(_ connection: NWConnection, status: String, body: String) {
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }

    private static func page(_ title: String, _ text: String) -> String {
        let escaped = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"><title>\(title)</title></head>
        <body style="font-family:-apple-system,sans-serif;text-align:center;padding-top:15vh">
        <h2>\(title)</h2><p style="color:#666">\(escaped)</p></body></html>
        """
    }

    private static func preferredUsername(fromIDToken token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return claims["preferred_username"] as? String ?? claims["email"] as? String ?? claims["name"] as? String
    }

    private static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private static func randomURLSafe(_ bytes: Int) -> String {
        var data = Data(count: bytes)
        _ = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        return base64URL(data)
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
