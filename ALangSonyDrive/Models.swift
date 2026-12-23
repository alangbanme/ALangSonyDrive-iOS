import Foundation

enum UploadState: Equatable {
    case pending          // chưa upload
    case uploading(Double) // 0...1
    case done
    case failed(String)
}

struct PhotoItem: Identifiable, Equatable {
    let id: String          // khóa chống trùng: tên|dung lượng|ngày sửa
    let url: URL
    let name: String
    let size: Int64
    let modified: Date
    var selected: Bool = true
    var state: UploadState = .pending

    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

enum AppError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let m): return m }
    }
}
