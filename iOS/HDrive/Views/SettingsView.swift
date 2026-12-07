//
//  SettingsView.swift
//  HDrive
//

import SwiftUI

public struct SettingsView: View {
    @ObservedObject var config = ServerConfig.shared
    @ObservedObject private var lockManager = AppLockManager.shared
    @State private var portString: String = "8080"
    @State private var showingRestartAlert = false
    @AppStorage("HDriveLanguage") private var language = "system"
    
    public init() {}
    
    public var body: some View {
        Form {
            Section(L10n.text("Dil")) {
                Picker(L10n.text("Dil"), selection: $language) {
                    Text(L10n.text("Sistem Dili")).tag("system")
                    Text("Türkçe").tag("tr")
                    Text("English").tag("en")
                }
                .onChange(of: language) { newLang in
                    if newLang == "tr" || newLang == "en" {
                        UserDefaults.standard.set([newLang], forKey: "AppleLanguages")
                    } else {
                        UserDefaults.standard.removeObject(forKey: "AppleLanguages")
                    }
                }
                Text("Dil değişikliği sonraki açılışta tüm ekranlara uygulanır.").font(.caption)
            }
            Section(header: Text("Sunucu Yapılandırması")) {
                HStack {
                    Text("Port")
                    Spacer()
                    TextField("8080", text: $portString)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 80)
                        .onChange(of: portString) { newValue in
                            if let newPort = UInt16(newValue) {
                                config.port = newPort
                                config.refreshIPAddress()
                                if config.isRunning {
                                    showingRestartAlert = true
                                }
                            }
                        }
                }
                
                Toggle("Yazma ve Düzenleme İzni", isOn: $config.allowWrite)
                Toggle("Ekranı Açık Tut (Uyku Engelleme)", isOn: $config.keepScreenOn)
                    .onChange(of: config.keepScreenOn) { enabled in
                        UIApplication.shared.isIdleTimerDisabled = enabled && config.isRunning
                    }
            }
            
            Section(
                header: Text("Güvenlik"),
                footer: Text("Açıldığında uygulama her açılışta ve arka plandan dönüşte Face ID ile korunur.")
            ) {
                Toggle(isOn: Binding(
                    get: { lockManager.isFaceIDEnabled },
                    set: { newValue in
                        lockManager.setFaceIDEnabled(newValue)
                    }
                )) {
                    Label("Face ID Kilidi", systemImage: "faceid")
                }
            }
            
            Section(L10n.text("Dosyalar")) {
                NavigationLink("Yerel ve Çevrimdışı Dosyalar") { FileBrowserView() }
                NavigationLink("Çevrimdışı Dosyalar, Önbellek ve Çöp Kutusu") { WorkspaceSettingsView() }
            }
            Section(header: Text(L10n.text("Uygulama Hakkında"))) {
                HStack {
                    Text(L10n.text("Sürüm"))
                    Spacer()
                    Text(AppVersion.display)
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("Protokol")
                    Spacer()
                    Text("WebDAV (RFC 4918) & HTTP")
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("Geliştirici Mimarisi")
                    Spacer()
                    Text("Native Swift & SwiftUI")
                        .foregroundColor(.secondary)
                }
            }
        }
        .navigationTitle("Ayarlar")
        .navigationBarTitleDisplayMode(.large)
        .onAppear {
            portString = "\(config.port)"
        }
        .alert("Sunucu Yeniden Başlatılsın mı?", isPresented: $showingRestartAlert) {
            Button("Evet, Yeniden Başlat") {
                WebDAVServer.shared.restart()
            }
            Button("Sonra", role: .cancel) {}
        } message: {
            Text("Port değişikliğinin geçerli olması için sunucunun yeniden başlatılması gerekir.")
        }
    }
}
