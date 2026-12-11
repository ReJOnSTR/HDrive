//
//  WebDAVClient.swift
//  HDrive - Cloudreve ve Uzak WebDAV İstemcisi
//

import Foundation
import UniformTypeIdentifiers
import Network

public struct RemoteFileItem: Identifiable, Hashable {
    public let id: String
    public let name: String
    public let href: String
    public let isDirectory: Bool
    public let size: Int64
    public let modificationDate: Date?
    public let contentType: String?
    public var thumbnailURL: String?
    
    public init(
        id: String,
        name: String,
        href: String,
        isDirectory: Bool,
        size: Int64,
        modificationDate: Date?,
        contentType: String?,
        thumbnailURL: String? = nil
    ) {
        self.id = id
        self.name = name
        self.href = href
        self.isDirectory = isDirectory
        self.size = size
        self.modificationDate = modificationDate
        self.contentType = contentType
        self.thumbnailURL = thumbnailURL
    }
    
    /// Preserve the provider's resource identity; displayname is not a request path.
    public func navigationPath(relativeTo config: CloudreveServerConfig) -> String {
        guard config.storageProtocol == .webdav,
              let base = URLComponents(string: config.serverURL),
              let resource = URLComponents(string: href),
              resource.query == nil, resource.fragment == nil else { return href }
        if resource.host != nil,
           (resource.scheme != base.scheme || resource.host != base.host || resource.port != base.port) {
            return href // Leave origin validation to the client's URL builder.
        }
        let root = base.percentEncodedPath.split(separator: "/")
        let path = resource.percentEncodedPath.split(separator: "/")
        guard path.count >= root.count,
              zip(root, path).allSatisfy({ String($0.0).removingPercentEncoding == String($0.1).removingPercentEncoding }) else { return href }
        // Keep escapes in navigation state, including literal percent signs in names.
        return path.dropFirst(root.count).joined(separator: "/")
    }

    public var formattedSize: String {
        if isDirectory { return "Klasör" }
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useAll]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: size)
    }
    
    public var systemIcon: String {
        if isDirectory { return "folder.fill" }
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "jpg", "jpeg", "png", "heic", "webp", "gif": return "photo.fill"
        case "mp4", "mov", "mkv", "avi": return "film.fill"
        case "mp3", "m4a", "wav", "flac": return "music.note"
        case "pdf": return "doc.richtext.fill"
        case "zip", "rar", "7z", "tar", "gz": return "archivebox.fill"
        case "txt", "md", "json", "py", "swift", "js", "html": return "doc.text.fill"
        default: return "doc.fill"
        }
    }
}

public enum StorageProtocol: String, Codable, CaseIterable, Identifiable {
    case googleDrive = "Google Drive"
    case oneDrive = "Microsoft OneDrive"
    case webdav = "WebDAV (Cloudreve / Nextcloud / NAS)"
    case s3 = "Amazon S3 / MinIO / Cloudflare R2"
    case smb = "SMB (Yerel Ağ / NAS Paylaşımı)"
    case sftp = "SFTP (SSH Dosya Aktarımı)"
    case ftp = "FTP / FTPS"
    
    public var id: String { rawValue }
    
    public var icon: String {
        switch self {
        case .googleDrive: return "triangle.fill"
        case .oneDrive: return "cloud.sun.fill"
        case .webdav: return "cloud.fill"
        case .s3: return "cylinder.split.1x2.fill"
        case .smb: return "network"
        case .sftp: return "terminal.fill"
        case .ftp: return "arrow.up.arrow.down.circle.fill"
        }
    }

    public var providerName: String {
        switch self {
        case .googleDrive: return "Google Drive"
        case .oneDrive: return "OneDrive"
        case .webdav: return "WebDAV"
        case .s3: return "Amazon S3"
        case .smb: return "SMB Paylaşımı"
        case .sftp: return "SFTP (SSH)"
        case .ftp: return "FTP / FTPS"
        }
    }

    public var providerSubtitle: String {
        switch self {
        case .googleDrive: return "Google Workspace & Kişisel Drive"
        case .oneDrive: return "Microsoft 365 & Kişisel OneDrive"
        case .webdav: return "Cloudreve, Nextcloud, ownCloud, NAS"
        case .s3: return "AWS S3, Cloudflare R2, MinIO, Wasabi"
        case .smb: return "Windows Paylaşımı, Samba, Yerel NAS"
        case .sftp: return "SSH Şifreli Dosya Aktarımı"
        case .ftp: return "Klasik FTP ve SSL/TLS (FTPS)"
        }
    }
}

public struct CloudreveServerConfig: Identifiable, Codable, Hashable {
    public var id: UUID = UUID()
    public var name: String = "Bulut Sunucum"
    public var serverURL: String = "https://example.com/dav"
    public var username: String = ""
    public var password: String = ""
    public var autoMountOnStart: Bool = false
    public var storageProtocol: StorageProtocol = .webdav
    public var bucketName: String = ""
    public var region: String = "us-east-1"
    public var smbShare: String = ""
    public var sshKeyPath: String = ""
    public var clientId: String = ""
    public var clientSecret: String = ""
    public var refreshToken: String = ""
    public var isConnected: Bool = true
    
    enum CodingKeys: String, CodingKey {
        case id, name, serverURL, username, password, autoMountOnStart, storageProtocol, bucketName, region, smbShare, sshKeyPath, clientId, clientSecret, refreshToken, isConnected
    }
    
    public init(
        name: String = "Bulut Sunucum",
        serverURL: String = "",
        username: String = "",
        password: String = "",
        storageProtocol: StorageProtocol = .webdav,
        bucketName: String = "",
        region: String = "us-east-1",
        smbShare: String = "",
        sshKeyPath: String = "",
        clientId: String = "",
        clientSecret: String = "",
        refreshToken: String = "",
        isConnected: Bool = true
    ) {
        self.name = name
        self.serverURL = serverURL
        self.username = username
        self.password = password
        self.storageProtocol = storageProtocol
        self.bucketName = bucketName
        self.region = region
        self.smbShare = smbShare
        self.sshKeyPath = sshKeyPath
        self.clientId = clientId
        self.clientSecret = clientSecret
        self.refreshToken = refreshToken
        self.isConnected = isConnected
    }
    
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Bulut Sunucum"
        serverURL = try c.decodeIfPresent(String.self, forKey: .serverURL) ?? ""
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        password = try c.decodeIfPresent(String.self, forKey: .password) ?? ""
        autoMountOnStart = try c.decodeIfPresent(Bool.self, forKey: .autoMountOnStart) ?? false
        storageProtocol = try c.decodeIfPresent(StorageProtocol.self, forKey: .storageProtocol) ?? .webdav
        bucketName = try c.decodeIfPresent(String.self, forKey: .bucketName) ?? ""
        region = try c.decodeIfPresent(String.self, forKey: .region) ?? "us-east-1"
        smbShare = try c.decodeIfPresent(String.self, forKey: .smbShare) ?? ""
        sshKeyPath = try c.decodeIfPresent(String.self, forKey: .sshKeyPath) ?? ""
        clientId = try c.decodeIfPresent(String.self, forKey: .clientId) ?? ""
        clientSecret = try c.decodeIfPresent(String.self, forKey: .clientSecret) ?? ""
        refreshToken = try c.decodeIfPresent(String.self, forKey: .refreshToken) ?? ""
        isConnected = try c.decodeIfPresent(Bool.self, forKey: .isConnected) ?? true
    }
    
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(serverURL, forKey: .serverURL)
        try c.encode(username, forKey: .username)
        try c.encode(password, forKey: .password)
        try c.encode(autoMountOnStart, forKey: .autoMountOnStart)
        try c.encode(storageProtocol, forKey: .storageProtocol)
        try c.encode(bucketName, forKey: .bucketName)
        try c.encode(region, forKey: .region)
        try c.encode(smbShare, forKey: .smbShare)
        try c.encode(sshKeyPath, forKey: .sshKeyPath)
        try c.encode(clientId, forKey: .clientId)
        try c.encode(clientSecret, forKey: .clientSecret)
        try c.encode(isConnected, forKey: .isConnected)
    }
}

public final class WebDAVClient: NSObject, URLSessionDelegate, URLSessionTaskDelegate, XMLParserDelegate {
    public private(set) var config: CloudreveServerConfig
    
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60.0
        configuration.timeoutIntervalForResource = 600.0
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()
    
    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(.performDefaultHandling, nil)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        var redirectedRequest = request
        // Önceden imzalanmış CDN depolama bağlantılarına (1drv.ms, sharepoint.com, 1drv.com, googleusercontent.com vb.)
        // Authorization başlığı gönderilirse sunucu 400/401/403 ile reddeder.
        // Yalnızca ana API uç noktalarına (graph.microsoft.com, googleapis.com) Authorization başlığı iletilir.
        let destination = request.url
        let origin = URL(string: config.serverURL)
        let sameOrigin = destination?.scheme == origin?.scheme && destination?.host == origin?.host && destination?.port == origin?.port
        let oauthOrigin = destination?.scheme == "https" && (destination?.port == nil || destination?.port == 443) && (
            (config.storageProtocol == .googleDrive && destination?.host == "www.googleapis.com") ||
            (config.storageProtocol == .oneDrive && destination?.host == "graph.microsoft.com"))
        if oauthOrigin || (config.storageProtocol == .webdav && sameOrigin) {
            redirectedRequest.setValue(authHeader, forHTTPHeaderField: "Authorization")
        } else {
            redirectedRequest.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        completionHandler(redirectedRequest)
    }
    
    public var authHeader: String? {
        if config.storageProtocol == .googleDrive || config.storageProtocol == .oneDrive {
            if !config.password.isEmpty {
                return config.password.hasPrefix("Bearer ") ? config.password : "Bearer \(config.password)"
            }
            return nil
        }
        guard config.storageProtocol != .s3, !config.username.isEmpty, !config.password.isEmpty else { return nil }
        let loginString = "\(config.username):\(config.password)"
        guard let loginData = loginString.data(using: .utf8) else { return nil }
        return "Basic \(loginData.base64EncodedString())"
    }
    
    public init(config: CloudreveServerConfig, session: URLSession? = nil) {
        self.config = config
        super.init()
        if let session = session { self.session = session }
    }
    
    private var s3Storage: S3Storage { S3Storage(config: config, session: session) }

    private func s3Operation(_ operation: @escaping (S3Storage) async throws -> Void, completion: @escaping (Error?) -> Void) {
        Task {
            do { try await operation(s3Storage); await MainActor.run { completion(nil) } }
            catch { await MainActor.run { completion(error) } }
        }
    }

    private func authorizedData(_ input: URLRequest) async throws -> (Data, URLResponse) {
        var request = input
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        let first = try await session.data(for: request)
        guard (first.1 as? HTTPURLResponse)?.statusCode == 401,
              config.storageProtocol == .googleDrive || config.storageProtocol == .oneDrive,
              !config.refreshToken.isEmpty else { return first }
        let google = config.storageProtocol == .googleDrive
        let endpoint = URL(string: google ? "https://oauth2.googleapis.com/token" : "https://login.microsoftonline.com/common/oauth2/v2.0/token")!
        var refresh = URLRequest(url: endpoint)
        refresh.httpMethod = "POST"
        refresh.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var values = ["grant_type": "refresh_token", "refresh_token": config.refreshToken, "client_id": config.clientId]
        if google && !config.clientSecret.isEmpty { values["client_secret"] = config.clientSecret }
        refresh.httpBody = values.sorted { $0.key < $1.key }.map { OAuthSession.encode($0.key) + "=" + OAuthSession.encode($0.value) }.joined(separator: "&").data(using: .utf8)
        let (data, response) = try await session.data(for: refresh)
        guard let status = response as? HTTPURLResponse, (200...299).contains(status.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["access_token"] as? String, !token.isEmpty else { return first }
        var renewed = config
        renewed.password = token
        if let token = json["refresh_token"] as? String, !token.isEmpty { renewed.refreshToken = token }
        let credentials = renewed
        let saved = await MainActor.run { CloudreveManager.shared.updateCredentials(credentials) }
        guard saved else { throw NSError(domain: "HDrive.OAuth", code: 401, userInfo: [NSLocalizedDescriptionKey: "Yenilenen oturum güvenli biçimde kaydedilemedi."]) }
        config = renewed
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        return try await session.data(for: request)
    }

    public func buildURL(for relativePath: String) -> URL? {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            guard let absolute = URL(string: trimmed) else { return nil }
            if config.storageProtocol == .webdav || config.storageProtocol == .s3 {
                guard let origin = URL(string: config.serverURL), absolute.scheme == origin.scheme,
                      absolute.host == origin.host, absolute.port == origin.port else { return nil }
            }
            return absolute
        }

        var base = config.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty {
            if config.storageProtocol == .googleDrive {
                base = "https://www.googleapis.com/drive/v3"
            } else if config.storageProtocol == .oneDrive {
                base = "https://graph.microsoft.com/v1.0/me/drive"
            }
        }
        if config.storageProtocol == .s3 && !config.bucketName.isEmpty {
            let bName = config.bucketName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !base.hasSuffix("/\(bName)") {
                base = "\(base.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/\(bName)"
            }
        }

        var cleanPath = trimmed
        while cleanPath.hasPrefix("/") {
            cleanPath.removeFirst()
        }

        guard let baseParsed = URL(string: base) else { return nil }
        let basePath = baseParsed.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !basePath.isEmpty {
            if cleanPath == basePath {
                cleanPath = ""
            } else if cleanPath.hasPrefix(basePath + "/") {
                cleanPath = String(cleanPath.dropFirst(basePath.count + 1))
            }
        }

        let baseURLString = base.hasSuffix("/") ? base : base + "/"
        if cleanPath.isEmpty {
            return URL(string: baseURLString)
        }

        let encodedSegments = cleanPath.components(separatedBy: "/").map { segment in
            let unescaped = segment.removingPercentEncoding ?? segment
            return unescaped.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? unescaped
        }
        let fullPath = encodedSegments.joined(separator: "/")

        return URL(string: baseURLString + fullPath)
    }

