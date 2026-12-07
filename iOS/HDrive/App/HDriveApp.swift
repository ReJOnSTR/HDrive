//
//  HDriveApp.swift
//  HDrive
//

import SwiftUI
import LocalAuthentication

@MainActor
public final class AppLockManager: ObservableObject {
    public static let shared = AppLockManager()
    private let enabledKey = "HDrive_FaceIDLockEnabled"

    @Published public var isFaceIDEnabled: Bool
    @Published public var isLocked: Bool
    @Published public var authError: String? = nil
    private var isAuthenticating = false

    private init() {
        let enabled = UserDefaults.standard.bool(forKey: enabledKey)
        self.isFaceIDEnabled = enabled
        self.isLocked = enabled
    }

    public func setFaceIDEnabled(_ enabled: Bool) {
        if enabled {
            authenticate(reason: "Face ID kilidini etkinleştirmek için doğrulayın") { success in
                if success {
                    self.isFaceIDEnabled = true
                    UserDefaults.standard.set(true, forKey: self.enabledKey)
                    ServerConfig.shared.requiresAuth = false
                }
            }
        } else {
            isFaceIDEnabled = false
            isLocked = false
            UserDefaults.standard.set(false, forKey: enabledKey)
        }
    }

    public func lockIfNeeded() {
        if isFaceIDEnabled {
            isLocked = true
        }
    }

    public func authenticate(reason: String = "HDrive kilidini açmak için doğrulayın", completion: ((Bool) -> Void)? = nil) {
        guard !isAuthenticating else { return }
        isAuthenticating = true
        authError = nil
        let context = LAContext()
        var error: NSError?
        let policy: LAPolicy = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
            ? .deviceOwnerAuthenticationWithBiometrics
            : .deviceOwnerAuthentication

        guard context.canEvaluatePolicy(policy, error: &error) else {
            isAuthenticating = false
            authError = error?.localizedDescription ?? "Face ID veya cihaz kilidi kullanılamıyor."
            completion?(false)
            return
        }

        context.evaluatePolicy(policy, localizedReason: reason) { success, evalError in
            Task { @MainActor in
                self.isAuthenticating = false
                if success {
                    self.isLocked = false
                    self.authError = nil
                    completion?(true)
                } else {
                    self.authError = evalError?.localizedDescription
                    completion?(false)
                }
            }
        }
    }
}

@main
struct HDriveApp: App {
    @StateObject private var accountManager = CloudreveManager.shared
    @StateObject private var config = ServerConfig.shared
    @StateObject private var server = WebDAVServer.shared
    @StateObject private var transferManager = TransferManager.shared
    @ObservedObject private var activityStore = MobileActivityStore.shared
    @ObservedObject private var lockManager = AppLockManager.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: Int = 0
    @State private var incomingShareMessage: String? = nil
    
