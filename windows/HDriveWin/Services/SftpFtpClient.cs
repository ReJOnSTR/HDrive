using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Net;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using HDriveWin.Models;
using Renci.SshNet;

namespace HDriveWin.Services;

public partial class WebDAVClient
{
    private (string Host, int Port, string BasePath) ParseSftpEndpoint()
    {
        var raw = (_config.ServerURL ?? "").Trim();
        if (!raw.Contains("://")) raw = "sftp://" + raw;
        if (Uri.TryCreate(raw, UriKind.Absolute, out var uri) && !string.IsNullOrEmpty(uri.Host))
        {
            var port = uri.Port > 0 ? uri.Port : 22;
            var basePath = uri.AbsolutePath.Trim('/');
            return (uri.Host, port, basePath);
        }
        return (raw.Trim('/'), 22, "");
    }

    private string ResolveSftpPath(string relativePath)
    {
        var (_, _, basePath) = ParseSftpEndpoint();
        var rel = (relativePath ?? "").Trim('/');
        if (string.IsNullOrEmpty(basePath) && string.IsNullOrEmpty(rel)) return ".";
        if (string.IsNullOrEmpty(basePath)) return "/" + rel;
        if (string.IsNullOrEmpty(rel)) return "/" + basePath;
        return "/" + basePath + "/" + rel;
    }

    private SftpClient CreateSftpClient()
    {
        var (host, port, _) = ParseSftpEndpoint();
        var user = string.IsNullOrWhiteSpace(_config.Username) ? Environment.UserName : _config.Username.Trim();
        var keyPath = (_config.SshKeyPath ?? "").Trim();
        if (keyPath.StartsWith("~"))
        {
            var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            keyPath = Path.Combine(home, keyPath[1..].TrimStart('/', '\\'));
        }

        if (!string.IsNullOrEmpty(keyPath) && File.Exists(keyPath))
        {
            var keyFile = string.IsNullOrEmpty(_config.Password)
                ? new PrivateKeyFile(keyPath)
                : new PrivateKeyFile(keyPath, _config.Password);
            return new SftpClient(host, port, user, keyFile);
        }

        return new SftpClient(host, port, user, _config.Password ?? "");
    }

    private async Task<(bool Success, string Message)> TestSftpAsync()
    {
        return await Task.Run(() =>
        {
            try
            {
                using var client = CreateSftpClient();
                client.OperationTimeout = TimeSpan.FromSeconds(15);
                client.Connect();
                var wd = client.WorkingDirectory;
                client.Disconnect();
                return (true, $"SFTP bağlantısı başarılı! (Dizin: {wd})");
            }
            catch (Exception ex)
            {
                return (false, $"SFTP bağlantı hatası: {ex.Message}");
            }
        }).ConfigureAwait(false);
    }

    private async Task<List<FileItem>> ListSftpAsync(string relativePath)
    {
        return await Task.Run(() =>
        {
            var list = new List<FileItem>();
            using var client = CreateSftpClient();
            client.Connect();
            var target = ResolveSftpPath(relativePath);
            var cleanRel = (relativePath ?? "").Trim('/');
            foreach (var entry in client.ListDirectory(target))
            {
                if (entry.Name == "." || entry.Name == "..") continue;
                var itemPath = string.IsNullOrEmpty(cleanRel) ? entry.Name : $"{cleanRel}/{entry.Name}";
                list.Add(new FileItem
                {
                    Name = entry.Name,
                    Path = itemPath,
                    IsDirectory = entry.IsDirectory,
                    Size = entry.IsDirectory ? 0 : entry.Length,
                    ModifiedDate = entry.LastWriteTime
                });
            }
            client.Disconnect();
            return list;
        }).ConfigureAwait(false);
    }

    private async Task DownloadSftpAsync(string remotePath, string localStaging, IProgress<TransferProgress>? progress, CancellationToken ct)
    {
        await Task.Run(() =>
        {
            using var client = CreateSftpClient();
            client.Connect();
            var fullRemote = ResolveSftpPath(remotePath);
            var attrs = client.GetAttributes(fullRemote);
            long total = attrs.Size;
            using var fs = File.Create(localStaging);
            client.DownloadFile(fullRemote, fs, downloaded =>
            {
                ct.ThrowIfCancellationRequested();
                progress?.Report(new TransferProgress((long)downloaded, total));
            });
            client.Disconnect();
        }, ct).ConfigureAwait(false);
    }

    private async Task UploadSftpAsync(string localPath, string remotePath, IProgress<TransferProgress>? progress, CancellationToken ct)
    {
        await Task.Run(() =>
        {
            using var client = CreateSftpClient();
            client.Connect();
            var fullRemote = ResolveSftpPath(remotePath);
            using var fs = File.OpenRead(localPath);
            long total = fs.Length;
            client.UploadFile(fs, fullRemote, true, uploaded =>
            {
                ct.ThrowIfCancellationRequested();
                progress?.Report(new TransferProgress((long)uploaded, total));
            });
            client.Disconnect();
        }, ct).ConfigureAwait(false);
    }

