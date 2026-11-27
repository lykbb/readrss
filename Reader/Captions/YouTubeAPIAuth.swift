import AppKit
import Observation
import CryptoKit
import Foundation
import Network
import Security

/// YouTube Data API 的桌面应用授权（仅用于下载「你有权编辑」的字幕）。
/// 依据 Google 官方说明：公开客户端、PKCE、系统浏览器、本机回环地址 `http://127.0.0.1:端口/`。
/// 不把客户端密钥写入仓库或钥匙串请求；未填写客户端 ID 时不假装已接通。
@MainActor
@Observable
final class YouTubeAPIAuthStore {
    static let shared = YouTubeAPIAuthStore()

    static let clientIDDefaultsKey = "youtubeOAuthClientID"
    private static let keychainService = "dev.local.Reader.youtube-oauth"
    private static let keychainAccount = "tokens"
    private static let authorizationEndpoint = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    private static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    /// 官方 captions.download 所需范围之一。只覆盖用户有权编辑的字幕，不是任意公开视频。
    private static let scope = "https://www.googleapis.com/auth/youtube.force-ssl"

    var clientID: String
    var statusMessage: String
    var isAuthorizing = false
    private(set) var hasTokens = false

    private var listener: LoopbackRedirectServer?
    private var currentState: String?
    private var currentVerifier: String?
    private var currentRedirect: String?

    var hasClientID: Bool {
        !normalizedClientID.isEmpty
    }

