import Foundation

/// Upload lên Google Drive bằng Drive API v3, resumable upload cho file lớn.
struct DriveUploader {
    let auth: DriveAuth

    /// Tìm folder theo tên (chỉ thấy folder do app tạo, vì scope drive.file),
    /// chưa có thì tạo mới. Trả về folder ID.
    func findOrCreateFolder(named name: String) async throws -> String {
        let token = try await auth.validAccessToken()
        let escaped = name.replacingOccurrences(of: "'", with: "\\'")
        let query = "name = '\(escaped)' and mimeType = 'application/vnd.google-apps.folder' and trashed = false"
        var comps = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        comps.queryItems = [
            .init(name: "q", value: query),
            .init(name: "fields", value: "files(id,name)"),
            .init(name: "pageSize", value: "10")
        ]
        var request = URLRequest(url: comps.url!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        try Self.check(response, data: data, context: "Tìm folder Drive")
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let files = json["files"] as? [[String: Any]],
           let id = files.first?["id"] as? String {
            return id
        }
        // Tạo folder mới
        var create = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files")!)
        create.httpMethod = "POST"
        create.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        create.setValue("application/json", forHTTPHeaderField: "Content-Type")
        create.httpBody = try JSONSerialization.data(withJSONObject: [
            "name": name,
            "mimeType": "application/vnd.google-apps.folder"
        ])
        let (cData, cResponse) = try await URLSession.shared.data(for: create)
        try Self.check(cResponse, data: cData, context: "Tạo folder Drive")
        let cJSON = (try? JSONSerialization.jsonObject(with: cData)) as? [String: Any] ?? [:]
        guard let id = cJSON["id"] as? String else {
            throw AppError.message("Tạo folder trên Drive thất bại.")
        }
        return id
    }

    /// Upload 1 file JPEG bằng resumable upload, báo tiến trình 0...1.
    func upload(fileURL: URL, name: String, size: Int64, folderID: String,
                progress: @escaping (Double) -> Void) async throws {
        let token = try await auth.validAccessToken()

        // 1) Mở phiên resumable
        var start = URLRequest(url: URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable")!)
        start.httpMethod = "POST"
        start.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        start.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        start.setValue("image/jpeg", forHTTPHeaderField: "X-Upload-Content-Type")
        start.setValue("\(size)", forHTTPHeaderField: "X-Upload-Content-Length")
        start.httpBody = try JSONSerialization.data(withJSONObject: [
            "name": name,
            "parents": [folderID]
        ])
        let (sData, sResponse) = try await URLSession.shared.data(for: start)
        try Self.check(sResponse, data: sData, context: "Mở phiên upload")
        guard let http = sResponse as? HTTPURLResponse,
              let location = http.value(forHTTPHeaderField: "Location"),
              let sessionURL = URL(string: location) else {
            throw AppError.message("Drive không cấp link upload cho \(name).")
        }

        // 2) Gửi từng khúc 8 MB (bội số của 256 KB theo yêu cầu của Google)
        let chunkSize = 8 * 1024 * 1024
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var offset: Int64 = 0
        while offset < size {
            let toRead = Int(min(Int64(chunkSize), size - offset))
            try handle.seek(toOffset: UInt64(offset))
            guard let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else {
                throw AppError.message("Không đọc được file \(name) trên thẻ nhớ.")
            }
            var attempt = 0
            while true {
                attempt += 1
                do {
                    var put = URLRequest(url: sessionURL)
                    put.httpMethod = "PUT"
                    put.setValue("\(chunk.count)", forHTTPHeaderField: "Content-Length")
                    put.setValue("bytes \(offset)-\(offset + Int64(chunk.count) - 1)/\(size)",
                                 forHTTPHeaderField: "Content-Range")
                    let (pData, pResponse) = try await URLSession.shared.upload(for: put, from: chunk)
                    guard let pHTTP = pResponse as? HTTPURLResponse else {
                        throw AppError.message("Upload \(name) không có phản hồi.")
                    }
                    if pHTTP.statusCode == 200 || pHTTP.statusCode == 201 {
                        offset = size
                        progress(1.0)
                        return
                    } else if pHTTP.statusCode == 308 {
                        // Resume Incomplete: Google báo đã nhận tới đâu qua header Range
                        if let range = pHTTP.value(forHTTPHeaderField: "Range"),
                           let last = range.split(separator: "-").last,
                           let received = Int64(last) {
                            offset = received + 1
                        } else {
                            offset += Int64(chunk.count)
                        }
                        progress(Double(offset) / Double(max(size, 1)))
                        break
                    } else {
                        try Self.check(pResponse, data: pData, context: "Upload \(name)")
                        break
                    }
                } catch {
                    if attempt >= 3 { throw error }
                    try await Task.sleep(nanoseconds: UInt64(attempt) * 2_000_000_000)
                }
            }
        }
        progress(1.0)
    }

    private static func check(_ response: URLResponse, data: Data, context: String) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            var detail = "HTTP \(http.statusCode)"
            if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let err = json["error"] as? [String: Any],
               let msg = err["message"] as? String {
                detail = msg
            }
            throw AppError.message("\(context) lỗi: \(detail)")
        }
    }
}
