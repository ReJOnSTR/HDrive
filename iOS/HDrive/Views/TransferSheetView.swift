//
//  TransferSheetView.swift
//  HDrive - iOS Transfer Kuyruğu Görünümü
//

import SwiftUI
import UIKit

public struct TransferSheetView: View {
    @ObservedObject var transferManager = TransferManager.shared
    
    public init() {}
    
    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let error = transferManager.persistenceError { Text(error).font(.caption).foregroundStyle(.red).padding() }
                if transferManager.items.isEmpty {
                    VStack(spacing: 16) {
                        Image(systemName: "tray.and.arrow.down")
                            .font(.system(size: 48))
                            .foregroundColor(.secondary.opacity(0.6))
                        Text("Aktif veya geçmiş transfer bulunmuyor")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.vertical, 60)
                } else {
                    List {
                        ForEach(transferManager.items) { item in
                            IOSTransferRowView(item: item)
                                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                                .listRowSeparator(.hidden)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Transferler")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !transferManager.items.isEmpty {
                        Button("Temizle") {
                            transferManager.clearCompleted()
                        }
                        .foregroundStyle(.primary)
                        .tint(.primary)
                        .font(.subheadline)
                    }
                }
            }
        }
    }
}

struct IOSTransferRowView: View {
    @ObservedObject var item: TransferItem
    
