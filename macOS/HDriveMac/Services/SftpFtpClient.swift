//
//  SftpFtpClient.swift
//  HDriveMac - SFTP (SSH) ve FTP/FTPS İstemcisi
//

import Foundation

enum SftpFtpClient {
    private struct Endpoint {
        let scheme: String
        let host: String
        let port: Int
        let basePath: String
    }

    private static func parseEndpoint(config: CloudreveServerConfig, defaultScheme: String, defaultPort: Int) -> Endpoint? {
        var raw = config.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.contains("://") {
            raw = "\(defaultScheme)://\(raw)"
        }
        guard let url = URL(string: raw), let host = url.host, !host.isEmpty else { return nil }
        let scheme = (url.scheme ?? defaultScheme).lowercased()
        let port = url.port ?? (scheme == "ftps" ? 990 : defaultPort)
        let basePath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return Endpoint(scheme: scheme, host: host, port: port, basePath: basePath)
    }

    private static func joinRemotePath(_ base: String, _ relative: String) -> String {
        let cleanBase = base.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let cleanRel = relative.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if cleanBase.isEmpty { return cleanRel.isEmpty ? "/" : "/\(cleanRel)" }
        if cleanRel.isEmpty { return "/\(cleanBase)" }
        return "/\(cleanBase)/\(cleanRel)"
    }

