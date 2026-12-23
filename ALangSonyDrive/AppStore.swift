import Foundation
import SwiftUI
import UIKit

@MainActor
final class AppStore: ObservableObject {
    @Published var photos: [PhotoItem] = []
    @Published var folderName: String = "Chưa chọn thư mục DCIM"
    @Published var isScanning = false
    @Published var isUploading = false
    @Published var statusText: String = ""
    @Published var driveFolderName: String {
        didSet { UserDefaults.standard.set(driveFolderName, forKey: "driveFolderName") }
    }

    let auth = DriveAuth()
    let ftp = FTPServer()

    // Realtime FTP
    @Published var isSessionRunning = false
    @Published var receivedCount = 0
    @Published var uploadedCount = 0
    @Published var failedCount = 0
    @Published var realtimeStatus = "Chưa bắt đầu phiên chụp."
    @Published var lastReceivedName = ""

    private var uploadQueue: [URL] = []
    private var isProcessingQueue = false
    private var cachedFolderID: String?

    private var rootURL: URL?
    private var accessing = false

    private var uploadedKeys: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "uploadedKeys") ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: "uploadedKeys") }
    }

    init() {
        driveFolderName = UserDefaults.standard.string(forKey: "driveFolderName") ?? "Sony A7 V"
        restoreBookmark()
        ftp.onFileReceived = { [weak self] url in
            self?.enqueueReceived(url)
        }
        ftp.onLog = { [weak self] text in
            self?.realtimeStatus = text
        }
    }

    // MARK: - Phiên chụp realtime (FTP)

    func startSession() {
        guard auth.isSignedIn else {
            realtimeStatus = "Chưa đăng nhập Google. Vào Cài đặt đăng nhập trước, rồi mới bắt đầu phiên chụp nhé."
            return
        }
        do {
            try ftp.start()
            isSessionRunning = true
            UIApplication.shared.isIdleTimerDisabled = true
            realtimeStatus = "Đang chờ ảnh từ máy ảnh... Nhập thông tin FTP bên dưới vào Sony A7 V."
            // Nhặt các ảnh đã nhận từ phiên trước mà chưa upload xong
            enqueuePendingIncoming()
        } catch {
            realtimeStatus = "Không mở được FTP server: \(error.localizedDescription)"
        }
    }

    func stopSession() {
        ftp.stop()
        isSessionRunning = false
        UIApplication.shared.isIdleTimerDisabled = false
        realtimeStatus = "Đã dừng phiên chụp. Ảnh trong hàng đợi vẫn sẽ upload nốt khi có mạng."
    }

    private func enqueuePendingIncoming() {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: ftp.incomingDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])) ?? []
        for url in files where ["jpg", "jpeg"].contains(url.pathExtension.lowercased()) {
            if !uploadedKeys.contains(Self.dedupeKey(for: url)) {
                enqueueReceived(url, countAsReceived: false)
            }
        }
    }

    private func enqueueReceived(_ url: URL, countAsReceived: Bool = true) {
        if countAsReceived {
            receivedCount += 1
            lastReceivedName = url.lastPathComponent
        }
        if uploadedKeys.contains(Self.dedupeKey(for: url)) {
            return // đã upload rồi, chống trùng
        }
        if !uploadQueue.contains(url) {
            uploadQueue.append(url)
        }
        realtimeStatus = "Đã nhận \(url.lastPathComponent), đang tự upload lên Drive..."
        processQueue()
    }

    private func processQueue() {
        guard !isProcessingQueue else { return }
        isProcessingQueue = true
        Task {
            while !uploadQueue.isEmpty {
                let url = uploadQueue[0]
                let ok = await uploadWithRetry(url)
                uploadQueue.removeFirst()
                if ok {
                    uploadedCount += 1
                    realtimeStatus = "Đã lên Drive: \(url.lastPathComponent). Đang chờ ảnh tiếp theo..."
                } else {
                    failedCount += 1
                    realtimeStatus = "Lỗi upload \(url.lastPathComponent). Ảnh vẫn giữ trong máy, bấm Bắt đầu lại để thử tiếp."
                }
            }
            isProcessingQueue = false
        }
    }

    /// Upload 1 ảnh nhận qua FTP, tự retry khi mất mạng (tối đa 5 lần, chờ tăng dần).
    private func uploadWithRetry(_ url: URL) async -> Bool {
        let uploader = DriveUploader(auth: auth)
        for attempt in 1...5 {
            do {
                if cachedFolderID == nil {
                    cachedFolderID = try await uploader.findOrCreateFolder(named: driveFolderName)
                }
                let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
                try await uploader.upload(fileURL: url, name: url.lastPathComponent,
                                          size: size, folderID: cachedFolderID!) { _ in }
                var keys = uploadedKeys
                keys.insert(Self.dedupeKey(for: url))
                uploadedKeys = keys
                return true
            } catch {
                cachedFolderID = nil
                if attempt == 5 { return false }
                realtimeStatus = "Mất mạng hoặc Drive lỗi, thử lại lần \(attempt + 1) sau \(attempt * 5) giây..."
                try? await Task.sleep(nanoseconds: UInt64(attempt * 5) * 1_000_000_000)
            }
        }
        return false
    }

    private static func dedupeKey(for url: URL) -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attrs?[.modificationDate] as? Date) ?? .distantPast
        return "\(url.lastPathComponent)|\(size)|\(Int(modified.timeIntervalSince1970))"
    }

    var newPhotos: [PhotoItem] { photos.filter { $0.state != .done } }
    var selectedNew: [PhotoItem] { photos.filter { $0.selected && $0.state != .done } }

    // MARK: - Thư mục thẻ nhớ

    func setFolder(_ url: URL) {
        stopAccessing()
        rootURL = url
        folderName = url.lastPathComponent
        if url.startAccessingSecurityScopedResource() {
            accessing = true
            if let bookmark = try? url.bookmarkData(options: .minimalBookmark,
                                                    includingResourceValuesForKeys: nil,
                                                    relativeTo: nil) {
                UserDefaults.standard.set(bookmark, forKey: "dcimBookmark")
            }
        }
        Task { await scan() }
    }

    private func restoreBookmark() {
        guard let data = UserDefaults.standard.data(forKey: "dcimBookmark") else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data,
                                 options: [],
                                 relativeTo: nil,
                                 bookmarkDataIsStale: &stale) else { return }
        rootURL = url
        folderName = url.lastPathComponent
        if url.startAccessingSecurityScopedResource() {
            accessing = true
        }
    }

    private func stopAccessing() {
        if accessing, let rootURL {
            rootURL.stopAccessingSecurityScopedResource()
        }
        accessing = false
    }

    // MARK: - Quét JPEG mới

    func scan() async {
        guard let rootURL else {
            statusText = "Hãy chọn thư mục DCIM trên thẻ nhớ trước nhé."
            return
        }
        isScanning = true
        defer { isScanning = false }

        let uploaded = uploadedKeys
        let found: [PhotoItem] = await Task.detached(priority: .userInitiated) {
            var items: [PhotoItem] = []
            let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
            let enumerator = FileManager.default.enumerator(
                at: rootURL,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles]
            )
            while let url = enumerator?.nextObject() as? URL {
                let ext = url.pathExtension.lowercased()
                guard ext == "jpg" || ext == "jpeg" else { continue }
                guard let values = try? url.resourceValues(forKeys: Set(keys)),
                      values.isRegularFile == true else { continue }
                let size = Int64(values.fileSize ?? 0)
                let modified = values.contentModificationDate ?? .distantPast
                let key = "\(url.lastPathComponent)|\(size)|\(Int(modified.timeIntervalSince1970))"
                var item = PhotoItem(id: key, url: url, name: url.lastPathComponent,
                                     size: size, modified: modified)
                if uploaded.contains(key) {
                    item.state = .done
                    item.selected = false
                }
                items.append(item)
            }
            return items.sorted { $0.modified > $1.modified }
        }.value

        // Giữ lựa chọn cũ nếu quét lại
        let oldSelection = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0.selected) })
        photos = found.map { item in
            var copy = item
            if let was = oldSelection[item.id], item.state != .done {
                copy.selected = was
            }
            return copy
        }
        let newCount = photos.filter { $0.state != .done }.count
        statusText = "Quét xong: \(photos.count) ảnh JPEG, \(newCount) ảnh mới chưa upload."
    }

    // MARK: - Upload

    func uploadSelected() async {
        await upload(items: selectedNew)
    }

    func uploadAllNew() async {
        for i in photos.indices where photos[i].state != .done {
            photos[i].selected = true
        }
        await upload(items: newPhotos)
    }

    private func upload(items: [PhotoItem]) async {
        guard !items.isEmpty else {
            statusText = "Chưa chọn ảnh nào để upload."
            return
        }
        guard auth.isSignedIn else {
            statusText = "Chưa đăng nhập Google. Vào Cài đặt (góc phải trên) để đăng nhập trước nhé."
            return
        }
        isUploading = true
        defer { isUploading = false }

        let uploader = DriveUploader(auth: auth)
        let folderID: String
        do {
            statusText = "Đang chuẩn bị folder \"\(driveFolderName)\" trên Drive..."
            folderID = try await uploader.findOrCreateFolder(named: driveFolderName)
        } catch {
            statusText = error.localizedDescription
            return
        }

        var doneCount = 0
        var failCount = 0
        for item in items {
            guard let index = photos.firstIndex(where: { $0.id == item.id }) else { continue }
            photos[index].state = .uploading(0)
            statusText = "Đang upload \(item.name) (\(doneCount + failCount + 1)/\(items.count))..."
            do {
                let id = item.id
                try await uploader.upload(fileURL: item.url, name: item.name,
                                          size: item.size, folderID: folderID) { [weak self] value in
                    Task { @MainActor in
                        if let i = self?.photos.firstIndex(where: { $0.id == id }) {
                            self?.photos[i].state = .uploading(value)
                        }
                    }
                }
                photos[index].state = .done
                photos[index].selected = false
                var keys = uploadedKeys
                keys.insert(item.id)
                uploadedKeys = keys
                doneCount += 1
            } catch {
                photos[index].state = .failed(error.localizedDescription)
                failCount += 1
            }
        }
        statusText = failCount == 0
            ? "Xong! Đã upload \(doneCount) ảnh lên folder \"\(driveFolderName)\" trên Drive."
            : "Upload xong \(doneCount) ảnh, lỗi \(failCount) ảnh. Bấm Upload lại để thử các ảnh lỗi."
    }

    func toggle(_ item: PhotoItem) {
        guard let index = photos.firstIndex(where: { $0.id == item.id }),
              photos[index].state != .done else { return }
        photos[index].selected.toggle()
    }

    func selectAllNew(_ select: Bool) {
        for i in photos.indices where photos[i].state != .done {
            photos[i].selected = select
        }
    }
}