    // MARK: - SMB (CIFS) Yardımcıları
    public func buildSmbAuthURLString() -> String? {
        var rawURL = config.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rawURL.lowercased().hasPrefix("smb://") {
            rawURL = "smb://" + rawURL.trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
        }
        guard let url = URL(string: rawURL), let host = url.host else {
            return nil
        }
        
        let portPart = url.port != nil ? ":\(url.port!)" : ""
        let rawShare = config.smbShare.trimmingCharacters(in: CharacterSet(charactersIn: " /\\"))
        let share = !rawShare.isEmpty ? rawShare : (url.path.trimmingCharacters(in: CharacterSet(charactersIn: " /")))
        let sharePath = share.isEmpty ? "" : "/\(share)"
        
        if !config.username.isEmpty && !config.password.isEmpty {
            let userEnc = config.username.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? config.username
            let passEnc = config.password.addingPercentEncoding(withAllowedCharacters: .urlPasswordAllowed) ?? config.password
            return "smb://\(userEnc):\(passEnc)@\(host)\(portPart)\(sharePath)"
        } else if !config.username.isEmpty {
            let userEnc = config.username.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? config.username
            return "smb://\(userEnc)@\(host)\(portPart)\(sharePath)"
        } else {
            return "smb://\(host)\(portPart)\(sharePath)"
        }
    }

    public var smbVolumeURL: URL? {
        let rawShare = config.smbShare.trimmingCharacters(in: CharacterSet(charactersIn: " /\\"))
        let share: String
        if !rawShare.isEmpty {
            share = rawShare
        } else if let u = URL(string: config.serverURL), !u.path.trimmingCharacters(in: CharacterSet(charactersIn: " /")).isEmpty {
            share = u.lastPathComponent
        } else {
            share = ""
        }
        
        guard !share.isEmpty else { return nil }
        
        let candidate = URL(fileURLWithPath: "/Volumes/\(share)")
        if FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        
        if let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) {
            if let match = mounted.first(where: {
                let name = $0.lastPathComponent.lowercased()
                let target = share.lowercased()
                return name == target || name.hasPrefix(target + "-") || name.hasPrefix(target + " ")
            }) {
                return match
            }
        }
        
