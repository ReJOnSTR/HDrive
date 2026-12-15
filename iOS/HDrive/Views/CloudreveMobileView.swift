//
//  CloudreveMobileView.swift
//  HDrive (iOS)
//

import SwiftUI
import PhotosUI
import Compression
import PDFKit
import Network
import SafariServices
import VisionKit

public struct CloudreveMobileView: View {
    @ObservedObject var manager = CloudreveManager.shared
    @ObservedObject private var activityStore = MobileActivityStore.shared
    @ObservedObject private var favoriteStore = MobileFavoriteStore.shared
    
    @State private var serverName: String = ""
    @State private var serverURL: String = ""
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var storageProtocol: StorageProtocol = .webdav
    @State private var bucketName: String = ""
    @State private var region: String = "us-east-1"
    @State private var smbShare: String = ""
    @State private var clientId: String = ""
    @State private var clientSecret: String = ""
    @State private var refreshToken: String = ""
    @State private var oauthBrowserURL: URL? = nil
    @StateObject private var bonjourBrowser = MobileBonjourBrowser()
    
    @State private var isConfiguring = false
    @State private var isCreatingNewAccount = false
    @State private var showBatchRename = false
    @State private var showMove = false
    @State private var previewURL: URL? = nil
    @State private var isLoadingPreview = false
    @State private var loadingOverlayText: String = "Önizleme hazırlanıyor..."
    @State private var sharePayload: SharePayload?
    @State private var showCloudManagement = false
    @State private var cloudActionConfig: CloudreveServerConfig?
    @State private var cloudActionFile: RemoteFileItem?
    @State private var cloudActionMode: CloudManagementView.Mode = .sharing

    @State private var isTesting = false
    @State private var testMessage: String? = nil
    
    // Uzak Dosya Gezgini Durumları
    @State private var currentPath: String = ""
    @State private var pathHistory: [String] = []
    @State private var pathTitles: [String] = []
    @State private var operationError: String?
    @State private var listingError: String?
    @State private var selecting = false
    @State private var selectedIDs = Set<String>()
    @State private var pendingDeletion: [RemoteFileItem] = []
    @State private var showDeleteConfirmation = false
    @State private var showDocumentPicker = false
    @State private var showDocumentScanner = false
    @State private var showPhotoPicker = false
    @State private var isScannedPreview = false
    @State private var loadGeneration = UUID()
    @State private var remoteFiles: [RemoteFileItem] = []
    @State private var fileAccountMap: [String: CloudreveServerConfig] = [:]
    @State private var showAllClouds: Bool = true
    @State private var wasAllCloudsBeforeFolder: Bool = false
    @State private var showFavoritesOnly: Bool = false
    @State private var wasFavoritesBeforeFolder: Bool = false
    @State private var showFavoritePicker: Bool = false
    @State private var showPasswordPlain: Bool = false
    @State private var showAdvancedOAuth: Bool = false
    @State private var isEditingAccountForm: Bool = false
    @State private var navDirection: Edge = .trailing
    @State private var isLoading = false
    @State private var showingNewFolderAlert = false
    @State private var newFolderName = ""
    @State private var showingRenameAlert = false
    @State private var itemToRename: RemoteFileItem? = nil
    @State private var renamingName = ""
    
    // Sıralama Durumları
    @State private var sortField: FileSortField = .name
    @State private var sortAscending: Bool = true
    @State private var foldersFirst: Bool = true
    @State private var folderSortPreferences: [String: FolderSortPreference] = FolderSortPreference.loadAll()
    @State private var searchText: String = ""
    @State private var isSearchVisible: Bool = false
    @State private var globalSearchResults: [RemoteFileItem] = []
    @State private var isSearchingGlobal: Bool = false
    @State private var globalSearchTask: Task<Void, Never>? = nil
    @State private var searchRestoreStack: [(depth: Int, query: String, results: [RemoteFileItem])] = []
    @State private var suppressNextSearchTrigger: Bool = false
    @StateObject private var thumbCache = MobileThumbnailCache.shared
    
    @State private var selectedPhotos: [PhotosPickerItem] = []
    
    public init() {}
    
    public var body: some View {
        NavigationStack { browserDialogs }
            .onAppear { handlePendingActivityNavigation() }
            .onChange(of: activityStore.pendingNavigation?.id) { _ in
                handlePendingActivityNavigation()
            }
    }

    private func handlePendingActivityNavigation() {
        guard let target = activityStore.pendingNavigation else { return }
        activityStore.pendingNavigation = nil

        if let accountID = target.accountID,
           let matched = manager.servers.first(where: { $0.id == accountID && $0.isConnected }) {
            manager.activeServer = matched
        } else if let matchedByName = manager.servers.first(where: { $0.name == target.subtitle && $0.isConnected }) {
            manager.activeServer = matchedByName
        }

        guard manager.activeServer != nil else { return }
        isConfiguring = false
        selecting = false
        selectedIDs.removeAll()
        pathHistory = []
        pathTitles = []

        if target.isDirectory || target.kind == .visitedFolder || target.kind == .createdFolder {
            let dest = target.remotePath ?? target.folderPath ?? ""
            currentPath = dest
            if !target.title.isEmpty && !dest.isEmpty {
                pathTitles = [target.title]
            }
            refreshFiles()
        } else {
            let folder = target.folderPath ?? ""
            currentPath = folder
            refreshFiles()
            if let remotePath = target.remotePath, !remotePath.isEmpty {
                let item = RemoteFileItem(
                    id: remotePath,
                    name: target.title,
                    href: remotePath,
                    isDirectory: false,
                    size: 0,
                    modificationDate: nil,
                    contentType: nil
                )
                openRemotePreview(item)
            }
        }
    }
    private var browserMain: some View {
            Group {
                if isConfiguring || manager.activeServer == nil {
                    serverSettingsForm
                        .transition(.opacity)
                } else {
                    remoteFilesView
                        .transition(.asymmetric(
                            insertion: .move(edge: navDirection).combined(with: .opacity),
                            removal: .move(edge: navDirection == .trailing ? .leading : .trailing).combined(with: .opacity)
                        ))
                }
            }
            .animation(.easeInOut(duration: 0.25), value: isConfiguring)
            .animation(.easeInOut(duration: 0.25), value: isEditingAccountForm)
            .navigationTitle(currentNavigationTitle)
            .navigationBarTitleDisplayMode(.large)
            .toolbar { browserToolbar }
            .toolbarTitleMenu {
                if currentPath.isEmpty && !isConfiguring && !selecting {
                    cloudSwitcherMenuContent
                }
            }
            .toolbar((isSearchVisible || previewURL != nil) ? .hidden : .visible, for: .navigationBar)
            .toolbar((selecting || previewURL != nil) ? .hidden : .visible, for: .tabBar)
            .animation(.spring(response: 0.25, dampingFraction: 0.85), value: selecting)
            .safeAreaInset(edge: .top) {
                if isSearchVisible {
                    NativeTopSearchBar(
                        text: $searchText,
                        placeholder: "Dosya veya klasör ara...",
                        onCancel: {
                            searchText = ""
                            isSearchVisible = false
                            globalSearchTask?.cancel()
                            globalSearchResults = []
                            searchRestoreStack.removeAll()
                            isSearchingGlobal = false
                        }
                    )
                    .frame(height: 52)
                    .padding(.horizontal, 8)
                    .background(.bar)
                }
            }
    }
    private var browserDialogs: some View {
        browserMain
            .onAppear {
                loadConfig()
                if !(manager.activeServer?.serverURL.isEmpty ?? true) {
                    refreshFiles()
                }
            }
            .alert("Yeni Klasör", isPresented: $showingNewFolderAlert) {
                TextField(L10n.text("Klasör Adı"), text: $newFolderName)
                Button(L10n.text("Oluştur"), action: createFolder)
                Button(L10n.text("İptal"), role: .cancel) { newFolderName = "" }
            }
            .alert("Yeniden Adlandır", isPresented: $showingRenameAlert) {
                TextField(L10n.text("Yeni İsim"), text: $renamingName)
                Button(L10n.text("Tamam"), action: commitRename)
                Button(L10n.text("İptal"), role: .cancel) { renamingName = ""; itemToRename = nil }
            }
            .onChange(of: selectedPhotos) { items in
                uploadSelectedPhotos(items)
            }
            .onChange(of: searchText) { newValue in
                if suppressNextSearchTrigger {
                    suppressNextSearchTrigger = false
                    return
                }
                scheduleGlobalSearch(for: newValue)
            }
            .alert("İşlem tamamlanamadı", isPresented: Binding(get: { operationError != nil }, set: { if !$0 { operationError = nil } })) {
                Button(L10n.text("Tamam")) { operationError = nil }
            } message: { Text(operationError ?? "") }
            .alert(pendingDeletion.count == 1 ? "Öğeyi Sil" : "\(pendingDeletion.count) Öğeyi Sil", isPresented: $showDeleteConfirmation) {
                Button(L10n.text("Sil"), role: .destructive) { deletePending() }
                Button(L10n.text("Vazgeç"), role: .cancel) { pendingDeletion = [] }
            } message: {
                Text("Seçili \(pendingDeletion.count) öğe silinsin mi? Bu işlem sağlayıcıya bağlı olarak kalıcı olabilir.")
            }

        .sheet(isPresented: $showMove) {
            if let account = manager.activeServer { CloudFolderPicker(config: account) { target in moveSelected(to: target, account: account) } }
        }
        .sheet(isPresented: $showFavoritePicker) {
            if let account = manager.activeServer ?? manager.servers.first(where: { $0.isConnected }) {
                CloudFolderPicker(config: account) { target in
                    favoriteStore.addFolder(remotePath: target, server: account)
                    if showFavoritesOnly && currentPath.isEmpty {
                        refreshFiles()
                    }
                }
            }
        }
        .sheet(item: $sharePayload) { payload in
            ShareSheet(activityItems: payload.items)
        }
        .sheet(isPresented: $showCloudManagement) {
            if let account = cloudActionConfig {
                CloudManagementView(config: account, href: cloudActionFile?.href ?? "", name: cloudActionFile?.name ?? "", mode: cloudActionMode)
            }
        }
            .sheet(isPresented: $showDocumentPicker) {
                DocumentPicker { urls in uploadDocuments(urls) }
            }
            .photosPicker(isPresented: $showPhotoPicker, selection: $selectedPhotos, matching: .any(of: [.images, .videos]))
            .sheet(isPresented: $showDocumentScanner) {
                MobileDocumentScannerView(
                    onScan: { scan in
                        showDocumentScanner = false
                        handleScannedDocument(scan)
                    },
                    onCancel: {
                        showDocumentScanner = false
                    },
                    onError: { err in
                        showDocumentScanner = false
                        operationError = err.localizedDescription
                    }
                )
                .ignoresSafeArea()
            }
            .sheet(isPresented: Binding(get: { oauthBrowserURL != nil }, set: { if !$0 { oauthBrowserURL = nil } })) {
                if let url = oauthBrowserURL {
                    MobileSafariView(url: url)
                        .ignoresSafeArea()
                }
            }
            .sheet(isPresented: $showBatchRename) {
                if let account = manager.activeServer {
                    MobileBatchRenameSheet(
                        items: remoteFiles.filter { selectedIDs.contains($0.id) },
                        currentPath: currentPath,
                        server: account,
                        onComplete: {
                            showBatchRename = false
                            selecting = false
                            selectedIDs.removeAll()
                            refreshFiles()
                        }
                    )
                }
            }
            .fullScreenCover(isPresented: Binding(get: { previewURL != nil }, set: { if !$0 { previewURL = nil; isScannedPreview = false } })) {
                if let url = previewURL {
                    MobileFilePreviewCoverView(
                        url: url,
                        isScannedPreview: isScannedPreview,
                        onSaveScanned: manager.activeServer != nil ? { uploadScannedPDFToCloud(url) } : nil,
                        onClose: {
                            previewURL = nil
                            isScannedPreview = false
                        }
                    )
                }
            }
            .overlay {
                if isLoadingPreview {
                    ZStack {
                        Color.black.opacity(0.25).ignoresSafeArea()
                        VStack(spacing: 10) {
                            ProgressView()
                            Text(loadingOverlayText).font(.caption)
                        }
                        .padding(18)
                        .background(.regularMaterial)
                        .cornerRadius(14)
                    }
                }
            }
    }

    private var currentNavigationTitle: String {
        if isConfiguring {
            return isCreatingNewAccount ? "Yeni Hesap" : "Sunucu Ayarları"
        }
        if !currentPath.isEmpty {
            return pathTitles.last ?? manager.activeServer?.name ?? "Bulut"
        }
        if showFavoritesOnly {
            return "Favoriler"
        }
        if showAllClouds && manager.servers.filter({ $0.isConnected }).count > 1 {
            return "Tüm Bulutlar"
        }
        return manager.activeServer?.name ?? "Bulut"
    }

    @ViewBuilder
    private var cloudSwitcherMenuContent: some View {
        let connected = manager.servers.filter { $0.isConnected }
        if connected.count > 1 {
            Button {
                showFavoritesOnly = false
                showAllClouds = true
                currentPath = ""
                pathHistory = []
                pathTitles = []
                selectedIDs.removeAll()
                refreshFiles()
            } label: {
                if showAllClouds && !showFavoritesOnly && currentPath.isEmpty {
                    Label("Tüm Bulutlar", systemImage: "checkmark")
                } else {
                    Label("Tüm Bulutlar", systemImage: "cloud.fill")
                }
            }
        }

        Button {
            showFavoritesOnly = true
            showAllClouds = false
            currentPath = ""
            pathHistory = []
            pathTitles = []
            selectedIDs.removeAll()
            refreshFiles()
        } label: {
            if showFavoritesOnly && currentPath.isEmpty {
                Label("Favoriler", systemImage: "checkmark")
            } else {
                Label("Favoriler", systemImage: "star.fill")
            }
        }
        Divider()

        ForEach(connected) { account in
            Button {
                showFavoritesOnly = false
                showAllClouds = false
                manager.setActiveServer(account)
                currentPath = ""
                pathHistory = []
                pathTitles = []
                selectedIDs.removeAll()
                loadConfig()
                refreshFiles()
            } label: {
                if !showFavoritesOnly && (!showAllClouds || connected.count <= 1) && currentPath.isEmpty && manager.activeServer?.id == account.id {
                    Label(account.name, systemImage: "checkmark")
                } else {
                    Label(account.name, systemImage: account.storageProtocol.icon)
                }
            }
        }

        Divider()
        Button {
            startNewAccount()
        } label: {
            Label("Yeni Hesap Ekle...", systemImage: "plus.circle")
        }
    }

