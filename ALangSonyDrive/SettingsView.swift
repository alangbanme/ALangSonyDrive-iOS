import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var clientID: String = ""
    @State private var clientSecret: String = ""
    @State private var message: String = ""
    @State private var isWorking = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Folder trên Google Drive") {
                    TextField("Tên folder", text: $store.driveFolderName)
                    Text("Ảnh sẽ upload vào folder này trên Drive của ALang. Chưa có thì app tự tạo.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Google OAuth") {
                    TextField("Client ID", text: $clientID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Client Secret", text: $clientSecret)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Lưu Client ID / Secret") {
                        store.auth.clientID = clientID
                        store.auth.clientSecret = clientSecret
                        message = "Đã lưu. Giờ bấm Đăng nhập Google nhé."
                    }
                    .frame(minHeight: 44)
                }

                Section("Tài khoản Google") {
                    if store.auth.isSignedIn {
                        Label("Đã đăng nhập Google", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Button("Đăng xuất", role: .destructive) {
                            store.auth.signOut()
                            message = "Đã đăng xuất."
                        }
                        .frame(minHeight: 44)
                    } else {
                        Button {
                            Task { await signIn() }
                        } label: {
                            Label(isWorking ? "Đang mở đăng nhập..." : "Đăng nhập Google",
                                  systemImage: "person.crop.circle.badge.checkmark")
                                .frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isWorking)
                    }
                    if !message.isEmpty {
                        Text(message).font(.footnote)
                    }
                }

                Section("Cách tạo Client ID (làm 1 lần)") {
                    Text("""
                    1. Mở console.cloud.google.com, tạo project mới.
                    2. APIs & Services > Library > bật "Google Drive API".
                    3. OAuth consent screen: chọn External, điền tên app, thêm email của ALang vào "Test users".
                    4. Credentials > Create Credentials > OAuth client ID > loại "Desktop app".
                    5. Sao chép Client ID và Client Secret dán vào ô phía trên, bấm Lưu rồi Đăng nhập Google.
                    Bundle ID của app: com.alang.sonydrive
                    """)
                    .font(.footnote)
                }
            }
            .navigationTitle("Cài đặt")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Xong") { dismiss() }
                }
            }
            .onAppear {
                clientID = store.auth.clientID
                clientSecret = store.auth.clientSecret
            }
        }
    }

    private func signIn() async {
        store.auth.clientID = clientID
        store.auth.clientSecret = clientSecret
        isWorking = true
        defer { isWorking = false }
        do {
            try await store.auth.signIn()
            message = "Đăng nhập Google thành công."
        } catch {
            message = error.localizedDescription
        }
    }
}
