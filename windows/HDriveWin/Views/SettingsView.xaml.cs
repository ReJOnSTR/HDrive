using System;
using System.IO;
using System.Linq;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using HDriveWin.Models;
using HDriveWin.Services;

namespace HDriveWin.Views;

public sealed partial class SettingsView : UserControl
{
    private readonly Window? _parentWindow;
    public event EventHandler? SettingsSaved;

    public Grid? DragRegion => CustomDragRegion;

    private ServerConfig _editingServer;
    private bool _isNewServer;

    public SettingsView() : this(null)
    {
    }

    public SettingsView(Window? parentWindow)
    {
        _parentWindow = parentWindow;
        this.InitializeComponent();
        AppVersionText.Text = "Sürüm " + typeof(App).Assembly.GetName().Version?.ToString(3) + " (Windows)";

        UpdateCurrentVersion.Text = "Mevcut sürüm: " + InstalledVersion;
        Unloaded += (_, _) =>
        {
            _updateCancellation?.Cancel();
            BonjourBrowserService.Instance.StopSearching();
        };

        BonjourDevicesList.ItemsSource = BonjourBrowserService.Instance.DiscoveredDevices;
        BonjourBrowserService.Instance.DevicesUpdated += (_, _) =>
        {
            DispatcherQueue?.TryEnqueue(UpdateBonjourUiState);
        };

        _editingServer = CloudreveManager.Instance.ActiveServer ?? new ServerConfig();
        ServersListView.ItemsSource = CloudreveManager.Instance.Servers;

        if (CloudreveManager.Instance.Servers.Count == 0)
        {
            AccountListPanel.Visibility = Visibility.Collapsed;
            AccountSelectProviderPanel.Visibility = Visibility.Visible;
            AccountEditPanel.Visibility = Visibility.Collapsed;
        }

        LoadViewSettings();
    }