    @ToolbarContentBuilder private var browserToolbar: some ToolbarContent {

                if selecting && !isConfiguring {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            let allIDs = Set(sortedRemoteFiles.map(\.id))
                            if selectedIDs.count == allIDs.count && !allIDs.isEmpty {
                                selectedIDs.removeAll()
                            } else {
                                selectedIDs = allIDs
                            }
                        } label: {
                            Text(selectedIDs.count == sortedRemoteFiles.count && !sortedRemoteFiles.isEmpty ? "Temizle" : "Tümünü Seç")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                        }
                        .tint(.primary)
                    }
                } else if !currentPath.isEmpty && !isConfiguring {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: goBack) {
                            Label(L10n.text("Geri"), systemImage: "chevron.backward")
                                .foregroundStyle(.primary)
                        }
                        .tint(.primary)
                    }
                } else if !isConfiguring {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu {
                            cloudSwitcherMenuContent
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: showFavoritesOnly ? "star.fill" : "cloud.fill")
                                    .font(.subheadline.weight(.semibold))
                                Image(systemName: "chevron.down")
                                    .font(.caption2.weight(.bold))
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 6)
                        }
                        .tint(.primary)
                        .accessibilityLabel("Bulutlar")
                    }
                }
                
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if isConfiguring {
                        Button(action: { isConfiguring = false }) {
                            Label("Kapat", systemImage: "xmark")
                                .foregroundStyle(.primary)
                        }
                        .tint(.primary)
                    } else if selecting {
                        Button("Bitti") {
                            selecting = false
                            selectedIDs.removeAll()
                        }
                        .fontWeight(.semibold)
                        .foregroundStyle(.primary)
                        .tint(.primary)
                    } else {
                        Button {
                            isSearchVisible = true
                        } label: {
                            Label("Ara", systemImage: "magnifyingglass")
                                .foregroundStyle(.primary)
                        }
                        .tint(.primary)

                        Menu {
                            Button { showDocumentPicker = true } label: { Label(L10n.text("Dosya Yükle"), systemImage: "doc.badge.plus") }
                            Button { showPhotoPicker = true } label: {
                                Label("Fotoğraf Yükle", systemImage: "photo.badge.plus")
                            }
                            if VNDocumentCameraViewController.isSupported {
                                Button { showDocumentScanner = true } label: {
                                    Label("Belge Tara", systemImage: "doc.viewfinder")
                                }
                            }
                            Button(action: { showingNewFolderAlert = true }) {
                                Label(L10n.text("Yeni Klasör"), systemImage: "folder.badge.plus")
                            }
                        } label: {
                            Label("Ekle", systemImage: "plus")
                                .foregroundStyle(.primary)
                        }
                        .tint(.primary)

                        CloudMoreMenuButton(
                            sortField: sortField,
                            sortAscending: sortAscending,
                            foldersFirst: foldersFirst,
                            isGoogleDrive: manager.activeServer?.storageProtocol == .googleDrive,
                            connectedServers: manager.servers.filter { $0.isConnected },
                            activeServerID: manager.activeServer?.id,
                            showAllClouds: showAllClouds,
                            showFavoritesOnly: showFavoritesOnly,
                            isAtRoot: currentPath.isEmpty,
                            onSelectMode: {
                                selecting = true
                                selectedIDs.removeAll()
                            },
                            onChangeSortField: { field in
                                sortField = field
                                saveSortForCurrentFolder()
                            },
                            onToggleAscending: { asc in
                                sortAscending = asc
                                saveSortForCurrentFolder()
                            },
                            onToggleFoldersFirst: {
                                foldersFirst.toggle()
                                saveSortForCurrentFolder()
                            },
                            onGoogleTrash: { presentCloudAction(nil, mode: .trash) },
                            onSelectAllClouds: {
                                showFavoritesOnly = false
                                showAllClouds = true
                                currentPath = ""; pathHistory = []; pathTitles = []; selectedIDs.removeAll()
                                refreshFiles()
                            },
                            onSelectFavorites: {
                                showFavoritesOnly = true
                                showAllClouds = false
                                currentPath = ""; pathHistory = []; pathTitles = []; selectedIDs.removeAll()
                                refreshFiles()
                            },
                            onSelectAccount: { account in
                                showFavoritesOnly = false
                                showAllClouds = false
                                manager.setActiveServer(account)
                                currentPath = ""; pathHistory = []; pathTitles = []; selectedIDs.removeAll()
                                loadConfig()
                                refreshFiles()
                            },
                            onAddAccount: { startNewAccount() },
                            onServerSettings: {
                                isCreatingNewAccount = false
                                isEditingAccountForm = false
                                loadConfig()
                                isConfiguring = true
                            }
                        )
                        .frame(width: 34, height: 34)
                    }
                }

                if selecting {
                    ToolbarItem(placement: .bottomBar) {
                        HStack(spacing: 24) {
                            Button { shareSelected() } label: {
                                Image(systemName: "square.and.arrow.up")
                            }
                            .accessibilityLabel(L10n.text("Paylaş"))
                            .disabled(selectedIDs.isEmpty)

                            Button { showMove = true } label: {
                                Image(systemName: "folder")
                            }
                            .accessibilityLabel(L10n.text("Taşı"))
                            .disabled(selectedIDs.isEmpty)

                            Menu {
                                Button { shareSelected() } label: {
                                    Label(L10n.text("Paylaş"), systemImage: "square.and.arrow.up")
                                }
                                if canShareSelectedCloudLinks {
                                    Button { shareSelectedLinks() } label: {
                                        Label(L10n.text("Paylaşım Bağlantısı"), systemImage: "link")
                                    }
                                }
                                if selectedIDs.count > 1 {
                                    Button { showBatchRename = true } label: {
                                        Label("Toplu Adlandır", systemImage: "pencil.and.list.clipboard")
                                    }
                                }
                                Button { archiveSelectedAsZip() } label: {
                                    Label("ZIP Olarak Arşivle", systemImage: "doc.zipper")
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                            }
                            .disabled(selectedIDs.isEmpty)
                        }
                        .fixedSize()
                        .padding(.horizontal, 8)
                    }

                    ToolbarItem(placement: .bottomBar) {
                        Spacer(minLength: 12)
                    }

                    ToolbarItem(placement: .bottomBar) {
                        Text("\(selectedIDs.count) seçili")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 12)
                    }

                    ToolbarItem(placement: .bottomBar) {
                        Spacer(minLength: 12)
                    }

                    ToolbarItem(placement: .bottomBar) {
                        Button(role: .destructive) {
                            pendingDeletion = selectedRemoteFiles
                            showDeleteConfirmation = true
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(selectedIDs.isEmpty ? Color.secondary : Color.red)
                        }
                        .padding(.horizontal, 4)
                        .disabled(selectedIDs.isEmpty)
                    }
                }

    }

    private var currentSortKey: String {
        if showFavoritesOnly && currentPath.isEmpty {
            return "FAVORITES"
        }
        let connected = manager.servers.filter { $0.isConnected }
        if showAllClouds && currentPath.isEmpty && connected.count > 1 {
            return "ALL_CLOUDS"
        }
        return "\(manager.activeServer?.id.uuidString ?? "default")::\(currentPath)"
    }

    private func syncSortForCurrentFolder() {
        let pref = folderSortPreferences[currentSortKey] ?? FolderSortPreference.default
        sortField = pref.field
        sortAscending = pref.ascending
        foldersFirst = pref.foldersFirst
    }

    private func saveSortForCurrentFolder() {
        let pref = FolderSortPreference(fieldRaw: sortField.rawValue, ascending: sortAscending, foldersFirst: foldersFirst)
        folderSortPreferences[currentSortKey] = pref
        FolderSortPreference.saveAll(folderSortPreferences)
    }

    private func providerAccentColor(for proto: StorageProtocol) -> Color {
        switch proto {
        case .googleDrive: return Color(red: 0.26, green: 0.52, blue: 0.96)
        case .oneDrive: return Color(red: 0.01, green: 0.47, blue: 0.84)
        case .webdav: return .indigo
        case .smb: return .blue
        case .s3: return Color(red: 0.95, green: 0.55, blue: 0.12)
        case .ftp: return .teal
        case .sftp: return .mint
        }
    }

    private func providerBadge(for proto: StorageProtocol, size: CGFloat = 32) -> some View {
        ProviderLogoView(proto: proto, size: size)
    }

    private func providerOptionRow(_ proto: StorageProtocol) -> some View {
        Button {
            startNewAccount(for: proto)
        } label: {
            HStack(spacing: 12) {
                ProviderLogoView(proto: proto, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(proto.providerName)
                        .font(.body)
                        .foregroundStyle(.primary)
                    Text(proto.providerSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Sunucu Yapılandırma Formu
    private var serverSettingsForm: some View {
        Form {
            if !isEditingAccountForm {
                if !manager.servers.isEmpty {
                    Section(header: Text("Kayıtlı Hesaplar")) {
                        ForEach(manager.servers) { account in
                            HStack(spacing: 12) {
                                Button {
                                    isCreatingNewAccount = false
                                    manager.setActiveServer(account)
                                    currentPath = ""; pathHistory = []; pathTitles = []; selectedIDs = []
                                    loadConfig()
                                    isConfiguring = false
                                    refreshFiles()
                                } label: {
                                    HStack(spacing: 12) {
                                        ProviderLogoView(proto: account.storageProtocol, size: 30)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(account.name)
                                                .font(.body)
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text(account.storageProtocol.providerName)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        if manager.activeServer?.id == account.id {
                                            Image(systemName: "checkmark")
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.indigo)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    isCreatingNewAccount = false
                                    manager.setActiveServer(account)
                                    loadConfig()
                                    testMessage = nil
                                    isEditingAccountForm = true
                                } label: {
                                    Image(systemName: "info.circle")
                                        .font(.body)
                                        .foregroundStyle(.indigo)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Hesap Detayları")
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    manager.deleteServer(account)
                                    loadConfig()
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .accessibilityLabel("Sil")
                                .tint(.red)
                            }
                        }
                    }
                }

                Section(header: Text("Hesap Ekle")) {
                    providerOptionRow(.googleDrive)
                    providerOptionRow(.oneDrive)
                    providerOptionRow(.webdav)
                    providerOptionRow(.smb)
                    providerOptionRow(.s3)
                    providerOptionRow(.ftp)
                }

                Section(header: HStack {
                    Text("Yerel Ağ (Wi-Fi)")
                    Spacer()
                    if bonjourBrowser.isSearching {
                        ProgressView().scaleEffect(0.75)
                    } else {
                        Button("Yenile") { bonjourBrowser.start() }
                            .font(.caption)
                    }
                }) {
                    if bonjourBrowser.devices.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "wifi")
                                .foregroundStyle(.secondary)
                            Text(bonjourBrowser.isSearching ? "Aynı ağdaki cihazlar taranıyor..." : "Wi-Fi üzerinde cihaz bulunamadı")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ForEach(bonjourBrowser.devices) { dev in
                            Button {
                                startNewAccount(for: dev.isSMB ? .smb : .webdav)
                                serverName = dev.name
                                serverURL = dev.urlString
                                testMessage = nil
                            } label: {
                                HStack(spacing: 12) {
                                    ProviderLogoView(proto: dev.isSMB ? .smb : .webdav, size: 28)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(dev.name)
                                            .font(.body)
                                            .foregroundStyle(.primary)
                                        Text(dev.urlString)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            } else {
                Section {
                    Button {
                        isCreatingNewAccount = false
                        isEditingAccountForm = false
                        testMessage = nil
                    } label: {
                        Label("Hesaplar", systemImage: "chevron.left")
                    }
                }

                Section {
                    HStack(spacing: 12) {
                        ProviderLogoView(proto: storageProtocol, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(storageProtocol.providerName)
                                .font(.headline)
                            Text(storageProtocol.providerSubtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)

                    if isCreatingNewAccount {
                        Picker("Sağlayıcı", selection: $storageProtocol) {
                            ForEach([StorageProtocol.googleDrive, .oneDrive, .webdav, .smb, .s3, .ftp]) { proto in
                                Text(proto.providerName).tag(proto)
                            }
                        }
                        .onChange(of: storageProtocol) { newProto in
                            let trimmedName = serverName.trimmingCharacters(in: .whitespacesAndNewlines)
                            let isDefaultName = trimmedName.isEmpty || StorageProtocol.allCases.contains(where: { $0.providerName == trimmedName }) || trimmedName == "Bulut Hesabım" || trimmedName == "Yeni Bulut Hesabım"
                            if isCreatingNewAccount || isDefaultName {
                                serverName = newProto.providerName
                            }
                            if isCreatingNewAccount || serverURL.isEmpty || serverURL == "ftp://" || serverURL == "https://s3.amazonaws.com" || serverURL.contains("googleapis.com/drive") || serverURL.contains("graph.microsoft.com") {
                                serverURL = defaultURL(for: newProto)
                            }
                        }
                    }
                }

                Section(header: Text(isCreatingNewAccount ? "Hesap Bilgileri" : "Bağlantı Ayarları")) {
                    HStack {
                        Text("Ad")
                            .foregroundStyle(.secondary)
                        TextField("örn: İş Drive, Ev NAS", text: $serverName)
                            .multilineTextAlignment(.trailing)
                    }

                    if storageProtocol == .webdav || storageProtocol == .s3 || storageProtocol == .ftp || storageProtocol == .smb {
                        HStack {
                            Text("Sunucu")
                                .foregroundStyle(.secondary)
                            TextField(
                                storageProtocol == .smb ? "smb://192.168.1.50" : (storageProtocol == .ftp ? "ftp://sunucu:21" : (storageProtocol == .s3 ? "https://s3.amazonaws.com" : "https://alanadi.com/dav")),
                                text: $serverURL
                            )
                            .multilineTextAlignment(.trailing)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                            .keyboardType(.URL)
                        }
                    }

                    if storageProtocol == .smb {
                        HStack {
                            Text("Paylaşım")
                                .foregroundStyle(.secondary)
                            TextField("Opsiyonel", text: $smbShare)
                                .multilineTextAlignment(.trailing)
                                .autocapitalization(.none)
                                .disableAutocorrection(true)
                        }
                    }

                    if storageProtocol == .s3 {
                        HStack {
                            Text("Bucket")
                                .foregroundStyle(.secondary)
                            TextField("bucket-adi", text: $bucketName)
                                .multilineTextAlignment(.trailing)
                                .autocapitalization(.none)
                                .disableAutocorrection(true)
                        }
                        HStack {
                            Text("Bölge")
                                .foregroundStyle(.secondary)
                            TextField("us-east-1", text: $region)
                                .multilineTextAlignment(.trailing)
                                .autocapitalization(.none)
                                .disableAutocorrection(true)
                        }
                    }

                    if storageProtocol == .googleDrive || storageProtocol == .oneDrive {
                        Button(action: startMobileOAuthLogin) {
                            HStack(spacing: 10) {
                                ProviderLogoView(proto: storageProtocol, size: 22)
                                Text(storageProtocol == .googleDrive ? "Google ile Giriş Yap" : "OneDrive ile Giriş Yap")
                                    .fontWeight(.medium)
                            }
                        }
                        .disabled(isTesting)

                        if !password.isEmpty {
                            Label("Bağlantı tokenı hazır", systemImage: "checkmark.seal.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                        }

                        DisclosureGroup("Gelişmiş Ayarlar", isExpanded: $showAdvancedOAuth) {
                            if storageProtocol == .googleDrive {
                                TextField("Client ID", text: $clientId)
                                    .autocapitalization(.none)
                                    .disableAutocorrection(true)
                                SecureField("Client Secret (Opsiyonel)", text: $clientSecret)
                            }
                            SecureField("Erişim Tokenı", text: $password)
                        }
                        .font(.subheadline)
                    } else {
                        HStack {
                            Text(storageProtocol == .s3 ? "Access Key" : L10n.text("Kullanıcı"))
                                .foregroundStyle(.secondary)
                            TextField(storageProtocol == .s3 ? "AKIA..." : "kullanici", text: $username)
                                .multilineTextAlignment(.trailing)
                                .autocapitalization(.none)
                                .disableAutocorrection(true)
                        }
                        HStack {
                            Text(storageProtocol == .s3 ? "Secret Key" : L10n.text("Şifre"))
                                .foregroundStyle(.secondary)
                            Group {
                                if showPasswordPlain {
                                    TextField("Şifre", text: $password)
                                } else {
                                    SecureField("••••••", text: $password)
                                }
                            }
                            .multilineTextAlignment(.trailing)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                            Button {
                                showPasswordPlain.toggle()
                            } label: {
                                Image(systemName: showPasswordPlain ? "eye.slash" : "eye")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Section {
                    Button(action: testAndSave) {
                        HStack {
                            if isTesting { ProgressView() }
                            Text(isTesting ? "Bağlanıyor..." : (isCreatingNewAccount ? "Hesabı Ekle ve Bağlan" : "Kaydet ve Bağlan"))
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(isTesting || ((storageProtocol == .googleDrive || storageProtocol == .oneDrive) ? password.isEmpty : serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))

                    if let msg = testMessage {
                        let isError = msg.lowercased().contains("hata") || msg.lowercased().contains("başarısız") || msg.lowercased().contains("error")
                        Label(msg, systemImage: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(isError ? .red : .green)
                    }

                    if !isCreatingNewAccount, let active = manager.activeServer {
                        Button(role: .destructive) {
                            manager.deleteServer(active)
                            isEditingAccountForm = false
                            loadConfig()
                        } label: {
                            Text("Hesabı Sil")
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
        }
        .onAppear { bonjourBrowser.start() }
        .onDisappear { bonjourBrowser.stop() }
    }
    
    // MARK: - Uzak Dosya Listesi ve Sıralama
    private func turkishSearchNormalized(_ value: String) -> String {
        value.lowercased(with: Locale(identifier: "tr_TR"))
            .replacingOccurrences(of: "ı", with: "i")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "tr_TR"))
    }

    private var sortedRemoteFiles: [RemoteFileItem] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let normQuery = turkishSearchNormalized(trimmed)
        let base: [RemoteFileItem]
        if normQuery.isEmpty {
            base = remoteFiles
        } else {
            var seen = Set<String>()
            var merged: [RemoteFileItem] = []
            for item in remoteFiles where turkishSearchNormalized(item.name).contains(normQuery) {
                let serverKey = fileAccountMap[item.id]?.id.uuidString ?? manager.activeServer?.id.uuidString ?? ""
                if seen.insert("\(serverKey)::\(item.id)").inserted {
                    merged.append(item)
                }
            }
            for item in globalSearchResults {
                let serverKey = fileAccountMap[item.id]?.id.uuidString ?? manager.activeServer?.id.uuidString ?? ""
                if seen.insert("\(serverKey)::\(item.id)").inserted {
                    merged.append(item)
                }
            }
            base = merged
        }
        return base.sorted(by: { (item1: RemoteFileItem, item2: RemoteFileItem) -> Bool in
            if foldersFirst {
                if item1.isDirectory && !item2.isDirectory { return true }
                if !item1.isDirectory && item2.isDirectory { return false }
            }
            
            let comparison: ComparisonResult
            switch sortField {
            case .name:
                comparison = item1.name.localizedStandardCompare(item2.name)
            case .date:
                let d1 = item1.modificationDate ?? Date.distantPast
                let d2 = item2.modificationDate ?? Date.distantPast
                if d1 == d2 {
                    comparison = item1.name.localizedStandardCompare(item2.name)
                } else {
                    comparison = d1.compare(d2)
                }
            case .size:
                if item1.size == item2.size {
                    comparison = item1.name.localizedStandardCompare(item2.name)
                } else if item1.size < item2.size {
                    comparison = .orderedAscending
                } else {
                    comparison = .orderedDescending
                }
            case .kind:
                let ext1 = item1.isDirectory ? "" : (item1.name as NSString).pathExtension.lowercased()
                let ext2 = item2.isDirectory ? "" : (item2.name as NSString).pathExtension.lowercased()
                if ext1 == ext2 {
                    comparison = item1.name.localizedStandardCompare(item2.name)
                } else {
                    comparison = ext1.localizedStandardCompare(ext2)
                }
            }
            return sortAscending ? (comparison == .orderedAscending) : (comparison == .orderedDescending)
        })
    }

    private var remoteFilesView: some View {
        VStack(spacing: 0) {
            if isLoading && remoteFiles.isEmpty {
                Spacer()
                ProgressView()
                Spacer()
            } else if let listingError = listingError {
                ContentUnavailableView {
                    Label(L10n.text("Klasör açılamadı"), systemImage: "exclamationmark.triangle")
                } description: { Text(listingError) } actions: {
                    Button(L10n.text("Yeniden Dene"), action: refreshFiles)
                }
            } else if remoteFiles.isEmpty && showFavoritesOnly && currentPath.isEmpty {
                VStack(spacing: 16) {
                    Spacer()
                    ZStack {
                        Circle()
                            .fill(Color.orange.opacity(0.10))
                            .frame(width: 84, height: 84)
                        Image(systemName: "star.fill")
                            .font(.system(size: 38))
                            .foregroundColor(.orange)
                    }
                    Text("Henüz Favori Yok")
                        .font(.title3.weight(.semibold))
                        .foregroundColor(.primary)
                    Text("Sık kullandığınız klasörleri favorilere eklemek için aşağıdan klasör seçin veya listede bir klasöre basılı tutun.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 36)
                    Button {
                        showFavoritePicker = true
                    } label: {
                        Label("Favori Klasör Seç", systemImage: "star.badge.plus")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else if remoteFiles.isEmpty && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(spacing: 16) {
                    Spacer()
                    ZStack {
                        Circle()
                            .fill(Color.indigo.opacity(0.08))
                            .frame(width: 84, height: 84)
                        Image(systemName: "cloud.fill")
                            .font(.system(size: 38))
                            .foregroundColor(.indigo)
                    }
                    
                    Text(L10n.text("Bu Klasör Boş"))
                        .font(.title3.weight(.semibold))
                        .foregroundColor(.primary)
                    
                    Text("Dosya eklemek için yukarıdaki + simgesine dokunabilir veya aşağıdaki butonları kullanabilirsiniz.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 36)
                    
                    HStack(spacing: 12) {
                        Button(action: { showingNewFolderAlert = true }) {
                            Label(L10n.text("Yeni Klasör"), systemImage: "folder.badge.plus")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        
                        PhotosPicker(selection: $selectedPhotos, matching: .any(of: [.images, .videos])) {
                            Label("Fotoğraf", systemImage: "photo.badge.plus")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.top, 4)
                    
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else {
                List {
                    if isSearchingGlobal {
                        HStack(spacing: 8) {
                            ProgressView().scaleEffect(0.8)
                            Text("Tüm klasörlerde aranıyor...")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .listRowSeparator(.hidden)
                    }
                    ForEach(sortedRemoteFiles) { file in
                        HStack(spacing: 14) {
                            if selecting {
                                let isSelected = selectedIDs.contains(file.id)
                                ZStack {
                                    Circle()
                                        .fill(isSelected ? Color.indigo : Color.clear)
                                        .frame(width: 24, height: 24)
                                    Circle()
                                        .stroke(isSelected ? Color.indigo : Color.secondary.opacity(0.45), lineWidth: 1.75)
                                        .frame(width: 24, height: 24)
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 12, weight: .bold))
                                            .foregroundStyle(.white)
                                    }
                                }
                                .animation(.spring(response: 0.2, dampingFraction: 0.75), value: isSelected)
                                .transition(.scale.combined(with: .opacity))
                            }
                            remoteFileLeadingIcon(for: file)
                                .onAppear {
                                    if let server = fileAccountMap[file.id] ?? manager.activeServer {
                                        thumbCache.loadIfNeeded(file: file, server: server)
                                    }
                                }
                            
                            VStack(alignment: .leading, spacing: 2) {
                                Text(file.name)
                                    .font(.body.weight(.medium))
                                    .lineLimit(1)
                                if ((showAllClouds || showFavoritesOnly) && currentPath.isEmpty) || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                   let account = fileAccountMap[file.id] {
                                    Text(file.isDirectory ? account.name : "\(file.formattedSize) · \(account.name)")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                } else {
                                    Text(file.formattedSize)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                            
                            Spacer()

                            if let account = fileAccountMap[file.id] ?? manager.activeServer,
                               favoriteStore.isFavorite(accountID: account.id, remotePath: file.href) {
                                Image(systemName: "star.fill")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                        .padding(.vertical, 4)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .alignmentGuide(.listRowSeparatorLeading) { _ in -16 }
                        .alignmentGuide(.listRowSeparatorTrailing) { d in d.width + 16 }
                        .listRowBackground(selecting && selectedIDs.contains(file.id) ? Color.indigo.opacity(0.08) : nil)
                        .contentShape(Rectangle())
                        .onTapGesture { activate(file) }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { activate(file) }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                pendingDeletion = [file]; showDeleteConfirmation = true
                            } label: {
                                Image(systemName: "trash")
                            }
                            .accessibilityLabel(L10n.text("Sil"))
                            .tint(.red)
                        }
                        .swipeActions(edge: .leading) {
                            Button {
                                startRenaming(file)
                            } label: {
                                Image(systemName: "pencil")
                            }
                            .accessibilityLabel("Adlandır")
                            .tint(.orange)
                        }
                        .contextMenu {
                            Button {
                                selecting = true
                                selectedIDs.insert(file.id)
                            } label: {
                                Label("Seç", systemImage: "checkmark.circle")
                            }

                            Button {
                                activate(file)
                            } label: {
                                Label(file.isDirectory ? "Klasörü Aç" : "Önizle", systemImage: file.isDirectory ? "folder" : "eye")
                            }

                            Button {
                                if let account = fileAccountMap[file.id] ?? manager.activeServer {
                                    favoriteStore.toggle(name: file.name, remotePath: file.href, server: account, isDirectory: file.isDirectory)
                                    if showFavoritesOnly && currentPath.isEmpty {
                                        refreshFiles()
                                    }
                                }
                            } label: {
                                let favServer = fileAccountMap[file.id] ?? manager.activeServer
                                let isFav = favServer.map { favoriteStore.isFavorite(accountID: $0.id, remotePath: file.href) } ?? false
                                Label(isFav ? "Favorilerden Çıkar" : "Favorilere Ekle", systemImage: isFav ? "star.slash" : "star")
                            }

                            Button {
                                selectedIDs = [file.id]
                                showMove = true
                            } label: {
                                Label("Taşı...", systemImage: "folder.badge.gearshape")
                            }

                            if let account = server(for: file), account.storageProtocol == .googleDrive || account.storageProtocol == .oneDrive {
                                Divider()
                                Button { presentCloudAction(file, mode: .sharing) } label: {
                                    Label(L10n.text("Paylaşım Bağlantısı..."), systemImage: "link")
                                }
                                if !file.isDirectory {
                                    Button { presentCloudAction(file, mode: .versions) } label: {
                                        Label(L10n.text("Sürüm Geçmişi..."), systemImage: "clock.arrow.circlepath")
                                    }
                                }
                            }

                            Divider()

                            if !file.isDirectory {
                                Button { shareFiles([file]) } label: {
                                    Label(L10n.text("Paylaş"), systemImage: "square.and.arrow.up")
                                }
                                Button { downloadFiles([file]) } label: {
                                    Label(L10n.text("Çevrimdışı Kaydet"), systemImage: "arrow.down.circle")
                                }
                            }
                            Button { archiveItemsAsZip([file]) } label: {
                                Label("ZIP Olarak Arşivle...", systemImage: "doc.zipper")
                            }
                            if !file.isDirectory && file.name.lowercased().hasSuffix(".zip") {
                                Button { extractRemoteZip(file) } label: {
                                    Label("Buraya Çıkar...", systemImage: "archivebox")
                                }
                            }
                            Button {
                                startRenaming(file)
                            } label: {
                                Label(L10n.text("Yeniden Adlandır"), systemImage: "pencil")
                            }

                            Divider()

                            Button(role: .destructive) {
                                pendingDeletion = [file]; showDeleteConfirmation = true
                            } label: {
                                Label(L10n.text("Sil"), systemImage: "trash")
                            }
                        }
                    }
                }
                .scrollDismissesKeyboard(.immediately)
                .listStyle(.plain)
                .refreshable {
                    refreshFiles()
                }
            }
        }
    }
    
    // MARK: - Uzak Dosya Küçük Resmi & Klasör Simgesi
    @ViewBuilder
    private func remoteFileLeadingIcon(for file: RemoteFileItem) -> some View {
        if file.isDirectory {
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
        } else if let thumb = thumbCache.thumbnails[file.id] {
            Image(uiImage: thumb)
                .resizable()
                .scaledToFit()
                .frame(width: 40, height: 40)
                .overlay(
                    Rectangle()
                        .stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
        } else {
            Image(systemName: file.systemIcon)
                .font(.system(size: 26, weight: .regular))
                .foregroundColor(file.name.lowercased().hasSuffix(".pdf") ? .red : .indigo)
                .frame(width: 40, height: 40)
        }
    }

    // MARK: - İşlemler
    private var selectedRemoteFiles: [RemoteFileItem] {
        sortedRemoteFiles.filter { selectedIDs.contains($0.id) }
    }

    private func server(for file: RemoteFileItem) -> CloudreveServerConfig? {
        fileAccountMap[file.id] ?? manager.activeServer
    }

    private var canShareSelectedCloudLinks: Bool {
        let targets = selectedRemoteFiles
        if targets.isEmpty {
            let proto = manager.activeServer?.storageProtocol
            return proto == .googleDrive || proto == .oneDrive
        }
        return targets.contains { file in
            let proto = server(for: file)?.storageProtocol
            return proto == .googleDrive || proto == .oneDrive
        }
    }

    private func shareSelected() {
        shareFiles(selectedRemoteFiles)
    }

    private func shareFiles(_ files: [RemoteFileItem]) {
        guard !files.isEmpty else { return }
        let regularFiles = files.filter { !$0.isDirectory }
        if regularFiles.isEmpty {
            let allCloudLinkable = files.allSatisfy { file in
                let proto = server(for: file)?.storageProtocol
                return proto == .googleDrive || proto == .oneDrive
            }
            if allCloudLinkable {
                shareLinks(for: files)
            } else {
                operationError = "Klasör doğrudan paylaşılamaz. Paylaşmak için dosya seçin."
            }
            return
        }

        let pairs: [(RemoteFileItem, CloudreveServerConfig?)] = regularFiles.map { ($0, server(for: $0)) }
        let folderPath = currentPath
        loadingOverlayText = "Paylaşım hazırlanıyor..."
        isLoadingPreview = true

        Task {
            let fm = FileManager.default
            let tmpRoot = fm.temporaryDirectory.appendingPathComponent("HDriveMobileShare", isDirectory: true)
            try? fm.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
            if let oldSessions = try? fm.contentsOfDirectory(at: tmpRoot, includingPropertiesForKeys: [.creationDateKey], options: []) {
                let cutoff = Date().addingTimeInterval(-3600)
                for entry in oldSessions {
                    let created = (try? entry.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? cutoff
                    if created < cutoff {
                        try? fm.removeItem(at: entry)
                    }
                }
            }
            let sessionDir = tmpRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? fm.createDirectory(at: sessionDir, withIntermediateDirectories: true)

            var downloadedURLs: [URL] = []
            var sharedPairs: [(RemoteFileItem, CloudreveServerConfig)] = []
            var errors: [String] = []

            for (file, account) in pairs {
                guard let account else {
                    errors.append("\(file.name): Hesap bulunamadı.")
                    continue
                }
                let localURL = Self.uniqueLocalURL(in: sessionDir, fileName: file.name)
                let client = WebDAVClient(config: account)
                do {
                    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                        client.downloadFile(href: file.href, to: localURL, progress: { _ in }) { err in
                            if let err { cont.resume(throwing: err) } else { cont.resume() }
                        }
                    }
                    downloadedURLs.append(localURL)
                    sharedPairs.append((file, account))
                } catch {
                    errors.append("\(file.name): \(error.localizedDescription)")
                }
            }

            let finalURLs = downloadedURLs
            let finalShared = sharedPairs
            let message = errors.joined(separator: "\n")
            await MainActor.run {
                isLoadingPreview = false
                if !finalURLs.isEmpty {
                    for (file, account) in finalShared {
                        MobileActivityStore.shared.record(
                            title: file.name,
                            subtitle: account.name,
                            kind: .shared,
                            accountID: account.id,
                            remotePath: file.href,
                            folderPath: folderPath,
                            isDirectory: file.isDirectory
                        )
                    }
                    sharePayload = SharePayload(items: finalURLs)
                } else {
                    operationError = message.isEmpty ? "Paylaşılacak dosya hazırlanamadı." : message
                }
            }
        }
    }

    private static func uniqueLocalURL(in directory: URL, fileName: String) -> URL {
        let fm = FileManager.default
        let safeName = (fileName as NSString).lastPathComponent
        let baseName = safeName.isEmpty ? "dosya" : safeName
        var candidate = directory.appendingPathComponent(baseName)
        if !fm.fileExists(atPath: candidate.path) {
            return candidate
        }
        let ns = baseName as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        var index = 2
        while fm.fileExists(atPath: candidate.path) {
            let nextName = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            candidate = directory.appendingPathComponent(nextName)
            index += 1
        }
        return candidate
    }

    private func shareSelectedLinks() {
        shareLinks(for: selectedRemoteFiles)
    }

    private func shareLinks(for files: [RemoteFileItem]) {
        guard !files.isEmpty else { return }
        let pairs: [(RemoteFileItem, CloudreveServerConfig?)] = files.map { ($0, server(for: $0)) }
        let folderPath = currentPath
        loadingOverlayText = "Paylaşım bağlantısı hazırlanıyor..."
        isLoadingPreview = true

        Task {
            var links: [URL] = []
            var sharedPairs: [(RemoteFileItem, CloudreveServerConfig)] = []
            var errors: [String] = []

            for (file, account) in pairs {
                guard let account else {
                    errors.append("\(file.name): Hesap bulunamadı.")
                    continue
                }
                guard account.storageProtocol == .googleDrive || account.storageProtocol == .oneDrive else {
                    errors.append("\(file.name): Bu sağlayıcı bağlantı paylaşımını desteklemiyor.")
                    continue
                }
                let client = WebDAVClient(config: account)
                do {
                    links.append(try await client.readOnlyLink(href: file.href))
                    sharedPairs.append((file, account))
                } catch {
                    errors.append("\(file.name): \(error.localizedDescription)")
                }
            }

            let values = links
            let finalShared = sharedPairs
            let message = errors.joined(separator: "\n")
            await MainActor.run {
                isLoadingPreview = false
                if !values.isEmpty {
                    for (file, account) in finalShared {
                        MobileActivityStore.shared.record(
                            title: file.name,
                            subtitle: account.name,
                            kind: .shared,
                            accountID: account.id,
                            remotePath: file.href,
                            folderPath: folderPath,
                            isDirectory: file.isDirectory
                        )
                    }
                    sharePayload = SharePayload(items: values)
                } else {
                    operationError = message.isEmpty ? "Paylaşım bağlantısı oluşturulamadı." : message
                }
            }
        }
    }
    private func moveSelected(to target: String, account: CloudreveServerConfig) {
        let files = remoteFiles.filter { selectedIDs.contains($0.id) }
        Task {
            var errors: [String] = []
            let client = WebDAVClient(config: account)
            do {
                let destinations: [RemoteFileItem] = try await withCheckedThrowingContinuation { continuation in client.listFiles(at: target) { continuation.resume(with: $0) } }
                for file in files {
                    if destinations.contains(where: { $0.name == file.name }) { errors.append(file.name + ": Hedefte aynı adlı öğe var."); continue }
                    do { try await client.moveItem(href: file.href, name: file.name, toFolder: target) }
                    catch { errors.append(file.name + ": " + error.localizedDescription) }
                }
            } catch { errors.append(error.localizedDescription) }
            let message = errors.joined(separator: "\n")
            await MainActor.run { if !message.isEmpty { operationError = message }; if manager.activeServer?.id == account.id { refreshFiles() } }
        }
    }

    private func activate(_ file: RemoteFileItem) {
        if selecting {
            if selectedIDs.contains(file.id) { selectedIDs.remove(file.id) } else { selectedIDs.insert(file.id) }
        } else {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            if let itemServer = fileAccountMap[file.id], manager.activeServer?.id != itemServer.id {
                manager.setActiveServer(itemServer)
            }
            if file.isDirectory {
                let activeQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                if isSearchVisible || !activeQuery.isEmpty {
                    searchRestoreStack.append((depth: pathHistory.count, query: searchText, results: globalSearchResults))
                    globalSearchTask?.cancel()
                    isSearchingGlobal = false
                    suppressNextSearchTrigger = true
                    searchText = ""
                    isSearchVisible = false
                    globalSearchResults = []
                }
                navDirection = .trailing
                withAnimation(.easeInOut(duration: 0.26)) {
                    if showFavoritesOnly && currentPath.isEmpty {
                        wasFavoritesBeforeFolder = true
                    }
                    if showAllClouds && currentPath.isEmpty {
                        wasAllCloudsBeforeFolder = true
                    }
                    showFavoritesOnly = false
                    showAllClouds = false
                    pathHistory.append(currentPath); pathTitles.append(file.name)
                    currentPath = file.href
                }
                refreshFiles()
                if let server = manager.activeServer {
                    MobileActivityStore.shared.record(
                        title: file.name,
                        subtitle: server.name,
                        kind: .visitedFolder,
                        accountID: server.id,
                        remotePath: file.href,
                        folderPath: file.href,
                        isDirectory: true
                    )
                }
            } else {
                openRemotePreview(file)
            }
        }
    }

    private nonisolated func listFilesAsync(client: WebDAVClient, path: String) async throws -> [RemoteFileItem] {
        try await withCheckedThrowingContinuation { continuation in
            client.listFiles(at: path) { result in
                continuation.resume(with: result)
            }
        }
    }

    private func scheduleGlobalSearch(for query: String) {
        globalSearchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            globalSearchResults = []
            isSearchingGlobal = false
            return
        }

        let normQuery = turkishSearchNormalized(trimmed)
        let connected = manager.servers.filter { $0.isConnected }
        var roots: [(CloudreveServerConfig, String)] = []
        if (showAllClouds || showFavoritesOnly) && currentPath.isEmpty && connected.count > 1 {
            roots = connected.map { ($0, "") }
        } else if let server = manager.activeServer {
            roots = [(server, currentPath)]
        }
        guard !roots.isEmpty else { return }

        let cache = MobileFolderSearchCache.shared
        let cacheTTL: TimeInterval = 120
        let maxResults = 250

        isSearchingGlobal = true
        globalSearchTask = Task.detached(priority: .userInitiated) {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }

            var matched: [RemoteFileItem] = []
            var seen = Set<String>()
            var accountUpdates: [String: CloudreveServerConfig] = [:]
            var bfsRoots: [(CloudreveServerConfig, String)] = []

            func normalizeLocal(_ value: String) -> String {
                value.lowercased(with: Locale(identifier: "tr_TR"))
                    .replacingOccurrences(of: "ı", with: "i")
                    .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "tr_TR"))
            }

            func collectMatches(_ items: [RemoteFileItem], server: CloudreveServerConfig) {
                for item in items {
                    guard matched.count < maxResults else { break }
                    guard normalizeLocal(item.name).contains(normQuery) else { continue }
                    let key = "\(server.id.uuidString)::\(item.id)"
                    if seen.insert(key).inserted {
                        matched.append(item)
                        accountUpdates[item.id] = server
                    }
                }
            }

            // 1. Önce sağlayıcıların yerleşik arama API'lerini (Google Drive, OneDrive, S3) paralel çalıştır
            await withTaskGroup(of: (CloudreveServerConfig, String, [RemoteFileItem]?).self) { group in
                for (server, path) in roots {
                    group.addTask {
                        let client = WebDAVClient(config: server)
                        let items = try? await client.searchAllFiles(query: trimmed, at: path)
                        return (server, path, items)
                    }
                }
                for await (server, path, items) in group {
                    if Task.isCancelled { return }
                    if let items {
                        collectMatches(items, server: server)
                    } else {
                        bfsRoots.append((server, path))
                    }
                }
            }

            if !matched.isEmpty && !Task.isCancelled {
                let snapshot = matched
                let mapSnapshot = accountUpdates
                await MainActor.run {
                    for (k, v) in mapSnapshot { self.fileAccountMap[k] = v }
                    self.globalSearchResults = snapshot
                }
            }

            // 2. WebDAV / SMB / FTP veya alt klasör için paralel BFS + bellek içi klasör önbelleği
            if !bfsRoots.isEmpty && !Task.isCancelled && matched.count < maxResults {
                var queue = bfsRoots
                var index = 0
                var visited = Set<String>()
                let maxFolders = 200
                let maxConcurrency = 8
                var lastPublish = Date()
                var lastPublishedCount = matched.count

                while index < queue.count && visited.count < maxFolders && matched.count < maxResults {
                    if Task.isCancelled { return }
                    var batch: [(CloudreveServerConfig, String, String)] = []
                    while batch.count < maxConcurrency && index < queue.count && visited.count < maxFolders {
                        let (server, path) = queue[index]
                        index += 1
                        let key = "\(server.id.uuidString)::\(path)"
                        if visited.insert(key).inserted {
                            batch.append((server, path, key))
                        }
                    }
                    if batch.isEmpty { break }

                    await withTaskGroup(of: (CloudreveServerConfig, String, [RemoteFileItem]?, Bool).self) { group in
                        for (server, path, key) in batch {
                            if let cached = cache.get(key, ttl: cacheTTL) {
                                group.addTask { (server, key, cached, true) }
                            } else {
                                group.addTask {
                                    let client = WebDAVClient(config: server)
                                    let items = try? await self.listFilesAsync(client: client, path: path)
                                    return (server, key, items, false)
                                }
                            }
                        }

                        for await (server, key, entries, fromCache) in group {
                            if Task.isCancelled { return }
                            guard let entries else { continue }
                            if !fromCache {
                                cache.set(key, items: entries)
                            }
                            collectMatches(entries, server: server)
                            for item in entries where item.isDirectory && visited.count + queue.count - index < maxFolders * 2 {
                                queue.append((server, item.href))
                            }
                        }
                    }

                    let now = Date()
                    if matched.count > lastPublishedCount && now.timeIntervalSince(lastPublish) >= 0.35 {
                        lastPublish = now
                        lastPublishedCount = matched.count
                        let snapshot = matched
                        let mapSnapshot = accountUpdates
                        await MainActor.run {
                            guard !Task.isCancelled else { return }
                            for (k, v) in mapSnapshot { self.fileAccountMap[k] = v }
                            self.globalSearchResults = snapshot
                        }
                    }
                }
            }

            let finalSnapshot = matched
            let finalMap = accountUpdates
            await MainActor.run {
                guard !Task.isCancelled else { return }
                for (k, v) in finalMap { self.fileAccountMap[k] = v }
                self.globalSearchResults = finalSnapshot
                self.isSearchingGlobal = false
            }
        }
    }

    private func openRemotePreview(_ file: RemoteFileItem) {
        guard let server = manager.activeServer else { return }
        MobileActivityStore.shared.record(
            title: file.name,
            subtitle: server.name,
            kind: .openedFile,
            accountID: server.id,
            remotePath: file.href,
            folderPath: currentPath,
            isDirectory: false
        )
        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("HDriveMobilePreviews", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let localURL = cacheDir.appendingPathComponent(file.name)
        if FileManager.default.fileExists(atPath: localURL.path) {
            previewURL = localURL
            return
        }
        loadingOverlayText = "Önizleme hazırlanıyor..."
        isLoadingPreview = true
        let client = WebDAVClient(config: server)
        client.downloadFile(href: file.href, to: localURL, progress: { _ in }) { err in
            isLoadingPreview = false
            if let err = err {
                operationError = err.localizedDescription
            } else {
                previewURL = localURL
            }
        }
    }

    private func presentCloudAction(_ file: RemoteFileItem?, mode: CloudManagementView.Mode) {
        cloudActionConfig = file.flatMap { server(for: $0) } ?? manager.activeServer
        cloudActionFile = file
        cloudActionMode = mode
        showCloudManagement = true
    }

    private func loadConfig() {
        if let current = manager.activeServer {
            self.serverName = current.name
            self.serverURL = current.serverURL
            self.username = current.username
            self.password = current.password
            self.storageProtocol = current.storageProtocol
            self.bucketName = current.bucketName
            self.region = current.region.isEmpty ? "us-east-1" : current.region
            self.smbShare = current.smbShare
            self.clientId = current.clientId
            self.clientSecret = current.clientSecret
            self.refreshToken = current.refreshToken
        }
    }
    
    private func defaultURL(for proto: StorageProtocol) -> String {
        switch proto {
        case .googleDrive: return "https://www.googleapis.com/drive/v3"
        case .oneDrive: return "https://graph.microsoft.com/v1.0/me/drive"
        case .s3: return "https://s3.amazonaws.com"
        case .ftp: return "ftp://"
        case .sftp: return "sftp://"
        case .smb: return "smb://"
        case .webdav: return ""
        }
    }

    private func startNewAccount(for proto: StorageProtocol = .webdav) {
        isCreatingNewAccount = true
        isEditingAccountForm = true
        storageProtocol = proto
        serverName = proto.providerName
        serverURL = defaultURL(for: proto)
        username = ""
        password = ""
        bucketName = ""
        region = "us-east-1"
        clientId = proto == .oneDrive ? MobileOAuthHelper.defaultOneDriveClientId : ""
        clientSecret = ""
        refreshToken = ""
        testMessage = nil
        isConfiguring = true
    }

    private func startMobileOAuthLogin() {
        testMessage = nil
        if storageProtocol == .googleDrive {
            let cid = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cid.isEmpty else {
                testMessage = "⚠️ Google ile giriş için lütfen OAuth Client ID girin."
                return
            }
            let csec = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
            isTesting = true
            testMessage = "⏳ Google giriş sayfası açılıyor..."
            MobileOAuthHelper.shared.startListener(path: "/oauth/callback") { code in
                testMessage = "⏳ Google yetkilendirme kodu alındı, token alınıyor..."
                MobileOAuthHelper.shared.exchangeGoogleCode(code: code, clientId: cid, clientSecret: csec) { result in
                    isTesting = false
                    oauthBrowserURL = nil
                    switch result {
                    case .success(let tokens):
                        password = tokens.accessToken
                        if !tokens.refreshToken.isEmpty { refreshToken = tokens.refreshToken }
                        testMessage = "✅ Google Drive oturumu açıldı!"
                        testAndSave()
                    case .failure(let err):
                        testMessage = "❌ Google giriş hatası: \(err.localizedDescription)"
                    }
                }
            }
            if let encId = cid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
               let url = URL(string: "https://accounts.google.com/o/oauth2/v2/auth?client_id=\(encId)&response_type=code&redirect_uri=http%3A%2F%2F127.0.0.1%3A8080%2Foauth%2Fcallback&scope=https%3A%2F%2Fwww.googleapis.com%2Fauth%2Fdrive&access_type=offline&prompt=consent&\(MobileOAuthHelper.shared.securityQuery)") {
                oauthBrowserURL = url
            }
        } else if storageProtocol == .oneDrive {
            let cid = clientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? MobileOAuthHelper.defaultOneDriveClientId
                : clientId.trimmingCharacters(in: .whitespacesAndNewlines)
            clientId = cid
            isTesting = true
            testMessage = "⏳ Microsoft giriş sayfası açılıyor..."
            MobileOAuthHelper.shared.startListener(path: "/") { code in
                testMessage = "⏳ Microsoft yetkilendirme kodu alındı, token alınıyor..."
                MobileOAuthHelper.shared.exchangeOneDriveCode(code: code, clientId: cid) { result in
                    isTesting = false
                    oauthBrowserURL = nil
                    switch result {
                    case .success(let tokens):
                        password = tokens.accessToken
                        if !tokens.refreshToken.isEmpty { refreshToken = tokens.refreshToken }
                        testMessage = "✅ OneDrive oturumu açıldı!"
                        testAndSave()
                    case .failure(let err):
                        testMessage = "❌ Microsoft giriş hatası: \(err.localizedDescription)"
                    }
                }
            }
            if let encId = cid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
               let url = URL(string: "https://login.microsoftonline.com/common/oauth2/v2.0/authorize?client_id=\(encId)&response_type=code&redirect_uri=http%3A%2F%2Flocalhost%3A8080&scope=offline_access%20Files.ReadWrite%20User.Read&\(MobileOAuthHelper.shared.securityQuery)") {
                oauthBrowserURL = url
            }
        }
    }

    private func testAndSave() {
        isTesting = true
        testMessage = nil
        
        var config = isCreatingNewAccount ? CloudreveServerConfig() : (manager.activeServer ?? CloudreveServerConfig())
        let trimmedName = serverName.trimmingCharacters(in: .whitespacesAndNewlines)
        config.name = trimmedName.isEmpty ? storageProtocol.providerName : trimmedName
        let trimmedURL = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        config.serverURL = trimmedURL.isEmpty ? defaultURL(for: storageProtocol) : trimmedURL
        config.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        config.password = password
        config.storageProtocol = storageProtocol
        config.bucketName = bucketName.trimmingCharacters(in: .whitespacesAndNewlines)
        config.region = region.trimmingCharacters(in: .whitespacesAndNewlines)
        config.smbShare = smbShare.trimmingCharacters(in: .whitespacesAndNewlines)
        config.clientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        if storageProtocol == .oneDrive && config.clientId.isEmpty {
            config.clientId = MobileOAuthHelper.defaultOneDriveClientId
        }
        config.clientSecret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        config.refreshToken = refreshToken
        
        let client = WebDAVClient(config: config)
        client.testConnection { success, message in
            isTesting = false
            testMessage = message
            if success {
                guard manager.saveServer(config) else {
                    testMessage = manager.lastError ?? "Hesap kaydedilemedi."
                    return
                }
                manager.setActiveServer(config)
                isCreatingNewAccount = false
                isConfiguring = false
                currentPath = ""; pathHistory = []; pathTitles = []; selectedIDs = []
                refreshFiles()
            }
        }
    }
    
    private func refreshFiles() {
        syncSortForCurrentFolder()
        if showFavoritesOnly && currentPath.isEmpty {
            isLoading = false
            listingError = nil
            selectedIDs.removeAll()
            var items: [RemoteFileItem] = []
            var map: [String: CloudreveServerConfig] = [:]
            for fav in favoriteStore.entries {
                guard let server = manager.servers.first(where: { $0.id == fav.accountID && $0.isConnected }) else { continue }
                let item = RemoteFileItem(
                    id: fav.id,
                    name: fav.name,
                    href: fav.remotePath,
                    isDirectory: fav.isDirectory,
                    size: 0,
                    modificationDate: fav.addedAt,
                    contentType: nil
                )
                items.append(item)
                map[item.id] = server
            }
            self.fileAccountMap = map
            self.remoteFiles = items
            return
        }

        let connected = manager.servers.filter { $0.isConnected }
        if showAllClouds && currentPath.isEmpty && connected.count > 1 {
            isLoading = true
            listingError = nil
            selectedIDs.removeAll()
            let generation = UUID(); loadGeneration = generation

            let group = DispatchGroup()
            let lock = NSLock()
            var combined: [RemoteFileItem] = []
            var accountMap: [String: CloudreveServerConfig] = [:]
            var errors: [String] = []

            for server in connected {
                group.enter()
                let client = WebDAVClient(config: server)
                client.listFiles(at: "") { result in
                    lock.lock()
                    switch result {
                    case .success(let files):
                        for f in files {
                            combined.append(f)
                            accountMap[f.id] = server
                        }
                    case .failure(let error):
                        errors.append("\(server.name): \(error.localizedDescription)")
                    }
                    lock.unlock()
                    group.leave()
                }
            }

            group.notify(queue: .main) {
                guard loadGeneration == generation else { return }
                isLoading = false
                if combined.isEmpty && !errors.isEmpty {
                    self.listingError = errors.joined(separator: "\n")
                } else {
                    self.fileAccountMap = accountMap
                    self.remoteFiles = combined
                }
            }
            return
        }

        guard let server = manager.activeServer else { return }
        isLoading = true
        listingError = nil
        selectedIDs.removeAll()
        let generation = UUID(); loadGeneration = generation
        let client = WebDAVClient(config: server)
        client.listFiles(at: currentPath) { result in
            guard loadGeneration == generation, manager.activeServer?.id == server.id else { return }
            isLoading = false
            switch result {
            case .success(let files):
                var map: [String: CloudreveServerConfig] = [:]
                for f in files { map[f.id] = server }
                self.fileAccountMap = map
                self.remoteFiles = files
            case .failure(let error):
                self.listingError = error.localizedDescription
            }
        }
    }
    
    private func navigateTo(_ folder: String) {
        currentPath = (currentPath.isEmpty ? "" : currentPath + "/") + folder
        refreshFiles()
    }
    
    private func goBack() {
        navDirection = .leading
        withAnimation(.easeInOut(duration: 0.26)) {
            currentPath = pathHistory.popLast() ?? ""
            if !pathTitles.isEmpty { pathTitles.removeLast() }
            if currentPath.isEmpty && wasFavoritesBeforeFolder {
                showFavoritesOnly = true
                wasFavoritesBeforeFolder = false
            } else if currentPath.isEmpty && wasAllCloudsBeforeFolder {
                showAllClouds = true
                wasAllCloudsBeforeFolder = false
            }
            if let saved = searchRestoreStack.last, saved.depth == pathHistory.count {
                searchRestoreStack.removeLast()
                suppressNextSearchTrigger = true
                searchText = saved.query
                globalSearchResults = saved.results
                isSearchVisible = true
                isSearchingGlobal = false
            }
        }
        refreshFiles()
    }

    private func createFolder() {
        guard let server = manager.activeServer else { return }
        let name: String
        do { name = try LocalFileOperations.validName(newFolderName) }
        catch { operationError = error.localizedDescription; return }
        let client = WebDAVClient(config: server)
        let target = (currentPath.isEmpty ? "" : currentPath + "/") + name
        client.createFolder(at: target) { error in
            if error == nil {
                MobileActivityStore.shared.record(
                    title: name,
                    subtitle: server.name,
                    kind: .createdFolder,
                    accountID: server.id,
                    remotePath: target,
                    folderPath: target,
                    isDirectory: true
                )
                newFolderName = ""
                refreshFiles()
            } else { operationError = error?.localizedDescription }
        }
    }
    
    private func deletePending() {
        guard let server = manager.activeServer else { return }
        let client = WebDAVClient(config: server)
        let files = pendingDeletion
        pendingDeletion = []
        Task {
            var errors: [String] = []
            for file in files {
                let error: Error? = await withCheckedContinuation { continuation in
                    client.moveToTrash(href: file.href, isDirectory: file.isDirectory) { continuation.resume(returning: $0) }
                }
                if let error = error { errors.append("\(file.name): \(error.localizedDescription)") }
            }
            let message = errors.joined(separator: "\n")
            await MainActor.run {
                if !message.isEmpty { operationError = message }
                if manager.activeServer?.id == server.id { refreshFiles() }
            }
        }
    }

    private func downloadFiles(_ files: [RemoteFileItem]) {
        guard let server = manager.activeServer else { return }
        let client = WebDAVClient(config: server)
        for file in files {
            guard !file.isDirectory else { operationError = "Klasör indirmek için içindeki dosyaları seçin."; continue }
            do {
                let target = try OfflineStore.destination(config: server, remotePath: file.href, name: file.name)
                TransferManager.shared.enqueueDownload(fileName: file.name, remoteHref: file.href, localTargetURL: target, client: client, expectedSize: file.size)
                MobileActivityStore.shared.record(
                    title: file.name,
                    subtitle: server.name,
                    kind: .downloaded,
                    accountID: server.id,
                    remotePath: file.href,
                    folderPath: currentPath,
                    isDirectory: false
                )
            } catch { operationError = error.localizedDescription }
        }
    }
    private func uploadDocuments(_ urls: [URL]) {
        guard let server = manager.activeServer else { return }
        let client = WebDAVClient(config: server)
        for source in urls {
            let access = source.startAccessingSecurityScopedResource()
            defer { if access { source.stopAccessingSecurityScopedResource() } }
            do {
                let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("HDrive/Uploads/" + UUID().uuidString)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                if let copy = try LocalFileOperations.importFile(source, into: directory) {
                    TransferManager.shared.enqueueUpload(fileURL: copy, remoteFolder: currentPath, client: client)
                    let remoteDest = (currentPath.isEmpty ? "" : currentPath + "/") + source.lastPathComponent
                    MobileActivityStore.shared.record(
                        title: source.lastPathComponent,
                        subtitle: server.name,
                        kind: .uploaded,
                        accountID: server.id,
                        remotePath: remoteDest,
                        folderPath: currentPath,
                        isDirectory: false
                    )
                }
            } catch { operationError = error.localizedDescription }
        }
    }

    private func handleScannedDocument(_ scan: VNDocumentCameraScan) {
        guard scan.pageCount > 0 else { return }
        let pdf = PDFDocument()
        for idx in 0..<scan.pageCount {
            let image = scan.imageOfPage(at: idx)
            if let page = PDFPage(image: image) {
                pdf.insert(page, at: pdf.pageCount)
            }
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let fileName = "Tarama_\(formatter.string(from: Date())).pdf"
        do {
            let doc = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            let hdriveDir = doc.appendingPathComponent("HDriveFiles", isDirectory: true)
            try FileManager.default.createDirectory(at: hdriveDir, withIntermediateDirectories: true)
            let localPDF = hdriveDir.appendingPathComponent(fileName)
            guard pdf.write(to: localPDF) else {
                operationError = "Taranan belge PDF olarak kaydedilemedi."
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                self.isScannedPreview = true
                self.previewURL = localPDF
            }
        } catch {
            operationError = error.localizedDescription
        }
    }

    private func uploadScannedPDFToCloud(_ pdfURL: URL) {
        guard let server = manager.activeServer else { return }
        let fileName = pdfURL.lastPathComponent
        let client = WebDAVClient(config: server)
        TransferManager.shared.enqueueUpload(fileURL: pdfURL, remoteFolder: currentPath, client: client)
        let remoteDest = (currentPath.isEmpty ? "" : currentPath + "/") + fileName
        MobileActivityStore.shared.record(
            title: fileName,
            subtitle: server.name,
            kind: .uploaded,
            accountID: server.id,
            remotePath: remoteDest,
            folderPath: currentPath,
            isDirectory: false
        )
    }

    private func startRenaming(_ file: RemoteFileItem) {
        itemToRename = file
        renamingName = file.name
        showingRenameAlert = true
    }
    
    private func commitRename() {
        guard let file = itemToRename, let server = manager.activeServer else { return }
        let newName = renamingName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty, newName != file.name else {
            itemToRename = nil
            renamingName = ""
            return
        }
        
        let client = WebDAVClient(config: server)
        client.renameItem(href: file.href, newName: newName, parentPath: currentPath) { error in
            itemToRename = nil
            renamingName = ""
            if error == nil {
                MobileActivityStore.shared.record(
                    title: "\(file.name) → \(newName)",
                    subtitle: server.name,
                    kind: .renamed,
                    accountID: server.id,
                    remotePath: nil,
                    folderPath: currentPath,
                    isDirectory: file.isDirectory
                )
                refreshFiles()
            } else { operationError = error?.localizedDescription }
        }
    }
    
    private func uploadSelectedPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty, let server = manager.activeServer else { return }
        let client = WebDAVClient(config: server)
        self.selectedPhotos.removeAll()
        
        for item in items {
            item.loadTransferable(type: Data.self) { result in
                if case .success(let data) = result, let data = data {
                    let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("IMG_\(UUID().uuidString).jpg")
                    do { try data.write(to: tempURL, options: .atomic) }
                    catch { DispatchQueue.main.async { operationError = error.localizedDescription }; return }
                    let remoteDest = (currentPath.isEmpty ? "" : currentPath + "/") + tempURL.lastPathComponent
                    client.uploadFile(localFileURL: tempURL, toRemotePath: remoteDest) { error in
                        try? FileManager.default.removeItem(at: tempURL)
                        DispatchQueue.main.async {
                            if let error = error { operationError = error.localizedDescription }
                            else {
                                MobileActivityStore.shared.record(
                                    title: tempURL.lastPathComponent,
                                    subtitle: server.name,
                                    kind: .uploaded,
                                    accountID: server.id,
                                    remotePath: remoteDest,
                                    folderPath: currentPath,
                                    isDirectory: false
                                )
                            }
                            self.refreshFiles()
                        }
                    }
                }
            }
        }
        self.selectedPhotos.removeAll()
    }

    private func archiveSelectedAsZip() {
        let targets = remoteFiles.filter { selectedIDs.contains($0.id) }
        guard !targets.isEmpty else { return }
        archiveItemsAsZip(targets)
    }

    private func archiveItemsAsZip(_ targets: [RemoteFileItem]) {
        guard let server = manager.activeServer else { return }
        let filesOnly = targets.filter { !$0.isDirectory }
        guard !filesOnly.isEmpty else {
            operationError = "ZIP arşivlemek için en az bir dosya seçin."
            return
        }
        let zipName = filesOnly.count == 1
            ? "\((filesOnly[0].name as NSString).deletingPathExtension).zip"
            : "Arsiv-\(Int(Date().timeIntervalSince1970)).zip"
        let client = WebDAVClient(config: server)
        let targetFolder = currentPath
        loadingOverlayText = "ZIP hazırlanıyor..."
        isLoadingPreview = true
        Task {
            do {
                var entries: [(name: String, data: Data)] = []
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("hdrive_zip_\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tmp) }
                for f in filesOnly {
                    let local = tmp.appendingPathComponent(f.name)
                    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                        client.downloadFile(href: f.href, to: local, progress: { _ in }) { err in
                            if let err = err { cont.resume(throwing: err) } else { cont.resume() }
                        }
                    }
                    entries.append((f.name, try Data(contentsOf: local)))
                }
                let zipData = MobileZipHelper.createZip(entries: entries)
                let zipURL = tmp.appendingPathComponent(zipName)
                try zipData.write(to: zipURL)
                let cleanBase = targetFolder.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let remotePath = cleanBase.isEmpty ? zipName : "\(cleanBase)/\(zipName)"
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    client.uploadFile(localFileURL: zipURL, toRemotePath: remotePath) { err in
                        if let err = err { cont.resume(throwing: err) } else { cont.resume() }
                    }
                }
                await MainActor.run {
                    isLoadingPreview = false
                    selecting = false
                    selectedIDs.removeAll()
                    refreshFiles()
                }
            } catch {
                await MainActor.run {
                    isLoadingPreview = false
                    operationError = "ZIP arşivleme hatası: \(error.localizedDescription)"
                }
            }
        }
    }

    private func extractRemoteZip(_ file: RemoteFileItem) {
        guard let server = manager.activeServer else { return }
        let client = WebDAVClient(config: server)
        let targetFolder = currentPath
        loadingOverlayText = "ZIP çıkarılıyor..."
        isLoadingPreview = true
        Task {
            do {
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("hdrive_unzip_\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tmp) }
                let localZip = tmp.appendingPathComponent(file.name)
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    client.downloadFile(href: file.href, to: localZip, progress: { _ in }) { err in
                        if let err = err { cont.resume(throwing: err) } else { cont.resume() }
                    }
                }
                let zipData = try Data(contentsOf: localZip)
                let entries = try MobileZipHelper.extractZip(data: zipData)
                let cleanBase = targetFolder.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                for (name, data) in entries {
                    let safeName = (name as NSString).lastPathComponent
                    if safeName.isEmpty || safeName.hasPrefix("._") || name.contains("__MACOSX") { continue }
                    let localOut = tmp.appendingPathComponent(safeName)
                    try data.write(to: localOut)
                    let remotePath = cleanBase.isEmpty ? safeName : "\(cleanBase)/\(safeName)"
                    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                        client.uploadFile(localFileURL: localOut, toRemotePath: remotePath) { err in
                            if let err = err { cont.resume(throwing: err) } else { cont.resume() }
                        }
                    }
                }
                await MainActor.run {
                    isLoadingPreview = false
                    refreshFiles()
                }
            } catch {
                await MainActor.run {
                    isLoadingPreview = false
                    operationError = "ZIP çıkarma hatası: \(error.localizedDescription)"
                }
            }
        }
    }
}

// MARK: - iOS Toplu Yeniden Adlandırma Sayfası
struct MobileBatchRenameSheet: View {
    enum Mode: String, CaseIterable, Identifiable {
        case replace = "Bul ve Değiştir"
        case prefixSuffix = "Ön/Son Ek"
        case sequential = "Sıralı"
        var id: String { rawValue }
    }

    let items: [RemoteFileItem]
    let currentPath: String
    let server: CloudreveServerConfig
    let onComplete: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var mode: Mode = .replace
    @State private var findText = ""
    @State private var replaceText = ""
    @State private var prefixText = ""
    @State private var suffixText = ""
    @State private var baseName = "Dosya"
    @State private var startNumber = 1
    @State private var isRunning = false
    @State private var errorText: String?

    private func previewName(for item: RemoteFileItem, index: Int) -> String {
        let ns = item.name as NSString
        let ext = item.isDirectory ? "" : ns.pathExtension
        let stem = item.isDirectory ? item.name : ns.deletingPathExtension
        let dotExt = ext.isEmpty ? "" : ".\(ext)"
        switch mode {
        case .replace:
            return findText.isEmpty ? item.name : item.name.replacingOccurrences(of: findText, with: replaceText)
        case .prefixSuffix:
            return "\(prefixText)\(stem)\(suffixText)\(dotExt)"
        case .sequential:
            let cleanBase = baseName.trimmingCharacters(in: .whitespacesAndNewlines)
            return "\(cleanBase.isEmpty ? "Dosya" : cleanBase)_\(String(format: "%02d", startNumber + index))\(dotExt)"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Yöntem") {
                    Picker("Yöntem", selection: $mode) {
                        ForEach(Mode.allCases) { m in Text(m.rawValue).tag(m) }
                    }
                    .pickerStyle(.segmented)

                    if mode == .replace {
                        TextField("Aranacak metin", text: $findText)
                        TextField("Yeni metin", text: $replaceText)
                    } else if mode == .prefixSuffix {
                        TextField("Ön ek", text: $prefixText)
                        TextField("Son ek", text: $suffixText)
                    } else {
                        TextField("Temel ad", text: $baseName)
                        Stepper("Başlangıç: \(startNumber)", value: $startNumber, in: 0...9999)
                    }
                }

                Section("Önizleme (\(items.count) Öge)") {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        let next = previewName(for: item, index: idx)
                        HStack {
                            Text(item.name).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                            Text(next).fontWeight(next != item.name ? .semibold : .regular).lineLimit(1)
                        }
                        .font(.footnote)
                    }
                }

                if let err = errorText {
                    Section { Text(err).foregroundStyle(.red).font(.caption) }
                }
            }
            .navigationTitle("Toplu Adlandır")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("İptal") { dismiss() }.disabled(isRunning)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isRunning ? "..." : "Uygula") { apply() }.disabled(isRunning)
                }
            }
        }
    }

    private func apply() {
        isRunning = true
        errorText = nil
        let client = WebDAVClient(config: server)
        let pairs = Array(items.enumerated()).compactMap { idx, item -> (RemoteFileItem, String)? in
            let next = previewName(for: item, index: idx).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !next.isEmpty, next != item.name else { return nil }
            return (item, next)
        }
        guard !pairs.isEmpty else { isRunning = false; dismiss(); return }
        Task {
            var failures = 0
            for (item, newName) in pairs {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    client.renameItem(href: item.href, newName: newName, parentPath: currentPath) { err in
                        if err != nil { failures += 1 }
                        cont.resume()
                    }
                }
            }
            await MainActor.run {
                isRunning = false
                if failures > 0 { errorText = "\(failures) öge yeniden adlandırılamadı." }
                else { onComplete() }
            }
        }
    }
}

// MARK: - Saf Swift ZIP Arşiv / Çıkarma Yardımcı Sınıfı
enum MobileZipHelper {
    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : (crc >> 1)
            }
        }
        return ~crc
    }

    private static func appendUInt16(_ d: inout Data, _ v: UInt16) {
        var le = v.littleEndian
        d.append(Data(bytes: &le, count: 2))
    }

    private static func appendUInt32(_ d: inout Data, _ v: UInt32) {
        var le = v.littleEndian
        d.append(Data(bytes: &le, count: 4))
    }

    private static func readUInt16(_ d: Data, _ off: Int) -> UInt16 {
        UInt16(d[off]) | (UInt16(d[off + 1]) << 8)
    }

    private static func readUInt32(_ d: Data, _ off: Int) -> UInt32 {
        UInt32(d[off]) | (UInt32(d[off + 1]) << 8) | (UInt32(d[off + 2]) << 16) | (UInt32(d[off + 3]) << 24)
    }

    static func createZip(entries: [(name: String, data: Data)]) -> Data {
        var archive = Data()
        var central = Data()
        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let crc = crc32(entry.data)
            let size = UInt32(entry.data.count)
            let localOffset = UInt32(archive.count)

            // Local file header (stored method 0 for universal compatibility)
            appendUInt32(&archive, 0x04034B50)
            appendUInt16(&archive, 20)
            appendUInt16(&archive, 0x0800) // UTF-8
            appendUInt16(&archive, 0)
            appendUInt16(&archive, 0)
            appendUInt16(&archive, 0)
            appendUInt32(&archive, crc)
            appendUInt32(&archive, size)
            appendUInt32(&archive, size)
            appendUInt16(&archive, UInt16(nameData.count))
            appendUInt16(&archive, 0)
            archive.append(nameData)
            archive.append(entry.data)

            // Central directory header
            appendUInt32(&central, 0x02014B50)
            appendUInt16(&central, 20)
            appendUInt16(&central, 20)
            appendUInt16(&central, 0x0800)
            appendUInt16(&central, 0)
            appendUInt16(&central, 0)
            appendUInt16(&central, 0)
            appendUInt32(&central, crc)
            appendUInt32(&central, size)
            appendUInt32(&central, size)
            appendUInt16(&central, UInt16(nameData.count))
            appendUInt16(&central, 0)
            appendUInt16(&central, 0)
            appendUInt16(&central, 0)
            appendUInt16(&central, 0)
            appendUInt32(&central, 0)
            appendUInt32(&central, localOffset)
            central.append(nameData)
        }
        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(central.count)
        archive.append(central)

        // End of central directory
        appendUInt32(&archive, 0x06054B50)
        appendUInt16(&archive, 0)
        appendUInt16(&archive, 0)
        appendUInt16(&archive, UInt16(entries.count))
        appendUInt16(&archive, UInt16(entries.count))
        appendUInt32(&archive, cdSize)
        appendUInt32(&archive, cdOffset)
        appendUInt16(&archive, 0)
        return archive
    }

    static func extractZip(data: Data) throws -> [(name: String, data: Data)] {
        var results: [(String, Data)] = []
        var offset = 0
        while offset + 30 <= data.count {
            let sig = readUInt32(data, offset)
            if sig != 0x04034B50 { break }
            let method = readUInt16(data, offset + 8)
            let compSize = Int(readUInt32(data, offset + 18))
            let uncompSize = Int(readUInt32(data, offset + 22))
            let nameLen = Int(readUInt16(data, offset + 26))
            let extraLen = Int(readUInt16(data, offset + 28))
            let headerEnd = offset + 30 + nameLen + extraLen
            guard headerEnd + compSize <= data.count else { break }
            let name = String(data: data.subdata(in: (offset + 30)..<(offset + 30 + nameLen)), encoding: .utf8) ?? ""
            let payload = data.subdata(in: headerEnd..<(headerEnd + compSize))
            offset = headerEnd + compSize
            if name.hasSuffix("/") { continue }

            if method == 0 {
                results.append((name, payload))
            } else if method == 8 {
                let dstCap = max(uncompSize, compSize * 4, 65536)
                var dst = Data(count: dstCap)
                let decodedCount = payload.withUnsafeBytes { srcPtr in
                    dst.withUnsafeMutableBytes { dstPtr in
                        guard let s = srcPtr.baseAddress?.assumingMemoryBound(to: UInt8.self),
                              let d = dstPtr.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                        return compression_decode_buffer(d, dstCap, s, payload.count, nil, COMPRESSION_ZLIB)
                    }
                }
                if decodedCount > 0 {
                    results.append((name, dst.prefix(decodedCount)))
                }
            }
        }
        return results
    }
}

// MARK: - iOS Küçük Resim Önbelleği (Görsel & PDF)
@MainActor
final class MobileThumbnailCache: ObservableObject {
    static let shared = MobileThumbnailCache()
    @Published var thumbnails: [String: UIImage] = [:]
    private var loading = Set<String>()

    private static let imageExts: Set<String> = ["jpg", "jpeg", "png", "heic", "webp", "gif", "bmp", "tiff"]

    func loadIfNeeded(file: RemoteFileItem, server: CloudreveServerConfig) {
        guard !file.isDirectory, thumbnails[file.id] == nil, !loading.contains(file.id) else { return }
        let ext = (file.name as NSString).pathExtension.lowercased()
        let isImage = Self.imageExts.contains(ext)
        let isPDF = ext == "pdf"
        guard isImage || isPDF || file.thumbnailURL != nil else { return }

        if let thumbStr = file.thumbnailURL, let url = URL(string: thumbStr) {
            loading.insert(file.id)
            URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
                let img = data.flatMap { UIImage(data: $0) }
                Task { @MainActor in
                    self?.loading.remove(file.id)
                    if let img = img { self?.thumbnails[file.id] = img }
                }
            }.resume()
            return
        }

        guard file.size <= 15 * 1024 * 1024 else { return }
        let cacheDir = FileManager.default.temporaryDirectory.appendingPathComponent("HDriveMobilePreviews", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let localURL = cacheDir.appendingPathComponent(file.name)

        if FileManager.default.fileExists(atPath: localURL.path) {
            generateThumbnail(from: localURL, isPDF: isPDF, fileID: file.id)
            return
        }

        loading.insert(file.id)
        let client = WebDAVClient(config: server)
        client.downloadFile(href: file.href, to: localURL, progress: { _ in }) { [weak self] err in
            Task { @MainActor in
                self?.loading.remove(file.id)
                if err == nil {
                    self?.generateThumbnail(from: localURL, isPDF: isPDF, fileID: file.id)
                }
            }
        }
    }

    private func generateThumbnail(from url: URL, isPDF: Bool, fileID: String) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var result: UIImage?
            if isPDF {
                if let doc = PDFDocument(url: url), let page = doc.page(at: 0) {
                    result = page.thumbnail(of: CGSize(width: 96, height: 96), for: .mediaBox)
                }
            } else if let img = UIImage(contentsOfFile: url.path) {
                let maxDim: CGFloat = 120
                let scale = min(maxDim / max(img.size.width, 1), maxDim / max(img.size.height, 1), 1)
                let target = CGSize(width: max(1, img.size.width * scale), height: max(1, img.size.height * scale))
                let renderer = UIGraphicsImageRenderer(size: target)
                result = renderer.image { _ in
                    img.draw(in: CGRect(origin: .zero, size: target))
                }
            }
            if let finalImg = result {
                Task { @MainActor in
                    self?.thumbnails[fileID] = finalImg
                }
            }
        }
    }
}

struct NativeTopSearchBar: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UISearchBar {
        let bar = UISearchBar(frame: .zero)
        bar.searchBarStyle = .minimal
        bar.placeholder = placeholder
        bar.showsCancelButton = true
        bar.autocapitalizationType = .none
        bar.autocorrectionType = .no
        bar.delegate = context.coordinator
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            bar.becomeFirstResponder()
        }
        return bar
    }

    func updateUIView(_ uiView: UISearchBar, context: Context) {
        if uiView.text != text { uiView.text = text }
    }

    final class Coordinator: NSObject, UISearchBarDelegate {
        var parent: NativeTopSearchBar
        init(_ parent: NativeTopSearchBar) { self.parent = parent }
        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
            parent.text = searchText
        }
        func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
            searchBar.resignFirstResponder()
        }
        func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
            searchBar.resignFirstResponder()
            parent.onCancel()
        }
    }
}

private struct MobileSafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }
    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

private final class MobileOAuthHelper {
    static let shared = MobileOAuthHelper()
    static let defaultOneDriveClientId = "232843cb-b028-4bbf-97d4-039b8a611dbd"

    private var listener: NWListener?
    private var loginSession: OAuthSession?
    private var timeoutItem: DispatchWorkItem?

    var securityQuery: String { loginSession?.query ?? "" }
    var codeVerifier: String { loginSession?.verifier ?? "" }

    func startListener(path: String, onCode: @escaping (String) -> Void) {
        stopListener()
        loginSession = OAuthSession()
        let timeout = DispatchWorkItem { [weak self] in self?.stopListener() }
        timeoutItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 180, execute: timeout)
        do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: 8080)
            guard let port = NWEndpoint.Port(rawValue: 8080) else { return }
            listener = try NWListener(using: params, on: port)
            listener?.newConnectionHandler = { connection in
                connection.start(queue: .main)
                connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                    if let data = data, let req = String(data: data, encoding: .utf8) {
                        let line = req.components(separatedBy: "\r\n").first ?? ""
                        let parts = line.components(separatedBy: " ")
                        if parts.count >= 2, parts[0] == "GET",
                           let url = URLComponents(string: parts[1]), url.path == path,
                           self.loginSession?.matches(url.queryItems?.first(where: { $0.name == "state" })?.value) == true,
                           let code = url.queryItems?.first(where: { $0.name == "code" })?.value, !code.isEmpty {
                            let html = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nConnection: close\r\n\r\n<!DOCTYPE html><html><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"></head><body style=\"font-family:-apple-system;text-align:center;padding:60px 20px;\"><h2 style=\"color:#10b981;\">Giriş Başarılı</h2><p>HDrive bağlantıyı tamamlıyor, bu pencereyi kapatabilirsiniz.</p></body></html>"
                            connection.send(content: Data(html.utf8), completion: .contentProcessed { _ in connection.cancel() })
                            DispatchQueue.main.async {
                                onCode(code)
                                self.stopListener()
                            }
                            return
                        }
                    }
                    connection.cancel()
                }
            }
            listener?.start(queue: .main)
        } catch {}
    }

    func stopListener() {
        timeoutItem?.cancel()
        timeoutItem = nil
        listener?.cancel()
        listener = nil
    }

    func exchangeGoogleCode(code: String, clientId: String, clientSecret: String, completion: @escaping (Result<(accessToken: String, refreshToken: String), Error>) -> Void) {
        guard let url = URL(string: "https://oauth2.googleapis.com/token") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encCode = code.addingPercentEncoding(withAllowedCharacters: allowed) ?? code
        let encId = clientId.addingPercentEncoding(withAllowedCharacters: allowed) ?? clientId
        let encSec = clientSecret.addingPercentEncoding(withAllowedCharacters: allowed) ?? clientSecret
        let verifier = codeVerifier.addingPercentEncoding(withAllowedCharacters: allowed) ?? codeVerifier
        var body = "code=\(encCode)&client_id=\(encId)&redirect_uri=http%3A%2F%2F127.0.0.1%3A8080%2Foauth%2Fcallback&grant_type=authorization_code&code_verifier=\(verifier)"
        if !encSec.isEmpty { body += "&client_secret=\(encSec)" }
        req.httpBody = Data(body.utf8)
        performTokenRequest(req, completion: completion)
    }

    func exchangeOneDriveCode(code: String, clientId: String, completion: @escaping (Result<(accessToken: String, refreshToken: String), Error>) -> Void) {
        guard let url = URL(string: "https://login.microsoftonline.com/common/oauth2/v2.0/token") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encCode = code.addingPercentEncoding(withAllowedCharacters: allowed) ?? code
        let encId = clientId.addingPercentEncoding(withAllowedCharacters: allowed) ?? clientId
        let verifier = codeVerifier.addingPercentEncoding(withAllowedCharacters: allowed) ?? codeVerifier
        let body = "client_id=\(encId)&code=\(encCode)&redirect_uri=http%3A%2F%2Flocalhost%3A8080&grant_type=authorization_code&scope=offline_access%20Files.ReadWrite%20User.Read&code_verifier=\(verifier)"
        req.httpBody = Data(body.utf8)
        performTokenRequest(req, completion: completion)
    }

    private func performTokenRequest(_ req: URLRequest, completion: @escaping (Result<(accessToken: String, refreshToken: String), Error>) -> Void) {
        URLSession.shared.dataTask(with: req) { data, _, error in
            DispatchQueue.main.async {
                if let error = error { completion(.failure(error)); return }
                guard let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let access = json["access_token"] as? String, !access.isEmpty else {
                    let raw = data.flatMap { String(data: $0, encoding: .utf8) } ?? "Token alınamadı"
                    completion(.failure(NSError(domain: "HDriveOAuth", code: 400, userInfo: [NSLocalizedDescriptionKey: raw])))
                    return
                }
                let refresh = json["refresh_token"] as? String ?? ""
                completion(.success((access, refresh)))
            }
        }.resume()
    }
}

final class MobileFolderSearchCache: @unchecked Sendable {
    static let shared = MobileFolderSearchCache()
    private let lock = NSLock()
    private var entries: [String: (date: Date, items: [RemoteFileItem])] = [:]

    func get(_ key: String, ttl: TimeInterval) -> [RemoteFileItem]? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[key], Date().timeIntervalSince(entry.date) < ttl else { return nil }
        return entry.items
    }

    func set(_ key: String, items: [RemoteFileItem]) {
        lock.lock()
        entries[key] = (Date(), items)
        lock.unlock()
    }
}

struct MobileFilePreviewCoverView: View {
    let url: URL
    let isScannedPreview: Bool
    var onSaveScanned: (() -> Void)? = nil
    let onClose: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                if MobileVideoPlayerView.isPlayableMedia(url) {
                    MobileVideoPlayerView(url: url)
                } else if url.pathExtension.lowercased() == "pdf" {
                    PDFViewer(url: url)
                } else {
                    MobileQuickLookView(url: url)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemBackground).ignoresSafeArea())
            .ignoresSafeArea(edges: .bottom)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarBackground(Color(uiColor: .systemBackground), for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(L10n.text("Kapat"))
                }
                ToolbarItem(placement: .principal) {
                    Text(url.lastPathComponent)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    ShareLink(item: url)
                    if isScannedPreview, let onSaveScanned {
                        Button {
                            onSaveScanned()
                            onClose()
                        } label: {
                            Image(systemName: "checkmark")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.indigo)
                        .accessibilityLabel("Kaydet")
                    }
                }
            }
        }
        .tint(.primary)
    }
}