    var normalizedClientID: String {
        clientID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private init() {
        let savedID = UserDefaults.standard.string(forKey: Self.clientIDDefaultsKey) ?? ""
        let tokensExist = (try? Self.readTokens()) != nil
        clientID = savedID
        hasTokens = tokensExist
        statusMessage = Self.initialStatus(
            hasClientID: !savedID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            hasTokens: tokensExist
        )
    }

    func saveClientID() {
        let value = normalizedClientID
        UserDefaults.standard.set(value, forKey: Self.clientIDDefaultsKey)
        if value.isEmpty {
            statusMessage = "已清除客户端 ID。在填写之前，无法开始数据接口授权。"
        } else {
            statusMessage = "已保存客户端 ID。授权只会用于下载你自己上传或有权编辑的字幕，不能获取任意公开视频的字幕。此流程尚未在本机完成实际验收。"
        }
    }

    func startAuthorization() {
        Task { await beginAuthorization() }
    }

    private func beginAuthorization() async {
        cancelAuthorization(silent: true)
        let clientID = normalizedClientID
        guard !clientID.isEmpty else {
            statusMessage = "尚未填写客户端 ID。请先在 Google Cloud 为「桌面应用」创建 OAuth 客户端，并把客户端 ID 填到这里。不要把客户端密钥放进本应用。"
            return
        }

        do {
            let verifier = Self.makeCodeVerifier()
            let challenge = Self.makeCodeChallenge(verifier)
            let state = Self.randomURLSafe(32)
            let server = LoopbackRedirectServer()
            let port = try await server.start()
            let redirect = "http://127.0.0.1:\(port)/"
            guard var components = URLComponents(url: Self.authorizationEndpoint, resolvingAgainstBaseURL: false) else {
                server.stop()
                statusMessage = "无法构造授权地址。"
                return
            }
            components.queryItems = [
                URLQueryItem(name: "client_id", value: clientID),
                URLQueryItem(name: "redirect_uri", value: redirect),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "scope", value: Self.scope),
                URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "code_challenge", value: challenge),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
                URLQueryItem(name: "access_type", value: "offline"),
                URLQueryItem(name: "prompt", value: "consent")
            ]
            guard let authURL = components.url else {
                server.stop()
                statusMessage = "无法构造授权地址。"
                return
            }

            isAuthorizing = true
            currentState = state
            currentVerifier = verifier
            currentRedirect = redirect
            listener = server
            statusMessage = "已在系统浏览器中打开授权页。完成后会回到本应用。取消授权或关闭浏览器后，可点「取消授权」。"

            let opened = NSWorkspace.shared.open(authURL)
            if !opened {
                cancelAuthorization(silent: true)
                statusMessage = "无法打开系统浏览器。"
                return
            }

            server.waitForCallback { [weak self] result in
                Task { @MainActor in
                    self?.handleRedirect(result)
                }
            }
        } catch {
            statusMessage = "无法在本机回环地址上监听授权回调：\(error.localizedDescription)"
            isAuthorizing = false
        }
    }

    func cancelAuthorization(silent: Bool = false) {
        listener?.stop()
        listener = nil
        currentState = nil
        currentVerifier = nil
        currentRedirect = nil
        isAuthorizing = false
        if !silent {
            statusMessage = "已取消数据接口授权。播放界面不受影响。"
        }
    }

    func clearTokens() {
        cancelAuthorization(silent: true)
        do {
            try Self.deleteTokens()
            hasTokens = false
            statusMessage = "已从钥匙串移除接口令牌。"
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func handleRedirect(_ result: Result<URL, Error>) {
        defer {
            listener?.stop()
            listener = nil
            isAuthorizing = false
            currentState = nil
            currentVerifier = nil
            currentRedirect = nil
        }
        switch result {
        case .failure(let error):
            if (error as? LoopbackRedirectServer.ServerError) == .cancelled {
                statusMessage = "已取消数据接口授权。播放界面不受影响。"
            } else {
                statusMessage = "授权回调失败：\(error.localizedDescription)"
            }
        case .success(let url):
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            var values: [String: String] = [:]
            for item in items {
                if let value = item.value, values[item.name] == nil {
                    values[item.name] = value
                }
            }
            if let error = values["error"] {
                if error == "access_denied" {
                    statusMessage = "你拒绝了数据接口授权。这不会影响播放，也不能用来获取任意视频的字幕。"
                } else {
                    statusMessage = "授权未完成：\(error)"
                }
                return
            }
            guard let code = values["code"], !code.isEmpty else {
                statusMessage = "授权回调里没有授权码。"
                return
            }
            guard values["state"] == currentState else {
                statusMessage = "授权回调的状态值不匹配，已中止。"
                return
            }
            guard let verifier = currentVerifier, let redirect = currentRedirect else {
                statusMessage = "授权会话已失效，请重试。"
                return
            }
            exchangeCode(code, verifier: verifier, redirect: redirect)
        }
    }

    private func exchangeCode(_ code: String, verifier: String, redirect: String) {
        let clientID = normalizedClientID
        var request = URLRequest(url: Self.tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body = [
            "client_id": clientID,
            "code": code,
            "code_verifier": verifier,
            "redirect_uri": redirect,
            "grant_type": "authorization_code"
        ]
        request.httpBody = Self.formEncoded(body)

        statusMessage = "正在交换授权令牌…"
        Task {
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else {
                    let snippet = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    await MainActor.run {
                        self.statusMessage = "令牌交换失败（HTTP \(status)）。尚未将此流程标记为可用。"
                        VideoPlayerLog.write("youtube oauth token exchange failed status=\(status) body=\(snippet.prefix(200))")
                    }
                    return
                }
                guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let access = json["access_token"] as? String, !access.isEmpty else {
                    await MainActor.run {
                        self.statusMessage = "令牌响应里没有 access_token。"
                    }
                    return
                }
                let tokens = StoredTokens(
                    accessToken: access,
                    refreshToken: json["refresh_token"] as? String,
                    expiresIn: json["expires_in"] as? Int
                )
                try Self.saveTokens(tokens)
                await MainActor.run {
                    self.hasTokens = true
                    self.statusMessage = "已保存接口令牌。它只能用于下载你有权编辑的字幕，不能解锁任意公开视频的字幕。用真实视频验证 captions.download 仍待你完成本次授权后进行，目前标记为未验证。"
                }
            } catch {
                await MainActor.run {
                    self.statusMessage = "令牌交换出错：\(error.localizedDescription)"
                }
            }
        }
    }

    private static func initialStatus(hasClientID: Bool, hasTokens: Bool) -> String {
        if hasTokens {
            return "本机已有接口令牌，但尚未用真实视频验证 captions.download。该接口只能下载你有权编辑的字幕。"
        }
        if hasClientID {
            return "已填写客户端 ID，但尚未完成授权验收。"
        }
        return "尚未配置。此授权不是「登录即可获取全部 YouTube 字幕」。"
    }

    private static func makeCodeVerifier() -> String {
        randomURLSafe(64)
    }

    private static func makeCodeChallenge(_ verifier: String) -> String {
        let hash = SHA256.hash(data: Data(verifier.utf8))
        return Data(hash).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func randomURLSafe(_ length: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: length)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            bytes = (0..<length).map { _ in UInt8.random(in: 0...255) }
        }
        let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return String(bytes.map { alphabet[Int($0) % alphabet.count] })
    }

    private static func formEncoded(_ fields: [String: String]) -> Data {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let joined = fields.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return Data(joined.utf8)
    }

    private struct StoredTokens: Codable {
        var accessToken: String
        var refreshToken: String?
        var expiresIn: Int?
    }

    private static func saveTokens(_ tokens: StoredTokens) throws {
        let data = try JSONEncoder().encode(tokens)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: "YouTubeAPIAuth", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "无法把接口令牌写入钥匙串。"])
        }
    }

    private static func readTokens() throws -> StoredTokens? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else {
            throw NSError(domain: "YouTubeAPIAuth", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "无法读取接口令牌。"])
        }
        return try JSONDecoder().decode(StoredTokens.self, from: data)
    }

    private static func deleteTokens() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw NSError(domain: "YouTubeAPIAuth", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "无法删除接口令牌。"])
        }
    }
}