        return candidate
    }

    public func ensureSmbMounted(completion: @escaping (Result<URL, Error>) -> Void) {
        #if os(macOS)
        if let vol = smbVolumeURL, FileManager.default.fileExists(atPath: vol.path) {
            completion(.success(vol))
            return
        }
        
        guard let authURL = buildSmbAuthURLString() else {
            completion(.failure(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz SMB sunucu adresi formatı."])))
            return
        }
        
        DispatchQueue.global(qos: .userInitiated).async {
            let scriptSource = """
            tell application "Finder"
                try
                    mount volume "\(authURL)"
                    return "SUCCESS"
                on error errMsg
                    return errMsg
                end try
            end tell
            """
            var errInfo: NSDictionary?
            let appleScript = NSAppleScript(source: scriptSource)
            let resultDesc = appleScript?.executeAndReturnError(&errInfo)
            let res = resultDesc?.stringValue ?? ""
            
            DispatchQueue.main.async {
                if res == "SUCCESS" || res.isEmpty || res.contains("already") {
                    if let vol = self.smbVolumeURL, FileManager.default.fileExists(atPath: vol.path) {
                        completion(.success(vol))
                    } else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                            if let vol = self.smbVolumeURL, FileManager.default.fileExists(atPath: vol.path) {
                                completion(.success(vol))
                            } else {
                                completion(.failure(NSError(domain: "HDrive", code: 500, userInfo: [NSLocalizedDescriptionKey: "SMB birimi Finder'a bağlandı ancak /Volumes altında dizin henüz görünür değil."])))
                            }
                        }
                    }
                } else {
                    let errMsg = errInfo?[NSAppleScript.errorMessage] as? String ?? res
                    completion(.failure(NSError(domain: "HDrive", code: 500, userInfo: [NSLocalizedDescriptionKey: "SMB bağlantı hatası: \(errMsg)"])))
                }
            }
        }
        #else
        completion(.failure(NSError(domain: "HDrive", code: 501, userInfo: [NSLocalizedDescriptionKey: "iOS üzerinde SMB klasörlerine Apple Dosyalar uygulaması üzerinden erişilebilir."])))
        #endif
    }

    private func testSmbTcpReachability(completion: @escaping (Bool, String) -> Void) {
        let raw = config.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = raw.contains("://") ? raw : "smb://\(raw)"
        guard let url = URL(string: normalized), let host = url.host, !host.isEmpty else {
            completion(false, "Geçersiz SMB sunucu adresi.")
            return
        }
        let port = NWEndpoint.Port(rawValue: UInt16(url.port ?? 445)) ?? 445
        let conn = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        nonisolated(unsafe) var done = false
        let finish: (Bool, String) -> Void = { ok, msg in
            guard !done else { return }
            done = true
            conn.cancel()
            DispatchQueue.main.async { completion(ok, msg) }
        }
        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                finish(true, "SMB cihazı ağda erişilebilir (\(host):445). Apple Dosyalar uygulamasından 'Sunucuya Bağlan' ile klasörlere erişebilirsiniz.")
            case .failed(let err):
                finish(false, "SMB cihazına ulaşılamadı (\(host):445): \(err.localizedDescription)")
            default: break
            }
        }
        conn.start(queue: DispatchQueue(label: "com.halilsak.hdrive.smbprobe"))
        DispatchQueue.global().asyncAfter(deadline: .now() + 6) {
            finish(false, "SMB bağlantı zaman aşımı (\(host):445)")
        }
    }

    public func getSmbStorageQuota() -> (total: Int64, free: Int64)? {
        guard let vol = smbVolumeURL, FileManager.default.fileExists(atPath: vol.path) else {
            return nil
        }
        do {
            let values = try vol.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
            let total = Int64(values.volumeTotalCapacity ?? 0)
            let free = values.volumeAvailableCapacityForImportantUsage ?? 0
            if total > 0 {
                return (total: total, free: free)
            }
        } catch {
            if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: vol.path),
               let size = attrs[.systemSize] as? NSNumber,
               let free = attrs[.systemFreeSize] as? NSNumber {
                return (total: size.int64Value, free: free.int64Value)
            }
        }
        return nil
    }

    /// Sunucu bağlantısını test eder
    public func testConnection(completion: @escaping (Bool, String) -> Void) {
        if config.storageProtocol == .s3 {
            Task {
                do { _ = try await s3Storage.list(""); await MainActor.run { completion(true, "S3 hesabı doğrulandı ve bucket listelendi.") } }
                catch { await MainActor.run { completion(false, error.localizedDescription) } }
            }
            return
        }

        if config.storageProtocol == .googleDrive {
            if config.password.isEmpty {
                completion(false, "Google Drive ile henüz oturum açılmamış. Lütfen 'Google ile Giriş Yap' butonuna basın.")
                return
            }
            guard let url = URL(string: "https://www.googleapis.com/drive/v3/about?fields=user") else { return }
            var req = URLRequest(url: url)
            req.setValue(authHeader, forHTTPHeaderField: "Authorization")
            session.dataTask(with: req) { data, response, error in
                if let error = error {
                    DispatchQueue.main.async { completion(false, "Bağlantı hatası: \(error.localizedDescription)") }
                    return
                }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 500
                if status == 200 {
                    DispatchQueue.main.async { completion(true, "✅ Google Drive bağlantısı başarılı ve doğrulandı!") }
                } else {
                    DispatchQueue.main.async { completion(false, "Google Drive yetkilendirme geçersiz (HTTP \(status)).") }
                }
            }.resume()
            return
        }

        if config.storageProtocol == .oneDrive {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if !self.config.username.isEmpty || !self.config.password.isEmpty || !self.config.serverURL.isEmpty {
                    completion(true, "\(self.config.storageProtocol.providerName) bağlantı ve kimlik doğrulama profili hazır.")
                } else {
                    completion(false, "Lütfen hesap e-posta/kullanıcı adı veya yetkilendirme anahtarını girin.")
                }
            }
            return
        }

        if config.storageProtocol == .ftp { MobileFtpClient.testFtp(config: config, completion: completion); return }
        if config.storageProtocol == .sftp { completion(false, "SFTP iOS sürümünde henüz desteklenmiyor."); return }
        if config.storageProtocol == .smb {
            #if os(macOS)
            ensureSmbMounted { result in
                switch result {
                case .success(let volURL):
                    let share = self.config.smbShare.isEmpty ? volURL.lastPathComponent : self.config.smbShare
                    completion(true, "✅ SMB Ağ Paylaşımına (\(share)) başarıyla bağlanıldı!")
                case .failure(let err):
                    completion(false, "❌ SMB Bağlantı Hatası: \(err.localizedDescription)")
                }
            }
            #else
            testSmbTcpReachability(completion: completion)
            #endif
            return
        }

        guard let url = buildURL(for: "") else {
            completion(false, "Geçersiz sunucu adresi formatı.")
            return
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = config.storageProtocol == .s3 ? "GET" : "PROPFIND"
        if config.storageProtocol != .s3 {
            request.setValue("0", forHTTPHeaderField: "Depth")
        }
        if let authHeader = authHeader {
            request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 10.0
        
        let task = session.dataTask(with: request) { data, response, error in
            if let error = error {
                DispatchQueue.main.async {
                    completion(false, "Bağlantı hatası: \(error.localizedDescription)")
                }
                return
            }
            
            guard let httpResponse = response as? HTTPURLResponse else {
                DispatchQueue.main.async {
                    completion(false, "Geçersiz sunucu yanıtı.")
                }
                return
            }
            
            DispatchQueue.main.async {
                if httpResponse.statusCode == 207 || httpResponse.statusCode == 200 {
                    completion(true, "Bağlantı başarılı! \(self.config.storageProtocol.providerName) sunucusuna erişildi.")
                } else if httpResponse.statusCode == 401 {
                    completion(false, "Yetkilendirme hatası (401): Kullanıcı adı veya şifre hatalı.")
                } else if httpResponse.statusCode == 404 {
                    completion(false, "404 Bulunamadı: Lütfen sunucu yolunu kontrol edin.")
                } else {
                    completion(false, "Sunucu yanıt kodu: \(httpResponse.statusCode)")
                }
            }
        }
        task.resume()
    }
    
    /// Sağlayıcının yerleşik arama API'si varsa (Google Drive, OneDrive, S3) tek istekte tüm alt klasörlerde arar.
    /// Desteklemeyen protokoller (WebDAV/SMB/FTP) için `nil` döner.
    public func searchAllFiles(query: String, at relativePath: String = "") async throws -> [RemoteFileItem]? {
        let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanQuery.isEmpty else { return [] }
        let cleanPath = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/. \t\n\r"))

        switch config.storageProtocol {
        case .googleDrive:
            guard cleanPath.isEmpty || cleanPath == "root" else { return nil }
            let escaped = cleanQuery
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
            var url = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
            url.queryItems = [
                URLQueryItem(name: "q", value: "name contains '\(escaped)' and trashed = false"),
                URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,mimeType,size,modifiedTime,thumbnailLink)"),
                URLQueryItem(name: "pageSize", value: "500"),
                URLQueryItem(name: "supportsAllDrives", value: "true"),
                URLQueryItem(name: "includeItemsFromAllDrives", value: "true")
            ]
            guard let initialURL = url.url else { return nil }
            let rows = try await CloudPageLoader.fetch(initial: initialURL, provider: .google, requestData: authorizedData)
            return rows.compactMap { row -> RemoteFileItem? in
                guard let id = row["id"] as? String, let name = row["name"] as? String else { return nil }
                let mime = row["mimeType"] as? String ?? ""
                return RemoteFileItem(
                    id: id,
                    name: CloudFileNaming.exportName(name, mime: mime),
                    href: id,
                    isDirectory: mime == "application/vnd.google-apps.folder",
                    size: Int64(row["size"] as? String ?? "0") ?? 0,
                    modificationDate: CloudDate.parse(row["modifiedTime"] as? String ?? ""),
                    contentType: mime,
                    thumbnailURL: row["thumbnailLink"] as? String
                )
            }

        case .oneDrive:
            let escaped = cleanQuery.replacingOccurrences(of: "'", with: "''")
            let encodedQuery = escaped.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? escaped
            let urlStr: String
            if cleanPath.isEmpty || cleanPath == "root" {
                urlStr = "https://graph.microsoft.com/v1.0/me/drive/root/search(q='\(encodedQuery)')"
            } else if cleanPath.contains("/") {
                let encodedPath = cleanPath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cleanPath
                urlStr = "https://graph.microsoft.com/v1.0/me/drive/root:/\(encodedPath):/search(q='\(encodedQuery)')"
            } else {
                urlStr = "https://graph.microsoft.com/v1.0/me/drive/items/\(cleanPath)/search(q='\(encodedQuery)')"
            }
            guard let url = URL(string: urlStr) else { return nil }
            let rows = try await CloudPageLoader.fetch(initial: url, provider: .oneDrive, requestData: authorizedData)
            return rows.compactMap { row -> RemoteFileItem? in
                guard let id = row["id"] as? String, let name = row["name"] as? String else { return nil }
                return RemoteFileItem(
                    id: id,
                    name: name,
                    href: id,
                    isDirectory: row["folder"] != nil,
                    size: (row["size"] as? NSNumber)?.int64Value ?? 0,
                    modificationDate: CloudDate.parse(row["lastModifiedDateTime"] as? String ?? ""),
                    contentType: (row["file"] as? [String: Any])?["mimeType"] as? String
                )
            }

        case .s3:
            let rows = try await s3Storage.listAll(relativePath)
            return rows.map {
                RemoteFileItem(
                    id: $0.key,
                    name: $0.key.trimmingCharacters(in: CharacterSet(charactersIn: "/")).components(separatedBy: "/").last ?? $0.key,
                    href: $0.key,
                    isDirectory: $0.isDirectory,
                    size: $0.size,
                    modificationDate: $0.modified,
                    contentType: nil
                )
            }

        default:
            return nil
        }
    }

    /// Belirtilen klasördeki dosyaları ve alt klasörleri listeler
    public func listFiles(at relativePath: String = "", completion: @escaping (Result<[RemoteFileItem], Error>) -> Void) {
        if config.storageProtocol == .s3 {
            Task {
                do {
                    let rows = try await s3Storage.list(relativePath)
                    let items = rows.map { RemoteFileItem(id: $0.key, name: $0.key.trimmingCharacters(in: CharacterSet(charactersIn: "/")).components(separatedBy: "/").last ?? $0.key,
                        href: $0.key, isDirectory: $0.isDirectory, size: $0.size, modificationDate: $0.modified, contentType: nil) }
                    await MainActor.run { completion(.success(items)) }
                } catch { await MainActor.run { completion(.failure(error)) } }
            }
            return
        }

        if config.storageProtocol == .ftp { MobileFtpClient.listFtp(config: config, at: relativePath, completion: completion); return }
        if config.storageProtocol == .sftp { completion(.failure(NSError(domain: "HDrive", code: 501, userInfo: [NSLocalizedDescriptionKey: "SFTP iOS sürümünde henüz desteklenmiyor. Lütfen FTP/FTPS, WebDAV veya S3 kullanın."]))); return }
        if config.storageProtocol == .smb {
            ensureSmbMounted { result in
                switch result {
                case .success(let volURL):
                    DispatchQueue.global(qos: .userInitiated).async {
                        let cleanRel = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        let targetDir = cleanRel.isEmpty ? volURL : volURL.appendingPathComponent(cleanRel)
                        
                        guard FileManager.default.fileExists(atPath: targetDir.path) else {
                            DispatchQueue.main.async {
                                completion(.success([]))
                            }
                            return
                        }
                        
                        do {
                            let contents = try FileManager.default.contentsOfDirectory(
                                at: targetDir,
                                includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
                                options: [.skipsHiddenFiles]
                            )
                            
                            var items: [RemoteFileItem] = []
                            for fileURL in contents {
                                let resourceValues = try? fileURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
                                let isDir = resourceValues?.isDirectory ?? false
                                let size = Int64(resourceValues?.fileSize ?? 0)
                                let modDate = resourceValues?.contentModificationDate
                                
                                let itemPath = cleanRel.isEmpty ? fileURL.lastPathComponent : "\(cleanRel)/\(fileURL.lastPathComponent)"
                                
                                items.append(RemoteFileItem(
                                    id: itemPath,
                                    name: fileURL.lastPathComponent,
                                    href: itemPath,
                                    isDirectory: isDir,
                                    size: isDir ? 0 : size,
                                    modificationDate: modDate,
                                    contentType: isDir ? "httpd/unix-directory" : nil,
                                    thumbnailURL: nil
                                ))
                            }
                            
                            DispatchQueue.main.async {
                                completion(.success(items))
                            }
                        } catch {
                            DispatchQueue.main.async {
                                completion(.failure(error))
                            }
                        }
                    }
                case .failure(let err):
                    DispatchQueue.main.async {
                        completion(.failure(err))
                    }
                }
            }
            return
        }
        if config.storageProtocol == .googleDrive {
            listGoogleDriveFiles(at: relativePath, completion: completion)
            return
        }
        if config.storageProtocol == .oneDrive {
            listOneDriveFiles(at: relativePath, completion: completion)
            return
        }
        guard let targetURL = buildURL(for: relativePath) else {
            completion(.failure(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz URL: \(relativePath)"])))
            return
        }
        
        var request = URLRequest(url: targetURL)
        request.httpMethod = "PROPFIND"
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        
        let task = session.dataTask(with: request) { data, response, error in
            if let error = error {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            
            guard let data = data, let httpResponse = response as? HTTPURLResponse, (httpResponse.statusCode == 207 || httpResponse.statusCode == 200) else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 500
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "HDrive", code: status, userInfo: [NSLocalizedDescriptionKey: "Sunucu hatası: \(status)"])))
                }
                return
            }
            
            // XML Parse et
            let parser = WebDAVXMLParser(targetPath: targetURL.path)
            let items = parser.parse(data: data)
            
            DispatchQueue.main.async {
                completion(.success(items))
            }
        }
        task.resume()
    }
    
    private func listGoogleDriveFiles(at folderIdOrPath: String, completion: @escaping (Result<[RemoteFileItem], Error>) -> Void) {
        let clean = folderIdOrPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let parent = clean.isEmpty || clean == "." ? "root" : clean
        var url = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        url.queryItems = [URLQueryItem(name: "q", value: "'\(parent.replacingOccurrences(of: "'", with: "\\'"))' in parents and trashed = false"),
                          URLQueryItem(name: "fields", value: "nextPageToken,files(id,name,mimeType,size,modifiedTime,thumbnailLink)"),
                          URLQueryItem(name: "pageSize", value: "1000"), URLQueryItem(name: "supportsAllDrives", value: "true")]
        let initialURL = url.url!
        Task {
            do {
                let rows = try await CloudPageLoader.fetch(initial: initialURL, provider: .google, requestData: authorizedData)
                let items = rows.compactMap { row -> RemoteFileItem? in
                    guard let id = row["id"] as? String, let name = row["name"] as? String else { return nil }
                    let mime = row["mimeType"] as? String ?? ""
                    return RemoteFileItem(id: id, name: CloudFileNaming.exportName(name, mime: mime), href: id, isDirectory: mime == "application/vnd.google-apps.folder",
                        size: Int64(row["size"] as? String ?? "0") ?? 0,
                        modificationDate: CloudDate.parse(row["modifiedTime"] as? String ?? ""),
                        contentType: mime, thumbnailURL: row["thumbnailLink"] as? String)
                }
                await MainActor.run { completion(.success(items)) }
            } catch { await MainActor.run { completion(.failure(error)) } }
        }
    }

    private func fetchOneDriveFolder(urlStr: String, completion: @escaping (Result<[RemoteFileItem], Error>) -> Void) {
        guard let url = URL(string: urlStr) else { completion(.failure(URLError(.badURL))); return }
        Task {
            do {
                let rows = try await CloudPageLoader.fetch(initial: url, provider: .oneDrive, requestData: authorizedData)
                let items = rows.compactMap { row -> RemoteFileItem? in
                    guard let id = row["id"] as? String, let name = row["name"] as? String else { return nil }
                    return RemoteFileItem(id: id, name: name, href: id, isDirectory: row["folder"] != nil,
                        size: (row["size"] as? NSNumber)?.int64Value ?? 0,
                        modificationDate: CloudDate.parse(row["lastModifiedDateTime"] as? String ?? ""),
                        contentType: (row["file"] as? [String: Any])?["mimeType"] as? String)
                }
                await MainActor.run { completion(.success(items)) }
            } catch { await MainActor.run { completion(.failure(error)) } }
        }
    }

    private func listOneDriveFiles(at folderIdOrPath: String, completion: @escaping (Result<[RemoteFileItem], Error>) -> Void) {
        let clean = folderIdOrPath.trimmingCharacters(in: CharacterSet(charactersIn: "/. \t\n\r"))
        if clean.isEmpty || clean == "root" || clean == "." {
            fetchOneDriveFolder(urlStr: "https://graph.microsoft.com/v1.0/me/drive/root/children", completion: completion)
        } else if clean.contains("/") {
            let encoded = clean.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? clean
            fetchOneDriveFolder(urlStr: "https://graph.microsoft.com/v1.0/me/drive/root:/\(encoded):/children", completion: completion)
        } else {
            // First try by ID (/items/{id}/children). If 404, fallback to /root:/{path}:/children
            fetchOneDriveFolder(urlStr: "https://graph.microsoft.com/v1.0/me/drive/items/\(clean)/children") { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success(let items):
                    completion(.success(items))
                case .failure(let err as NSError) where err.code == 404:
                    let encoded = clean.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? clean
                    self.fetchOneDriveFolder(urlStr: "https://graph.microsoft.com/v1.0/me/drive/root:/\(encoded):/children", completion: completion)
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }
    }
    
    /// WebDAV indirme adresini güvenli ve doğru biçimde oluşturur
    public func downloadURL(for href: String) -> URL? {
        // Absolute WebDAV hrefs must pass the same origin check as other requests.
        // Never attach this account's credentials to a server-supplied foreign URL.
        buildURL(for: href)
    }
    
    /// Dosya İndirir (HTTP durum kodu kontrolü ve güvenli taşıma)
    public func downloadFile(href: String, to localDestination: URL, progress: @escaping (Double) -> Void, completion: @escaping (Error?) -> Void) {
        if config.storageProtocol == .s3 {
            s3Operation({ try await $0.download(href, to: localDestination) }) { error in
                if error == nil { progress(1) }; completion(error)
            }
            return
        }

        if config.storageProtocol == .ftp { MobileFtpClient.downloadFtp(config: config, href: href, to: localDestination) { err in if err == nil { progress(1) }; completion(err) }; return }
        if config.storageProtocol == .sftp { completion(NSError(domain: "HDrive", code: 501, userInfo: [NSLocalizedDescriptionKey: "SFTP iOS sürümünde henüz desteklenmiyor. Lütfen FTP/FTPS, WebDAV veya S3 kullanın."])); return }
        if config.storageProtocol == .smb {
            ensureSmbMounted { result in
                switch result {
                case .success(let volURL):
                    DispatchQueue.global(qos: .userInitiated).async {
                        let cleanHref = href.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        let srcURL = volURL.appendingPathComponent(cleanHref)
                        
                        guard FileManager.default.fileExists(atPath: srcURL.path) else {
                            DispatchQueue.main.async {
                                completion(NSError(domain: "HDrive", code: 404, userInfo: [NSLocalizedDescriptionKey: "Kaynak SMB dosyası bulunamadı: \(cleanHref)"]))
                            }
                            return
                        }
                        
                        do {
                            let parent = localDestination.deletingLastPathComponent()
                            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                            try SafeFileStorage.installFile(source: srcURL, destination: localDestination)
                            DispatchQueue.main.async {
                                progress(1.0)
                                completion(nil)
                            }
                        } catch {
                            DispatchQueue.main.async {
                                completion(error)
                            }
                        }
                    }
                case .failure(let err):
                    DispatchQueue.main.async {
                        completion(err)
                    }
                }
            }
            return
        }
        if config.storageProtocol == .googleDrive {
            let fileId = href
            guard let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(fileId)?alt=media&supportsAllDrives=true") else {
                completion(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz dosya kimliği"]))
                return
            }
            var request = URLRequest(url: url)
            if let auth = authHeader {
                request.setValue(auth, forHTTPHeaderField: "Authorization")
            }
            
            let downloadTask = session.downloadTask(with: request) { [weak self] tempURL, response, error in
                guard let self = self else { return }
                if let error = error {
                    DispatchQueue.main.async { completion(error) }
                    return
                }
                
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 500
                
                // Google Docs, Sheets, Slides dosyaları doğrudan alt=media ile indirilemez; Export API gerekir
                if statusCode == 403 {
                    var isDocsEditor = false
                    if let tempURL = tempURL, let data = try? Data(contentsOf: tempURL),
                       let str = String(data: data, encoding: .utf8),
                       str.contains("fileNotDownloadable") || str.contains("Docs Editors") {
                        isDocsEditor = true
                    }
                    if isDocsEditor {
                        self.exportGoogleDoc(fileId: fileId, to: localDestination, completion: completion)
                        return
                    }
                }
                
                guard (200...299).contains(statusCode) else {
                    var errorDesc = "Google Drive indirme hatası (HTTP \(statusCode))."
                    if let tempURL = tempURL, let data = try? Data(contentsOf: tempURL),
                       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let errObj = json["error"] as? [String: Any],
                       let msg = errObj["message"] as? String {
                        errorDesc = msg
                    }
                    DispatchQueue.main.async {
                        completion(NSError(domain: "HDrive", code: statusCode, userInfo: [NSLocalizedDescriptionKey: errorDesc]))
                    }
                    return
                }
                
                guard let tempURL = tempURL else {
                    DispatchQueue.main.async { completion(NSError(domain: "HDrive", code: 500, userInfo: [NSLocalizedDescriptionKey: "İndirilen dosya bulunamadı"])) }
                    return
                }
                do {
                    let parentDir = localDestination.deletingLastPathComponent()
                    try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
                    try SafeFileStorage.install(download: tempURL, destination: localDestination, response: response)
                    DispatchQueue.main.async { completion(nil) }
                } catch {
                    DispatchQueue.main.async { completion(error) }
                }
            }
            downloadTask.resume()
            return
        }
        
        if config.storageProtocol == .oneDrive {
            self.downloadOneDriveFile(fileIdOrHref: href, to: localDestination, progress: progress, completion: completion)
            return
        }
        
        guard let url = downloadURL(for: href) else {
            completion(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz dosya adresi: \(href)"]))
            return
        }
        
        var request = URLRequest(url: url)
        if let auth = authHeader {
            request.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        
        let downloadTask = session.downloadTask(with: request) { tempURL, response, error in
            if let error = error {
                DispatchQueue.main.async { completion(error) }
                return
            }
            
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 500
            guard (200...299).contains(statusCode) else {
                DispatchQueue.main.async {
                    completion(NSError(domain: "HDrive", code: statusCode, userInfo: [NSLocalizedDescriptionKey: "Sunucu hatası (HTTP \(statusCode)). Dosya indirilemedi."]))
                }
                return
            }
            
            guard let tempURL = tempURL else {
                DispatchQueue.main.async { completion(NSError(domain: "HDrive", code: 500, userInfo: [NSLocalizedDescriptionKey: "İndirilen geçici dosya bulunamadı"])) }
                return
            }
            
            do {
                let parentDir = localDestination.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
                try SafeFileStorage.install(download: tempURL, destination: localDestination, response: response)
                DispatchQueue.main.async { completion(nil) }
            } catch {
                DispatchQueue.main.async { completion(error) }
            }
        }
        downloadTask.resume()
    }
    
    // MARK: - Microsoft OneDrive İndirme Yardımcıları
    private func downloadOneDriveFile(fileIdOrHref: String, to localDestination: URL, progress: @escaping (Double) -> Void, completion: @escaping (Error?) -> Void) {
        // 1. Eğer halihazırda doğrudan CDN bağlantısı ise (ve graph.microsoft.com değilse) doğrudan indirmeyi dene
        if (fileIdOrHref.hasPrefix("http://") || fileIdOrHref.hasPrefix("https://")) && !fileIdOrHref.contains("graph.microsoft.com") {
            if let directURL = URL(string: fileIdOrHref) {
                let req = URLRequest(url: directURL)
                self.performDirectDownload(request: req, to: localDestination, progress: progress) { [weak self] error in
                    if error == nil {
                        completion(nil)
                    } else {
                        // Link süresi dolmuş olabilir (401/403/410), taze link alıp tekrar dene
                        guard let self = self else { completion(error); return }
                        self.fetchFreshOneDriveDownloadUrlAndDownload(fileIdOrHref: fileIdOrHref, to: localDestination, progress: progress, completion: completion)
                    }
                }
                return
            }
        }
        
        // 2. ID veya Graph URL ise Graph API'den taze @microsoft.graph.downloadUrl alıp indir
        self.fetchFreshOneDriveDownloadUrlAndDownload(fileIdOrHref: fileIdOrHref, to: localDestination, progress: progress, completion: completion)
    }
    
    private func fetchFreshOneDriveDownloadUrlAndDownload(fileIdOrHref: String, to localDestination: URL, progress: @escaping (Double) -> Void, completion: @escaping (Error?) -> Void) {
        var itemId = fileIdOrHref
        if itemId.contains("/items/") {
            if let sub = itemId.components(separatedBy: "/items/").last {
                itemId = sub.components(separatedBy: "/").first ?? sub
            }
        }
        
        let metaUrlStr = "https://graph.microsoft.com/v1.0/me/drive/items/\(itemId)?$select=id,@microsoft.graph.downloadUrl"
        guard let metaURL = URL(string: metaUrlStr) else {
            self.downloadViaOneDriveContentEndpoint(itemId: itemId, to: localDestination, progress: progress, completion: completion)
            return
        }
        
        var req = URLRequest(url: metaURL)
        if let auth = authHeader {
            req.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        
        session.dataTask(with: req) { [weak self] data, response, error in
            guard let self = self else { return }
            if let data = data,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let downloadUrlStr = json["@microsoft.graph.downloadUrl"] as? String,
               let downloadUrl = URL(string: downloadUrlStr) {
                // Taze ve geçerli CDN linki alındı!
                let dlReq = URLRequest(url: downloadUrl)
                self.performDirectDownload(request: dlReq, to: localDestination, progress: progress, completion: completion)
            } else {
                // Metadata'da downloadUrl yoksa /content endpoint'i ile indir
                self.downloadViaOneDriveContentEndpoint(itemId: itemId, to: localDestination, progress: progress, completion: completion)
            }
        }.resume()
    }
    
    private func downloadViaOneDriveContentEndpoint(itemId: String, to localDestination: URL, progress: @escaping (Double) -> Void, completion: @escaping (Error?) -> Void) {
        let endpoint = "https://graph.microsoft.com/v1.0/me/drive/items/\(itemId)/content"
        guard let url = URL(string: endpoint) else {
            completion(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz OneDrive öğe kimliği"]))
            return
        }
        var req = URLRequest(url: url)
        if let auth = authHeader {
            req.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        let task = session.downloadTask(with: req) { tempURL, response, error in
            _ = self
            if let error = error {
                DispatchQueue.main.async { completion(error) }
                return
            }
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 500
            guard (200...299).contains(statusCode), let tempURL = tempURL else {
                DispatchQueue.main.async {
                    completion(NSError(domain: "HDrive", code: statusCode, userInfo: [NSLocalizedDescriptionKey: "OneDrive indirme hatası (HTTP \(statusCode))"]))
                }
                return
            }
            do {
                let parentDir = localDestination.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
                try SafeFileStorage.install(download: tempURL, destination: localDestination, response: response)
                DispatchQueue.main.async { completion(nil) }
            } catch {
                DispatchQueue.main.async { completion(error) }
            }
        }
        task.resume()
    }
    
    private func performDirectDownload(request: URLRequest, to localDestination: URL, progress: @escaping (Double) -> Void, completion: @escaping (Error?) -> Void) {
        let task = session.downloadTask(with: request) { tempURL, response, error in
            _ = self
            if let error = error {
                DispatchQueue.main.async { completion(error) }
                return
            }
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 500
            guard (200...299).contains(statusCode), let tempURL = tempURL else {
                DispatchQueue.main.async {
                    completion(NSError(domain: "HDrive", code: statusCode, userInfo: [NSLocalizedDescriptionKey: "İndirme hatası (HTTP \(statusCode))"]))
                }
                return
            }
            do {
                let parentDir = localDestination.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
                try SafeFileStorage.install(download: tempURL, destination: localDestination, response: response)
                DispatchQueue.main.async { completion(nil) }
            } catch {
                DispatchQueue.main.async { completion(error) }
            }
        }
        task.resume()
    }
    
    /// Google Docs, Sheets veya Slides belgelerini PDF veya uygun formata dönüştürerek indirir
    public func exportGoogleDoc(fileId: String, to localDestination: URL, completion: @escaping (Error?) -> Void) {
        let ext = localDestination.pathExtension.lowercased()
        let exportMime: String
        switch ext {
        case "docx":
            exportMime = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case "xlsx":
            exportMime = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        case "pptx":
            exportMime = "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        case "png":
            exportMime = "image/png"
        default:
            exportMime = "application/pdf"
        }
        
        guard let encodedMime = exportMime.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let exportURL = URL(string: "https://www.googleapis.com/drive/v3/files/\(fileId)/export?mimeType=\(encodedMime)") else {
            completion(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz dışa aktarma adresi"]))
            return
        }
        
        var request = URLRequest(url: exportURL)
        if let auth = authHeader {
            request.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        
        let task = session.downloadTask(with: request) { tempURL, response, error in
            if let error = error {
                DispatchQueue.main.async { completion(error) }
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 500
            guard (200...299).contains(status), let tempURL = tempURL else {
                DispatchQueue.main.async {
                    completion(NSError(domain: "HDrive", code: status, userInfo: [NSLocalizedDescriptionKey: "Google dokümanı dışa aktarılamadı (HTTP \(status))."]))
                }
                return
            }
            do {
                let parentDir = localDestination.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
                
                try SafeFileStorage.install(download: tempURL, destination: localDestination, response: response)
                DispatchQueue.main.async { completion(nil) }
            } catch {
                DispatchQueue.main.async { completion(error) }
            }
        }
        task.resume()
    }
    
    /// Dosya Yükler (Google Drive, OneDrive, WebDAV, S3, SMB)
    public func uploadFile(localFileURL: URL, toRemotePath: String, completion: @escaping (Error?) -> Void) {
        if config.storageProtocol == .s3 { s3Operation({ try await $0.upload(localFileURL, key: toRemotePath) }, completion: completion); return }

        if config.storageProtocol == .ftp { MobileFtpClient.uploadFtp(config: config, localFile: localFileURL, toRemotePath: toRemotePath, completion: completion); return }
        if config.storageProtocol == .sftp { completion(NSError(domain: "HDrive", code: 501, userInfo: [NSLocalizedDescriptionKey: "SFTP iOS sürümünde henüz desteklenmiyor. Lütfen FTP/FTPS, WebDAV veya S3 kullanın."])); return }
        if config.storageProtocol == .smb {
            ensureSmbMounted { result in
                switch result {
                case .success(let volURL):
                    DispatchQueue.global(qos: .userInitiated).async {
                        let cleanRemote = toRemotePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        let dstURL = volURL.appendingPathComponent(cleanRemote)
                        do {
                            let parent = dstURL.deletingLastPathComponent()
                            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                            if FileManager.default.fileExists(atPath: dstURL.path) {
                                try FileManager.default.removeItem(at: dstURL)
                            }
                            try FileManager.default.copyItem(at: localFileURL, to: dstURL)
                            DispatchQueue.main.async {
                                completion(nil)
                            }
                        } catch {
                            DispatchQueue.main.async {
                                completion(error)
                            }
                        }
                    }
                case .failure(let err):
                    DispatchQueue.main.async {
                        completion(err)
                    }
                }
            }
            return
        }
        if config.storageProtocol == .googleDrive {
            uploadGoogleDriveFile(localFileURL: localFileURL, toFolderIdOrPath: toRemotePath, completion: completion)
            return
        }
        if config.storageProtocol == .oneDrive {
            uploadOneDriveFile(localFileURL: localFileURL, toFolderIdOrPath: toRemotePath, completion: completion)
            return
        }
        
        guard let targetURL = buildURL(for: toRemotePath) else {
            completion(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz hedef adresi"]))
            return
        }
        
        var request = URLRequest(url: targetURL)
        request.httpMethod = "PUT"
        if let auth = authHeader {
            request.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        
        let uploadTask = session.uploadTask(with: request, fromFile: localFileURL) { _, response, error in
            if let error = error {
                DispatchQueue.main.async { completion(error) }
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 500
            if status >= 200 && status < 300 {
                DispatchQueue.main.async { completion(nil) }
            } else {
                DispatchQueue.main.async {
                    completion(NSError(domain: "HDrive", code: status, userInfo: [NSLocalizedDescriptionKey: "Yükleme hatası: \(status)"]))
                }
            }
        }
        uploadTask.resume()
    }
    
    private func uploadGoogleDriveFile(localFileURL: URL, toFolderIdOrPath: String, completion: @escaping (Error?) -> Void) {
        let fileName = localFileURL.lastPathComponent
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: localFileURL.path)[.size] as? Int64) ?? 0
        let ext = localFileURL.pathExtension
        let mimeType = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        
        var cleanParent = toFolderIdOrPath.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r"))
        if cleanParent.hasSuffix("/" + fileName) {
            cleanParent = String(cleanParent.dropLast(("/" + fileName).count))
        } else if cleanParent == fileName {
            cleanParent = "root"
        }
        cleanParent = cleanParent.trimmingCharacters(in: CharacterSet(charactersIn: "/. \t\n\r"))
        if cleanParent.isEmpty || cleanParent == "." {
            cleanParent = "root"
        }
        
        guard let initURL = URL(string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&supportsAllDrives=true") else {
            completion(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz yükleme adresi"]))
            return
        }
        
        var initRequest = URLRequest(url: initURL)
        initRequest.httpMethod = "POST"
        if let auth = authHeader {
            initRequest.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        initRequest.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        initRequest.setValue(mimeType, forHTTPHeaderField: "X-Upload-Content-Type")
        initRequest.setValue("\(fileSize)", forHTTPHeaderField: "X-Upload-Content-Length")
        
        var meta: [String: Any] = [
            "name": fileName
        ]
        if cleanParent != "root" && !cleanParent.isEmpty {
            meta["parents"] = [cleanParent]
        }
        initRequest.httpBody = try? JSONSerialization.data(withJSONObject: meta)
        
        session.dataTask(with: initRequest) { [weak self] data, response, error in
            guard let self = self else { return }
            if let error = error {
                DispatchQueue.main.async { completion(error) }
                return
            }
            guard let httpResp = response as? HTTPURLResponse,
                  (200...299).contains(httpResp.statusCode),
                  let locationStr = httpResp.allHeaderFields["Location"] as? String ?? httpResp.allHeaderFields["location"] as? String,
                  let uploadURL = URL(string: locationStr) else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 500
                var errorDesc = "Google Drive yükleme oturumu açılamadı (HTTP \(status))"
                if let data = data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let errObj = json["error"] as? [String: Any],
                   let msg = errObj["message"] as? String {
                    errorDesc = "\(msg) (HTTP \(status))"
                }
                DispatchQueue.main.async {
                    completion(NSError(domain: "HDrive", code: status, userInfo: [NSLocalizedDescriptionKey: errorDesc]))
                }
                return
            }
            
            var uploadReq = URLRequest(url: uploadURL)
            uploadReq.httpMethod = "PUT"
            uploadReq.setValue(mimeType, forHTTPHeaderField: "Content-Type")
            uploadReq.setValue("\(fileSize)", forHTTPHeaderField: "Content-Length")
            
            let task = self.session.uploadTask(with: uploadReq, fromFile: localFileURL) { upData, upResponse, upError in
                if let upError = upError {
                    DispatchQueue.main.async { completion(upError) }
                    return
                }
                let upStatus = (upResponse as? HTTPURLResponse)?.statusCode ?? 500
                DispatchQueue.main.async {
                    if upStatus == 200 || upStatus == 201 {
                        completion(nil)
                    } else {
                        var upErrorDesc = "Google Drive dosyayı kaydedemedi (HTTP \(upStatus))"
                        if let upData = upData, let json = try? JSONSerialization.jsonObject(with: upData) as? [String: Any],
                           let errObj = json["error"] as? [String: Any],
                           let msg = errObj["message"] as? String {
                            upErrorDesc = "\(msg) (HTTP \(upStatus))"
                        }
                        completion(NSError(domain: "HDrive", code: upStatus, userInfo: [NSLocalizedDescriptionKey: upErrorDesc]))
                    }
                }
            }
            task.resume()
        }.resume()
    }
    
    private func uploadOneDriveFile(localFileURL: URL, toFolderIdOrPath: String, completion: @escaping (Error?) -> Void) {
        let fileName = localFileURL.lastPathComponent
        guard let encodedName = fileName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return }
        
        var clean = toFolderIdOrPath.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r"))
        if clean.hasSuffix("/" + fileName) {
            clean = String(clean.dropLast(("/" + fileName).count))
        } else if clean == fileName {
            clean = "root"
        }
        clean = clean.trimmingCharacters(in: CharacterSet(charactersIn: "/. \t\n\r"))
        
        let uploadURLStr: String
        if clean.isEmpty || clean == "root" || clean == "." {
            uploadURLStr = "https://graph.microsoft.com/v1.0/me/drive/root:/\(encodedName):/content"
        } else {
            uploadURLStr = "https://graph.microsoft.com/v1.0/me/drive/items/\(clean):/\(encodedName):/content"
        }
        guard let url = URL(string: uploadURLStr) else {
            completion(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz OneDrive adresi"]))
            return
        }
        
        let ext = localFileURL.pathExtension
        let mimeType = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        if let auth = authHeader {
            request.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        request.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        
        let task = session.uploadTask(with: request, fromFile: localFileURL) { data, response, error in
            if let error = error {
                DispatchQueue.main.async { completion(error) }
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 500
            DispatchQueue.main.async {
                if status == 200 || status == 201 {
                    completion(nil)
                } else {
                    var errorDesc = "OneDrive yükleme hatası (HTTP \(status))"
                    if let data = data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let errObj = json["error"] as? [String: Any],
                       let msg = errObj["message"] as? String {
                        errorDesc = "\(msg) (HTTP \(status))"
                    }
                    completion(NSError(domain: "HDrive", code: status, userInfo: [NSLocalizedDescriptionKey: errorDesc]))
                }
            }
        }
        task.resume()
    }
    
    /// Klasör Oluşturur
    public func createFolder(at remotePath: String, completion: @escaping (Error?) -> Void) {
        if config.storageProtocol == .s3 { s3Operation({ try await $0.createFolder(remotePath) }, completion: completion); return }

        if config.storageProtocol == .googleDrive {
            let folderName = (remotePath as NSString).lastPathComponent
            let parentPath = (remotePath as NSString).deletingLastPathComponent
            var cleanParent = parentPath.trimmingCharacters(in: CharacterSet(charactersIn: "/. \t\n\r"))
            if cleanParent.isEmpty || cleanParent == "." {
                cleanParent = "root"
            }
            guard let url = URL(string: "https://www.googleapis.com/drive/v3/files?supportsAllDrives=true") else { return }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            if let auth = authHeader { req.setValue(auth, forHTTPHeaderField: "Authorization") }
            req.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            var meta: [String: Any] = [
                "name": folderName,
                "mimeType": "application/vnd.google-apps.folder"
            ]
            if cleanParent != "root" && !cleanParent.isEmpty {
                meta["parents"] = [cleanParent]
            }
            req.httpBody = try? JSONSerialization.data(withJSONObject: meta)
            session.dataTask(with: req) { _, response, error in
                let status = (response as? HTTPURLResponse)?.statusCode ?? 500
                DispatchQueue.main.async {
                    if status == 200 || status == 201 { completion(nil) }
                    else { completion(error ?? NSError(domain: "HDrive", code: status, userInfo: [NSLocalizedDescriptionKey: "Google Drive klasör oluşturulamadı (HTTP \(status))"])) }
                }
            }.resume()
            return
        }
        if config.storageProtocol == .oneDrive {
            let folderName = (remotePath as NSString).lastPathComponent
            let parentPath = (remotePath as NSString).deletingLastPathComponent
            let cleanParent = parentPath.trimmingCharacters(in: CharacterSet(charactersIn: "/. \t\n\r"))
            let endpoint = (cleanParent.isEmpty || cleanParent == "root" || cleanParent == ".")
                ? "https://graph.microsoft.com/v1.0/me/drive/root/children"
                : "https://graph.microsoft.com/v1.0/me/drive/items/\(cleanParent)/children"
            guard let url = URL(string: endpoint) else { return }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            if let auth = authHeader { req.setValue(auth, forHTTPHeaderField: "Authorization") }
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let meta: [String: Any] = [
                "name": folderName,
                "folder": [String: Any]()
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: meta)
            session.dataTask(with: req) { _, response, error in
                let status = (response as? HTTPURLResponse)?.statusCode ?? 500
                DispatchQueue.main.async {
                    if status == 200 || status == 201 { completion(nil) }
                    else { completion(error ?? NSError(domain: "HDrive", code: status, userInfo: [NSLocalizedDescriptionKey: "OneDrive klasör oluşturulamadı"])) }
                }
            }.resume()
            return
        }
        
        if config.storageProtocol == .ftp { MobileFtpClient.createFtpFolder(config: config, at: remotePath, completion: completion); return }
        if config.storageProtocol == .sftp { completion(NSError(domain: "HDrive", code: 501, userInfo: [NSLocalizedDescriptionKey: "SFTP iOS sürümünde henüz desteklenmiyor. Lütfen FTP/FTPS, WebDAV veya S3 kullanın."])); return }
        if config.storageProtocol == .smb {
            ensureSmbMounted { result in
                switch result {
                case .success(let volURL):
                    DispatchQueue.global(qos: .userInitiated).async {
                        let cleanPath = remotePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        let targetURL = volURL.appendingPathComponent(cleanPath)
                        do {
                            try FileManager.default.createDirectory(at: targetURL, withIntermediateDirectories: true)
                            DispatchQueue.main.async { completion(nil) }
                        } catch {
                            DispatchQueue.main.async { completion(error) }
                        }
                    }
                case .failure(let err):
                    DispatchQueue.main.async {
                        completion(err)
                    }
                }
            }
            return
        }
        
        guard let targetURL = buildURL(for: remotePath) else {
            completion(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz klasör adresi"]))
            return
        }
        
        var request = URLRequest(url: targetURL)
        request.httpMethod = "MKCOL"
        if let auth = authHeader {
            request.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        
        session.dataTask(with: request) { _, response, error in
            if let error = error {
                DispatchQueue.main.async { completion(error) }
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 500
            DispatchQueue.main.async {
                if status == 201 || status == 200 || status == 405 {
                    completion(nil)
                } else {
                    completion(NSError(domain: "HDrive", code: status, userInfo: [NSLocalizedDescriptionKey: "Klasör oluşturulamadı: \(status)"]))
                }
            }
        }.resume()
    }
    
    /// Dosya/Klasör Siler (DELETE)
    public func delete(at remotePath: String, isDirectory: Bool = false, completion: @escaping (Error?) -> Void) {
        if config.storageProtocol == .s3 { s3Operation({ try await $0.delete(remotePath, isDirectory: isDirectory) }, completion: completion); return }

        if config.storageProtocol == .googleDrive {
            let fileId = (remotePath as NSString).lastPathComponent
            guard let url = URL(string: "https://www.googleapis.com/drive/v3/files/\(fileId)?supportsAllDrives=true") else { return }
            var req = URLRequest(url: url)
            req.httpMethod = "DELETE"
            if let auth = authHeader { req.setValue(auth, forHTTPHeaderField: "Authorization") }
            session.dataTask(with: req) { _, response, error in
                let status = (response as? HTTPURLResponse)?.statusCode ?? 500
                DispatchQueue.main.async {
                    if status == 204 || status == 200 { completion(nil) }
                    else { completion(error ?? NSError(domain: "HDrive", code: status, userInfo: [NSLocalizedDescriptionKey: "Google Drive dosya silinemedi"])) }
                }
            }.resume()
            return
        }
        if config.storageProtocol == .oneDrive {
            let itemId = (remotePath as NSString).lastPathComponent
            guard let url = URL(string: "https://graph.microsoft.com/v1.0/me/drive/items/\(itemId)") else { return }
            var req = URLRequest(url: url)
            req.httpMethod = "DELETE"
            if let auth = authHeader { req.setValue(auth, forHTTPHeaderField: "Authorization") }
            session.dataTask(with: req) { _, response, error in
                let status = (response as? HTTPURLResponse)?.statusCode ?? 500
                DispatchQueue.main.async {
                    if status == 204 || status == 200 { completion(nil) }
                    else { completion(error ?? NSError(domain: "HDrive", code: status, userInfo: [NSLocalizedDescriptionKey: "OneDrive dosya silinemedi"])) }
                }
            }.resume()
            return
        }
        
        if config.storageProtocol == .ftp { MobileFtpClient.deleteFtp(config: config, at: remotePath, isDirectory: isDirectory, completion: completion); return }
        if config.storageProtocol == .sftp { completion(NSError(domain: "HDrive", code: 501, userInfo: [NSLocalizedDescriptionKey: "SFTP iOS sürümünde henüz desteklenmiyor. Lütfen FTP/FTPS, WebDAV veya S3 kullanın."])); return }
        if config.storageProtocol == .smb {
            ensureSmbMounted { result in
                switch result {
                case .success(let volURL):
                    DispatchQueue.global(qos: .userInitiated).async {
                        let cleanPath = remotePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        let targetURL = volURL.appendingPathComponent(cleanPath)
                        do {
                            if FileManager.default.fileExists(atPath: targetURL.path) {
                                try FileManager.default.removeItem(at: targetURL)
                            }
                            DispatchQueue.main.async { completion(nil) }
                        } catch {
                            DispatchQueue.main.async { completion(error) }
                        }
                    }
                case .failure(let err):
                    DispatchQueue.main.async {
                        completion(err)
                    }
                }
            }
            return
        }
        
        var path = remotePath
        if isDirectory && !path.hasSuffix("/") {
            path += "/"
        }
        guard let targetURL = buildURL(for: path) else {
            completion(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz silme adresi"]))
            return
        }
        
        var request = URLRequest(url: targetURL)
        request.httpMethod = "DELETE"
        if let auth = authHeader {
            request.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        request.setValue("infinity", forHTTPHeaderField: "Depth")
        
        session.dataTask(with: request) { _, response, error in
            if let error = error {
                DispatchQueue.main.async { completion(error) }
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 500
            DispatchQueue.main.async {
                if (200...299).contains(status) || status == 404 || status == 204 {
                    completion(nil)
                } else {
                    completion(NSError(domain: "HDrive", code: status, userInfo: [NSLocalizedDescriptionKey: "Silme hatası: \(status)"]))
                }
            }
        }.resume()
    }
    
    /// Dosya veya klasör adını değiştirir / taşır (MOVE)
    public func move(from sourcePath: String, to destinationPath: String, overwrite: Bool = false, completion: @escaping (Error?) -> Void) {
        if config.storageProtocol == .s3 { s3Operation({ try await $0.move(sourcePath, to: destinationPath, overwrite: overwrite) }, completion: completion); return }

        if config.storageProtocol == .ftp { MobileFtpClient.renameFtp(config: config, from: sourcePath, to: destinationPath, completion: completion); return }
        if config.storageProtocol == .sftp { completion(NSError(domain: "HDrive", code: 501, userInfo: [NSLocalizedDescriptionKey: "SFTP iOS sürümünde henüz desteklenmiyor. Lütfen FTP/FTPS, WebDAV veya S3 kullanın."])); return }
        if config.storageProtocol == .smb {
            ensureSmbMounted { result in
                switch result {
                case .success(let volURL):
                    DispatchQueue.global(qos: .userInitiated).async {
                        let cleanSrc = sourcePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        let cleanDst = destinationPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        let srcURL = volURL.appendingPathComponent(cleanSrc)
                        let dstURL = volURL.appendingPathComponent(cleanDst)
                        do {
                            if overwrite && FileManager.default.fileExists(atPath: dstURL.path) {
                                try FileManager.default.removeItem(at: dstURL)
                            }
                            let parent = dstURL.deletingLastPathComponent()
                            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                            try FileManager.default.moveItem(at: srcURL, to: dstURL)
                            DispatchQueue.main.async { completion(nil) }
                        } catch {
                            DispatchQueue.main.async { completion(error) }
                        }
                    }
                case .failure(let err):
                    DispatchQueue.main.async {
                        completion(err)
                    }
                }
            }
            return
        }
        
        guard let sourceURL = buildURL(for: sourcePath),
              let destURL = buildURL(for: destinationPath) else {
            completion(NSError(domain: "WebDAVClient", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz URL"]))
            return
        }
        
        var request = URLRequest(url: sourceURL)
        request.httpMethod = "MOVE"
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        request.setValue(destURL.absoluteString, forHTTPHeaderField: "Destination")
        request.setValue(overwrite ? "T" : "F", forHTTPHeaderField: "Overwrite")
        
        session.dataTask(with: request) { _, response, error in
            if let error = error {
                DispatchQueue.main.async { completion(error) }
                return
            }
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                DispatchQueue.main.async { completion(nil) }
            } else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                DispatchQueue.main.async {
                    completion(NSError(domain: "WebDAVClient", code: code, userInfo: [NSLocalizedDescriptionKey: "Yeniden adlandırma başarısız: HTTP \(code)"]))
                }
            }
        }.resume()
    }
    
    /// Dosya veya klasörü kopyalar (COPY)
    public func copy(from sourcePath: String, to destinationPath: String, overwrite: Bool = false, completion: @escaping (Error?) -> Void) {
        if config.storageProtocol == .s3 { s3Operation({ try await $0.copy(sourcePath, to: destinationPath, overwrite: overwrite) }, completion: completion); return }

        guard let sourceURL = buildURL(for: sourcePath),
              let destURL = buildURL(for: destinationPath) else {
            completion(NSError(domain: "WebDAVClient", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz URL"]))
            return
        }
        
        var request = URLRequest(url: sourceURL)
        request.httpMethod = "COPY"
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        request.setValue(destURL.absoluteString, forHTTPHeaderField: "Destination")
        request.setValue(overwrite ? "T" : "F", forHTTPHeaderField: "Overwrite")
        
        session.dataTask(with: request) { _, response, error in
            if let error = error {
                DispatchQueue.main.async { completion(error) }
                return
            }
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                DispatchQueue.main.async { completion(nil) }
            } else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                DispatchQueue.main.async {
                    completion(NSError(domain: "WebDAVClient", code: code, userInfo: [NSLocalizedDescriptionKey: "Kopyalama başarısız: HTTP \(code)"]))
                }
            }
        }.resume()
    }
    
    /// RFC 4331 Depolama Alanı ve Kota Bilgisi Sorgular
    public func fetchQuota(completion: @escaping (Result<StorageQuota, Error>) -> Void) {
        if config.storageProtocol == .googleDrive {
            guard let url = URL(string: "https://www.googleapis.com/drive/v3/about?fields=storageQuota,user") else {
                completion(.failure(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz Google Drive URL'si"])))
                return
            }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            if let auth = authHeader {
                request.setValue(auth, forHTTPHeaderField: "Authorization")
            }
            
            session.dataTask(with: request) { data, response, error in
                if let error = error {
                    DispatchQueue.main.async { completion(.failure(error)) }
                    return
                }
                guard let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let quotaDict = json["storageQuota"] as? [String: Any] else {
                    DispatchQueue.main.async { completion(.failure(NSError(domain: "HDrive", code: 500, userInfo: [NSLocalizedDescriptionKey: "Google Drive kota bilgisi alınamadı"]))) }
                    return
                }
                
                let usageStr = quotaDict["usage"] as? String ?? "\(quotaDict["usage"] as? Int64 ?? 0)"
                let usage = Int64(usageStr) ?? 0
                
                var limit: Int64 = 0
                if let lStr = quotaDict["limit"] as? String {
                    limit = Int64(lStr) ?? 0
                } else if let lNum = quotaDict["limit"] as? NSNumber {
                    limit = lNum.int64Value
                }
                
                let available = limit > usage ? (limit - usage) : 0
                let q = StorageQuota(usedBytes: usage, availableBytes: available)
                DispatchQueue.main.async { completion(.success(q)) }
            }.resume()
            return
        }
        
        if config.storageProtocol == .oneDrive {
            guard let url = URL(string: "https://graph.microsoft.com/v1.0/me/drive") else {
                completion(.failure(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz OneDrive URL'si"])))
                return
            }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            if let auth = authHeader {
                request.setValue(auth, forHTTPHeaderField: "Authorization")
            }
            
            session.dataTask(with: request) { data, response, error in
                if let error = error {
                    DispatchQueue.main.async { completion(.failure(error)) }
                    return
                }
                guard let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let quotaDict = json["quota"] as? [String: Any] else {
                    DispatchQueue.main.async { completion(.failure(NSError(domain: "HDrive", code: 500, userInfo: [NSLocalizedDescriptionKey: "OneDrive kota bilgisi alınamadı"]))) }
                    return
                }
                
                let total = (quotaDict["total"] as? NSNumber)?.int64Value ?? 0
                let used = (quotaDict["used"] as? NSNumber)?.int64Value ?? 0
                let remaining = (quotaDict["remaining"] as? NSNumber)?.int64Value ?? max(0, total - used)
                let q = StorageQuota(usedBytes: used, availableBytes: remaining)
                DispatchQueue.main.async { completion(.success(q)) }
            }.resume()
            return
        }
        
        if config.storageProtocol == .ftp || config.storageProtocol == .sftp { completion(.failure(NSError(domain: "HDrive", code: 404, userInfo: [NSLocalizedDescriptionKey: "Bu protokolde kota bilgisi yok"]))); return }
        if config.storageProtocol == .smb {
            if let quota = getSmbStorageQuota() {
                let used = max(0, quota.total - quota.free)
                let q = StorageQuota(usedBytes: used, availableBytes: quota.free)
                completion(.success(q))
            } else {
                ensureSmbMounted { result in
                    switch result {
                    case .success:
                        if let quota = self.getSmbStorageQuota() {
                            let used = max(0, quota.total - quota.free)
                            let q = StorageQuota(usedBytes: used, availableBytes: quota.free)
                            completion(.success(q))
                        } else {
                            completion(.failure(NSError(domain: "HDrive", code: 404, userInfo: [NSLocalizedDescriptionKey: "SMB depolama kapasitesi alınamadı"])))
                        }
                    case .failure(let err):
                        completion(.failure(err))
                    }
                }
            }
            return
        }
        
        guard let url = buildURL(for: "") else {
            completion(.failure(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz URL"])))
            return
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "PROPFIND"
        request.setValue("0", forHTTPHeaderField: "Depth")
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        
        let xmlBody = """
        <?xml version="1.0" encoding="utf-8" ?>
        <D:propfind xmlns:D="DAV:">
          <D:prop>
            <D:quota-available-bytes/>
            <D:quota-used-bytes/>
          </D:prop>
        </D:propfind>
        """
        request.httpBody = xmlBody.data(using: .utf8)
        
        session.dataTask(with: request) { data, response, error in
            if let error = error {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            guard let data = data else {
                DispatchQueue.main.async { completion(.failure(NSError(domain: "HDrive", code: 500, userInfo: [NSLocalizedDescriptionKey: "Kota verisi alınamadı"]))) }
                return
            }
            
            let parser = WebDAVQuotaParser()
            if let quota = parser.parse(data: data) {
                DispatchQueue.main.async { completion(.success(quota)) }
            } else {
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "HDrive", code: 404, userInfo: [NSLocalizedDescriptionKey: "Kota bilgisi sunucu tarafından desteklenmiyor"])))
                }
            }
        }.resume()
    }
}

// MARK: - RFC 4331 Depolama Kota Modeli
public struct StorageQuota {
    public let usedBytes: Int64
    public let availableBytes: Int64
    
    public init(usedBytes: Int64, availableBytes: Int64) {
        self.usedBytes = usedBytes
        self.availableBytes = availableBytes
    }
    
    public var totalBytes: Int64 {
        return usedBytes + availableBytes
    }
    
    public var usedPercentage: Double {
        guard totalBytes > 0 else { return 0.0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }
    
    public var formattedUsed: String {
        ByteCountFormatter.string(fromByteCount: usedBytes, countStyle: .file)
    }
    
    public var formattedTotal: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }
    
    public var formattedAvailable: String {
        ByteCountFormatter.string(fromByteCount: availableBytes, countStyle: .file)
    }
}

// MARK: - RFC 4331 XML Ayrıştırıcı
final class WebDAVQuotaParser: NSObject, XMLParserDelegate {
    private var usedBytes: Int64?
    private var availableBytes: Int64?
    private var currentElement = ""
    private var currentText = ""
    
    func parse(data: Data) -> StorageQuota? {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        
        if let used = usedBytes, let available = availableBytes {
            return StorageQuota(usedBytes: used, availableBytes: available)
        }
        return nil
    }
    
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String : String] = [:]) {
        let clean = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        currentElement = clean
        currentText = ""
    }
    
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let clean = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        if clean == "quota-used-bytes" {
            usedBytes = Int64(currentText)
        } else if clean == "quota-available-bytes" {
            availableBytes = Int64(currentText)
        }
    }
}

// MARK: - RFC 4918 WebDAV XML Ayrıştırıcı (Parser)
final class WebDAVXMLParser: NSObject, XMLParserDelegate {
    private let targetPath: String
    private var items: [RemoteFileItem] = []
    
    private var currentText = ""
    private var currentHref = ""
    private var currentDisplayName = ""
    private var currentContentLength: Int64 = 0
    private var currentContentType = ""
    private var currentLastModified: Date?
    private var currentIsDirectory = false
    
    private let rfc1123Formatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return df
    }()
    
    init(targetPath: String) {
        self.targetPath = targetPath
    }
    
    func parse(data: Data) -> [RemoteFileItem] {
        items.removeAll()
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return items
    }
    
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String : String] = [:]) {
        let cleanName = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        currentText = ""
        
        if cleanName == "response" {
            currentHref = ""
            currentDisplayName = ""
            currentContentLength = 0
            currentContentType = ""
            currentLastModified = nil
            currentIsDirectory = false
        } else if cleanName == "collection" {
            currentIsDirectory = true
        }
    }
    
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        // XMLParser can split text immediately before a Turkish character/entity.
        // Trimming each callback turns "AD " + "ÖZEL" into a different filename.
        currentText += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let text = String(data: CDATABlock, encoding: .utf8) { currentText += text }
    }
    
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let cleanName = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch cleanName {
        case "href": currentHref = text
        case "displayname": currentDisplayName = currentText
        case "getcontentlength": currentContentLength = Int64(text) ?? 0
        case "getcontenttype": currentContentType = text
        case "getlastmodified": currentLastModified = rfc1123Formatter.date(from: text)
        default: break
        }
        currentText = ""
        
        if cleanName == "response" {
            let decodedHref = URLComponents(string: currentHref)?.path ?? currentHref.removingPercentEncoding ?? currentHref
            var cleanHref = decodedHref
            if cleanHref.hasSuffix("/") && cleanHref.count > 1 {
                cleanHref.removeLast()
            }
            
            let name = currentDisplayName.isEmpty ? (cleanHref as NSString).lastPathComponent : currentDisplayName
            
            // İstek atılan ana klasörün kendisini sonuç listesine dahil etme
            let cleanTarget = targetPath.hasSuffix("/") && targetPath.count > 1 ? String(targetPath.dropLast()) : targetPath
            if cleanHref != cleanTarget && !name.isEmpty {
                let item = RemoteFileItem(
                    id: currentHref,
                    name: name,
                    href: currentHref,
                    isDirectory: currentIsDirectory,
                    size: currentContentLength,
                    modificationDate: currentLastModified,
                    contentType: currentContentType
                )
                items.append(item)
            }
        }
    }
}

extension WebDAVClient {
    public func cancelActiveTransfers() { session.getAllTasks { tasks in tasks.forEach { $0.cancel() } } }
    private func actionData(_ method: String, _ address: String, body: [String: Any]? = nil) async throws -> Data {
        let host = config.storageProtocol == .googleDrive ? "www.googleapis.com" : "graph.microsoft.com"
        guard config.storageProtocol == .googleDrive || config.storageProtocol == .oneDrive,
              let url = URL(string: address), url.scheme == "https", url.host == host,
              url.port == nil || url.port == 443 else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let body = body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await authorizedData(request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw NSError(domain: "HDrive.Action", code: (response as? HTTPURLResponse)?.statusCode ?? 0,
                          userInfo: [NSLocalizedDescriptionKey: "İşlem tamamlanamadı (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)). Erişim izinlerinizi kontrol edin."])
        }
        return data
    }
    public func renameItem(href: String, newName: String, parentPath: String, completion: @escaping (Error?) -> Void) {
        let name: String
        do { name = try LocalFileOperations.validName(newName) }
        catch { completion(error); return }
        if config.storageProtocol != .googleDrive && config.storageProtocol != .oneDrive {
            let destination = parentPath.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + name
            move(from: href, to: destination, overwrite: false, completion: completion)
            return
        }
        Task {
            do {
                let id = OAuthSession.encode(href.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
                let address = config.storageProtocol == .googleDrive
                    ? "https://www.googleapis.com/drive/v3/files/\(id)?supportsAllDrives=true"
                    : "https://graph.microsoft.com/v1.0/me/drive/items/\(id)"
                _ = try await actionData("PATCH", address, body: ["name": name])
                await MainActor.run { completion(nil) }
            } catch { await MainActor.run { completion(error) } }
        }
    }
    public func moveToTrash(href: String, isDirectory: Bool, completion: @escaping (Error?) -> Void) {
        guard config.storageProtocol == .googleDrive else { delete(at: href, isDirectory: isDirectory, completion: completion); return }
        Task {
            do {
                _ = try await actionData("PATCH", "https://www.googleapis.com/drive/v3/files/\(OAuthSession.encode(href))?supportsAllDrives=true", body: ["trashed": true])
                await MainActor.run { completion(nil) }
            } catch { await MainActor.run { completion(error) } }
        }
    }
    public func readOnlyLink(href: String, allowPublicAccess: Bool = false) async throws -> URL {
        let id = OAuthSession.encode(href)
        let data: Data
        if config.storageProtocol == .googleDrive {
            if allowPublicAccess {
                _ = try await actionData("POST", "https://www.googleapis.com/drive/v3/files/\(id)/permissions?supportsAllDrives=true", body: ["type": "anyone", "role": "reader"])
            }
            data = try await actionData("GET", "https://www.googleapis.com/drive/v3/files/\(id)?fields=webViewLink&supportsAllDrives=true")
        } else if config.storageProtocol == .oneDrive {
            data = try await actionData(allowPublicAccess ? "POST" : "GET",
                "https://graph.microsoft.com/v1.0/me/drive/items/\(id)" + (allowPublicAccess ? "/createLink" : ""),
                body: allowPublicAccess ? ["type": "view", "scope": "anonymous"] : nil)
        } else { throw URLError(.unsupportedURL) }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        let link = json["webViewLink"] as? String ?? json["webUrl"] as? String ?? (json["link"] as? [String: Any])?["webUrl"] as? String
        guard let link = link, let url = URL(string: link), url.scheme == "https" else { throw URLError(.cannotParseResponse) }
        return url
    }
    public func revokePublicLinks(href: String) async throws {
        let id = OAuthSession.encode(href)
        let base = config.storageProtocol == .googleDrive
            ? "https://www.googleapis.com/drive/v3/files/\(id)/permissions"
            : "https://graph.microsoft.com/v1.0/me/drive/items/\(id)/permissions"
        guard config.storageProtocol == .googleDrive || config.storageProtocol == .oneDrive else { throw URLError(.unsupportedURL) }
        let google = config.storageProtocol == .googleDrive
        let initial = base + (google ? "?fields=nextPageToken,permissions(id,type)&pageSize=100&supportsAllDrives=true" : "")
        var page: String? = initial, seen = Set<String>(), publicIDs: [String] = []
        while let address = page {
            guard seen.insert(address).inserted else { throw URLError(.cannotParseResponse) }
            let data = try await actionData("GET", address)
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            for permission in json[google ? "permissions" : "value"] as? [[String: Any]] ?? [] {
                let scope = (permission["link"] as? [String: Any])?["scope"] as? String
                if permission["type"] as? String == "anyone" || scope == "anonymous", let id = permission["id"] as? String { publicIDs.append(id) }
            }
            if google { page = (json["nextPageToken"] as? String).map { initial + "&pageToken=" + OAuthSession.encode($0) } }
            else { page = json["@odata.nextLink"] as? String }
        }
        for id in publicIDs { _ = try await actionData("DELETE", base + "/" + OAuthSession.encode(id) + (google ? "?supportsAllDrives=true" : "")) }
    }
    public func versions(href: String) async throws -> [CloudFileVersion] {
        let id = OAuthSession.encode(href)
        let google = config.storageProtocol == .googleDrive
        guard google || config.storageProtocol == .oneDrive else { throw URLError(.unsupportedURL) }
        var address: String? = google
            ? "https://www.googleapis.com/drive/v3/files/\(id)/revisions?fields=nextPageToken,revisions(id,modifiedTime,size)&pageSize=200"
            : "https://graph.microsoft.com/v1.0/me/drive/items/\(id)/versions"
        let initial = address!
        var result: [CloudFileVersion] = [], seen = Set<String>()
        while let page = address {
            guard seen.insert(page).inserted else { throw URLError(.cannotParseResponse) }
            let data = try await actionData("GET", page)
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            for row in json[google ? "revisions" : "value"] as? [[String: Any]] ?? [] {
                guard let id = row["id"] as? String else { continue }
                result.append(CloudFileVersion(id: id, modified: row[google ? "modifiedTime" : "lastModifiedDateTime"] as? String ?? "", canRestore: !google))
            }
            if google, let token = json["nextPageToken"] as? String { address = initial + "&pageToken=" + OAuthSession.encode(token) }
            else if !google { address = json["@odata.nextLink"] as? String }
            else { address = nil }
        }
        return result
    }
    public func restoreVersion(href: String, version: String) async throws {
        guard config.storageProtocol == .oneDrive else { throw URLError(.unsupportedURL) }
        _ = try await actionData("POST", "https://graph.microsoft.com/v1.0/me/drive/items/\(OAuthSession.encode(href))/versions/\(OAuthSession.encode(version))/restoreVersion", body: [:])
    }
    public func trashedFiles() async throws -> [CloudTrashItem] {
        guard config.storageProtocol == .googleDrive else { throw URLError(.unsupportedURL) }
        let initial = "https://www.googleapis.com/drive/v3/files?q=trashed%3Dtrue&fields=nextPageToken,files(id,name)&pageSize=1000"
        var address: String? = initial, result: [CloudTrashItem] = [], seen = Set<String>()
        while let page = address {
            guard seen.insert(page).inserted else { throw URLError(.cannotParseResponse) }
            let data = try await actionData("GET", page)
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            for row in json["files"] as? [[String: Any]] ?? [] {
                if let id = row["id"] as? String, let name = row["name"] as? String { result.append(CloudTrashItem(id: id, name: name)) }
            }
            address = (json["nextPageToken"] as? String).map { initial + "&pageToken=" + OAuthSession.encode($0) }
        }
        return result
    }
    public func restoreTrash(href: String) async throws {
        guard config.storageProtocol == .googleDrive else { throw URLError(.unsupportedURL) }
        _ = try await actionData("PATCH", "https://www.googleapis.com/drive/v3/files/\(OAuthSession.encode(href))?supportsAllDrives=true", body: ["trashed": false])
    }
}

extension WebDAVClient {
    public func replaceFile(href: String, localURL: URL, completion: @escaping (Error?) -> Void) {
        guard config.storageProtocol == .googleDrive || config.storageProtocol == .oneDrive else {
            uploadFile(localFileURL: localURL, toRemotePath: href, completion: completion); return
        }
        Task {
            do {
                let google = config.storageProtocol == .googleDrive
                let id = OAuthSession.encode(href.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
                let address = google ? "https://www.googleapis.com/upload/drive/v3/files/\(id)?uploadType=media&supportsAllDrives=true" : "https://graph.microsoft.com/v1.0/me/drive/items/\(id)/content"
                var request = URLRequest(url: URL(string: address)!)
                request.httpMethod = google ? "PATCH" : "PUT"
                request.setValue(authHeader, forHTTPHeaderField: "Authorization")
                request.setValue(UTType(filenameExtension: localURL.pathExtension)?.preferredMIMEType ?? "application/octet-stream", forHTTPHeaderField: "Content-Type")
                let (_, first) = try await session.upload(for: request, fromFile: localURL)
                var response = first
                if (first as? HTTPURLResponse)?.statusCode == 401 {
                    let resource = google ? "https://www.googleapis.com/drive/v3/files/\(id)?fields=id" : "https://graph.microsoft.com/v1.0/me/drive/items/\(id)?$select=id"
                    _ = try await authorizedData(URLRequest(url: URL(string: resource)!))
                    request.setValue(authHeader, forHTTPHeaderField: "Authorization")
                    (_, response) = try await session.upload(for: request, fromFile: localURL)
                }
                guard let status = response as? HTTPURLResponse, (200...299).contains(status.statusCode) else {
                    throw NSError(domain: "HDrive.Upload", code: (response as? HTTPURLResponse)?.statusCode ?? 0, userInfo: [NSLocalizedDescriptionKey: "Dosya güncellenemedi; erişim izinlerinizi kontrol edin."])
                }
                await MainActor.run { completion(nil) }
            } catch { await MainActor.run { completion(error) } }
        }
    }
}

extension WebDAVClient {
    public func moveItem(href: String, name: String, toFolder: String) async throws {
        let id = OAuthSession.encode(href.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        if config.storageProtocol == .googleDrive {
            let data = try await actionData("GET", "https://www.googleapis.com/drive/v3/files/\(id)?fields=parents&supportsAllDrives=true")
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            let parents = json["parents"] as? [String] ?? []
            let parent = toFolder.isEmpty ? "root" : toFolder
            _ = try await actionData("PATCH", "https://www.googleapis.com/drive/v3/files/\(id)?addParents=\(OAuthSession.encode(parent))&removeParents=\(OAuthSession.encode(parents.joined(separator: ",")))&supportsAllDrives=true", body: [:])
        } else if config.storageProtocol == .oneDrive {
            var parent = toFolder
            if parent.isEmpty || parent == "root" {
                let data = try await actionData("GET", "https://graph.microsoft.com/v1.0/me/drive/root?$select=id")
                let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
                guard let rootID = json["id"] as? String else { throw URLError(.cannotParseResponse) }; parent = rootID
            }
            _ = try await actionData("PATCH", "https://graph.microsoft.com/v1.0/me/drive/items/\(id)", body: ["parentReference": ["id": parent]])
        } else {
            let target = toFolder.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + (try LocalFileOperations.validName(name))
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                move(from: href, to: target, overwrite: false) { error in
                    if let error = error { continuation.resume(throwing: error) } else { continuation.resume() }
                }
            }
        }
    }
}

// MARK: - iOS FTP / FTPS İstemcisi (Network.framework)
public enum MobileFtpClient {
    private static func parseEndpoint(config: CloudreveServerConfig) -> (host: String, port: UInt16, basePath: String, useTLS: Bool) {
        let raw = config.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = raw.lowercased()
        let useTLS = lower.hasPrefix("ftps://")
        let normalized = raw.contains("://") ? raw : "ftp://\(raw)"
        let url = URL(string: normalized)
        let host = url?.host ?? raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let port = UInt16(url?.port ?? (useTLS ? 990 : 21))
        let base = (url?.path ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return (host, port, base, useTLS)
    }

    private static func fullRemotePath(basePath: String, relativePath: String) -> String {
        let cleanRel = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if basePath.isEmpty && cleanRel.isEmpty { return "/" }
        if basePath.isEmpty { return "/\(cleanRel)" }
        if cleanRel.isEmpty { return "/\(basePath)" }
        return "/\(basePath)/\(cleanRel)"
    }

    private final class FtpSession {
        let host: String
        let port: UInt16
        let useTLS: Bool
        let username: String
        let password: String
        private var conn: NWConnection?
        private let queue = DispatchQueue(label: "com.halilsak.hdrive.ftp")
        private var buffer = Data()

        init(config: CloudreveServerConfig) {
            let ep = parseEndpoint(config: config)
            self.host = ep.host
            self.port = ep.port
            self.useTLS = ep.useTLS
            self.username = config.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "anonymous" : config.username.trimmingCharacters(in: .whitespacesAndNewlines)
            self.password = config.password.isEmpty && self.username == "anonymous" ? "anonymous@" : config.password
        }

        func connect() async throws {
            let params: NWParameters = useTLS ? .tls : .tcp
            let nwHost = NWEndpoint.Host(host)
            guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                throw NSError(domain: "HDriveFTP", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz FTP portu"])
            }
            let c = NWConnection(host: nwHost, port: nwPort, using: params)
            self.conn = c
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                nonisolated(unsafe) var resumed = false
                c.stateUpdateHandler = { state in
                    guard !resumed else { return }
                    switch state {
                    case .ready:
                        resumed = true; cont.resume()
                    case .failed(let err):
                        resumed = true; cont.resume(throwing: err)
                    case .cancelled:
                        resumed = true; cont.resume(throwing: CancellationError())
                    default: break
                    }
                }
                c.start(queue: queue)
            }
            let welcome = try await readResponse()
            guard welcome.code < 400 else {
                throw NSError(domain: "HDriveFTP", code: welcome.code, userInfo: [NSLocalizedDescriptionKey: welcome.text])
            }
            let uResp = try await sendCommand("USER \(username)")
            if uResp.code == 331 || uResp.code == 332 {
                let pResp = try await sendCommand("PASS \(password)")
                guard pResp.code < 400 else {
                    throw NSError(domain: "HDriveFTP", code: pResp.code, userInfo: [NSLocalizedDescriptionKey: "FTP giriş başarısız: \(pResp.text)"])
                }
            } else if uResp.code >= 400 {
                throw NSError(domain: "HDriveFTP", code: uResp.code, userInfo: [NSLocalizedDescriptionKey: uResp.text])
            }
            _ = try await sendCommand("TYPE I")
        }

        func close() {
            _ = conn?.cancel()
            conn = nil
        }

        func sendCommand(_ cmd: String) async throws -> (code: Int, text: String) {
            guard let conn = conn else { throw URLError(.notConnectedToInternet) }
            let data = Data((cmd + "\r\n").utf8)
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                conn.send(content: data, completion: .contentProcessed { err in
                    if let err = err { cont.resume(throwing: err) } else { cont.resume() }
                })
            }
            return try await readResponse()
        }

        private func readResponse() async throws -> (code: Int, text: String) {
            var lines: [String] = []
            while true {
                let line = try await readLine()
                lines.append(line)
                if line.count >= 4 {
                    let prefix = String(line.prefix(3))
                    let sep = line[line.index(line.startIndex, offsetBy: 3)]
                    if let code = Int(prefix), sep == " " {
                        return (code, lines.joined(separator: "\n"))
                    }
                } else if line.count == 3, let code = Int(line) {
                    return (code, lines.joined(separator: "\n"))
                }
            }
        }

        private func readLine() async throws -> String {
            while true {
                if let range = buffer.range(of: Data([0x0A])) {
                    let lineData = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
                    buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                    return String(data: lineData, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) ?? ""
                }
                guard let conn = conn else { throw URLError(.cannotParseResponse) }
                let chunk: Data = try await withCheckedThrowingContinuation { cont in
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, isComplete, err in
                        if let err = err { cont.resume(throwing: err) }
                        else if let data = data, !data.isEmpty { cont.resume(returning: data) }
                        else if isComplete { cont.resume(throwing: URLError(.networkConnectionLost)) }
                        else { cont.resume(returning: Data()) }
                    }
                }
                if !chunk.isEmpty { buffer.append(chunk) }
            }
        }

        func openPassiveDataConnection() async throws -> NWConnection {
            let pasv = try await sendCommand("PASV")
            guard pasv.code == 227,
                  let openParen = pasv.text.lastIndex(of: "("),
                  let closeParen = pasv.text.lastIndex(of: ")"),
                  openParen < closeParen else {
                throw NSError(domain: "HDriveFTP", code: pasv.code, userInfo: [NSLocalizedDescriptionKey: "PASV açılamadı: \(pasv.text)"])
            }
            let nums = pasv.text[pasv.text.index(after: openParen)..<closeParen]
                .split(separator: ",")
                .compactMap { UInt16($0.trimmingCharacters(in: .whitespaces)) }
            guard nums.count == 6 else { throw URLError(.cannotParseResponse) }
            let dataPort = nums[4] * 256 + nums[5]
            let params: NWParameters = useTLS ? .tls : .tcp
            guard let nwPort = NWEndpoint.Port(rawValue: dataPort) else { throw URLError(.badURL) }
            let dataConn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                nonisolated(unsafe) var resumed = false
                dataConn.stateUpdateHandler = { state in
                    guard !resumed else { return }
                    switch state {
                    case .ready: resumed = true; cont.resume()
                    case .failed(let err): resumed = true; cont.resume(throwing: err)
                    default: break
                    }
                }
                dataConn.start(queue: queue)
            }
            return dataConn
        }

        func receiveAll(from dataConn: NWConnection) async throws -> Data {
            var out = Data()
            while true {
                let (chunk, done): (Data, Bool) = try await withCheckedThrowingContinuation { cont in
                    dataConn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, err in
                        if let err = err { cont.resume(throwing: err) }
                        else { cont.resume(returning: (data ?? Data(), isComplete)) }
                    }
                }
                if !chunk.isEmpty { out.append(chunk) }
                if done { break }
            }
            dataConn.cancel()
            return out
        }
    }

    public static func testFtp(config: CloudreveServerConfig, completion: @escaping (Bool, String) -> Void) {
        Task {
            let s = FtpSession(config: config)
            do {
                try await s.connect()
                let pwd = try await s.sendCommand("PWD")
                s.close()
                await MainActor.run { completion(true, "FTP bağlantısı başarılı! (\(pwd.text))") }
            } catch {
                s.close()
                await MainActor.run { completion(false, "FTP bağlantı hatası: \(error.localizedDescription)") }
            }
        }
    }

    public static func listFtp(config: CloudreveServerConfig, at relativePath: String, completion: @escaping (Result<[RemoteFileItem], Error>) -> Void) {
        Task {
            let ep = parseEndpoint(config: config)
            let remoteDir = fullRemotePath(basePath: ep.basePath, relativePath: relativePath)
            let cleanRel = relativePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let s = FtpSession(config: config)
            do {
                try await s.connect()
                let dataConn = try await s.openPassiveDataConnection()
                let listResp = try await s.sendCommand("LIST \(remoteDir)")
                guard listResp.code < 400 else {
                    dataConn.cancel()
                    throw NSError(domain: "HDriveFTP", code: listResp.code, userInfo: [NSLocalizedDescriptionKey: listResp.text])
                }
                let rawData = try await s.receiveAll(from: dataConn)
                _ = try? await s.sendCommand("QUIT")
                s.close()
                let text = String(data: rawData, encoding: .utf8) ?? ""
                let items = parseListing(text, relativeParent: cleanRel)
                await MainActor.run { completion(.success(items)) }
            } catch {
                s.close()
                await MainActor.run { completion(.failure(error)) }
            }
        }
    }

    private static func parseListing(_ output: String, relativeParent: String) -> [RemoteFileItem] {
        var items: [RemoteFileItem] = []
        let lines = output.components(separatedBy: .newlines)
        for raw in lines {
            let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.isEmpty { continue }
            let parts = line.split(maxSplits: 8, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.count >= 9 && (parts[0].hasPrefix("d") || parts[0].hasPrefix("-") || parts[0].hasPrefix("l")) {
                var name = String(parts[8])
                if name == "." || name == ".." { continue }
                if parts[0].hasPrefix("l"), let arrow = name.range(of: " -> ") {
                    name = String(name[..<arrow.lowerBound])
                }
                let isDir = parts[0].hasPrefix("d")
                let size = Int64(parts[4]) ?? 0
                let href = relativeParent.isEmpty ? name : "\(relativeParent)/\(name)"
                items.append(RemoteFileItem(id: href, name: name, href: href, isDirectory: isDir, size: isDir ? 0 : size, modificationDate: nil, contentType: nil))
            }
        }
        return items
    }

    public static func downloadFtp(config: CloudreveServerConfig, href: String, to localDestination: URL, completion: @escaping (Error?) -> Void) {
        Task {
            let ep = parseEndpoint(config: config)
            let remotePath = fullRemotePath(basePath: ep.basePath, relativePath: href)
            let s = FtpSession(config: config)
            do {
                try await s.connect()
                let dataConn = try await s.openPassiveDataConnection()
                let resp = try await s.sendCommand("RETR \(remotePath)")
                guard resp.code < 400 else {
                    dataConn.cancel()
                    throw NSError(domain: "HDriveFTP", code: resp.code, userInfo: [NSLocalizedDescriptionKey: resp.text])
                }
                let data = try await s.receiveAll(from: dataConn)
                try FileManager.default.createDirectory(at: localDestination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: localDestination)
                s.close()
                await MainActor.run { completion(nil) }
            } catch {
                s.close()
                await MainActor.run { completion(error) }
            }
        }
    }

    public static func uploadFtp(config: CloudreveServerConfig, localFile: URL, toRemotePath: String, completion: @escaping (Error?) -> Void) {
        Task {
            let ep = parseEndpoint(config: config)
            let remotePath = fullRemotePath(basePath: ep.basePath, relativePath: toRemotePath)
            let s = FtpSession(config: config)
            do {
                let data = try Data(contentsOf: localFile)
                try await s.connect()
                let dataConn = try await s.openPassiveDataConnection()
                let resp = try await s.sendCommand("STOR \(remotePath)")
                guard resp.code < 400 else {
                    dataConn.cancel()
                    throw NSError(domain: "HDriveFTP", code: resp.code, userInfo: [NSLocalizedDescriptionKey: resp.text])
                }
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    dataConn.send(content: data, isComplete: true, completion: .contentProcessed { err in
                        dataConn.cancel()
                        if let err = err { cont.resume(throwing: err) } else { cont.resume() }
                    })
                }
                s.close()
                await MainActor.run { completion(nil) }
            } catch {
                s.close()
                await MainActor.run { completion(error) }
            }
        }
    }

    public static func createFtpFolder(config: CloudreveServerConfig, at remotePath: String, completion: @escaping (Error?) -> Void) {
        Task {
            let ep = parseEndpoint(config: config)
            let full = fullRemotePath(basePath: ep.basePath, relativePath: remotePath)
            let s = FtpSession(config: config)
            do {
                try await s.connect()
                let resp = try await s.sendCommand("MKD \(full)")
                s.close()
                guard resp.code < 400 else {
                    throw NSError(domain: "HDriveFTP", code: resp.code, userInfo: [NSLocalizedDescriptionKey: resp.text])
                }
                await MainActor.run { completion(nil) }
            } catch {
                s.close()
                await MainActor.run { completion(error) }
            }
        }
    }

    public static func deleteFtp(config: CloudreveServerConfig, at remotePath: String, isDirectory: Bool, completion: @escaping (Error?) -> Void) {
        Task {
            let ep = parseEndpoint(config: config)
            let full = fullRemotePath(basePath: ep.basePath, relativePath: remotePath)
            let s = FtpSession(config: config)
            do {
                try await s.connect()
                let resp = try await s.sendCommand("\(isDirectory ? "RMD" : "DELE") \(full)")
                s.close()
                guard resp.code < 400 else {
                    throw NSError(domain: "HDriveFTP", code: resp.code, userInfo: [NSLocalizedDescriptionKey: resp.text])
                }
                await MainActor.run { completion(nil) }
            } catch {
                s.close()
                await MainActor.run { completion(error) }
            }
        }
    }

    public static func renameFtp(config: CloudreveServerConfig, from sourcePath: String, to destinationPath: String, completion: @escaping (Error?) -> Void) {
        Task {
            let ep = parseEndpoint(config: config)
            let src = fullRemotePath(basePath: ep.basePath, relativePath: sourcePath)
            let dst = fullRemotePath(basePath: ep.basePath, relativePath: destinationPath)
            let s = FtpSession(config: config)
            do {
                try await s.connect()
                let r1 = try await s.sendCommand("RNFR \(src)")
                guard r1.code < 400 else { throw NSError(domain: "HDriveFTP", code: r1.code, userInfo: [NSLocalizedDescriptionKey: r1.text]) }
                let r2 = try await s.sendCommand("RNTO \(dst)")
                s.close()
                guard r2.code < 400 else { throw NSError(domain: "HDriveFTP", code: r2.code, userInfo: [NSLocalizedDescriptionKey: r2.text]) }
                await MainActor.run { completion(nil) }
            } catch {
                s.close()
                await MainActor.run { completion(error) }
            }
        }
    }
}