    var body: some View {
        HStack(spacing: 12) {
            // Yön ve Durum Simgesi
            ZStack {
                Circle()
                    .fill(iconBackgroundColor)
                    .frame(width: 36, height: 36)
                
                Image(systemName: iconName)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(iconColor)
            }
            
            // Bilgi ve İlerleme
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(item.fileName)
                        .font(.system(size: 14, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text(item.status.rawValue)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(statusColor)
                }
                
                // İlerleme Çubuğu
                if item.status == .running || item.status == .paused {
                    ProgressView(value: item.progress)
                        .progressViewStyle(.linear)
                        .tint(statusColor)
                }
                
                // Alt Metin: Boyut & Hız
                HStack {
                    Text(item.formattedSize)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    
                    if !item.formattedSpeed.isEmpty {
                        Text("• \(item.formattedSpeed)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.indigo)
                    }
                    
                    Spacer()
                    
                    if let err = item.errorMessage {
                        Text(err)
                            .font(.system(size: 10))
                            .foregroundColor(.red)
                            .lineLimit(1)
                    }
                }
            }
            
            // Eylem Butonları
            HStack(spacing: 6) {
                if item.status == .running {
                    Button(action: { TransferManager.shared.pauseTask(id: item.id) }) {
                        Image(systemName: "pause.circle.fill").accessibilityLabel("Aktarımı duraklat")
                            .font(.system(size: 20))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    
                    Button(action: { TransferManager.shared.cancelTask(id: item.id) }) {
                        Image(systemName: "xmark.circle.fill").accessibilityLabel("Aktarımı iptal et")
                            .font(.system(size: 20))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                } else if item.status == .paused {
                    Button(action: { TransferManager.shared.resumeTask(id: item.id) }) {
                        Image(systemName: "play.circle.fill").accessibilityLabel("Aktarımı sürdür")
                            .font(.system(size: 20))
                            .foregroundColor(.indigo)
                    }
                    .buttonStyle(.plain)
                    
                    Button(action: { TransferManager.shared.cancelTask(id: item.id) }) {
                        Image(systemName: "xmark.circle.fill").accessibilityLabel("Aktarımı iptal et")
                            .font(.system(size: 20))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                } else if item.status == .failed {
                    Button(action: { TransferManager.shared.retryTask(id: item.id) }) {
                        Image(systemName: "arrow.clockwise.circle.fill").accessibilityLabel("Aktarımı yeniden dene")
                            .font(.system(size: 20))
                            .foregroundColor(.orange)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
    }
    
    private var iconName: String {
        switch item.direction {
        case .download: return "arrow.down"
        case .upload: return "arrow.up"
        }
    }
    
    private var iconColor: Color {
        switch item.status {
        case .completed: return .green
        case .failed: return .red
        case .running: return .indigo
        case .paused: return .orange
        default: return .secondary
        }
    }
    
    private var iconBackgroundColor: Color {
        iconColor.opacity(0.12)
    }
    
    private var statusColor: Color {
        switch item.status {
        case .completed: return .green
        case .failed: return .red
        case .running: return .indigo
        case .paused: return .orange
        case .queued: return .secondary
        case .cancelled: return .secondary
        }
    }
}

// MARK: - Son İşlemler ve Geçmiş (Son Yüklenenler, Gönderilenler, İndirilenler, Açılanlar, Klasörler)
public enum MobileActivityKind: String, Codable {
    case uploaded = "Yüklenen"
    case shared = "Gönderilen"
    case downloaded = "İndirilen"
    case openedFile = "Açılan Dosya"
    case visitedFolder = "Girilen Klasör"
    case createdFolder = "Oluşturulan Klasör"
    case renamed = "Yeniden Adlandırılan"
    case archived = "ZIP İşlemi"

    var icon: String {
        switch self {
        case .uploaded: return "arrow.up.circle.fill"
        case .shared: return "paperplane.fill"
        case .downloaded: return "arrow.down.circle.fill"
        case .openedFile: return "doc.text.magnifyingglass"
        case .visitedFolder: return "folder.fill"
        case .createdFolder: return "folder.badge.plus"
        case .renamed: return "pencil.circle.fill"
        case .archived: return "doc.zipper"
        }
    }

    var color: Color {
        switch self {
        case .uploaded: return .green
        case .shared: return .indigo
        case .downloaded: return .cyan
        case .openedFile: return .blue
        case .visitedFolder: return .orange
        case .createdFolder: return .teal
        case .renamed: return .mint
        case .archived: return .purple
        }
    }
}

public struct MobileActivityEntry: Identifiable, Codable {
    public let id: UUID
    public let title: String
    public let subtitle: String
    public let kind: MobileActivityKind
    public let date: Date
    public let accountID: UUID?
    public let remotePath: String?
    public let folderPath: String?
    public let isDirectory: Bool

    public init(
        id: UUID = UUID(),
        title: String,
        subtitle: String,
        kind: MobileActivityKind,
        date: Date = Date(),
        accountID: UUID? = nil,
        remotePath: String? = nil,
        folderPath: String? = nil,
        isDirectory: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.kind = kind
        self.date = date
        self.accountID = accountID
        self.remotePath = remotePath
        self.folderPath = folderPath
        self.isDirectory = isDirectory
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        subtitle = try container.decode(String.self, forKey: .subtitle)
        kind = try container.decode(MobileActivityKind.self, forKey: .kind)
        date = try container.decode(Date.self, forKey: .date)
        accountID = try container.decodeIfPresent(UUID.self, forKey: .accountID)
        remotePath = try container.decodeIfPresent(String.self, forKey: .remotePath)
        folderPath = try container.decodeIfPresent(String.self, forKey: .folderPath)
        isDirectory = try container.decodeIfPresent(Bool.self, forKey: .isDirectory) ?? false
    }
}

@MainActor
public final class MobileActivityStore: ObservableObject {
    public static let shared = MobileActivityStore()
    @Published public private(set) var entries: [MobileActivityEntry] = []
    @Published public var requestedTab: Int? = nil
    @Published public var pendingNavigation: MobileActivityEntry? = nil

    private let storageKey = "HDrive_MobileActivityHistory_v1"

    private init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([MobileActivityEntry].self, from: data) {
            self.entries = decoded
        }
    }

    public func record(
        title: String,
        subtitle: String,
        kind: MobileActivityKind,
        accountID: UUID? = nil,
        remotePath: String? = nil,
        folderPath: String? = nil,
        isDirectory: Bool = false
    ) {
        let entry = MobileActivityEntry(
            title: title,
            subtitle: subtitle,
            kind: kind,
            date: Date(),
            accountID: accountID,
            remotePath: remotePath,
            folderPath: folderPath,
            isDirectory: isDirectory
        )
        entries.removeAll { $0.title == title && $0.subtitle == subtitle && $0.kind == kind }
        entries.insert(entry, at: 0)
        if entries.count > 150 {
            entries = Array(entries.prefix(150))
        }
        save()
    }

    public func open(_ entry: MobileActivityEntry) {
        pendingNavigation = entry
        requestedTab = 0
    }

    public func remove(id: UUID) {
        entries.removeAll { $0.id == id }
        save()
    }

    public func clear() {
        entries.removeAll()
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}

public struct MobileActivityHistoryView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "Tümü"
        case uploaded = "Yüklenenler"
        case shared = "Gönderilenler"
        case downloaded = "İndirilenler"
        case opened = "Açılanlar"
        case folders = "Klasörler"
        var id: String { rawValue }

        var icon: String {
            switch self {
            case .all: return "sparkles"
            case .uploaded: return "arrow.up.circle.fill"
            case .shared: return "paperplane.fill"
            case .downloaded: return "arrow.down.circle.fill"
            case .opened: return "doc.text.magnifyingglass"
            case .folders: return "folder.fill"
            }
        }
    }

    private struct CategorySection: Identifiable {
        let title: String
        let icon: String
        let color: Color
        let entries: [MobileActivityEntry]
        var id: String { title }
    }

    @ObservedObject private var store = MobileActivityStore.shared
    @ObservedObject private var transferManager = TransferManager.shared
    @ObservedObject private var thumbCache = MobileThumbnailCache.shared
    @State private var filter: Filter = .all
    @State private var searchText: String = ""
    @State private var isSearchVisible: Bool = false
    @State private var previewURL: URL? = nil
    @State private var isLoadingPreview: Bool = false
    @State private var previewError: String? = nil
    @State private var cloudRecentUploads: [MobileActivityEntry] = []
    @State private var isLoadingCloudRecent: Bool = false

    private var combinedEntries: [MobileActivityEntry] {
        var result = store.entries
        var existingUploadKeys = Set(result.filter { $0.kind == .uploaded }.map { "\($0.title.lowercased())::\($0.subtitle.lowercased())" })

        for item in transferManager.items where item.direction == .upload && item.status == .completed {
            let serverName = CloudreveManager.shared.servers.first(where: { $0.id == item.accountID })?.name ?? "Bulut"
            let key = "\(item.fileName.lowercased())::\(serverName.lowercased())"
            if !existingUploadKeys.contains(key) {
                existingUploadKeys.insert(key)
                let folder = (item.remotePath as NSString).deletingLastPathComponent
                result.append(MobileActivityEntry(
                    title: item.fileName,
                    subtitle: serverName,
                    kind: .uploaded,
                    date: Date(),
                    accountID: item.accountID,
                    remotePath: item.remotePath,
                    folderPath: folder == "/" ? "" : folder,
                    isDirectory: false
                ))
            }
        }

        for item in cloudRecentUploads {
            let key = "\(item.title.lowercased())::\(item.subtitle.lowercased())"
            if !existingUploadKeys.contains(key) {
                existingUploadKeys.insert(key)
                result.append(item)
            }
        }
        return result.sorted { $0.date > $1.date }
    }

    private func entries(for filter: Filter) -> [MobileActivityEntry] {
        let all = combinedEntries
        switch filter {
        case .all:
            return all
        case .uploaded:
            return all.filter { $0.kind == .uploaded }
        case .shared:
            return all.filter { $0.kind == .shared }
        case .downloaded:
            return all.filter { $0.kind == .downloaded }
        case .opened:
            return all.filter { $0.kind == .openedFile }
        case .folders:
            return all.filter { $0.kind == .visitedFolder || $0.kind == .createdFolder }
        }
    }

    private var filteredEntries: [MobileActivityEntry] {
        let base = entries(for: filter)
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }
        let trLocale = Locale(identifier: "tr_TR")
        let normalizedQuery = q.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: trLocale)
        return base.filter { entry in
            let titleNorm = entry.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: trLocale)
            let subNorm = entry.subtitle.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: trLocale)
            let kindNorm = entry.kind.rawValue.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: trLocale)
            return titleNorm.contains(normalizedQuery) || subNorm.contains(normalizedQuery) || kindNorm.contains(normalizedQuery)
        }
    }

    private var categorySections: [CategorySection] {
        let source = filteredEntries
        let uploaded = source.filter { $0.kind == .uploaded }
        let shared = source.filter { $0.kind == .shared }
        let downloaded = source.filter { $0.kind == .downloaded }
        let opened = source.filter { $0.kind == .openedFile }
        let folders = source.filter { $0.kind == .visitedFolder }
        let other = source.filter { $0.kind == .createdFolder || $0.kind == .renamed || $0.kind == .archived }

        var result: [CategorySection] = []
        if !uploaded.isEmpty {
            result.append(CategorySection(title: "Son Yüklenenler", icon: "arrow.up.circle.fill", color: .green, entries: uploaded))
        }
        if !shared.isEmpty {
            result.append(CategorySection(title: "Son Gönderilenler", icon: "paperplane.fill", color: .indigo, entries: shared))
        }
        if !downloaded.isEmpty {
            result.append(CategorySection(title: "Son İndirilenler", icon: "arrow.down.circle.fill", color: .cyan, entries: downloaded))
        }
        if !opened.isEmpty {
            result.append(CategorySection(title: "Son Açılan Dosyalar", icon: "doc.text.magnifyingglass", color: .blue, entries: opened))
        }
        if !folders.isEmpty {
            result.append(CategorySection(title: "Son Girilen Klasörler", icon: "folder.fill", color: .orange, entries: folders))
        }
        if !other.isEmpty {
            result.append(CategorySection(title: "Diğer İşlemler", icon: "slider.horizontal.3", color: .purple, entries: other))
        }
        return result
    }

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            if filteredEntries.isEmpty {
                emptyState
            } else {
                List {
                    ForEach(categorySections) { section in
                        Section(section.title) {
                            ForEach(section.entries) { entry in
                                activityRow(entry)
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .refreshable {
                    await refreshCloudRecentUploads()
                }
            }
        }
        .onAppear {
            Task { await refreshCloudRecentUploads() }
        }
        .navigationTitle(filter == .all ? "Geçmiş" : filter.rawValue)
        .navigationBarTitleDisplayMode(.large)
        .toolbar(isSearchVisible ? .hidden : .visible, for: .navigationBar)
        .safeAreaInset(edge: .top) {
            if isSearchVisible {
                NativeTopSearchBar(
                    text: $searchText,
                    placeholder: "Dosya, klasör veya hesap ara...",
                    onCancel: {
                        isSearchVisible = false
                        searchText = ""
                    }
                )
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    isSearchVisible = true
                } label: {
                    Label("Ara", systemImage: "magnifyingglass")
                        .foregroundStyle(.primary)
                }
                .tint(.primary)

                Menu {
                    ForEach(Filter.allCases) { f in
                        Button {
                            filter = f
                        } label: {
                            if filter == f {
                                Label(f.rawValue, systemImage: "checkmark")
                            } else {
                                Label(f.rawValue, systemImage: f.icon)
                            }
                        }
                    }
                } label: {
                    Label("Filtrele", systemImage: filter == .all ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                        .foregroundStyle(.primary)
                }
                .tint(.primary)
            }
        }
        .fullScreenCover(isPresented: Binding(get: { previewURL != nil }, set: { if !$0 { previewURL = nil } })) {
            if let url = previewURL {
                MobileFilePreviewCoverView(url: url, isScannedPreview: false, onClose: { previewURL = nil })
            }
        }
        .overlay {
            if isLoadingPreview {
                ZStack {
                    Color.black.opacity(0.25).ignoresSafeArea()
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Önizleme hazırlanıyor...").font(.caption)
                    }
                    .padding(18)
                    .background(.regularMaterial)
                    .cornerRadius(14)
                }
            }
        }
        .alert("Dosya Açılamadı", isPresented: Binding(get: { previewError != nil }, set: { if !$0 { previewError = nil } })) {
            Button(L10n.text("Tamam")) { previewError = nil }
        } message: {
            Text(previewError ?? "")
        }
    }

    private func activityRow(_ entry: MobileActivityEntry) -> some View {
        let isFolder = entry.isDirectory || entry.kind == .visitedFolder || entry.kind == .createdFolder
        let item = RemoteFileItem(
            id: entry.remotePath ?? entry.id.uuidString,
            name: entry.title,
            href: entry.remotePath ?? "",
            isDirectory: isFolder,
            size: 0,
            modificationDate: entry.date,
            contentType: nil
        )
        return Button {
            openEntry(entry, isFolder: isFolder)
        } label: {
            HStack(spacing: 14) {
                activityLeadingIcon(for: item, entry: entry)

                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(entry.kind.rawValue) · \(entry.subtitle)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Text(entry.date, style: .relative)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        .alignmentGuide(.listRowSeparatorLeading) { _ in -16 }
        .alignmentGuide(.listRowSeparatorTrailing) { d in d.width + 16 }
        .contextMenu {
            Button {
                openEntry(entry, isFolder: isFolder)
            } label: {
                Label(isFolder ? "Klasörü Aç" : "Dosyayı Aç", systemImage: isFolder ? "folder" : "eye")
            }
        }
    }

    private func openEntry(_ entry: MobileActivityEntry, isFolder: Bool) {
        if isFolder {
            store.open(entry)
            return
        }
        guard let remotePath = entry.remotePath, !remotePath.isEmpty else {
            previewError = "Bu dosya için uzak yol bilgisi bulunamadı."
            return
        }
        let server = CloudreveManager.shared.servers.first(where: { $0.id == entry.accountID && $0.isConnected })
            ?? CloudreveManager.shared.servers.first(where: { $0.name == entry.subtitle && $0.isConnected })
            ?? CloudreveManager.shared.activeServer
        guard let server else {
            previewError = "Bağlı bulut hesabı bulunamadı."
            return
        }
        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("HDriveMobilePreviews", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let localURL = cacheDir.appendingPathComponent(entry.title)
        if FileManager.default.fileExists(atPath: localURL.path) {
            previewURL = localURL
            return
        }
        isLoadingPreview = true
        let client = WebDAVClient(config: server)
        client.downloadFile(href: remotePath, to: localURL, progress: { _ in }) { err in
            isLoadingPreview = false
            if let err = err {
                previewError = err.localizedDescription
            } else {
                previewURL = localURL
            }
        }
    }

    @ViewBuilder
    private func activityLeadingIcon(for item: RemoteFileItem, entry: MobileActivityEntry) -> some View {
        if item.isDirectory {
            Image(systemName: "folder.fill")
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(
                    LinearGradient(
                        colors: [Color(red: 0.35, green: 0.74, blue: 1.0), Color(red: 0.14, green: 0.50, blue: 0.94)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 40, height: 40)
        } else if let thumb = thumbCache.thumbnails[item.id] {
            Image(uiImage: thumb)
                .resizable()
                .scaledToFit()
                .frame(width: 40, height: 40)
                .overlay(
                    Rectangle()
                        .stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
        } else {
            Image(systemName: item.systemIcon)
                .font(.system(size: 26, weight: .regular))
                .foregroundColor(item.name.lowercased().hasSuffix(".pdf") ? .red : .indigo)
                .frame(width: 40, height: 40)
                .onAppear {
                    guard let path = entry.remotePath, !path.isEmpty else { return }
                    let server = entry.accountID.flatMap { id in
                        CloudreveManager.shared.servers.first { $0.id == id && $0.isConnected }
                    } ?? CloudreveManager.shared.servers.first { $0.name == entry.subtitle && $0.isConnected }
                    if let server = server {
                        thumbCache.loadIfNeeded(file: item, server: server)
                    }
                }
        }
    }

    private func refreshCloudRecentUploads() async {
        let connected = CloudreveManager.shared.servers.filter { $0.isConnected }
        guard !connected.isEmpty, !isLoadingCloudRecent else { return }
        await MainActor.run { isLoadingCloudRecent = true }

        var fetched: [MobileActivityEntry] = []
        await withTaskGroup(of: [MobileActivityEntry].self) { group in
            for server in connected {
                group.addTask {
                    let client = WebDAVClient(config: server)
                    let rootFiles: [RemoteFileItem] = await withCheckedContinuation { continuation in
                        client.listFiles(at: "") { result in
                            if case .success(let files) = result {
                                continuation.resume(returning: files)
                            } else {
                                continuation.resume(returning: [])
                            }
                        }
                    }

                    var allFiles: [(file: RemoteFileItem, folder: String)] = rootFiles
                        .filter { !$0.isDirectory }
                        .map { ($0, "") }

                    if allFiles.count < 5 {
                        let subFolders = rootFiles.filter { $0.isDirectory }.prefix(3)
                        for folder in subFolders {
                            let subFiles: [RemoteFileItem] = await withCheckedContinuation { continuation in
                                client.listFiles(at: folder.href) { result in
                                    if case .success(let files) = result {
                                        continuation.resume(returning: files)
                                    } else {
                                        continuation.resume(returning: [])
                                    }
                                }
                            }
                            allFiles.append(contentsOf: subFiles.filter { !$0.isDirectory }.map { ($0, folder.href) })
                        }
                    }

                    let recent = allFiles
                        .sorted { ($0.file.modificationDate ?? .distantPast) > ($1.file.modificationDate ?? .distantPast) }
                        .prefix(10)
                        .map { pair in
                            MobileActivityEntry(
                                title: pair.file.name,
                                subtitle: server.name,
                                kind: .uploaded,
                                date: pair.file.modificationDate ?? Date(),
                                accountID: server.id,
                                remotePath: pair.file.href,
                                folderPath: pair.folder,
                                isDirectory: false
                            )
                        }
                    return Array(recent)
                }
            }
            for await items in group {
                fetched.append(contentsOf: items)
            }
        }

        await MainActor.run {
            cloudRecentUploads = fetched.sorted { $0.date > $1.date }
            isLoadingCloudRecent = false
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Spacer()
            ZStack {
                Circle()
                    .fill(Color.indigo.opacity(0.08))
                    .frame(width: 84, height: 84)
                Image(systemName: "clock.fill")
                    .font(.system(size: 38))
                    .foregroundColor(.indigo)
            }
            Text(searchText.isEmpty ? "Henüz Geçmiş Yok" : "Eşleşen Öğe Bulunamadı")
                .font(.title3.weight(.semibold))
                .foregroundColor(.primary)
            Text(searchText.isEmpty
                 ? "Açtığınız dosyalar, girdiğiniz klasörler ve yüklediğiniz öğeler burada listelenir."
                 : "Farklı bir arama terimi veya filtre deneyin.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