// MARK: - iOS Wi-Fi Yerel Ağ Cihaz Keşfi (Bonjour + WS-Discovery + SMB Subnet)
@MainActor
final class MobileBonjourBrowser: NSObject, ObservableObject, NetServiceDelegate {
    struct DiscoveredDevice: Identifiable, Hashable {
        let id: String
        let name: String
        let urlString: String
        let isSMB: Bool
    }

    @Published var devices: [DiscoveredDevice] = []
    @Published var isSearching = false

    private var smbBrowser: NWBrowser?
    private var webdavBrowser: NWBrowser?
    private var resolvingServices: [NetService] = []
    private var activeProbesRemaining = 0
    private let tokenLock = NSLock()
    private nonisolated(unsafe) var _activeScanToken = UUID()

    private nonisolated var currentScanToken: UUID {
        tokenLock.lock()
        defer { tokenLock.unlock() }
        return _activeScanToken
    }

    private nonisolated func rotateScanToken() -> UUID {
        let next = UUID()
        tokenLock.lock()
        _activeScanToken = next
        tokenLock.unlock()
        return next
    }

    func start() {
        stop()
        let token = rotateScanToken()
        devices.removeAll()
        isSearching = true
        startBrowser(type: "_smb._tcp", isSMB: true, token: token)
        startBrowser(type: "_webdav._tcp", isSMB: false, token: token)

        activeProbesRemaining = 2
        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.runWSDiscoveryProbe(token: token)
            self?.finishProbe(token: token)
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.runSmbSubnetScan(token: token)
            self?.finishProbe(token: token)
        }
    }

    func stop() {
        _ = rotateScanToken()
        activeProbesRemaining = 0
        smbBrowser?.cancel(); smbBrowser = nil
        webdavBrowser?.cancel(); webdavBrowser = nil
        resolvingServices.forEach { $0.stop() }
        resolvingServices.removeAll()
        isSearching = false
    }

    private nonisolated func finishProbe(token: UUID) {
        Task { @MainActor [weak self] in
            guard let self = self, self.currentScanToken == token else { return }
            self.activeProbesRemaining = max(0, self.activeProbesRemaining - 1)
            if self.activeProbesRemaining == 0 {
                self.isSearching = false
            }
        }
    }

    private nonisolated func appendDiscoveredDevice(_ device: DiscoveredDevice, hostKey: String, token: UUID) {
        Task { @MainActor [weak self] in
            guard let self = self, self.currentScanToken == token else { return }
            if let idx = self.devices.firstIndex(where: {
                $0.id == device.id || ($0.isSMB == device.isSMB && $0.urlString.caseInsensitiveCompare(device.urlString) == .orderedSame)
            }) {
                // Ham IP yerine açıklayıcı NetBIOS / Bonjour adını tercih et
                if self.devices[idx].name == hostKey && device.name != hostKey {
                    self.devices[idx] = device
                }
                return
            }
            self.devices.append(device)
        }
    }

    private func startBrowser(type: String, isSMB: Bool, token: UUID) {
        let params = NWParameters()
        params.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: type, domain: "local."), using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in
                guard let self = self, self.currentScanToken == token else { return }
                for result in results {
                    if case .service(let name, let svcType, let domain, _) = result.endpoint {
                        let service = NetService(domain: domain, type: svcType, name: name)
                        service.delegate = self
                        self.resolvingServices.append(service)
                        service.resolve(withTimeout: 5.0)
                    }
                }
            }
        }
        browser.start(queue: .main)
        if isSMB { smbBrowser = browser } else { webdavBrowser = browser }
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        let token = currentScanToken
        let name = sender.name
        let isSMB = sender.type.contains("_smb._tcp")
        let port = sender.port
        var ip: String?
        if let addrs = sender.addresses {
            for data in addrs {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                data.withUnsafeBytes { ptr in
                    guard let sa = ptr.baseAddress?.assumingMemoryBound(to: sockaddr.self) else { return }
                    if sa.pointee.sa_family == UInt8(AF_INET) {
                        getnameinfo(sa, socklen_t(data.count), &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST)
                    }
                }
                let s = String(cString: hostname)
                if !s.isEmpty && !s.hasPrefix("127.") { ip = s; break }
            }
        }
        let host = ip ?? sender.hostName?.trimmingCharacters(in: CharacterSet(charactersIn: ".")) ?? name
        let urlStr = isSMB ? "smb://\(host)" : "http://\(host):\(port > 0 ? port : 8080)"
        let id = "\(isSMB ? "smb" : "webdav"):\(name)"
        let dev = DiscoveredDevice(id: id, name: name, urlString: urlStr, isSMB: isSMB)
        appendDiscoveredDevice(dev, hostKey: host, token: token)
    }

    // MARK: - WS-Discovery (UDP 3702) - Windows 10/11 PC'ler için
    private nonisolated func runWSDiscoveryProbe(token: UUID) {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        defer { close(fd) }

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(tv_sec: 0, tv_usec: 350_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = in_port_t(3702).bigEndian
        inet_pton(AF_INET, "239.255.255.250", &dest.sin_addr)

        let msgId = UUID().uuidString.lowercased()
        let probeXML = """
        <?xml version="1.0" encoding="utf-8"?>
        <soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope" xmlns:wsa="http://schemas.xmlsoap.org/ws/2004/08/addressing" xmlns:wsd="http://schemas.xmlsoap.org/ws/2005/04/discovery" xmlns:wsdp="http://schemas.xmlsoap.org/ws/2006/02/devprof">
          <soap:Header>
            <wsa:To>urn:schemas-xmlsoap-org:ws:2005:04:discovery</wsa:To>
            <wsa:Action>http://schemas.xmlsoap.org/ws/2005/04/discovery/Probe</wsa:Action>
            <wsa:MessageID>urn:uuid:\(msgId)</wsa:MessageID>
          </soap:Header>
          <soap:Body>
            <wsd:Probe><wsd:Types>wsdp:Device</wsd:Types></wsd:Probe>
          </soap:Body>
        </soap:Envelope>
        """
        guard let payload = probeXML.data(using: .utf8) else { return }
        _ = payload.withUnsafeBytes { buf in
            withUnsafePointer(to: &dest) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    sendto(fd, buf.baseAddress, buf.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        let deadline = Date().addingTimeInterval(2.5)
        var recvBuf = [UInt8](repeating: 0, count: 8192)
        while Date() < deadline && currentScanToken == token {
            var src = sockaddr_in()
            var srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &src) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    recvfrom(fd, &recvBuf, recvBuf.count, 0, sa, &srcLen)
                }
            }
            if count <= 0 { continue }
            var ipChars = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var addr = src.sin_addr
            inet_ntop(AF_INET, &addr, &ipChars, socklen_t(INET_ADDRSTRLEN))
            let ip = String(cString: ipChars)
            guard !ip.isEmpty, ip != "127.0.0.1" else { continue }
            guard isTcpPortOpen(ip: ip, port: 445, timeoutMs: 300) else { continue }
            let name = resolveNetBIOSName(ip: ip) ?? reverseDnsName(ip: ip) ?? ip
            let dev = DiscoveredDevice(id: "smb:\(ip)", name: name, urlString: "smb://\(ip)", isSMB: true)
            appendDiscoveredDevice(dev, hostKey: ip, token: token)
        }
    }

    // MARK: - Yerel Wi-Fi /24 Alt Ağ TCP 445 + NetBIOS NBSTAT (UDP 137) Taraması
    private nonisolated func runSmbSubnetScan(token: UUID) {
        let localIPs = wifiIPv4Addresses()
        guard let primary = localIPs.first else { return }
        let parts = primary.split(separator: ".")
        guard parts.count == 4 else { return }
        let prefix = "\(parts[0]).\(parts[1]).\(parts[2])."
        let localSet = Set(localIPs)

        let group = DispatchGroup()
        let limit = DispatchSemaphore(value: 32)

        for host in 1...254 {
            if currentScanToken != token { break }
            let ip = "\(prefix)\(host)"
            if localSet.contains(ip) { continue }
            limit.wait()
            group.enter()
            DispatchQueue.global(qos: .utility).async { [weak self] in
                defer {
                    limit.signal()
                    group.leave()
                }
                guard let self = self, self.currentScanToken == token else { return }
                if self.isTcpPortOpen(ip: ip, port: 445, timeoutMs: 280) {
                    let name = self.resolveNetBIOSName(ip: ip) ?? self.reverseDnsName(ip: ip) ?? ip
                    let dev = DiscoveredDevice(id: "smb:\(ip)", name: name, urlString: "smb://\(ip)", isSMB: true)
                    self.appendDiscoveredDevice(dev, hostKey: ip, token: token)
                }
            }
        }
        group.wait()
    }

    private nonisolated func wifiIPv4Addresses() -> [String] {
        var prioritized: [String] = []
        var fallback: [String] = []
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return [] }
        defer { freeifaddrs(first) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING)
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            let ifName = String(cString: current.pointee.ifa_name)
            // Hücresel (pdp_ip*) ve VPN tünelleri (utun*) yerine yerel ağ arayüzlerini (en0/en*) tara
            if isUp && !isLoopback && ifName.hasPrefix("en"),
               let sa = current.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if !ip.hasPrefix("169.254.") && ip != "127.0.0.1" {
                        if ifName == "en0" {
                            prioritized.append(ip)
                        } else {
                            fallback.append(ip)
                        }
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return prioritized + fallback
    }

    private nonisolated func isTcpPortOpen(ip: String, port: UInt16, timeoutMs: Int32) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return false }

        let res = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if res == 0 { return true }
        if errno != EINPROGRESS { return false }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let ready = poll(&pfd, 1, timeoutMs)
        guard ready > 0 else { return false }
        var sockErr: Int32 = 0
        var errLen = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &sockErr, &errLen)
        return sockErr == 0
    }

    private nonisolated func resolveNetBIOSName(ip: String) -> String? {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var tv = timeval(tv_sec: 0, tv_usec: 250_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = UInt16(137).bigEndian
        guard inet_pton(AF_INET, ip, &dest.sin_addr) == 1 else { return nil }

        // Wildcard '*' için NetBIOS Node Status (NBSTAT) isteği
        var packet: [UInt8] = [
            0xAB, 0xCD, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x20, 0x43, 0x4B
        ]
        packet.append(contentsOf: Array(repeating: 0x41, count: 30))
        packet.append(contentsOf: [0x00, 0x00, 0x21, 0x00, 0x01])

        _ = packet.withUnsafeBytes { buf in
            withUnsafePointer(to: &dest) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    sendto(fd, buf.baseAddress, buf.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        var recvBuf = [UInt8](repeating: 0, count: 1024)
        let count = recv(fd, &recvBuf, recvBuf.count, 0)
        guard count > 57 else { return nil }
        let nameCount = Int(recvBuf[56])
        var offset = 57
        for _ in 0..<nameCount {
            guard offset + 18 <= count else { break }
            let rawBytes = Array(recvBuf[offset..<(offset + 15)])
            let suffix = recvBuf[offset + 15]
            let flags = (UInt16(recvBuf[offset + 16]) << 8) | UInt16(recvBuf[offset + 17])
            let isGroup = (flags & 0x8000) != 0
            if !isGroup && (suffix == 0x20 || suffix == 0x00),
               let name = String(bytes: rawBytes, encoding: .ascii)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty {
                return name
            }
            offset += 18
        }
        return nil
    }

    private nonisolated func reverseDnsName(ip: String) -> String? {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else { return nil }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let res = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getnameinfo(sa, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NAMEREQD)
            }
        }
        guard res == 0 else { return nil }
        let resolved = String(cString: host)
        return resolved.isEmpty ? nil : resolved
    }
}