    #region Tab Navigation
    private void TabBtn_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not Button btn || btn.Tag is not string tag) return;

        PanelAccount.Visibility = (tag == "Account") ? Visibility.Visible : Visibility.Collapsed;
        PanelView.Visibility = (tag == "View") ? Visibility.Visible : Visibility.Collapsed;
        PanelUpdates.Visibility = (tag == "Updates") ? Visibility.Visible : Visibility.Collapsed;
        PanelAbout.Visibility = (tag == "About") ? Visibility.Visible : Visibility.Collapsed;

        var selectedBrush = (Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"];
        var transparentBrush = new SolidColorBrush(Microsoft.UI.Colors.Transparent);

        TabBtnAccount.Background = (tag == "Account") ? selectedBrush : transparentBrush;
        TabBtnView.Background = (tag == "View") ? selectedBrush : transparentBrush;
        TabBtnUpdates.Background = (tag == "Updates") ? selectedBrush : transparentBrush;
        TabBtnAbout.Background = (tag == "About") ? selectedBrush : transparentBrush;

        if (tag == "Account")
        {
            AccountListPanel.Visibility = Visibility.Visible;
            AccountSelectProviderPanel.Visibility = Visibility.Collapsed;
            AccountEditPanel.Visibility = Visibility.Collapsed;
        }
    }
    #endregion

    private static string InstalledVersion => typeof(App).Assembly.GetName().Version?.ToString(3) ?? "0.0.0";
    private readonly AppUpdateService _updates = new();
    private AppRelease? _updateRelease;
    private CancellationTokenSource? _updateCancellation;
    private string? _updateInstaller;
    private bool _updateBusy;

    private void SetUpdateBusy(bool busy, bool downloading = false)
    {
        _updateBusy = busy;
        CheckUpdatesButton.IsEnabled = !busy;
        DownloadUpdateButton.IsEnabled = !busy;
        OpenUpdateInstallerButton.IsEnabled = !busy;
        UpdateProgress.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;
        UpdateProgress.IsIndeterminate = busy && !downloading;
        CancelUpdateButton.Visibility = busy ? Visibility.Visible : Visibility.Collapsed;
    }

    private async void CheckUpdates_Click(object sender, RoutedEventArgs e)
    {
        if (_updateBusy) return;
        _updateCancellation = new CancellationTokenSource();
        SetUpdateBusy(true);
        _updateRelease = null; _updateInstaller = null;
        DownloadUpdateButton.Visibility = Visibility.Collapsed;
        OpenUpdateInstallerButton.Visibility = Visibility.Collapsed;
        UpdateNotes.Text = ""; UpdateNotesTitle.Text = "";
        UpdateStatus.Text = "Güncellemeler kontrol ediliyor…";
        try
        {
            _updateRelease = await _updates.CheckAsync(_updateCancellation.Token);
            UpdateLastChecked.Text = "Son kontrol: " + DateTime.Now.ToString("g");
            if (_updateRelease is null) { UpdateStatus.Text = "Henüz yayımlanmış bir sürüm bulunmuyor."; return; }
            var newer = _updateRelease.IsNewerThan(InstalledVersion);
            var downloadable = _updateRelease.WindowsAsset?.Sha256 is not null;
            DownloadUpdateButton.Visibility = newer && downloadable ? Visibility.Visible : Visibility.Collapsed;
            UpdateStatus.Text = newer
                ? (downloadable ? _updateRelease.Tag + " sürümü hazır." : _updateRelease.Tag + " yayımlandı. Uygun kurulum paketi için yayın sayfasına bakın.")
                : (AppUpdateService.ParseVersion(_updateRelease.Tag) == AppUpdateService.ParseVersion(InstalledVersion)
                    ? "HDrive güncel." : "Bu kurulum, yayımlanan " + _updateRelease.Tag + " sürümünden daha yeni.");
            UpdateNotesTitle.Text = _updateRelease.Tag + " — Yenilikler";
            UpdateNotes.Text = string.IsNullOrWhiteSpace(_updateRelease.Notes) ? "Bu sürüm için yayın notu yok." : _updateRelease.Notes;
        }
        catch (OperationCanceledException) { UpdateStatus.Text = "Kontrol iptal edildi veya zaman aşımına uğradı."; }
        catch (Exception error) { UpdateStatus.Text = "Kontrol yapılamadı: " + error.Message; }
        finally { SetUpdateBusy(false); _updateCancellation.Dispose(); _updateCancellation = null; }
    }

    private async void DownloadUpdate_Click(object sender, RoutedEventArgs e)
    {
        if (_updateBusy || _updateRelease is null) return;
        _updateCancellation = new CancellationTokenSource();
        SetUpdateBusy(true, downloading: true);
        UpdateProgress.Value = 0;
        _updateInstaller = null;
        OpenUpdateInstallerButton.Visibility = Visibility.Collapsed;
        UpdateStatus.Text = "Güncelleme indiriliyor…";
        try
        {
            var directory = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "HDrive", "Updates");
            _updateInstaller = await _updates.DownloadAsync(_updateRelease, InstalledVersion, directory,
                new Progress<double>(value => UpdateProgress.Value = value * 100), _updateCancellation.Token);
            _updateCancellation.Token.ThrowIfCancellationRequested();
            OpenUpdateInstallerButton.Visibility = Visibility.Visible;
            OpenUpdateInstaller();
        }
        catch (OperationCanceledException) { UpdateStatus.Text = "İndirme iptal edildi."; }
        catch (Exception error) { UpdateStatus.Text = "İndirme başarısız: " + error.Message; }
        finally { SetUpdateBusy(false); _updateCancellation.Dispose(); _updateCancellation = null; }
    }
    private void CancelUpdate_Click(object sender, RoutedEventArgs e) => _updateCancellation?.Cancel();
    private void OpenUpdateInstaller_Click(object sender, RoutedEventArgs e) => OpenUpdateInstaller();
    private void OpenUpdateInstaller()
    {
        if (_updateInstaller is null) return;
        try
        {
            System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(_updateInstaller) { UseShellExecute = true });
            UpdateStatus.Text = "Kurulum başlatıldı. Açılan kurulum penceresindeki adımları tamamlayın; istenirse HDrive’ı kapatın.";
        }
        catch (Exception error) { UpdateStatus.Text = "Kurulum açılamadı: " + error.Message; }
    }

    #region Account & Provider Management
    private void AddConnectionButton_Click(object sender, RoutedEventArgs e)
    {
        AccountListPanel.Visibility = Visibility.Collapsed;
        AccountSelectProviderPanel.Visibility = Visibility.Visible;
        AccountEditPanel.Visibility = Visibility.Collapsed;
    }

    private void BackToConnections_Click(object sender, RoutedEventArgs e)
    {
        AccountListPanel.Visibility = Visibility.Visible;
        AccountSelectProviderPanel.Visibility = Visibility.Collapsed;
        AccountEditPanel.Visibility = Visibility.Collapsed;
    }

    private void BackFromEdit_Click(object sender, RoutedEventArgs e)
    {
        if (_isNewServer)
        {
            AccountListPanel.Visibility = Visibility.Collapsed;
            AccountSelectProviderPanel.Visibility = Visibility.Visible;
            AccountEditPanel.Visibility = Visibility.Collapsed;
        }
        else
        {
            AccountListPanel.Visibility = Visibility.Visible;
            AccountSelectProviderPanel.Visibility = Visibility.Collapsed;
            AccountEditPanel.Visibility = Visibility.Collapsed;
        }
    }

    private void CancelEditBtn_Click(object sender, RoutedEventArgs e)
    {
        BackFromEdit_Click(sender, e);
    }

    private void ProviderTile_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button btn && btn.Tag is string tagStr)
        {
            _isNewServer = true;
            _editingServer = new ServerConfig();

            switch (tagStr)
            {
                case "GoogleDrive":
                    _editingServer.Protocol = StorageProtocol.GoogleDrive;
                    _editingServer.Name = "Google Drive";
                    _editingServer.ServerURL = "https://www.googleapis.com/drive/v3";
                    _editingServer.ClientId = OAuthHelper.GetDefaultGoogleClientId();
                    _editingServer.ClientSecret = OAuthHelper.GetDefaultGoogleClientSecret();
                    break;

                case "OneDrive":
                    _editingServer.Protocol = StorageProtocol.OneDrive;
                    _editingServer.Name = "OneDrive";
                    _editingServer.ServerURL = "https://graph.microsoft.com/v1.0/me/drive";
                    _editingServer.ClientId = OAuthHelper.DefaultOneDriveClientId;
                    break;

                case "S3":
                    _editingServer.Protocol = StorageProtocol.S3;
                    _editingServer.Name = "Amazon S3";
                    _editingServer.ServerURL = "https://s3.amazonaws.com";
                    _editingServer.Region = "us-east-1";
                    break;

                case "SMB":
                    _editingServer.Protocol = StorageProtocol.SMB;
                    _editingServer.Name = "Windows Paylaşımı";
                    _editingServer.ServerURL = "smb://192.168.1.100";
                    break;

                case "SFTP":
                    _editingServer.Protocol = StorageProtocol.SFTP;
                    _editingServer.Name = "SFTP (SSH)";
                    _editingServer.ServerURL = "sftp://";
                    break;

                case "FTP":
                    _editingServer.Protocol = StorageProtocol.FTP;
                    _editingServer.Name = "FTP / FTPS";
                    _editingServer.ServerURL = "ftp://";
                    break;

                case "WebDAV":
                default:
                    _editingServer.Protocol = StorageProtocol.WebDAV;
                    _editingServer.Name = "WebDAV Deposu";
                    _editingServer.ServerURL = "";
                    break;
            }

            SetupEditPanel();
        }
    }

    private void SetupEditPanel()
    {
        AccountListPanel.Visibility = Visibility.Collapsed;
        AccountSelectProviderPanel.Visibility = Visibility.Collapsed;
        AccountEditPanel.Visibility = Visibility.Visible;

        EditProviderTitleText.Text = _isNewServer ? $"{_editingServer.ProviderName} Kurulumu" : $"{_editingServer.Name} Düzenle";

        ServerNameBox.Text = _editingServer.Name ?? "";
        ServerUrlBox.Text = _editingServer.ServerURL ?? "";
        UsernameBox.Text = _editingServer.Username ?? "";
        PasswordBox.Password = _editingServer.Password ?? "";

        var isOAuth = (_editingServer.Protocol == StorageProtocol.GoogleDrive || _editingServer.Protocol == StorageProtocol.OneDrive);
        OAuthLoginCard.Visibility = isOAuth ? Visibility.Visible : Visibility.Collapsed;
        TraditionalCredentialsPanel.Visibility = isOAuth ? Visibility.Collapsed : Visibility.Visible;

        if (isOAuth)
        {
            OAuthCardBadge.Protocol = _editingServer.Protocol;
            OAuthCardTitle.Text = $"{_editingServer.ProviderName} Hesabınızı Bağlayın";
            OAuthLoginButtonText.Text = string.IsNullOrEmpty(_editingServer.Password) 
                ? $"{_editingServer.ProviderName} ile Giriş Yap" 
                : $"{_editingServer.ProviderName} Hesabını Yeniden Bağla";
            OAuthStatusBadge.Visibility = !string.IsNullOrEmpty(_editingServer.Password) ? Visibility.Visible : Visibility.Collapsed;
            OAuthStatusText.Text = "Oturum Açık & Bağlantı Hazır";
        }
        else
        {
            S3FieldsGrid.Visibility = (_editingServer.Protocol == StorageProtocol.S3) ? Visibility.Visible : Visibility.Collapsed;
            BucketBox.Text = _editingServer.BucketName ?? "";
            RegionBox.Text = string.IsNullOrEmpty(_editingServer.Region) ? "us-east-1" : _editingServer.Region;

            SmbShareBox.Visibility = (_editingServer.Protocol == StorageProtocol.SMB) ? Visibility.Visible : Visibility.Collapsed;
            SmbShareBox.Text = _editingServer.SmbShareName ?? "";

            SshKeyPathBox.Visibility = (_editingServer.Protocol == StorageProtocol.SFTP) ? Visibility.Visible : Visibility.Collapsed;
            SshKeyPathBox.Text = _editingServer.SshKeyPath ?? "";

            if (_editingServer.Protocol == StorageProtocol.S3)
            {
                CloudInfoTipBorder.Visibility = Visibility.Visible;
                CloudInfoTipText.Text = "💡 Amazon S3 veya MinIO için Access Key (Kullanıcı Adı) ve Secret Key (Şifre) giriniz.";
            }
            else
            {
                CloudInfoTipBorder.Visibility = Visibility.Collapsed;
            }

            if (_editingServer.Protocol is StorageProtocol.WebDAV or StorageProtocol.SMB)
            {
                bool isSmb = _editingServer.Protocol == StorageProtocol.SMB;
                if (BonjourDiscoveryTitle != null)
                {
                    BonjourDiscoveryTitle.Text = isSmb
                        ? "Yerel Ağdaki Windows / macOS Bilgisayarları"
                        : "Yerel Ağdaki WebDAV Sunucuları (Bonjour)";
                }
                BonjourDiscoveryPanel.Visibility = Visibility.Visible;
                BonjourBrowserService.Instance.StartSearching(action => DispatcherQueue?.TryEnqueue(() => action()), smbMode: isSmb);
                UpdateBonjourUiState();
            }
            else
            {
                BonjourDiscoveryPanel.Visibility = Visibility.Collapsed;
                BonjourBrowserService.Instance.StopSearching();
            }
        }

        TestResultInfoBar.IsOpen = false;
    }

    private void UpdateBonjourUiState()
    {
        if (BonjourDiscoveryPanel == null) return;
        var svc = BonjourBrowserService.Instance;
        bool isSmb = _editingServer?.Protocol == StorageProtocol.SMB;
        RefreshBonjourBtnText.Text = svc.IsSearching ? "Taranıyor..." : "Yeniden Tara";
        if (svc.DiscoveredDevices.Count == 0)
        {
            BonjourStatusText.Visibility = Visibility.Visible;
            BonjourStatusText.Text = svc.IsSearching
                ? (isSmb ? "Yerel ağdaki paylaşımı açık Windows / macOS cihazları aranıyor..." : "Yerel ağdaki WebDAV servisleri aranıyor...")
                : (isSmb ? "Yerel ağda paylaşımı açık Windows / macOS cihazı bulunamadı." : "Yerel ağda yayın yapan WebDAV sunucusu bulunamadı.");
        }
        else
        {
            BonjourStatusText.Visibility = Visibility.Collapsed;
        }
    }

    private void RefreshBonjourBtn_Click(object sender, RoutedEventArgs e)
    {
        bool isSmb = _editingServer?.Protocol == StorageProtocol.SMB;
        BonjourBrowserService.Instance.StartSearching(action => DispatcherQueue?.TryEnqueue(() => action()), smbMode: isSmb);
        UpdateBonjourUiState();
    }

    private void DiscoveredDevice_Click(object sender, RoutedEventArgs e)
    {
        if (sender is Button btn && btn.Tag is DiscoveredWebDavDevice device)
        {
            ServerNameBox.Text = device.Name;
            ServerUrlBox.Text = device.ConnectionUrl;
        }
    }

    private async void OAuthLoginButton_Click(object sender, RoutedEventArgs e)
    {
        OAuthLoginButton.IsEnabled = false;
        TestResultInfoBar.IsOpen = true;
        TestResultInfoBar.Severity = InfoBarSeverity.Informational;
        TestResultInfoBar.Title = "Yetkilendirme Başlatıldı";
        TestResultInfoBar.Message = "Tarayıcınızda giriş ekranı açıldı. Lütfen hesabınızı onaylayın...";

        try
        {
            var (success, token, refreshToken, msg) = await OAuthHelper.StartOAuthLoginAsync(
                _editingServer.Protocol, 
                _editingServer.ClientId, 
                _editingServer.ClientSecret);

            if (success && !string.IsNullOrEmpty(token))
            {
                _editingServer.Password = token;
                if (!string.IsNullOrEmpty(refreshToken))
                {
                    _editingServer.RefreshToken = refreshToken;
                }
                _editingServer.IsConnected = true;

                OAuthStatusBadge.Visibility = Visibility.Visible;
                OAuthStatusText.Text = "Oturum Açık & Bağlantı Hazır";
                OAuthLoginButtonText.Text = $"{_editingServer.ProviderName} Hesabını Yeniden Bağla";

                TestResultInfoBar.Severity = InfoBarSeverity.Success;
                TestResultInfoBar.Title = "Giriş Başarılı";
                TestResultInfoBar.Message = $"✅ {msg} Oturum tokenı kaydedildi.";

                // Otomatik olarak ayarları kaydet ve listeyi güncelle
                SaveAndConnectBtn_Click(sender, e);

                // Giriş tamamlandıktan sonra ayarlar penceresini kapatıp gezginde dosyaları aç
                await Task.Delay(500);
                _parentWindow?.Close();
            }
            else
            {
                TestResultInfoBar.Severity = InfoBarSeverity.Error;
                TestResultInfoBar.Title = "Giriş Başarısız";
                TestResultInfoBar.Message = msg;
            }
        }
        catch (Exception ex)
        {
            TestResultInfoBar.Severity = InfoBarSeverity.Error;
            TestResultInfoBar.Title = "Yetkilendirme Hatası";
            TestResultInfoBar.Message = ex.Message;
        }
        finally
        {
            OAuthLoginButton.IsEnabled = true;
        }
    }

    private void EditServer_Click(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement fe && fe.Tag is string serverId)
        {
            var s = CloudreveManager.Instance.Servers.FirstOrDefault(x => x.Id == serverId);
            if (s != null)
            {
                _isNewServer = false;
                _editingServer = s;
                SetupEditPanel();
            }
        }
    }

    private void DeleteServer_Click(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement fe && fe.Tag is string id)
        {
            var target = CloudreveManager.Instance.Servers.FirstOrDefault(s => s.Id == id);
            if (target != null)
            {
                CloudreveManager.Instance.DeleteServer(target);
                ServersListView.ItemsSource = null;
                ServersListView.ItemsSource = CloudreveManager.Instance.Servers;

                if (CloudreveManager.Instance.Servers.Count == 0)
                {
                    AccountListPanel.Visibility = Visibility.Collapsed;
                    AccountSelectProviderPanel.Visibility = Visibility.Visible;
                }

                FooterStatusText.Text = "Bağlantı silindi.";
                SettingsSaved?.Invoke(this, EventArgs.Empty);
            }
        }
    }

    private void ConnectServer_Click(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement fe && fe.Tag is string id)
        {
            var target = CloudreveManager.Instance.Servers.FirstOrDefault(s => s.Id == id);
            if (target != null)
            {
                // Eğer bu sunucu halihazırda bağlıysa, kullanıcı buton ile BAĞLANTIYI KESER
                if (target.IsConnected)
                {
                    CloudreveManager.Instance.DisconnectServer(target);
                    FooterStatusText.Text = $"{target.Name} bağlantısı kesildi.";
                    ServersListView.ItemsSource = null;
                    ServersListView.ItemsSource = CloudreveManager.Instance.Servers;
                    SettingsSaved?.Invoke(this, EventArgs.Empty);
                    return;
                }

                // Bağlan: Google Drive veya OneDrive oturumu açılmamışsa kurulum formunu aç (kullanıcı butona basacak)
                if ((target.Protocol == StorageProtocol.GoogleDrive || target.Protocol == StorageProtocol.OneDrive) && string.IsNullOrEmpty(target.Password))
                {
                    _isNewServer = false;
                    _editingServer = target;
                    SetupEditPanel();
                    return;
                }

                CloudreveManager.Instance.SetActiveServer(target);
                FooterStatusText.Text = $"{target.Name} bağlandı.";
                ServersListView.ItemsSource = null;
                ServersListView.ItemsSource = CloudreveManager.Instance.Servers;
                SettingsSaved?.Invoke(this, EventArgs.Empty);
            }
        }
    }

    private void SaveAndConnectBtn_Click(object sender, RoutedEventArgs e)
    {
        _editingServer.Name = ServerNameBox.Text.Trim();

        var isOAuth = (_editingServer.Protocol == StorageProtocol.GoogleDrive || _editingServer.Protocol == StorageProtocol.OneDrive);
        if (!isOAuth)
        {
            _editingServer.ServerURL = ServerUrlBox.Text.Trim();
            _editingServer.Username = UsernameBox.Text.Trim();
            _editingServer.Password = PasswordBox.Password;

            if (_editingServer.Protocol == StorageProtocol.S3)
            {
                _editingServer.BucketName = BucketBox.Text.Trim();
                _editingServer.Region = RegionBox.Text.Trim();
            }
            else if (_editingServer.Protocol == StorageProtocol.SMB)
            {
                _editingServer.SmbShareName = SmbShareBox.Text.Trim();
            }
            else if (_editingServer.Protocol == StorageProtocol.SFTP)
            {
                _editingServer.SshKeyPath = SshKeyPathBox.Text.Trim();
            }
        }

        if (string.IsNullOrWhiteSpace(_editingServer.Name))
        {
            _editingServer.Name = _editingServer.ProviderName;
        }

        CloudreveManager.Instance.SaveServer(_editingServer);
        CloudreveManager.Instance.SetActiveServer(_editingServer);

        ServersListView.ItemsSource = null;
        ServersListView.ItemsSource = CloudreveManager.Instance.Servers;

        AccountListPanel.Visibility = Visibility.Visible;
        AccountSelectProviderPanel.Visibility = Visibility.Collapsed;
        AccountEditPanel.Visibility = Visibility.Collapsed;

        FooterStatusText.Text = $"{_editingServer.Name} kaydedildi ve bağlandı.";
        SettingsSaved?.Invoke(this, EventArgs.Empty);
    }

    private async void TestButton_Click(object sender, RoutedEventArgs e)
    {
        TestButton.IsEnabled = false;
        TestResultInfoBar.IsOpen = false;

        try
        {
            var testConfig = new ServerConfig
            {
                Name = ServerNameBox.Text.Trim(),
                ServerURL = ServerUrlBox.Text.Trim(),
                Username = UsernameBox.Text.Trim(),
                Password = PasswordBox.Password,
                Protocol = _editingServer.Protocol,
                ClientId = _editingServer.ClientId ?? "",
                ClientSecret = _editingServer.ClientSecret ?? "",
                BucketName = BucketBox.Text.Trim(),
                Region = RegionBox.Text.Trim(),
                SmbShareName = SmbShareBox.Text.Trim(),
                SshKeyPath = SshKeyPathBox.Text.Trim()
            };

            var client = new WebDAVClient(testConfig);
            var (success, msg) = await client.TestConnectionAsync();

            TestResultInfoBar.Severity = success ? InfoBarSeverity.Success : InfoBarSeverity.Error;
            TestResultInfoBar.Title = success ? "Bağlantı Başarılı" : "Bağlantı Hatası";
            TestResultInfoBar.Message = msg;
            TestResultInfoBar.IsOpen = true;
        }
        catch (Exception ex)
        {
            TestResultInfoBar.Severity = InfoBarSeverity.Error;
            TestResultInfoBar.Title = "Bağlantı Hatası";
            TestResultInfoBar.Message = ex.Message;
            TestResultInfoBar.IsOpen = true;
        }
        finally
        {
            TestButton.IsEnabled = true;
        }
    }
    #endregion

    #region View Settings & Persistence
    private string GetViewSettingsFilePath()
    {
        var dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "HDrive");
        Directory.CreateDirectory(dir);
        return Path.Combine(dir, "view_settings.json");
    }

    private void LoadViewSettings()
    {
        try
        {
            var filePath = GetViewSettingsFilePath();
            if (File.Exists(filePath))
            {
                var json = File.ReadAllText(filePath).Trim();
                var vSettings = System.Text.Json.JsonSerializer.Deserialize<MainWindow.ViewSettingsModel>(json);
                if (vSettings != null)
                {
                    PreviewPaneToggleSwitch.IsOn = vSettings.ShowPreviewPane;
                    DefaultViewComboBox.SelectedIndex = vSettings.ViewMode switch
                    {
                        MainWindow.ExplorerViewMode.Medium => 1,
                        MainWindow.ExplorerViewMode.Details => 2,
                        _ => 0
                    };
                    return;
                }
            }
        }
        catch { }

        DefaultViewComboBox.SelectedIndex = 0;
        PreviewPaneToggleSwitch.IsOn = false;
    }

    private void SaveViewSettings()
    {
        try
        {
            var filePath = GetViewSettingsFilePath();
            MainWindow.ViewSettingsModel vSettings;
            if (File.Exists(filePath))
            {
                var json = File.ReadAllText(filePath).Trim();
                vSettings = System.Text.Json.JsonSerializer.Deserialize<MainWindow.ViewSettingsModel>(json) ?? new MainWindow.ViewSettingsModel();
            }
            else
            {
                vSettings = new MainWindow.ViewSettingsModel();
            }

            vSettings.ShowPreviewPane = PreviewPaneToggleSwitch.IsOn;
            vSettings.ViewMode = DefaultViewComboBox.SelectedIndex switch
            {
                1 => MainWindow.ExplorerViewMode.Medium,
                2 => MainWindow.ExplorerViewMode.Details,
                _ => MainWindow.ExplorerViewMode.Large
            };

            var outJson = System.Text.Json.JsonSerializer.Serialize(vSettings, new System.Text.Json.JsonSerializerOptions { WriteIndented = true });
            File.WriteAllText(filePath, outJson);
        }
        catch { }
    }
    #endregion

    #region Classic Windows Folder Settings Footer Buttons (Tamam, İptal, Uygula)
    private void OkButton_Click(object sender, RoutedEventArgs e)
    {
        SaveViewSettings();
        SettingsSaved?.Invoke(this, EventArgs.Empty);
        _parentWindow?.Close();
    }

    private void CancelButton_Click(object sender, RoutedEventArgs e)
    {
        _parentWindow?.Close();
    }

    private void ApplyButton_Click(object sender, RoutedEventArgs e)
    {
        SaveViewSettings();
        SettingsSaved?.Invoke(this, EventArgs.Empty);
        FooterStatusText.Text = "Ayarlar başarıyla uygulandı.";
    }
    #endregion
}

