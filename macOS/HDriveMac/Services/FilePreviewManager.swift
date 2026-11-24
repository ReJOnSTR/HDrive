//
//  FilePreviewManager.swift
//  HDriveMac - Önizleme ve Hızlı Bakış (Quick Look) Yöneticisi
//

import Foundation
import AppKit
import SwiftUI
import QuickLookUI
import PDFKit

public extension RemoteFileItem {
    var fileExtension: String {
        (name as NSString).pathExtension.lowercased()
    }
    
    var isImage: Bool {
        let ext = fileExtension
        return ["jpg", "jpeg", "png", "heic", "webp", "gif", "svg", "bmp", "tiff", "ico"].contains(ext)
    }
    
    var isMedia: Bool {
        let ext = fileExtension
        return ["mp4", "mov", "mkv", "avi", "m4v", "mp3", "m4a", "wav", "flac"].contains(ext)
    }
    
    var isPDF: Bool {
        fileExtension == "pdf"
    }
    
    var isTextOrCode: Bool {
        let ext = fileExtension
        return ["txt", "md", "json", "py", "swift", "js", "ts", "html", "css", "log", "sh", "yaml", "yml", "xml", "csv"].contains(ext)
    }
    
    var kindDescription: String {
        if isDirectory { return "Klasör" }
        let ext = fileExtension.uppercased()
        switch fileExtension {
        case "jpg", "jpeg", "png", "heic", "webp", "gif", "bmp", "tiff":
            return "\(ext) Görüntüsü"
        case "mp4", "mov", "mkv", "avi", "m4v":
            return "\(ext) Video Dosyası"
        case "mp3", "m4a", "wav", "flac", "aac":
            return "\(ext) Ses Dosyası"
        case "pdf":
            return "PDF Belgesi"
        case "zip", "rar", "7z", "tar", "gz":
            return "\(ext) Arşivi"
        case "doc", "docx":
            return "Microsoft Word Belgesi"
        case "xls", "xlsx", "csv":
            return "Microsoft Excel Çalışma Tablosu"
        case "ppt", "pptx":
            return "Microsoft PowerPoint Sunusu"
        case "txt":
            return "Düz Metin Belgesi"
        case "md":
            return "Markdown Belgesi"
        case "swift":
            return "Swift Kaynak Kodu"
        case "py":
            return "Python Kaynak Kodu"
        case "json":
            return "JSON Veri Dosyası"
        case "html", "htm":
            return "HTML Web Belgesi"
        case "dmg":
            return "Apple Disk Görüntüsü"
        case "pkg":
            return "macOS Yükleyici Paketi"
        default:
            return ext.isEmpty ? "Belge" : "\(ext) Dosyası"
        }
    }
}

public final class FilePreviewManager: ObservableObject {
    public static let shared = FilePreviewManager()
    
    @Published public var cachedImages: [String: NSImage] = [:]
    @Published public var cachedLocalURLs: [String: URL] = [:]
    @Published public var loadingPreviewIDs: Set<String> = []
    @Published public var failedPreviewIDs: Set<String> = []
    