    private async Task<bool> CreateSftpFolderAsync(string remotePath)
    {
        return await Task.Run(() =>
        {
            try
            {
                using var client = CreateSftpClient();
                client.Connect();
                client.CreateDirectory(ResolveSftpPath(remotePath));
                client.Disconnect();
                return true;
            }
            catch { return false; }
        }).ConfigureAwait(false);
    }

    private async Task<bool> DeleteSftpAsync(string remotePath, bool isDirectory)
    {
        return await Task.Run(() =>
        {
            try
            {
                using var client = CreateSftpClient();
                client.Connect();
                var full = ResolveSftpPath(remotePath);
                if (isDirectory)
                {
                    DeleteSftpDirectoryRecursive(client, full);
                }
                else
                {
                    client.DeleteFile(full);
                }
                client.Disconnect();
                return true;
            }
            catch { return false; }
        }).ConfigureAwait(false);
    }

    private static void DeleteSftpDirectoryRecursive(SftpClient client, string path)
    {
        foreach (var item in client.ListDirectory(path))
        {
            if (item.Name == "." || item.Name == "..") continue;
            if (item.IsDirectory) DeleteSftpDirectoryRecursive(client, item.FullName);
            else client.DeleteFile(item.FullName);
        }
        client.DeleteDirectory(path);
    }

    private async Task<bool> MoveSftpAsync(string sourceRemotePath, string destRemotePath)
    {
        return await Task.Run(() =>
        {
            try
            {
                using var client = CreateSftpClient();
                client.Connect();
                client.RenameFile(ResolveSftpPath(sourceRemotePath), ResolveSftpPath(destRemotePath));
                client.Disconnect();
                return true;
            }
            catch { return false; }
        }).ConfigureAwait(false);
    }

    // MARK: - FTP / FTPS

    private (Uri BaseUri, bool UseSsl) BuildFtpUri(string relativePath)
    {
        var raw = (_config.ServerURL ?? "").Trim();
        var useSsl = raw.StartsWith("ftps://", StringComparison.OrdinalIgnoreCase);
        if (useSsl) raw = "ftp://" + raw["ftps://".Length..];
        else if (!raw.Contains("://")) raw = "ftp://" + raw;

        raw = raw.TrimEnd('/');
        var rel = (relativePath ?? "").Trim('/');
        var full = string.IsNullOrEmpty(rel) ? raw + "/" : raw + "/" + Uri.EscapeDataString(rel).Replace("%2F", "/");
        return (new Uri(full), useSsl);
    }

#pragma warning disable SYSLIB0014
    private FtpWebRequest CreateFtpRequest(string relativePath, string method)
    {
        var (uri, useSsl) = BuildFtpUri(relativePath);
        var req = (FtpWebRequest)WebRequest.Create(uri);
        req.Method = method;
        req.EnableSsl = useSsl;
        req.UseBinary = true;
        req.UsePassive = true;
        req.KeepAlive = false;
        req.Timeout = 20000;
        var user = string.IsNullOrWhiteSpace(_config.Username) ? "anonymous" : _config.Username.Trim();
        var pass = string.IsNullOrEmpty(_config.Password) && user == "anonymous" ? "anonymous@" : (_config.Password ?? "");
        req.Credentials = new NetworkCredential(user, pass);
        return req;
    }
#pragma warning restore SYSLIB0014

    private async Task<(bool Success, string Message)> TestFtpAsync()
    {
        try
        {
            var req = CreateFtpRequest("", WebRequestMethods.Ftp.ListDirectory);
            using var resp = (FtpWebResponse)await req.GetResponseAsync().ConfigureAwait(false);
            return (true, $"FTP bağlantısı başarılı! ({resp.StatusDescription?.Trim()})");
        }
        catch (Exception ex)
        {
            return (false, $"FTP bağlantı hatası: {ex.Message}");
        }
    }

    private async Task<List<FileItem>> ListFtpAsync(string relativePath)
    {
        var list = new List<FileItem>();
        var req = CreateFtpRequest(relativePath, WebRequestMethods.Ftp.ListDirectoryDetails);
        using var resp = (FtpWebResponse)await req.GetResponseAsync().ConfigureAwait(false);
        using var stream = resp.GetResponseStream();
        using var reader = new StreamReader(stream);
        var text = await reader.ReadToEndAsync().ConfigureAwait(false);
        var cleanRel = (relativePath ?? "").Trim('/');

        foreach (var rawLine in text.Split('\n', StringSplitOptions.RemoveEmptyEntries))
        {
            var line = rawLine.TrimEnd('\r');
            if (string.IsNullOrWhiteSpace(line)) continue;
            var item = ParseFtpListLine(line, cleanRel);
            if (item != null) list.Add(item);
        }
        return list;
    }

