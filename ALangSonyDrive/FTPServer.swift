import Foundation
import Network

/// FTP server nhỏ chạy ngay trên iPhone để Sony A7 V tự gửi JPEG khi chụp
/// (Auto FTP Transfer). Hỗ trợ passive mode (PASV/EPSV), đăng nhập user/pass,
/// nhận file bằng STOR/APPE, đổi tên RNFR/RNTO, LIST/MLSD rỗng, SIZE, MDTM.
final class FTPServer {
    var onFileReceived: ((URL) -> Void)?
    var onLog: ((String) -> Void)?

    let port: UInt16 = 2121
    private(set) var username: String
    private(set) var password: String

    private var listener: NWListener?
    private var sessions: [FTPSession] = []
    private let queue = DispatchQueue(label: "com.alang.sonydrive.ftp")
    private let incomingDir: URL

    init() {
        let defaults = UserDefaults.standard
        if let u = defaults.string(forKey: "ftpUsername"),
           let p = defaults.string(forKey: "ftpPassword") {
            username = u
            password = p
        } else {
            username = "alang"
            password = Self.randomDigits(length: 6)
            defaults.set(username, forKey: "ftpUsername")
            defaults.set(password, forKey: "ftpPassword")
        }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        incomingDir = docs.appendingPathComponent("Incoming", isDirectory: true)
        try? FileManager.default.createDirectory(at: incomingDir, withIntermediateDirectories: true)
    }

    var incomingDirectory: URL { incomingDir }

    func regeneratePassword() {
        password = Self.randomDigits(length: 6)
        UserDefaults.standard.set(password, forKey: "ftpPassword")
    }

    /// IP Wi-Fi/hotspot của iPhone để nhập vào máy ảnh.
    var hostIP: String {
        Self.localIPAddress() ?? "172.20.10.1"
    }

    func start() throws {
        stop()
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            let session = FTPSession(connection: connection,
                                     username: self.username,
                                     password: self.password,
                                     incomingDir: self.incomingDir,
                                     hostIP: self.hostIP)
            session.onFileReceived = { [weak self] url in
                DispatchQueue.main.async { self?.onFileReceived?(url) }
            }
            session.onLog = { [weak self] text in
                DispatchQueue.main.async { self?.onLog?(text) }
            }
            session.onClose = { [weak self, weak session] in
                self?.queue.async {
                    self?.sessions.removeAll { $0 === session }
                }
            }
            self.queue.async { self.sessions.append(session) }
            session.start()
        }
        listener.start(queue: queue)
    }

    func stop() {
        listener?.cancel()
        listener = nil
        queue.async { [weak self] in
            self?.sessions.forEach { $0.close() }
            self?.sessions.removeAll()
        }
    }

    private static func randomDigits(length: Int) -> String {
        String((0..<length).map { _ in String(Int.random(in: 0...9)) }.joined())
    }

    private static func localIPAddress() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let interface = current.pointee
            if interface.ifa_addr.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                // en0 = Wi-Fi, bridge100 = Personal Hotspot
                if name == "en0" || name == "bridge100" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(interface.ifa_addr, socklen_t(interface.ifa_addr.pointee.sa_len),
                                &hostname, socklen_t(hostname.count),
                                nil, 0, NI_NUMERICHOST)
                    let ip = String(cString: hostname)
                    if name == "bridge100" { return ip } // ưu tiên hotspot
                    address = ip
                }
            }
            ptr = interface.ifa_next
        }
        return address
    }
}

// MARK: - Một phiên kết nối FTP từ máy ảnh

private final class FTPSession {
    var onFileReceived: ((URL) -> Void)?
    var onLog: ((String) -> Void)?
    var onClose: (() -> Void)?

    private let connection: NWConnection
    private let username: String
    private let password: String
    private let incomingDir: URL
    private let hostIP: String
    private let queue = DispatchQueue(label: "com.alang.sonydrive.ftp.session")

    private var buffer = Data()
    private var pendingUser: String?
    private var authenticated = false
    private var dataListener: NWListener?
    private var dataConnection: NWConnection?
    private var renameFrom: String?
    private var closed = false

    init(connection: NWConnection, username: String, password: String,
         incomingDir: URL, hostIP: String) {
        self.connection = connection
        self.username = username
        self.password = password
        self.incomingDir = incomingDir
        self.hostIP = hostIP
    }

    func start() {
        connection.start(queue: queue)
        send("220 ALang Sony Drive FTP san sang")
        receiveLoop()
    }

    func close() {
        if closed { return }
        closed = true
        dataListener?.cancel()
        dataConnection?.cancel()
        connection.cancel()
        onClose?()
    }

