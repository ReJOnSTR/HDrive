using System;
using System.Text.Json.Serialization;

namespace HDriveWin.Models;

public enum StorageProtocol
{
    WebDAV,
    S3,
    SMB,
    GoogleDrive,
    OneDrive,
    SFTP,
    FTP
}

public class ServerConfig
{
    public string Id { get; set; } = Guid.NewGuid().ToString();
    public string Name { get; set; } = "Bulut Sunucum";
    public string ServerURL { get; set; } = "";
    public string Username { get; set; } = "";
    public string Password { get; set; } = "";
    public StorageProtocol Protocol { get; set; } = StorageProtocol.WebDAV;
    public string BucketName { get; set; } = "";
    public string Region { get; set; } = "us-east-1";
    public string SmbShareName { get; set; } = "";
    public string SshKeyPath { get; set; } = "";
    public string ClientId { get; set; } = "";
    public string ClientSecret { get; set; } = "";
    public string RefreshToken { get; set; } = "";
    public bool AutoSyncEnabled { get; set; } = true;
    public bool IsConnected { get; set; } = true;

    // Presentation properties must not participate in account persistence.
    // In particular, IsActive accesses the manager that is still being constructed
    // when config.json is migrated on the first launch after an upgrade.
    [JsonIgnore]
    public string ProviderName => Protocol switch
    {
        StorageProtocol.GoogleDrive => "Google Drive",
        StorageProtocol.OneDrive => "OneDrive",
        StorageProtocol.S3 => "Amazon S3",
        StorageProtocol.SMB => "SMB Paylaşımı",
        StorageProtocol.SFTP => "SFTP (SSH)",
        StorageProtocol.FTP => "FTP / FTPS",
        _ => "WebDAV"
    };

    [JsonIgnore]
    public string GlyphIcon => Protocol switch
    {
        StorageProtocol.GoogleDrive => "\uE753", // Drive
        StorageProtocol.OneDrive => "\uE753", // Cloud
        StorageProtocol.S3 => "\uEDA2", // Database / Storage
        StorageProtocol.SMB => "\uE839", // Workstation / LAN
        StorageProtocol.SFTP => "\uE756", // Command Prompt / SSH
        StorageProtocol.FTP => "\uE896", // Sync / Transfer
        _ => "\uE753"
    };

    [JsonIgnore]
    public string Subtitle => $"{ProviderName} • {(string.IsNullOrEmpty(ServerURL) ? "Yerel / Bulut" : ServerURL)}";

    [JsonIgnore]
    public bool IsActive => Services.CloudreveManager.Instance.ActiveServer?.Id == Id;
    [JsonIgnore]
    public string ConnectionStatusText => IsConnected ? "Bağlı" : "Bağlı Değil";
    [JsonIgnore]
    public string ConnectionActionText => IsConnected ? "Bağlantıyı Kes" : "Bağlan";
    [JsonIgnore]
    public Microsoft.UI.Xaml.Media.SolidColorBrush StatusDotBrush => new(IsConnected 
        ? Windows.UI.Color.FromArgb(255, 16, 124, 65) 
        : Windows.UI.Color.FromArgb(255, 138, 136, 134));
    [JsonIgnore]
    public Microsoft.UI.Xaml.Media.SolidColorBrush StatusTextBrush => new(IsConnected 
        ? Windows.UI.Color.FromArgb(255, 16, 124, 65) 
        : Windows.UI.Color.FromArgb(255, 138, 136, 134));
    [JsonIgnore]
    public Microsoft.UI.Xaml.Media.SolidColorBrush StatusBgBrush => new(IsConnected 
        ? Windows.UI.Color.FromArgb(30, 16, 124, 65) 
        : Windows.UI.Color.FromArgb(20, 138, 136, 134));
}