/// 在 127.0.0.1 的随机端口上接收一次 OAuth 回环重定向。
final class LoopbackRedirectServer: @unchecked Sendable {
    enum ServerError: Error, Equatable {
        case bindFailed
        case cancelled
        case timeout
        case invalidRequest
    }

    private var listener: NWListener?
    private var completion: ((Result<URL, Error>) -> Void)?
    private var finished = false

    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener
        return try await withCheckedThrowingContinuation { continuation in
            let lock = NSLock()
            let settled = UnsafeMutableBox(false)
            listener.stateUpdateHandler = { state in
                lock.lock()
                if settled.value {
                    lock.unlock()
                    return
                }
                switch state {
                case .ready:
                    if let value = listener.port?.rawValue, value > 0 {
                        settled.value = true
                        lock.unlock()
                        continuation.resume(returning: value)
                    } else {
                        settled.value = true
                        lock.unlock()
                        continuation.resume(throwing: ServerError.bindFailed)
                    }
                case .failed(let error):
                    settled.value = true
                    lock.unlock()
                    continuation.resume(throwing: error)
                case .cancelled:
                    settled.value = true
                    lock.unlock()
                    continuation.resume(throwing: ServerError.cancelled)
                default:
                    lock.unlock()
                }
            }
            listener.start(queue: DispatchQueue(label: "dev.local.Reader.oauth-loopback"))
        }
    }

    func waitForCallback(completion: @escaping (Result<URL, Error>) -> Void) {
        self.completion = completion
        listener?.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
    }

    func stop() {
        finish(.failure(ServerError.cancelled))
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: DispatchQueue(label: "dev.local.Reader.oauth-loopback.conn"))
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, error in
            guard let self else {
                connection.cancel()
                return
            }
            if let error {
                connection.cancel()
                self.finish(.failure(error))
                return
            }
            guard let data, let request = String(data: data, encoding: .utf8),
                  let path = Self.requestTarget(from: request),
                  let url = URL(string: "http://127.0.0.1\(path)") else {
                Self.respond(connection, status: 400, body: "无法解析授权回调。")
                connection.cancel()
                self.finish(.failure(ServerError.invalidRequest))
                return
            }
            Self.respond(connection, status: 200, body: "可以回到阅读器，并关闭此页。")
            connection.cancel()
            self.finish(.success(url))
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        guard !finished else { return }
        finished = true
        listener?.cancel()
        listener = nil
        let completion = self.completion
        self.completion = nil
        DispatchQueue.main.async {
            completion?(result)
        }
    }

    private static func requestTarget(from request: String) -> String? {
        let first = request.split(separator: "\r\n", maxSplits: 1, omittingEmptySubsequences: false).first
            ?? request.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first
        guard let first else { return nil }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        return String(parts[1])
    }

    private static func respond(_ connection: NWConnection, status: Int, body: String) {
        let reason = status == 200 ? "OK" : "Bad Request"
        let payload = Data(body.utf8)
        let header = """
        HTTP/1.1 \(status) \(reason)\r
        Content-Type: text/plain; charset=utf-8\r
        Content-Length: \(payload.count)\r
        Connection: close\r
        \r
        """
        var data = Data(header.utf8)
        data.append(payload)
        connection.send(content: data, completion: .contentProcessed { _ in })
    }
}


private final class UnsafeMutableBox<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}