    public let previewCacheDir: URL = {
        let paths = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
        let dir = paths[0].appendingPathComponent("HDrivePreviews", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    
    private init() {}
    
    private var accountIdentity = ""
    private var previewGeneration = UUID()
    public func resetForAccount(_ config: CloudreveServerConfig, force: Bool = false) {
        let identity = OfflineStore.identity(config)
        if force || accountIdentity != identity { accountIdentity = identity; previewGeneration = UUID(); cachedImages = [:]; cachedLocalURLs = [:]; loadingPreviewIDs = []; failedPreviewIDs = [] }
    }
    private func cacheURL(for file: RemoteFileItem, config: CloudreveServerConfig) -> URL {
        let key = S3Signing.hash(OfflineStore.identity(config) + "|" + file.href + "|" + String(file.size) + "|" + String(file.modificationDate?.timeIntervalSince1970 ?? -1))
        let directory = previewCacheDir.appendingPathComponent(key)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = (try? LocalFileOperations.validName(file.name)) ?? "preview"
        return directory.appendingPathComponent(name)
    }
    public func resolvedLocalURL(for file: RemoteFileItem, client: WebDAVClient? = nil) -> URL? {
        guard let config = client?.config ?? CloudreveManager.shared.activeServer else { return nil }
        let target = cacheURL(for: file, config: config)
        return FileManager.default.fileExists(atPath: target.path) ? target : nil
    }

    /// Görsel dosyasının veya bulut küçük resminin (thumbnail) görselini yükler veya indirir
    public func loadThumbnail(for file: RemoteFileItem, client: WebDAVClient?) {
        guard file.isImage || file.thumbnailURL != nil else { return }
        if let client = client { resetForAccount(client.config) }
        let identity = accountIdentity
        let generation = previewGeneration
        
        // Zaten bellekte varsa tekrar indirme
        if cachedImages[file.id] != nil { return }
        
        // Bulut küçük resim URL'i varsa doğrudan indir (Google Drive, OneDrive vs.)
        if let thumbStr = file.thumbnailURL, let thumbURL = URL(string: thumbStr) {
            if loadingPreviewIDs.contains(file.id) { return }
            loadingPreviewIDs.insert(file.id)
            URLSession.shared.dataTask(with: thumbURL) { [weak self] data, _, _ in
                DispatchQueue.main.async {
                    self?.loadingPreviewIDs.remove(file.id)
                    if self?.accountIdentity == identity, self?.previewGeneration == generation, let data = data, let img = NSImage(data: data) {
                        self?.cachedImages[file.id] = img
                    }
                }
            }.resume()
            return
        }
        
        // Yerel dosyadan yükle
        if let localURL = resolvedLocalURL(for: file, client: client),
           let img = NSImage(contentsOf: localURL) {
            DispatchQueue.main.async {
                self.cachedImages[file.id] = img
            }
            return
        }
        
        // Sunucudan indir (30MB altı dosyalar için otomatik)
        guard let client = client, !loadingPreviewIDs.contains(file.id) else { return }
        if file.size > 30 * 1024 * 1024 { return }
        
        loadingPreviewIDs.insert(file.id)
        let destURL = cacheURL(for: file, config: client.config)
        
        client.downloadFile(href: file.href, to: destURL, progress: { _ in }) { [weak self] error in
            DispatchQueue.main.async {
                self?.loadingPreviewIDs.remove(file.id)
                if self?.accountIdentity == identity, self?.previewGeneration == generation, error == nil, let img = NSImage(contentsOf: destURL) {
                    self?.cachedImages[file.id] = img
                }
            }
        }
    }
    
    /// Hızlı Bakış (Quick Look) veya doğrudan inceleme için dosyanın yerel kopyasını garanti eder
    public func ensureLocalFile(file: RemoteFileItem, client: WebDAVClient, completion: @escaping (URL?) -> Void) {
        resetForAccount(client.config)
        let identity = accountIdentity
        let generation = previewGeneration
        if let local = resolvedLocalURL(for: file, client: client) {
            DispatchQueue.main.async {
                if self.accountIdentity == identity, self.previewGeneration == generation {
                    self.cachedLocalURLs[file.id] = local
                    self.failedPreviewIDs.remove(file.id)
                }
                completion(local)
            }
            return
        }
        if loadingPreviewIDs.contains(file.id) { return }
        
        let destURL = cacheURL(for: file, config: client.config)
        DispatchQueue.main.async {
            self.failedPreviewIDs.remove(file.id)
            self.loadingPreviewIDs.insert(file.id)
        }
        
        client.downloadFile(href: file.href, to: destURL, progress: { _ in }) { [weak self] error in
            DispatchQueue.main.async {
                self?.loadingPreviewIDs.remove(file.id)
                guard let self = self, self.accountIdentity == identity, self.previewGeneration == generation else {
                    completion(nil)
                    return
                }
                if error == nil, FileManager.default.fileExists(atPath: destURL.path) {
                    self.cachedLocalURLs[file.id] = destURL
                    if file.isImage, let img = NSImage(contentsOf: destURL) {
                        self.cachedImages[file.id] = img
                    }
                    completion(destURL)
                } else {
                    self.failedPreviewIDs.insert(file.id)
                    completion(nil)
                }
            }
        }
    }
}

public struct QuickLookPreviewView: NSViewRepresentable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.autostarts = true
        view.previewItem = url as QLPreviewItem
        return view
    }

    public func updateNSView(_ nsView: QLPreviewView, context: Context) {
        if (nsView.previewItem as? URL) != url {
            nsView.previewItem = url as QLPreviewItem
        }
    }
}

public struct ScrollablePDFPreviewView: NSViewRepresentable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.backgroundColor = .textBackgroundColor
        view.document = PDFDocument(url: url)
        return view
    }

    public func updateNSView(_ nsView: PDFView, context: Context) {
        if nsView.document?.documentURL != url {
            nsView.document = PDFDocument(url: url)
        }
    }
}
