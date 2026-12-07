//
//  ShareViewController.swift
//  HDriveShare
//

import UIKit
import SwiftUI
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: ShareExtensionRootView(
            extensionContext: extensionContext,
            onDismiss: { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
            }
        ))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        host.didMove(toParent: self)
    }
}

private struct SharedUploadItem: Identifiable {
    let id = UUID()
    let name: String
    let localURL: URL
}

private struct ShareExtensionRootView: View {
    let extensionContext: NSExtensionContext?
    let onDismiss: () -> Void

    @State private var servers: [CloudreveServerConfig] = []
    @State private var selectedServerID: UUID?
    @State private var currentFolderPath: String = ""
    @State private var folderHistory: [String] = []
    @State private var folderTitles: [String] = []
    @State private var folders: [RemoteFileItem] = []
    @State private var isLoadingFolders = false

    @State private var items: [SharedUploadItem] = []
    @State private var isPreparing = true
    @State private var isUploading = false
    @State private var uploadedCount = 0
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private var selectedServer: CloudreveServerConfig? {
        servers.first(where: { $0.id == selectedServerID }) ?? servers.first
    }

    var body: some View {
        NavigationStack {
            Form {
                if isPreparing {
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Dosyalar hazırlanıyor...")
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if items.isEmpty {
                    Section {
                        Label("Paylaşılan dosya bulunamadı.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section(header: Text("Yüklenecek Öğeler (\(items.count))")) {
                        ForEach(items) { item in
                            HStack(spacing: 10) {
                                Image(systemName: "doc.fill")
                                    .foregroundStyle(.indigo)
                                Text(item.name)
                                    .lineLimit(1)
                            }
                        }
                    }
                }

                if servers.isEmpty {
                    Section {
                        Label("Önce HDrive uygulamasında bir bulut hesabı bağlayın.", systemImage: "icloud.slash")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section(header: Text("Hedef Bulut")) {
                        Picker("Hesap", selection: $selectedServerID) {
                            ForEach(servers) { server in
                                Label(server.name, systemImage: server.storageProtocol.icon)
                                    .tag(Optional(server.id))
                            }
                        }
                        .onChange(of: selectedServerID) { _ in
                            currentFolderPath = ""
                            folderHistory = []
                            folderTitles = []
                            loadFolders()
                        }
                    }

                    Section(header: HStack {
                        Text(folderTitles.last ?? "Kök Klasör")
                        Spacer()
                        if isLoadingFolders {
                            ProgressView().scaleEffect(0.75)
                        }
                    }) {
                        if !currentFolderPath.isEmpty {
                            Button {
                                currentFolderPath = folderHistory.popLast() ?? ""
                                if !folderTitles.isEmpty { folderTitles.removeLast() }
                                loadFolders()
                            } label: {
                                Label("Üst Klasöre Dön", systemImage: "chevron.left")
                            }
                        }
                        ForEach(folders) { folder in
                            Button {
                                folderHistory.append(currentFolderPath)
                                folderTitles.append(folder.name)
                                currentFolderPath = folder.href
                                loadFolders()
                            } label: {
                                HStack {
                                    Image(systemName: "folder.fill")
                                        .foregroundStyle(.blue)
                                    Text(folder.name)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }
                }

                if let status = statusMessage {
                    Section {
                        Label(status, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }

                if let err = errorMessage {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("HDrive'a Yükle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("İptal") {
                        cleanupTempFiles()
                        onDismiss()
                    }
                    .disabled(isUploading)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        startUpload()
                    } label: {
                        if isUploading {
                            ProgressView()
                        } else {
                            Text("Yükle")
                                .fontWeight(.semibold)
                        }
                    }
                    .disabled(isPreparing || isUploading || items.isEmpty || selectedServer == nil)
                }
            }
            .onAppear {
                let loaded = CloudreveManager.loadSharedServersFromKeychain()
                self.servers = loaded.servers.filter { $0.isConnected }
                self.selectedServerID = loaded.activeID ?? self.servers.first?.id
                loadSharedAttachments()
                loadFolders()
            }
        }
        .tint(.indigo)
    }

    private func loadFolders() {
        guard let server = selectedServer else { folders = []; return }
        isLoadingFolders = true
        let client = WebDAVClient(config: server)
        client.listFiles(at: currentFolderPath) { result in
            DispatchQueue.main.async {
                isLoadingFolders = false
                if case .success(let list) = result {
                    self.folders = list.filter { $0.isDirectory }
                }
            }
        }
    }

    private func loadSharedAttachments() {
        guard let inputItems = extensionContext?.inputItems as? [NSExtensionItem] else {
            isPreparing = false
            return
        }
        let providers = inputItems.flatMap { $0.attachments ?? [] }
        guard !providers.isEmpty else {
            isPreparing = false
            return
        }

        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("HDriveShare_" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

        let group = DispatchGroup()
        let lock = NSLock()
        var collected: [SharedUploadItem] = []

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    if let url = item as? URL {
                        let access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        let dest = uniqueDestination(in: staging, name: url.lastPathComponent)
                        if (try? FileManager.default.copyItem(at: url, to: dest)) != nil {
                            lock.lock()
                            collected.append(SharedUploadItem(name: dest.lastPathComponent, localURL: dest))
                            lock.unlock()
                        }
                    }
                    group.leave()
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.image.identifier, options: nil) { item, _ in
                    var destURL: URL?
                    if let url = item as? URL {
                        let dest = uniqueDestination(in: staging, name: url.lastPathComponent)
                        if (try? FileManager.default.copyItem(at: url, to: dest)) != nil { destURL = dest }
                    } else if let img = item as? UIImage, let data = img.jpegData(compressionQuality: 0.92) {
                        let dest = uniqueDestination(in: staging, name: "IMG_\(Int(Date().timeIntervalSince1970)).jpg")
                        if (try? data.write(to: dest)) != nil { destURL = dest }
                    } else if let data = item as? Data {
                        let dest = uniqueDestination(in: staging, name: "IMG_\(Int(Date().timeIntervalSince1970)).jpg")
                        if (try? data.write(to: dest)) != nil { destURL = dest }
                    }
                    if let d = destURL {
                        lock.lock()
                        collected.append(SharedUploadItem(name: d.lastPathComponent, localURL: d))
                        lock.unlock()
                    }
                    group.leave()
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                group.enter()
                provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { url, _ in
                    if let url = url {
                        let dest = uniqueDestination(in: staging, name: url.lastPathComponent)
                        if (try? FileManager.default.copyItem(at: url, to: dest)) != nil {
                            lock.lock()
                            collected.append(SharedUploadItem(name: dest.lastPathComponent, localURL: dest))
                            lock.unlock()
                        }
                    }
                    group.leave()
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.data.identifier) {
                group.enter()
                provider.loadFileRepresentation(forTypeIdentifier: UTType.data.identifier) { url, _ in
                    if let url = url {
                        let dest = uniqueDestination(in: staging, name: url.lastPathComponent)
                        if (try? FileManager.default.copyItem(at: url, to: dest)) != nil {
                            lock.lock()
                            collected.append(SharedUploadItem(name: dest.lastPathComponent, localURL: dest))
                            lock.unlock()
                        }
                    }
                    group.leave()
                }
            }
        }

        group.notify(queue: .main) {
            self.items = collected
            self.isPreparing = false
        }
    }

    private func uniqueDestination(in folder: URL, name: String) -> URL {
        let safe = name.isEmpty ? "Dosya_\(UUID().uuidString.prefix(6))" : name
        var candidate = folder.appendingPathComponent(safe)
        if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        let stem = (safe as NSString).deletingPathExtension
        let ext = (safe as NSString).pathExtension
        let stamped = ext.isEmpty ? "\(stem)_\(UUID().uuidString.prefix(4))" : "\(stem)_\(UUID().uuidString.prefix(4)).\(ext)"
        candidate = folder.appendingPathComponent(stamped)
        return candidate
    }

    private func startUpload() {
        guard let server = selectedServer, !items.isEmpty else { return }
        isUploading = true
        errorMessage = nil
        statusMessage = nil
        uploadedCount = 0

        let client = WebDAVClient(config: server)
        let queue = items
        let targetFolder = currentFolderPath

        func uploadNext(_ index: Int) {
            if index >= queue.count {
                DispatchQueue.main.async {
                    self.isUploading = false
                    self.statusMessage = "\(queue.count) öğe '\(server.name)' hesabına yüklendi."
                    self.cleanupTempFiles()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                        self.onDismiss()
                    }
                }
                return
            }
            let entry = queue[index]
            let remoteDest = (targetFolder.isEmpty ? "" : targetFolder + "/") + entry.name
            client.uploadFile(localFileURL: entry.localURL, toRemotePath: remoteDest) { err in
                if let err = err {
                    DispatchQueue.main.async {
                        self.isUploading = false
                        self.errorMessage = "\(entry.name): \(err.localizedDescription)"
                    }
                } else {
                    DispatchQueue.main.async {
                        self.uploadedCount = index + 1
                    }
                    uploadNext(index + 1)
                }
            }
        }

        uploadNext(0)
    }

    private func cleanupTempFiles() {
        for item in items {
            try? FileManager.default.removeItem(at: item.localURL)
        }
    }
}