    private func receiveLoop() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                self.processBuffer()
            }
            if isComplete || error != nil {
                self.close()
                return
            }
            self.receiveLoop()
        }
    }

    private func processBuffer() {
        while let range = buffer.range(of: Data("\r\n".utf8)) {
            let lineData = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
            buffer.removeSubrange(buffer.startIndex..<range.upperBound)
            if let line = String(data: lineData, encoding: .utf8) {
                handle(line: line)
            }
        }
    }

    private func send(_ text: String) {
        connection.send(content: Data((text + "\r\n").utf8), completion: .idempotent)
    }

    private func handle(line: String) {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let command = (parts.first ?? "").uppercased()
        let argument = parts.count > 1 ? parts[1] : ""

        switch command {
        case "USER":
            pendingUser = argument
            send("331 Nhap mat khau")
        case "PASS":
            if pendingUser == username && argument == password {
                authenticated = true
                send("230 Dang nhap thanh cong")
                onLog?("Máy ảnh đã kết nối FTP.")
            } else {
                send("530 Sai tai khoan hoac mat khau")
                onLog?("Máy ảnh nhập sai user/pass FTP.")
            }
        case "SYST":
            send("215 UNIX Type: L8")
        case "FEAT":
            send("211-Features:")
            send(" UTF8")
            send("211 End")
        case "OPTS":
            send("200 OK")
        case "TYPE":
            send("200 Type set")
        case "PWD", "XPWD":
            send("257 \"/\" la thu muc hien tai")
        case "CWD", "XCWD", "CDUP", "XCUP":
            send("250 OK")
        case "MKD", "XMKD":
            send("257 Thu muc da san sang")
        case "NOOP":
            send("200 OK")
        case "QUIT":
            send("221 Tam biet")
            close()
        case "PASV":
            openPassiveData { [weak self] port in
                guard let self else { return }
                if let port {
                    let ip = self.hostIP.split(separator: ".").joined(separator: ",")
                    self.send("227 Entering Passive Mode (\(ip),\(port / 256),\(port % 256))")
                } else {
                    self.send("425 Khong mo duoc kenh du lieu")
                }
            }
        case "EPSV":
            openPassiveData { [weak self] port in
                guard let self else { return }
                if let port {
                    self.send("229 Entering Extended Passive Mode (|||\(port)|)")
                } else {
                    self.send("425 Khong mo duoc kenh du lieu")
                }
            }
        case "STOR", "APPE":
            guard authenticated else { send("530 Chua dang nhap"); return }
            receiveFile(named: argument, append: command == "APPE")
        case "RNFR":
            renameFrom = (argument as NSString).lastPathComponent
            send("350 San sang doi ten")
        case "RNTO":
            let newName = (argument as NSString).lastPathComponent
            if let from = renameFrom {
                let src = incomingDir.appendingPathComponent(from)
                let dst = incomingDir.appendingPathComponent(newName)
                try? FileManager.default.removeItem(at: dst)
                try? FileManager.default.moveItem(at: src, to: dst)
                if Self.isJPEG(newName) { onFileReceived?(dst) }
            }
            renameFrom = nil
            send("250 Da doi ten")
        case "SIZE":
            let url = incomingDir.appendingPathComponent((argument as NSString).lastPathComponent)
            if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber {
                send("213 \(size.int64Value)")
            } else {
                send("550 Khong thay file")
            }
        case "MDTM":
            send("213 20260101000000")
        case "LIST", "NLST", "MLSD":
            sendEmptyListing()
        case "DELE":
            send("250 Da xoa")
        default:
            send("502 Lenh chua ho tro")
        }
    }

    private func openPassiveData(completion: @escaping (UInt16?) -> Void) {
        dataListener?.cancel()
        dataConnection = nil
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: .any)
            dataListener = listener
            listener.newConnectionHandler = { [weak self] connection in
                self?.dataConnection = connection
                connection.start(queue: self?.queue ?? .global())
            }
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    completion(listener.port?.rawValue)
                case .failed:
                    completion(nil)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        } catch {
            completion(nil)
        }
    }

    private func receiveFile(named rawName: String, append: Bool) {
        let name = (rawName as NSString).lastPathComponent
        guard !name.isEmpty else { send("550 Ten file trong"); return }
        send("150 San sang nhan file")

        // Chờ máy ảnh mở kênh dữ liệu (tối đa ~10 giây)
        waitForDataConnection(timeout: 10) { [weak self] connection in
            guard let self else { return }
            guard let connection else {
                self.send("425 Khong co kenh du lieu")
                return
            }
            let dest = self.incomingDir.appendingPathComponent(name)
            if !append { try? FileManager.default.removeItem(at: dest) }
            FileManager.default.createFile(atPath: dest.path, contents: nil)
            guard let handle = try? FileHandle(forWritingTo: dest) else {
                self.send("550 Khong ghi duoc file")
                return
            }
            if append { _ = try? handle.seekToEnd() }
            self.readData(connection: connection, handle: handle) { [weak self] success in
                guard let self else { return }
                try? handle.close()
                connection.cancel()
                self.dataConnection = nil
                self.dataListener?.cancel()
                self.dataListener = nil
                if success {
                    self.send("226 Da nhan xong file")
                    if Self.isJPEG(name) {
                        self.onLog?("Đã nhận \(name) từ máy ảnh.")
                        self.onFileReceived?(dest)
                    }
                } else {
                    self.send("426 Ket noi du lieu bi dut")
                }
            }
        }
    }

    private func readData(connection: NWConnection, handle: FileHandle,
                          completion: @escaping (Bool) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 262144) { [weak self] data, _, isComplete, error in
            if let data, !data.isEmpty {
                try? handle.write(contentsOf: data)
            }
            if isComplete {
                completion(true)
                return
            }
            if error != nil {
                completion(false)
                return
            }
            self?.readData(connection: connection, handle: handle, completion: completion)
        }
    }

    private func sendEmptyListing() {
        send("150 Danh sach")
        waitForDataConnection(timeout: 10) { [weak self] connection in
            connection?.send(content: Data(), completion: .contentProcessed { _ in
                connection?.cancel()
            })
            self?.dataConnection = nil
            self?.dataListener?.cancel()
            self?.dataListener = nil
            self?.send("226 Xong")
        }
    }

    private func waitForDataConnection(timeout: TimeInterval,
                                       completion: @escaping (NWConnection?) -> Void) {
        if let dataConnection {
            completion(dataConnection)
            return
        }
        let deadline = Date().addingTimeInterval(timeout)
        func poll() {
            if let dataConnection {
                completion(dataConnection)
            } else if Date() > deadline {
                completion(nil)
            } else {
                queue.asyncAfter(deadline: .now() + 0.1) { poll() }
            }
        }
        poll()
    }

    private static func isJPEG(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return ext == "jpg" || ext == "jpeg"
    }
}