    private static func sftpQuote(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    // MARK: - SFTP (macOS /usr/bin/sftp)
    static func testSftp(config: CloudreveServerConfig, completion: @escaping (Bool, String) -> Void) {
        runSftpBatch(config: config, commands: ["pwd"]) { result in
            switch result {
            case .success:
                completion(true, "✅ SFTP (SSH) sunucusuna başarıyla bağlanıldı!")
            case .failure(let err):
                completion(false, "❌ SFTP Bağlantı Hatası: \(err.localizedDescription)")
            }
        }
    }

    static func listSftp(config: CloudreveServerConfig, at path: String, completion: @escaping (Result<[RemoteFileItem], Error>) -> Void) {
        guard let ep = parseEndpoint(config: config, defaultScheme: "sftp", defaultPort: 22) else {
            completion(.failure(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz SFTP sunucu adresi."])))
            return
        }
        let targetDir = joinRemotePath(ep.basePath, path)
        let cleanRel = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        runSftpBatch(config: config, commands: ["ls -la \(sftpQuote(targetDir))"]) { result in
            switch result {
            case .success(let output):
                let items = parseUnixListOutput(output, parentRel: cleanRel)
                completion(.success(items))
            case .failure(let err):
                completion(.failure(err))
            }
        }
    }

    static func downloadSftp(config: CloudreveServerConfig, href: String, to localDestination: URL, completion: @escaping (Error?) -> Void) {
        guard let ep = parseEndpoint(config: config, defaultScheme: "sftp", defaultPort: 22) else {
            completion(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz SFTP adresi."]))
            return
        }
        let remotePath = joinRemotePath(ep.basePath, href)
        let staging = localDestination.deletingLastPathComponent().appendingPathComponent(".hdrive-sftp-\(UUID().uuidString).part")
        try? FileManager.default.createDirectory(at: staging.deletingLastPathComponent(), withIntermediateDirectories: true)
        runSftpBatch(config: config, commands: ["get \(sftpQuote(remotePath)) \(sftpQuote(staging.path))"]) { result in
            switch result {
            case .success:
                do {
                    try SafeFileStorage.installFile(source: staging, destination: localDestination)
                    completion(nil)
                } catch {
                    try? FileManager.default.removeItem(at: staging)
                    completion(error)
                }
            case .failure(let err):
                try? FileManager.default.removeItem(at: staging)
                completion(err)
            }
        }
    }

    static func uploadSftp(config: CloudreveServerConfig, localFile: URL, toRemotePath: String, completion: @escaping (Error?) -> Void) {
        guard let ep = parseEndpoint(config: config, defaultScheme: "sftp", defaultPort: 22) else {
            completion(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz SFTP adresi."]))
            return
        }
        let remotePath = joinRemotePath(ep.basePath, toRemotePath)
        runSftpBatch(config: config, commands: ["put \(sftpQuote(localFile.path)) \(sftpQuote(remotePath))"]) { result in
            switch result {
            case .success: completion(nil)
            case .failure(let err): completion(err)
            }
        }
    }

    static func createSftpFolder(config: CloudreveServerConfig, at path: String, completion: @escaping (Error?) -> Void) {
        guard let ep = parseEndpoint(config: config, defaultScheme: "sftp", defaultPort: 22) else {
            completion(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz SFTP adresi."]))
            return
        }
        let remotePath = joinRemotePath(ep.basePath, path)
        runSftpBatch(config: config, commands: ["mkdir \(sftpQuote(remotePath))"]) { result in
            switch result {
            case .success: completion(nil)
            case .failure(let err): completion(err)
            }
        }
    }

    static func deleteSftp(config: CloudreveServerConfig, at path: String, isDirectory: Bool, completion: @escaping (Error?) -> Void) {
        guard let ep = parseEndpoint(config: config, defaultScheme: "sftp", defaultPort: 22) else {
            completion(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz SFTP adresi."]))
            return
        }
        let remotePath = joinRemotePath(ep.basePath, path)
        let cmd = isDirectory ? "rmdir \(sftpQuote(remotePath))" : "rm \(sftpQuote(remotePath))"
        runSftpBatch(config: config, commands: [cmd]) { result in
            switch result {
            case .success: completion(nil)
            case .failure(let err): completion(err)
            }
        }
    }

    static func renameSftp(config: CloudreveServerConfig, from sourcePath: String, to destinationPath: String, completion: @escaping (Error?) -> Void) {
        guard let ep = parseEndpoint(config: config, defaultScheme: "sftp", defaultPort: 22) else {
            completion(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz SFTP adresi."]))
            return
        }
        let src = joinRemotePath(ep.basePath, sourcePath)
        let dst = joinRemotePath(ep.basePath, destinationPath)
        runSftpBatch(config: config, commands: ["rename \(sftpQuote(src)) \(sftpQuote(dst))"]) { result in
            switch result {
            case .success: completion(nil)
            case .failure(let err): completion(err)
            }
        }
    }

    private static func runSftpBatch(config: CloudreveServerConfig, commands: [String], completion: @escaping (Result<String, Error>) -> Void) {
        guard let ep = parseEndpoint(config: config, defaultScheme: "sftp", defaultPort: 22) else {
            completion(.failure(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz SFTP sunucu adresi."])))
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/sftp")
            var args = [
                "-P", "\(ep.port)",
                "-o", "StrictHostKeyChecking=accept-new",
                "-o", "ConnectTimeout=12"
            ]
            let keyPath = config.sshKeyPath.trimmingCharacters(in: .whitespacesAndNewlines)
            var askpassURL: URL? = nil
            var env = ProcessInfo.processInfo.environment

            if !keyPath.isEmpty {
                let expanded = (keyPath as NSString).expandingTildeInPath
                args += ["-i", expanded, "-o", "BatchMode=yes"]
            } else if !config.password.isEmpty {
                args += ["-o", "PreferredAuthentications=password,keyboard-interactive"]
                let tempScript = FileManager.default.temporaryDirectory.appendingPathComponent("hdrive-askpass-\(UUID().uuidString).sh")
                let escapedPw = config.password.replacingOccurrences(of: "'", with: "'\\''")
                let scriptContent = "#!/bin/sh\nprintf '%s\\n' '\(escapedPw)'\n"
                try? scriptContent.write(to: tempScript, atomically: true, encoding: .utf8)
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempScript.path)
                askpassURL = tempScript
                env["SSH_ASKPASS"] = tempScript.path
                env["SSH_ASKPASS_REQUIRE"] = "force"
                env["DISPLAY"] = ":0"
            } else {
                args += ["-o", "BatchMode=yes"]
            }

            let userPrefix = config.username.isEmpty ? "" : "\(config.username)@"
            args += ["-b", "-", "\(userPrefix)\(ep.host)"]
            proc.arguments = args
            proc.environment = env

            let inPipe = Pipe()
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardInput = inPipe
            proc.standardOutput = outPipe
            proc.standardError = errPipe

            defer {
                if let url = askpassURL { try? FileManager.default.removeItem(at: url) }
            }

            do {
                try proc.run()
                let batchScript = commands.joined(separator: "\n") + "\nbye\n"
                if let data = batchScript.data(using: .utf8) {
                    inPipe.fileHandleForWriting.write(data)
                }
                try? inPipe.fileHandleForWriting.close()
                proc.waitUntilExit()

                let outStr = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                DispatchQueue.main.async {
                    if proc.terminationStatus == 0 {
                        completion(.success(outStr))
                    } else {
                        completion(.failure(NSError(domain: "HDrive.SFTP", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: errStr.isEmpty ? "SFTP hatası (kod \(proc.terminationStatus))" : errStr])))
                    }
                }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    // MARK: - FTP / FTPS (macOS /usr/bin/curl)
    static func testFtp(config: CloudreveServerConfig, completion: @escaping (Bool, String) -> Void) {
        runFtpCurl(config: config, path: "", isDirectory: true, extraArgs: ["--list-only"]) { result in
            switch result {
            case .success:
                completion(true, "✅ FTP/FTPS sunucusuna başarıyla bağlanıldı!")
            case .failure(let err):
                completion(false, "❌ FTP/FTPS Bağlantı Hatası: \(err.localizedDescription)")
            }
        }
    }

    static func listFtp(config: CloudreveServerConfig, at path: String, completion: @escaping (Result<[RemoteFileItem], Error>) -> Void) {
        let cleanRel = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        runFtpCurl(config: config, path: cleanRel, isDirectory: true, extraArgs: []) { result in
            switch result {
            case .success(let output):
                let items = parseUnixListOutput(output, parentRel: cleanRel)
                completion(.success(items))
            case .failure(let err):
                completion(.failure(err))
            }
        }
    }

    static func downloadFtp(config: CloudreveServerConfig, href: String, to localDestination: URL, completion: @escaping (Error?) -> Void) {
        let staging = localDestination.deletingLastPathComponent().appendingPathComponent(".hdrive-ftp-\(UUID().uuidString).part")
        try? FileManager.default.createDirectory(at: staging.deletingLastPathComponent(), withIntermediateDirectories: true)
        runFtpCurl(config: config, path: href, isDirectory: false, extraArgs: ["-o", staging.path]) { result in
            switch result {
            case .success:
                do {
                    try SafeFileStorage.installFile(source: staging, destination: localDestination)
                    completion(nil)
                } catch {
                    try? FileManager.default.removeItem(at: staging)
                    completion(error)
                }
            case .failure(let err):
                try? FileManager.default.removeItem(at: staging)
                completion(err)
            }
        }
    }

    static func uploadFtp(config: CloudreveServerConfig, localFile: URL, toRemotePath: String, completion: @escaping (Error?) -> Void) {
        runFtpCurl(config: config, path: toRemotePath, isDirectory: false, extraArgs: ["-T", localFile.path]) { result in
            switch result {
            case .success: completion(nil)
            case .failure(let err): completion(err)
            }
        }
    }

    static func createFtpFolder(config: CloudreveServerConfig, at path: String, completion: @escaping (Error?) -> Void) {
        guard let ep = parseEndpoint(config: config, defaultScheme: "ftp", defaultPort: 21) else {
            completion(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz FTP adresi."]))
            return
        }
        let remotePath = joinRemotePath(ep.basePath, path)
        runFtpCurl(config: config, path: "", isDirectory: true, extraArgs: ["-Q", "MKD \(remotePath)", "--list-only"]) { result in
            switch result {
            case .success: completion(nil)
            case .failure(let err): completion(err)
            }
        }
    }

    static func deleteFtp(config: CloudreveServerConfig, at path: String, isDirectory: Bool, completion: @escaping (Error?) -> Void) {
        guard let ep = parseEndpoint(config: config, defaultScheme: "ftp", defaultPort: 21) else {
            completion(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz FTP adresi."]))
            return
        }
        let remotePath = joinRemotePath(ep.basePath, path)
        let cmd = isDirectory ? "RMD \(remotePath)" : "DELE \(remotePath)"
        runFtpCurl(config: config, path: "", isDirectory: true, extraArgs: ["-Q", cmd, "--list-only"]) { result in
            switch result {
            case .success: completion(nil)
            case .failure(let err): completion(err)
            }
        }
    }

    static func renameFtp(config: CloudreveServerConfig, from sourcePath: String, to destinationPath: String, completion: @escaping (Error?) -> Void) {
        guard let ep = parseEndpoint(config: config, defaultScheme: "ftp", defaultPort: 21) else {
            completion(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz FTP adresi."]))
            return
        }
        let src = joinRemotePath(ep.basePath, sourcePath)
        let dst = joinRemotePath(ep.basePath, destinationPath)
        runFtpCurl(config: config, path: "", isDirectory: true, extraArgs: ["-Q", "RNFR \(src)", "-Q", "RNTO \(dst)", "--list-only"]) { result in
            switch result {
            case .success: completion(nil)
            case .failure(let err): completion(err)
            }
        }
    }

    private static func runFtpCurl(config: CloudreveServerConfig, path: String, isDirectory: Bool, extraArgs: [String], completion: @escaping (Result<String, Error>) -> Void) {
        guard let ep = parseEndpoint(config: config, defaultScheme: "ftp", defaultPort: 21) else {
            completion(.failure(NSError(domain: "HDrive", code: 400, userInfo: [NSLocalizedDescriptionKey: "Geçersiz FTP sunucu adresi."])))
            return
        }
        let remotePath = joinRemotePath(ep.basePath, path)
        let encodedPath = remotePath.split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
            .joined(separator: "/")
        let trailing = isDirectory ? "/" : ""
        let targetScheme = ep.scheme == "ftps" ? "ftps" : "ftp"
        let fullURL = "\(targetScheme)://\(ep.host):\(ep.port)/\(encodedPath)\(encodedPath.isEmpty ? "" : trailing)"

        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            var args = ["-sS", "--connect-timeout", "12"]
            if ep.scheme == "ftps" {
                args += ["--ftp-ssl-reqd"]
            }
            if !config.username.isEmpty {
                args += ["-u", "\(config.username):\(config.password)"]
            }
            args += extraArgs + [fullURL]
            proc.arguments = args

            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe

            do {
                try proc.run()
                proc.waitUntilExit()
                let outStr = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                DispatchQueue.main.async {
                    if proc.terminationStatus == 0 {
                        completion(.success(outStr))
                    } else {
                        completion(.failure(NSError(domain: "HDrive.FTP", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: errStr.isEmpty ? "FTP hatası (kod \(proc.terminationStatus))" : errStr])))
                    }
                }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    // MARK: - Shared POSIX `ls -l` / FTP LIST Parser
    private static func parseUnixListOutput(_ raw: String, parentRel: String) -> [RemoteFileItem] {
        var items: [RemoteFileItem] = []
        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: CharacterSet.newlines.union(.init(charactersIn: "\r")))
            if line.isEmpty || line.hasPrefix("sftp>") || line.hasPrefix("total ") { continue }

            // Standard Unix ls -l: permissions links owner group size month day time_or_year name
            let parts = line.split(maxSplits: 8, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.count == 9, let firstChar = parts[0].first, firstChar == "d" || firstChar == "-" || firstChar == "l" {
                let isDir = firstChar == "d"
                let size = Int64(parts[4]) ?? 0
                var name = String(parts[8])
                if firstChar == "l", let arrowRange = name.range(of: " -> ") {
                    name = String(name[..<arrowRange.lowerBound])
                }
                if name == "." || name == ".." || name.isEmpty { continue }
                let itemPath = parentRel.isEmpty ? name : "\(parentRel)/\(name)"
                items.append(RemoteFileItem(
                    id: itemPath,
                    name: name,
                    href: itemPath,
                    isDirectory: isDir,
                    size: isDir ? 0 : size,
                    modificationDate: nil,
                    contentType: isDir ? "httpd/unix-directory" : nil,
                    thumbnailURL: nil
                ))
                continue
            }

            // Windows IIS FTP format: MM-DD-YY  HH:MMAM  <DIR>|size  name
            let winParts = line.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            if winParts.count == 4, winParts[0].contains("-") {
                let isDir = winParts[2].uppercased() == "<DIR>"
                let size = isDir ? 0 : (Int64(winParts[2]) ?? 0)
                let name = String(winParts[3])
                if name == "." || name == ".." || name.isEmpty { continue }
                let itemPath = parentRel.isEmpty ? name : "\(parentRel)/\(name)"
                items.append(RemoteFileItem(
                    id: itemPath,
                    name: name,
                    href: itemPath,
                    isDirectory: isDir,
                    size: size,
                    modificationDate: nil,
                    contentType: isDir ? "httpd/unix-directory" : nil,
                    thumbnailURL: nil
                ))
            }
        }
        return items
    }
}