    private static FileItem? ParseFtpListLine(string line, string cleanRel)
    {
        // UNIX: drwxr-xr-x 2 user group 4096 Jan 01 12:00 Folder
        var unixMatch = Regex.Match(line, @"^([d\-l])[rwxstST\-]{9}\s+\d+\s+\S+\s+\S+\s+(\d+)\s+(\w{3}\s+\d+\s+[\d:]+)\s+(.+)$");
        if (unixMatch.Success)
        {
            var isDir = unixMatch.Groups[1].Value == "d";
            long.TryParse(unixMatch.Groups[2].Value, out var size);
            var name = unixMatch.Groups[4].Value;
            if (name == "." || name == "..") return null;
            if (unixMatch.Groups[1].Value == "l" && name.Contains(" -> "))
                name = name[..name.IndexOf(" -> ", StringComparison.Ordinal)];
            return new FileItem
            {
                Name = name,
                Path = string.IsNullOrEmpty(cleanRel) ? name : $"{cleanRel}/{name}",
                IsDirectory = isDir,
                Size = isDir ? 0 : size,
                ModifiedDate = DateTime.Now
            };
        }

        // Windows IIS: 01-01-26  12:00PM       <DIR>          FolderName
        var winMatch = Regex.Match(line, @"^\d{2}-\d{2}-\d{2,4}\s+\d{2}:\d{2}[AP]M\s+(<DIR>|\d+)\s+(.+)$");
        if (winMatch.Success)
        {
            var tag = winMatch.Groups[1].Value;
            var isDir = tag == "<DIR>";
            long.TryParse(isDir ? "0" : tag, out var size);
            var name = winMatch.Groups[2].Value.Trim();
            if (name == "." || name == "..") return null;
            return new FileItem
            {
                Name = name,
                Path = string.IsNullOrEmpty(cleanRel) ? name : $"{cleanRel}/{name}",
                IsDirectory = isDir,
                Size = size,
                ModifiedDate = DateTime.Now
            };
        }

        return null;
    }

    private async Task DownloadFtpAsync(string remotePath, string localStaging, IProgress<TransferProgress>? progress, CancellationToken ct)
    {
        var req = CreateFtpRequest(remotePath, WebRequestMethods.Ftp.DownloadFile);
        using var resp = (FtpWebResponse)await req.GetResponseAsync().ConfigureAwait(false);
        await using var input = resp.GetResponseStream();
        await CopyToStagingAsync(input, localStaging, resp.ContentLength, progress, ct).ConfigureAwait(false);
    }

    private async Task UploadFtpAsync(string localPath, string remotePath, IProgress<TransferProgress>? progress, CancellationToken ct)
    {
        var req = CreateFtpRequest(remotePath, WebRequestMethods.Ftp.UploadFile);
        await using var fileStream = File.OpenRead(localPath);
        req.ContentLength = fileStream.Length;
        await using var reqStream = await req.GetRequestStreamAsync().ConfigureAwait(false);
        var buffer = new byte[81920];
        long totalSent = 0;
        int read;
        while ((read = await fileStream.ReadAsync(buffer, ct).ConfigureAwait(false)) > 0)
        {
            await reqStream.WriteAsync(buffer.AsMemory(0, read), ct).ConfigureAwait(false);
            totalSent += read;
            progress?.Report(new TransferProgress(totalSent, fileStream.Length));
        }
        await reqStream.FlushAsync(ct).ConfigureAwait(false);
        using var _ = (FtpWebResponse)await req.GetResponseAsync().ConfigureAwait(false);
    }

    private async Task<bool> CreateFtpFolderAsync(string remotePath)
    {
        try
        {
            var req = CreateFtpRequest(remotePath, WebRequestMethods.Ftp.MakeDirectory);
            using var _ = (FtpWebResponse)await req.GetResponseAsync().ConfigureAwait(false);
            return true;
        }
        catch { return false; }
    }

    private async Task<bool> DeleteFtpAsync(string remotePath, bool isDirectory)
    {
        try
        {
            var method = isDirectory ? WebRequestMethods.Ftp.RemoveDirectory : WebRequestMethods.Ftp.DeleteFile;
            var req = CreateFtpRequest(remotePath, method);
            using var _ = (FtpWebResponse)await req.GetResponseAsync().ConfigureAwait(false);
            return true;
        }
        catch { return false; }
    }

    private async Task<bool> MoveFtpAsync(string sourceRemotePath, string destRemotePath)
    {
        try
        {
            var req = CreateFtpRequest(sourceRemotePath, WebRequestMethods.Ftp.Rename);
            req.RenameTo = "/" + destRemotePath.Trim('/');
            using var _ = (FtpWebResponse)await req.GetResponseAsync().ConfigureAwait(false);
            return true;
        }
        catch { return false; }
    }
}
