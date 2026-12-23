import SwiftUI
import UniformTypeIdentifiers
import ImageIO
import UIKit


struct ContentView: View {
    var body: some View {
        TabView {
            RealtimeView()
                .tabItem { Label("Chụp realtime", systemImage: "bolt.fill") }
            OldPhotosView()
                .tabItem { Label("Ảnh cũ qua cáp", systemImage: "cable.connector") }
        }
    }
}

struct RealtimeView: View {
    @EnvironmentObject var store: AppStore
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    statusCard
                    counters
                    ftpInfo
                    Text("Giữ app mở, màn hình sáng trong lúc chụp sự kiện để nhận ảnh liên tục. iOS sẽ tạm dừng nhận FTP nếu app bị đưa xuống nền quá lâu.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
                .padding()
            }
            .navigationTitle("Chụp realtime → Drive")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape.fill").font(.title3)
                    }
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView().environmentObject(store)
            }
        }
    }

    private var statusCard: some View {
        VStack(spacing: 12) {
            Image(systemName: store.isSessionRunning ? "dot.radiowaves.left.and.right" : "pause.circle")
                .font(.system(size: 54))
                .foregroundStyle(store.isSessionRunning ? .green : .secondary)
            Text(store.isSessionRunning ? "Đang chờ ảnh từ máy ảnh" : "Chưa bắt đầu phiên chụp")
                .font(.title2.bold())
                .multilineTextAlignment(.center)
            Text(store.realtimeStatus)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if store.isSessionRunning {
                Button(role: .destructive) {
                    store.stopSession()
                } label: {
                    Label("Dừng phiên chụp", systemImage: "stop.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 56)
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button {
                    store.startSession()
                } label: {
                    Label("Bắt đầu phiên chụp", systemImage: "play.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 56)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.gray.opacity(0.12)))
    }

    private var counters: some View {
        HStack(spacing: 10) {
            counterBox(title: "Đã nhận", value: store.receivedCount, color: .blue)
            counterBox(title: "Đã lên Drive", value: store.uploadedCount, color: .green)
            counterBox(title: "Lỗi", value: store.failedCount, color: .red)
        }
    }

    private func counterBox(title: String, value: Int, color: Color) -> some View {
        VStack(spacing: 4) {
            Text("\(value)").font(.system(size: 34, weight: .bold)).foregroundStyle(color)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.gray.opacity(0.12)))
    }

    private var ftpInfo: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Nhập vào Sony A7 V (FTP Transfer)").font(.headline)
            infoRow("Host", store.ftp.hostIP)
            infoRow("Port", "\(store.ftp.port)")
            infoRow("User", store.ftp.username)
            infoRow("Password", store.ftp.password)
            infoRow("Folder Drive", store.driveFolderName)
            Text("Máy ảnh và iPhone phải cùng mạng: bật Điểm truy cập cá nhân trên iPhone rồi cho máy ảnh nối vào, hoặc nối cả hai vào cùng Wi-Fi.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.gray.opacity(0.12)))
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.body.bold()).textSelection(.enabled)
        }
    }
}

struct OldPhotosView: View {
    @EnvironmentObject var store: AppStore
    @State private var showFolderPicker = false
    @State private var showSettings = false

    private let columns = [GridItem(.adaptive(minimum: 105), spacing: 8)]

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                header
                actionButtons
                if !store.statusText.isEmpty {
                    Text(store.statusText)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
                photoGrid
            }
            .padding(.top, 8)
            .navigationTitle("Lấy ảnh cũ qua cáp")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.title3)
                    }
                }
            }
            .fileImporter(isPresented: $showFolderPicker,
                          allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result {
                    store.setFolder(url)
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
                    .environmentObject(store)
            }
        }
    }

    private var header: some View {
        VStack(spacing: 4) {
            Text("Thư mục thẻ nhớ: \(store.folderName)")
                .font(.headline)
            Text("Ảnh mới chưa upload: \(store.newPhotos.count)  •  Đã chọn: \(store.selectedNew.count)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var actionButtons: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    showFolderPicker = true
                } label: {
                    Label("Chọn thư mục DCIM", systemImage: "folder.fill")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)

                Button {
                    Task { await store.scan() }
                } label: {
                    Label(store.isScanning ? "Đang quét..." : "Quét lại",
                          systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .disabled(store.isScanning || store.isUploading)
            }

            HStack(spacing: 8) {
                Button("Chọn tất cả ảnh mới") { store.selectAllNew(true) }
                    .frame(maxWidth: .infinity, minHeight: 40)
                Button("Bỏ chọn hết") { store.selectAllNew(false) }
                    .frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.bordered)

            Button {
                Task { await store.uploadSelected() }
            } label: {
                Label(store.isUploading ? "Đang upload..." : "Upload ảnh đã chọn lên Drive",
                      systemImage: "icloud.and.arrow.up.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 52)
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isUploading || store.selectedNew.isEmpty)

            Button {
                Task { await store.uploadAllNew() }
            } label: {
                Label("Upload tất cả ảnh mới", systemImage: "photo.stack.fill")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .disabled(store.isUploading || store.newPhotos.isEmpty)
        }
        .padding(.horizontal)
    }

    private var photoGrid: some View {
        ScrollView {
            if store.photos.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "camera.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("Chưa có ảnh nào.\nCắm cáp USB-C từ Sony A7 V (PORT 1) vào iPhone,\nchọn thư mục DCIM trên thẻ nhớ rồi bấm Quét lại.")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 60)
                .padding(.horizontal)
            } else {
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(store.photos) { item in
                        PhotoCell(item: item)
                            .onTapGesture { store.toggle(item) }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 16)
            }
        }
    }
}

struct PhotoCell: View {
    let item: PhotoItem
    @State private var thumbnail: UIImage?

    var body: some View {
        VStack(spacing: 4) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Rectangle()
                            .fill(Color.gray.opacity(0.25))
                            .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
                    }
                }
                .frame(width: 105, height: 105)
                .clipped()
                .cornerRadius(8)

                badge
                    .padding(4)
            }
            Text(item.name)
                .font(.caption2)
                .lineLimit(1)
            Text(item.sizeText)
                .font(.caption2)
                .foregroundStyle(.secondary)
            stateText
        }
        .opacity(item.state == .done ? 0.55 : 1)
        .task(id: item.id) {
            thumbnail = await Self.loadThumbnail(url: item.url)
        }
    }

    @ViewBuilder
    private var badge: some View {
        switch item.state {
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .background(Circle().fill(.white))
        case .uploading:
            ProgressView()
                .background(Circle().fill(.white).frame(width: 24, height: 24))
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
                .background(Circle().fill(.white))
        case .pending:
            Image(systemName: item.selected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(item.selected ? .blue : .white)
                .background(Circle().fill(.white.opacity(0.85)))
        }
    }

    @ViewBuilder
    private var stateText: some View {
        switch item.state {
        case .done:
            Text("Đã upload").font(.caption2).foregroundStyle(.green)
        case .uploading(let value):
            Text("\(Int(value * 100))%").font(.caption2).foregroundStyle(.blue)
        case .failed:
            Text("Lỗi, chạm để chọn lại").font(.caption2).foregroundStyle(.red)
        case .pending:
            Text(item.selected ? "Sẽ upload" : "Bỏ qua").font(.caption2).foregroundStyle(.secondary)
        }
    }

    private static func loadThumbnail(url: URL) async -> UIImage? {
        await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 320,
                kCGImageSourceCreateThumbnailWithTransform: true
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            return UIImage(cgImage: cg)
        }.value
    }
}