// MARK: - Favori Klasör ve Dosyalar
public struct MobileFavoriteEntry: Identifiable, Codable {
    public let id: String
    public let name: String
    public let remotePath: String
    public let accountID: UUID
    public let accountName: String
    public let isDirectory: Bool
    public let addedAt: Date
}

@MainActor
public final class MobileFavoriteStore: ObservableObject {
    public static let shared = MobileFavoriteStore()
    @Published public private(set) var entries: [MobileFavoriteEntry] = []

    private let storageKey = "HDrive_MobileFavorites_v1"

    private init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([MobileFavoriteEntry].self, from: data) {
            self.entries = decoded
        }
    }

    public func key(accountID: UUID, remotePath: String) -> String {
        "\(accountID.uuidString)::\(remotePath)"
    }

    public func isFavorite(accountID: UUID, remotePath: String) -> Bool {
        let k = key(accountID: accountID, remotePath: remotePath)
        return entries.contains { $0.id == k }
    }

    public func toggle(name: String, remotePath: String, server: CloudreveServerConfig, isDirectory: Bool) {
        let k = key(accountID: server.id, remotePath: remotePath)
        if let idx = entries.firstIndex(where: { $0.id == k }) {
            entries.remove(at: idx)
        } else {
            let entry = MobileFavoriteEntry(
                id: k,
                name: name,
                remotePath: remotePath,
                accountID: server.id,
                accountName: server.name,
                isDirectory: isDirectory,
                addedAt: Date()
            )
            entries.insert(entry, at: 0)
        }
        save()
    }

    public func addFolder(remotePath: String, server: CloudreveServerConfig) {
        let trimmed = remotePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let name = trimmed.isEmpty ? server.name : ((trimmed as NSString).lastPathComponent)
        let k = key(accountID: server.id, remotePath: remotePath)
        entries.removeAll { $0.id == k }
        let entry = MobileFavoriteEntry(
            id: k,
            name: name.isEmpty ? server.name : name,
            remotePath: remotePath,
            accountID: server.id,
            accountName: server.name,
            isDirectory: true,
            addedAt: Date()
        )
        entries.insert(entry, at: 0)
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}


