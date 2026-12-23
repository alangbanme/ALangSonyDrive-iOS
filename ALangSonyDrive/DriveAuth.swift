import Foundation
import UIKit
import AuthenticationServices
import CryptoKit

/// OAuth2 PKCE tự implement, không dùng SDK ngoài.
/// Dùng OAuth Client loại "iOS" + ASWebAuthenticationSession.
/// Redirect URI là reversed client ID scheme tính động từ Client ID:
///   Client ID:  <id>.apps.googleusercontent.com
///   Scheme:     com.googleusercontent.apps.<id>
///   Redirect:   com.googleusercontent.apps.<id>:/oauth2callback
/// Client iOS không có Client Secret; token exchange/refresh không gửi secret
/// (chỉ gửi nếu người dùng đã nhập sẵn từ bản cũ).
@MainActor
final class DriveAuth: NSObject, ObservableObject {
    @Published var isSignedIn: Bool = Keychain.get("refreshToken") != nil

    private var accessToken: String?
    private var accessTokenExpiry: Date = .distantPast
    private var authSession: ASWebAuthenticationSession?

    var clientID: String {
        get { UserDefaults.standard.string(forKey: "googleClientID") ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "googleClientID") }
    }
    /// Giữ lại để tương thích bản cũ; client iOS không cần secret.
    var clientSecret: String {
        get { Keychain.get("googleClientSecret") ?? "" }
        set { Keychain.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), for: "googleClientSecret") }
    }

    /// Reversed client ID scheme, ví dụ "com.googleusercontent.apps.1234567890-abc".
    private var callbackScheme: String? {
        let suffix = ".apps.googleusercontent.com"
        guard clientID.hasSuffix(suffix) else { return nil }
        let core = String(clientID.dropLast(suffix.count))
        guard !core.isEmpty else { return nil }
        return "com.googleusercontent.apps.\(core)"
    }

    // MARK: - Đăng nhập

    func signIn() async throws {
        guard !clientID.isEmpty else {
            throw AppError.message("Chưa nhập Google Client ID trong Cài đặt.")
        }
        guard let scheme = callbackScheme else {
            throw AppError.message("Client ID không đúng định dạng của OAuth client loại iOS (phải kết thúc bằng .apps.googleusercontent.com). Kiểm tra lại trong Cài đặt nhé.")
        }
        let redirectURI = "\(scheme):/oauth2callback"
        let verifier = Self.randomURLSafeString(length: 64)
        let challenge = Self.sha256URLSafe(verifier)
        let state = Self.randomURLSafeString(length: 24)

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

        let callbackURL: URL = try await withCheckedThrowingContinuation { cont in
            var resumed = false
            func resumeOnce(_ result: Result<URL, Error>) {
                if resumed { return }
                resumed = true
                switch result {
                case .success(let url): cont.resume(returning: url)
                case .failure(let error): cont.resume(throwing: error)
                }
            }
            let session = ASWebAuthenticationSession(url: authURL, callbackURLScheme: scheme) { url, error in
                if let url {
                    resumeOnce(.success(url))
                } else if let authError = error as? ASWebAuthenticationSessionError,
                          authError.code == .canceledLogin {
                    resumeOnce(.failure(AppError.message("Đã hủy đăng nhập Google.")))
                } else {
                    resumeOnce(.failure(AppError.message("Đăng nhập Google thất bại: \(error?.localizedDescription ?? "không rõ lỗi")")))
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            authSession = session
            if !session.start() {
                resumeOnce(.failure(AppError.message("Không mở được màn hình đăng nhập Google.")))
            }
        }
        authSession = nil

        let items = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let error = items.first(where: { $0.name == "error" })?.value {
            throw AppError.message("Google từ chối đăng nhập: \(error)")
        }
        guard items.first(where: { $0.name == "state" })?.value == state else {
            throw AppError.message("Mã đăng nhập không khớp (state). Thử lại nhé.")
        }
        guard let code = items.first(where: { $0.name == "code" })?.value else {
            throw AppError.message("Không nhận được mã đăng nhập từ Google.")
        }
        try await exchangeCode(code, verifier: verifier, redirectURI: redirectURI)
        isSignedIn = true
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
        var fields: [String: String] = [
            "client_id": clientID,
            "refresh_token": refresh,
            "grant_type": "refresh_token"
        ]
        if !clientSecret.isEmpty { fields["client_secret"] = clientSecret }
        let json = try await postForm("https://oauth2.googleapis.com/token", fields: fields)
        guard let token = json["access_token"] as? String else {
            throw AppError.message("Google không cấp access token. Thử đăng nhập lại trong Cài đặt.")
        }
        accessToken = token
        let expires = (json["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        accessTokenExpiry = Date().addingTimeInterval(expires)
        return token
    }

    private func exchangeCode(_ code: String, verifier: String, redirectURI: String) async throws {
        var fields: [String: String] = [
            "client_id": clientID,
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI
        ]
        if !clientSecret.isEmpty { fields["client_secret"] = clientSecret }
        let json = try await postForm("https://oauth2.googleapis.com/token", fields: fields)
        guard let token = json["access_token"] as? String else {
            throw AppError.message("Đổi mã đăng nhập thất bại. Kiểm tra Client ID loại iOS và Bundle ID com.alang.sonydrive.")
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

    // MARK: - Tiện ích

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

// MARK: - ASWebAuthenticationPresentationContextProviding

extension DriveAuth: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        // Hàm này được hệ thống gọi trên main thread.
        MainActor.assumeIsolated {
            let scene = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first(where: { $0.activationState == .foregroundActive })
            return scene?.windows.first(where: { $0.isKeyWindow })
                ?? scene?.windows.first
                ?? ASPresentationAnchor()
        }
    }
}
