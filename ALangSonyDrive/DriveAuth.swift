import Foundation
import UIKit
import SafariServices
import Network
import CryptoKit

/// OAuth2 PKCE tự implement, không dùng SDK ngoài.
/// Dùng OAuth Client loại "Desktop app" + redirect loopback http://127.0.0.1:<port>
/// (Google cho phép loopback với client Desktop). App mở trang đăng nhập bằng
/// SFSafariViewController và hứng mã code bằng một HTTP server nhỏ chạy local.
@MainActor
final class DriveAuth: ObservableObject {
    @Published var isSignedIn: Bool = Keychain.get("refreshToken") != nil

    private var accessToken: String?
    private var accessTokenExpiry: Date = .distantPast
    private var listener: NWListener?
    private weak var safari: SFSafariViewController?

    var clientID: String {
        get { UserDefaults.standard.string(forKey: "googleClientID") ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "googleClientID") }
    }
    var clientSecret: String {
        get { Keychain.get("googleClientSecret") ?? "" }
        set { Keychain.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), for: "googleClientSecret") }
    }

    // MARK: - Đăng nhập

    func signIn() async throws {
        guard !clientID.isEmpty, !clientSecret.isEmpty else {
            throw AppError.message("Chưa nhập Google Client ID / Client Secret trong Cài đặt.")
        }
        let verifier = Self.randomURLSafeString(length: 64)
        let challenge = Self.sha256URLSafe(verifier)
        let state = Self.randomURLSafeString(length: 24)

        // Mở cổng local ngẫu nhiên để hứng redirect
        let (port, codeTask) = try startLoopbackServer(expectedState: state)
        let redirectURI = "http://127.0.0.1:\(port)/oauth2callback"

        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            .init(name: "client_id", value: clientID),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: "https://www.googleapis.com/auth/drive.file"),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
            .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent")
        ]
        guard let authURL = comps.url else { throw AppError.message("Không tạo được link đăng nhập Google.") }

        let safariVC = SFSafariViewController(url: authURL)
        safari = safariVC
        Self.topViewController()?.present(safariVC, animated: true)

        do {
            let code = try await withThrowingTaskGroup(of: String.self) { group in
                group.addTask { try await codeTask.value }
                group.addTask {
                    try await Task.sleep(nanoseconds: 300 * 1_000_000_000)
                    throw AppError.message("Đăng nhập Google quá lâu (5 phút). Bấm Đăng nhập lại nhé.")
                }
                let result = try await group.next()!
                group.cancelAll()
                return result
            }
            safariVC.dismiss(animated: true)
            try await exchangeCode(code, verifier: verifier, redirectURI: redirectURI)
            isSignedIn = true
        } catch {
            safariVC.dismiss(animated: true)
            stopLoopbackServer()
            throw error
        }
        stopLoopbackServer()
    }

    func signOut() {
        Keychain.delete("refreshToken")
        accessToken = nil
        isSignedIn = false
    }

    // MARK: - Token

    func validAccessToken() async throws -> String {
        if let token = accessToken, Date() < accessTokenExpiry.addingTimeInterval(-60) {
            return token
        }
        guard let refresh = Keychain.get("refreshToken") else {
            throw AppError.message("Chưa đăng nhập Google. Vào Cài đặt để đăng nhập.")
        }
        let json = try await postForm("https://oauth2.googleapis.com/token", fields: [
            "client_id": clientID,
            "client_secret": clientSecret,
            "refresh_token": refresh,
            "grant_type": "refresh_token"
        ])
        guard let token = json["access_token"] as? String else {
            throw AppError.message("Google không cấp access token. Thử đăng nhập lại trong Cài đặt.")
        }
        accessToken = token
        let expires = (json["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        accessTokenExpiry = Date().addingTimeInterval(expires)
        return token
    }

    private func exchangeCode(_ code: String, verifier: String, redirectURI: String) async throws {
        let json = try await postForm("https://oauth2.googleapis.com/token", fields: [
            "client_id": clientID,
            "client_secret": clientSecret,
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI
        ])
        guard let token = json["access_token"] as? String else {
            throw AppError.message("Đổi mã đăng nhập thất bại. Kiểm tra Client ID/Secret.")
        }
        accessToken = token
        let expires = (json["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        accessTokenExpiry = Date().addingTimeInterval(expires)
        if let refresh = json["refresh_token"] as? String {
            Keychain.set(refresh, for: "refreshToken")
        }
    }

    private func postForm(_ urlString: String, fields: [String: String]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: urlString)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = fields
            .map { "\(Self.formEncode($0.key))=\(Self.formEncode($0.value))" }
            .joined(separator: "&")
            .data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let msg = (json["error_description"] as? String) ?? (json["error"] as? String) ?? "HTTP \(http.statusCode)"
            throw AppError.message("Google OAuth lỗi: \(msg)")
        }
        return json
    }

    // MARK: - Loopback server hứng code

    private func startLoopbackServer(expectedState: String) throws -> (UInt16, Task<String, Error>) {
        stopLoopbackServer()
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener

        let task = Task<String, Error> {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
                var resumed = false
                func resumeOnce(_ result: Result<String, Error>) {
                    if resumed { return }
                    resumed = true
                    switch result {
                    case .success(let v): cont.resume(returning: v)
                    case .failure(let e): cont.resume(throwing: e)
                    }
                }
                listener.newConnectionHandler = { connection in
                    connection.start(queue: DispatchQueue.global())
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                        let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                        // Dòng đầu: GET /oauth2callback?code=...&state=... HTTP/1.1
                        let firstLine = text.split(separator: "\r\n").first.map(String.init) ?? ""
                        let path = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                        let comps = URLComponents(string: "http://127.0.0.1" + path)
                        let items = comps?.queryItems ?? []
                        let code = items.first(where: { $0.name == "code" })?.value
                        let state = items.first(where: { $0.name == "state" })?.value
                        let error = items.first(where: { $0.name == "error" })?.value

                        let html = "<html><body style='font-family:sans-serif;text-align:center;padding-top:60px'><h2>Đăng nhập xong</h2><p>Quay lại app ALang Sony Drive nhé.</p></body></html>"
                        let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n" + html
                        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                            connection.cancel()
                        })

                        if let error {
                            resumeOnce(.failure(AppError.message("Google từ chối đăng nhập: \(error)")))
                        } else if state != expectedState {
                            resumeOnce(.failure(AppError.message("Mã đăng nhập không khớp (state). Thử lại nhé.")))
                        } else if let code {
                            resumeOnce(.success(code))
                        } else {
                            resumeOnce(.failure(AppError.message("Không nhận được mã đăng nhập từ Google.")))
                        }
                    }
                }
                listener.stateUpdateHandler = { state in
                    if case .failed(let err) = state {
                        resumeOnce(.failure(AppError.message("Không mở được cổng local: \(err.localizedDescription)")))
                    }
                }
            }
        }

        // Chờ listener sẵn sàng để lấy port thật
        let semaphore = DispatchSemaphore(value: 0)
        var readyPort: UInt16 = 0
        listener.stateUpdateHandler = { state in
            if case .ready = state {
                readyPort = listener.port?.rawValue ?? 0
                semaphore.signal()
            } else if case .failed = state {
                semaphore.signal()
            }
        }
        listener.start(queue: DispatchQueue.global())
        _ = semaphore.wait(timeout: .now() + 5)
        guard readyPort != 0 else {
            task.cancel()
            throw AppError.message("Không mở được cổng local để đăng nhập Google.")
        }
        return (readyPort, task)
    }

    private func stopLoopbackServer() {
        listener?.cancel()
        listener = nil
    }

    // MARK: - Tiện ích

    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })
        var vc = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController
        while let presented = vc?.presentedViewController { vc = presented }
        return vc
    }

    private static func randomURLSafeString(length: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return String((0..<length).map { _ in chars.randomElement()! })
    }

    private static func sha256URLSafe(_ string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func formEncode(_ string: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return string.addingPercentEncoding(withAllowedCharacters: allowed) ?? string
    }
}