    init() {
        let lang = UserDefaults.standard.string(forKey: "HDriveLanguage") ?? "system"
        if lang == "tr" || lang == "en" {
            UserDefaults.standard.set([lang], forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        }
        UINavigationBar.appearance().tintColor = .label
    }
    
    var body: some Scene {
        WindowGroup {
            TabView(selection: $selectedTab) {
                CloudreveMobileView()
                    .tabItem {
                        Image(systemName: "cloud.fill")
                    }
                    .accessibilityLabel(L10n.text("Bulut"))
                    .tag(0)
                
                NavigationStack {
                    MobileActivityHistoryView()
                }
                .tabItem {
                    Image(systemName: "clock.fill")
                }
                .accessibilityLabel("Geçmiş")
                .tag(1)
                
                TransferSheetView()
                    .tabItem {
                        Image(systemName: "tray.and.arrow.down.fill")
                    }
                    .accessibilityLabel(L10n.text("Transferler"))
                    .badge(transferManager.activeTransfersCount)
                    .tag(2)
                
                NavigationStack {
                    SettingsView()
                }
                .tabItem {
                    Image(systemName: "gearshape.fill")
                }
                .accessibilityLabel(L10n.text("Ayarlar"))
                .tag(3)
            }
            .onChange(of: activityStore.requestedTab) { newTab in
                if let tab = newTab {
                    selectedTab = tab
                    activityStore.requestedTab = nil
                }
            }
            .alert("Hesap kaydı", isPresented: Binding(
                get: { accountManager.lastError != nil },
                set: { if !$0 { accountManager.lastError = nil } })) {
                Button(L10n.text("Tamam")) { accountManager.lastError = nil }
            } message: { Text(accountManager.lastError ?? "") }
            .alert("Paylaşılan Dosya", isPresented: Binding(
                get: { incomingShareMessage != nil },
                set: { if !$0 { incomingShareMessage = nil } })) {
                Button(L10n.text("Tamam")) { incomingShareMessage = nil }
            } message: { Text(incomingShareMessage ?? "") }
            .onOpenURL { url in
                handleIncomingSharedURL(url)
            }
            .tint(.indigo)
            .onAppear {
                DispatchQueue.global(qos: .utility).async {
                    let doc = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
                    let hdriveDir = doc.appendingPathComponent("HDriveFiles", isDirectory: true)
                    try? FileManager.default.createDirectory(at: hdriveDir, withIntermediateDirectories: true)
                }
                // IP adresini ve depolama alanını yenile
                config.refreshIPAddress()
                config.updateDiskSpace()
                if lockManager.isLocked {
                    lockManager.authenticate()
                }
            }
            .onChange(of: scenePhase) { newPhase in
                if newPhase == .background {
                    lockManager.lockIfNeeded()
                } else if newPhase == .active && lockManager.isLocked {
                    lockManager.authenticate()
                }
            }
            .overlay {
                if lockManager.isLocked {
                    FaceIDLockScreenView(
                        errorText: lockManager.authError,
                        onUnlock: { lockManager.authenticate() }
                    )
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.22), value: lockManager.isLocked)
        }
    }

    private func handleIncomingSharedURL(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }

        let fileName = url.lastPathComponent
        guard let server = accountManager.activeServer ?? accountManager.servers.first(where: { $0.isConnected }) else {
            let doc = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            let hdriveDir = doc.appendingPathComponent("HDriveFiles", isDirectory: true)
            try? FileManager.default.createDirectory(at: hdriveDir, withIntermediateDirectories: true)
            _ = try? LocalFileOperations.importFile(url, into: hdriveDir)
            incomingShareMessage = "'\(fileName)' yerel dosyalara kaydedildi. Buluta yüklemek için önce bir bulut hesabı bağlayın."
            return
        }

        do {
            let uploadsDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("HDrive/Uploads/" + UUID().uuidString)
            try FileManager.default.createDirectory(at: uploadsDir, withIntermediateDirectories: true)
            if let copy = try LocalFileOperations.importFile(url, into: uploadsDir) {
                let client = WebDAVClient(config: server)
                TransferManager.shared.enqueueUpload(fileURL: copy, remoteFolder: "", client: client)
                MobileActivityStore.shared.record(
                    title: fileName,
                    subtitle: server.name,
                    kind: .uploaded,
                    accountID: server.id,
                    remotePath: fileName,
                    folderPath: "",
                    isDirectory: false
                )
                selectedTab = 0
                incomingShareMessage = "'\(fileName)' '\(server.name)' hesabına yükleniyor."
            }
        } catch {
            incomingShareMessage = "Dosya alınamadı: \(error.localizedDescription)"
        }
    }
}


private struct FaceIDLockScreenView: View {
    let errorText: String?
    let onUnlock: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            VStack(spacing: 14) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 46, weight: .semibold))
                    .foregroundStyle(.indigo)

                Text("HDrive Kilitli")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.primary)

                Text("Devam etmek için Face ID ile doğrulayın.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)

                if let err = errorText, !err.isEmpty {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 36)
                        .padding(.top, 2)
                }
            }

            Button(action: onUnlock) {
                Label("Face ID ile Aç", systemImage: "faceid")
                    .font(.body.weight(.semibold))
                    .padding(.horizontal, 12)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(.indigo)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
    }
}