private struct FolderSortPreference: Codable, Equatable {
    let fieldRaw: String
    let ascending: Bool
    let foldersFirst: Bool

    static let `default` = FolderSortPreference(fieldRaw: FileSortField.name.rawValue, ascending: true, foldersFirst: true)
    private static let storageKey = "HDrive_FolderSortPreferences_v1"

    var field: FileSortField {
        FileSortField(rawValue: fieldRaw) ?? .name
    }

    static func loadAll() -> [String: FolderSortPreference] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([String: FolderSortPreference].self, from: data) else {
            return [:]
        }
        return decoded
    }

    static func saveAll(_ dict: [String: FolderSortPreference]) {
        if let data = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}


private struct CloudMoreMenuButton: UIViewRepresentable {
    let sortField: FileSortField
    let sortAscending: Bool
    let foldersFirst: Bool
    let isGoogleDrive: Bool
    let connectedServers: [CloudreveServerConfig]
    let activeServerID: UUID?
    let showAllClouds: Bool
    let showFavoritesOnly: Bool
    let isAtRoot: Bool
    let onSelectMode: () -> Void
    let onChangeSortField: (FileSortField) -> Void
    let onToggleAscending: (Bool) -> Void
    let onToggleFoldersFirst: () -> Void
    let onGoogleTrash: () -> Void
    let onSelectAllClouds: () -> Void
    let onSelectFavorites: () -> Void
    let onSelectAccount: (CloudreveServerConfig) -> Void
    let onAddAccount: () -> Void
    let onServerSettings: () -> Void

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        let cfg = UIImage.SymbolConfiguration(pointSize: 16, weight: .regular)
        button.setImage(UIImage(systemName: "ellipsis", withConfiguration: cfg), for: .normal)
        button.tintColor = .label
        button.showsMenuAsPrimaryAction = true
        button.menu = buildMenu()
        return button
    }

    func updateUIView(_ uiView: UIButton, context: Context) {
        uiView.menu = buildMenu()
    }

    private func buildMenu() -> UIMenu {
        let selectAction = UIAction(title: "Seç", image: UIImage(systemName: "checkmark.circle")) { _ in
            onSelectMode()
        }

        let sortFieldActions = FileSortField.allCases.map { field in
            UIAction(
                title: field.rawValue,
                state: sortField == field ? .on : .off
            ) { _ in
                onChangeSortField(field)
            }
        }
        for a in sortFieldActions { a.attributes = .keepsMenuPresented }

        let ascAction = UIAction(
            title: L10n.text("Artan (A-Z)"),
            state: sortAscending ? .on : .off
        ) { _ in
            onToggleAscending(true)
        }
        ascAction.attributes = .keepsMenuPresented

        let descAction = UIAction(
            title: L10n.text("Azalan (Z-A)"),
            state: !sortAscending ? .on : .off
        ) { _ in
            onToggleAscending(false)
        }
        descAction.attributes = .keepsMenuPresented

        let foldersAction = UIAction(
            title: "Klasörler Üstte",
            state: foldersFirst ? .on : .off
        ) { _ in
            onToggleFoldersFirst()
        }
        foldersAction.attributes = .keepsMenuPresented

        let sortFieldMenu = UIMenu(title: L10n.text("Sıralama Ölçütü"), options: .displayInline, children: sortFieldActions)
        let sortDirMenu = UIMenu(title: L10n.text("Sıralama Yönü"), options: .displayInline, children: [ascAction, descAction])
        let sortExtraMenu = UIMenu(title: "", options: .displayInline, children: [foldersAction])
        let sortMenu = UIMenu(title: "Sırala", image: UIImage(systemName: "arrow.up.arrow.down"), children: [sortFieldMenu, sortDirMenu, sortExtraMenu])

        var switcherItems: [UIMenuElement] = []
        if connectedServers.count > 1 {
            switcherItems.append(UIAction(
                title: "Tüm Bulutlar",
                image: UIImage(systemName: "cloud.fill"),
                state: (showAllClouds && !showFavoritesOnly && isAtRoot) ? .on : .off
            ) { _ in
                onSelectAllClouds()
            })
        }
        switcherItems.append(UIAction(
            title: "Favoriler",
            image: UIImage(systemName: "star.fill"),
            state: (showFavoritesOnly && isAtRoot) ? .on : .off
        ) { _ in
            onSelectFavorites()
        })

        let accountActions = connectedServers.map { account in
            let isSelected = !showFavoritesOnly && (!showAllClouds || connectedServers.count <= 1) && isAtRoot && activeServerID == account.id
            return UIAction(
                title: account.name,
                image: UIImage(systemName: account.storageProtocol.icon),
                state: isSelected ? .on : .off
            ) { _ in
                onSelectAccount(account)
            }
        }
        if !accountActions.isEmpty {
            switcherItems.append(UIMenu(title: "", options: .displayInline, children: accountActions))
        }
        switcherItems.append(UIMenu(title: "", options: .displayInline, children: [
            UIAction(title: "Yeni Hesap Ekle...", image: UIImage(systemName: "plus.circle")) { _ in
                onAddAccount()
            }
        ]))
        let switcherMenu = UIMenu(title: "Bulut / Görünüm", image: UIImage(systemName: "cloud"), children: switcherItems)

        let settingsGroup = UIMenu(title: "", options: .displayInline, children: [
            UIAction(title: "Sunucu Ayarları", image: UIImage(systemName: "gearshape")) { _ in
                onServerSettings()
            }
        ])

        var menuChildren: [UIMenuElement] = [selectAction, sortMenu]
        if isGoogleDrive {
            let trashGroup = UIMenu(title: "", options: .displayInline, children: [
                UIAction(title: L10n.text("Google Drive Çöp Kutusu"), image: UIImage(systemName: "trash")) { _ in
                    onGoogleTrash()
                }
            ])
            menuChildren.append(trashGroup)
        }
        menuChildren.append(contentsOf: [switcherMenu, settingsGroup])

        return UIMenu(title: "", children: menuChildren)
    }
}