/// <summary>
/// Standalone native Windows 11 window hosting SettingsView with custom titlebar, Mica backdrop, and geometry
/// </summary>
public sealed class SettingsWindow : Window
{
    private readonly SettingsView _view;

    public event EventHandler? SettingsSaved
    {
        add => _view.SettingsSaved += value;
        remove => _view.SettingsSaved -= value;
    }

    public SettingsWindow()
    {
        this.Title = "HDrive - Ayarlar";
        _view = new SettingsView(this);
        this.Content = _view;

        SetupWindowGeometry();
        SetupTitleBar();
    }

    private void SetupWindowGeometry()
    {
        try
        {
            var hwnd = WinRT.Interop.WindowNative.GetWindowHandle(this);
            var windowId = Microsoft.UI.Win32Interop.GetWindowIdFromWindow(hwnd);
            var appWindow = Microsoft.UI.Windowing.AppWindow.GetFromWindowId(windowId);

            if (appWindow != null)
            {
                const int width = 860;
                const int height = 680;
                appWindow.Resize(new Windows.Graphics.SizeInt32(width, height));

                var displayArea = Microsoft.UI.Windowing.DisplayArea.GetFromWindowId(windowId, Microsoft.UI.Windowing.DisplayAreaFallback.Primary);
                if (displayArea != null)
                {
                    var centeredX = Math.Max(0, (displayArea.WorkArea.Width - width) / 2);
                    var centeredY = Math.Max(0, (displayArea.WorkArea.Height - height) / 2);
                    appWindow.Move(new Windows.Graphics.PointInt32(centeredX, centeredY));
                }
            }
        }
        catch { }

        try
        {
            this.SystemBackdrop = new MicaBackdrop();
        }
        catch { }
    }

    private void SetupTitleBar()
    {
        try
        {
            ExtendsContentIntoTitleBar = true;
            if (_view.DragRegion != null)
            {
                SetTitleBar(_view.DragRegion);
            }
        }
        catch { }

        try
        {
            var baseDir = AppContext.BaseDirectory;
            var iconPath = Path.Combine(baseDir, "app.ico");
            if (File.Exists(iconPath))
            {
                AppWindow?.SetIcon(iconPath);
            }
            else
            {
                AppWindow?.SetIcon("app.ico");
            }
        }
        catch { }
    }
}