private struct MobileDocumentScannerView: UIViewControllerRepresentable {
    let onScan: (VNDocumentCameraScan) -> Void
    let onCancel: () -> Void
    let onError: (Error) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let parent: MobileDocumentScannerView
        init(parent: MobileDocumentScannerView) { self.parent = parent }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            parent.onScan(scan)
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            parent.onCancel()
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            parent.onError(error)
        }
    }
}


// MARK: - Resmi Sağlayıcı Marka Logoları (Assets.xcassets)
private struct ProviderLogoView: View {
    let proto: StorageProtocol
    var size: CGFloat = 30

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground))
                .frame(width: size, height: size)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 0.6)
                )

            switch proto {
            case .googleDrive:
                Image("LogoGoogleDrive")
                    .resizable()
                    .scaledToFit()
                    .frame(width: size * 0.72, height: size * 0.72)
            case .oneDrive:
                Image("LogoOneDrive")
                    .resizable()
                    .scaledToFit()
                    .frame(width: size * 0.74, height: size * 0.74)
            case .webdav:
                Image("LogoWebDAV")
                    .resizable()
                    .scaledToFit()
                    .frame(width: size * 0.74, height: size * 0.74)
            case .s3:
                Image("LogoS3")
                    .resizable()
                    .scaledToFit()
                    .frame(width: size * 0.72, height: size * 0.72)
            case .smb:
                Image("LogoSMB")
                    .resizable()
                    .scaledToFit()
                    .frame(width: size * 0.64, height: size * 0.64)
            case .ftp:
                Image(systemName: "server.rack")
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(Color(red: 0.88, green: 0.52, blue: 0.14))
            case .sftp:
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: size * 0.48, weight: .semibold))
                    .foregroundStyle(Color(red: 0.18, green: 0.65, blue: 0.42))
            }
        }
    }
}
