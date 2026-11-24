using System;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using HDriveWin.Models;

namespace HDriveWin.Services;

public readonly record struct TransferProgress(long TransferredBytes, long TotalBytes);

public partial class WebDAVClient
{
    private readonly SemaphoreSlim _refreshGate = new(1, 1);

    private async Task<HttpResponseMessage> SendAuthorizedAsync(Func<HttpRequestMessage> createRequest,
        CancellationToken ct = default, HttpCompletionOption completion = HttpCompletionOption.ResponseHeadersRead)
    {
        var originalToken = _config.Password;
        for (var attempt = 0; ; attempt++)
        {
            using var request = createRequest();
            if (_config.Protocol == StorageProtocol.S3) S3RequestSigner.Sign(request, _config);
            else if (_config.Protocol is StorageProtocol.GoogleDrive or StorageProtocol.OneDrive)
                request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", _config.Password);
            var response = await _httpClient.SendAsync(request, completion, ct).ConfigureAwait(false);
            if (response.StatusCode != HttpStatusCode.Unauthorized || attempt != 0 ||
                _config.Protocol is not (StorageProtocol.GoogleDrive or StorageProtocol.OneDrive)) return response;
            await _refreshGate.WaitAsync(ct).ConfigureAwait(false);
            bool refreshed;
            try { refreshed = _config.Password != originalToken || await TryRefreshOAuthTokenAsync().ConfigureAwait(false); }
            finally { _refreshGate.Release(); }
            if (!refreshed) return response;
            response.Dispose();
        }
    }

    private static readonly System.Collections.Generic.HashSet<string> WindowsReservedNames = new(StringComparer.OrdinalIgnoreCase)
    {
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"
    };

    internal static string SafeFileName(string? name, string fallback = "download")
    {
        if (string.IsNullOrWhiteSpace(name)) return fallback;
        // Cloud titles may contain '/', '\', or ':'; replace them instead of stripping everything before a slash.
        var builder = new StringBuilder(name.Length);
        var invalidChars = Path.GetInvalidFileNameChars();
        foreach (var ch in name)
        {
            if (ch == '/' || ch == '\\' || ch == ':' || ch == '\0' || Array.IndexOf(invalidChars, ch) >= 0)
                builder.Append('_');
            else
                builder.Append(ch);
        }
        var sanitized = builder.ToString().Trim();
        if (sanitized is "." or ".." || string.IsNullOrWhiteSpace(sanitized)) return fallback;
        sanitized = sanitized.TrimEnd('.', ' ');
        if (string.IsNullOrWhiteSpace(sanitized) || sanitized is "." or "..") return fallback;
        var stem = Path.GetFileNameWithoutExtension(sanitized);
        if (WindowsReservedNames.Contains(stem)) sanitized = "_" + sanitized;
        return sanitized;
    }

    internal static string UniquePath(string path)
    {
        if (!File.Exists(path) && !Directory.Exists(path)) return path;
        var dir = Path.GetDirectoryName(path) ?? "";
        var name = Path.GetFileName(path);
        var ext = Path.GetExtension(name);
        var stem = string.IsNullOrEmpty(ext) ? name : Path.GetFileNameWithoutExtension(name);
        for (var number = 2; ; number++)
        {
            var candidate = Path.Combine(dir, $"{stem} ({number}){ext}");
            if (!File.Exists(candidate) && !Directory.Exists(candidate)) return candidate;
        }
    }

    internal string LocalFileName(string remotePath, string? preferredFileName, string? contentType = null)
    {
        var raw = string.IsNullOrWhiteSpace(preferredFileName)
            ? Path.GetFileName(remotePath.TrimEnd('/'))
            : preferredFileName;
        var name = SafeFileName(raw);
        var mime = (contentType ?? "").Split(';')[0].Trim().ToLowerInvariant();
        if (_config.Protocol == StorageProtocol.GoogleDrive && !string.IsNullOrEmpty(mime))
        {
            name = NativeFileName(name, mime);
        }
        if (string.IsNullOrEmpty(Path.GetExtension(name)))
        {
            if (_config.Protocol is StorageProtocol.WebDAV or StorageProtocol.SMB or StorageProtocol.S3 or StorageProtocol.SFTP or StorageProtocol.FTP)
            {
                var remoteExt = Path.GetExtension(remotePath.TrimEnd('/'));
                if (!string.IsNullOrEmpty(remoteExt) && remoteExt.Length > 1 && remoteExt[1..].All(char.IsLetterOrDigit))
                {
                    name += remoteExt;
                }
            }
            if (string.IsNullOrEmpty(Path.GetExtension(name)) && !string.IsNullOrEmpty(mime))
            {
                var mimeExt = ExtensionForMimeType(mime);
                if (!string.IsNullOrEmpty(mimeExt)) name += mimeExt;
            }
        }
        return SafeFileName(name);
    }

    private static string ExtensionForMimeType(string mime) => mime switch
    {
        "application/pdf" => ".pdf",
        "text/plain" => ".txt",
        "text/markdown" => ".md",
        "text/csv" => ".csv",
        "text/html" => ".html",
        "application/json" => ".json",
        "application/xml" or "text/xml" => ".xml",
        "application/zip" => ".zip",
        "image/jpeg" => ".jpg",
        "image/png" => ".png",
        "image/gif" => ".gif",
        "image/webp" => ".webp",
        "image/svg+xml" => ".svg",
        "audio/mpeg" => ".mp3",
        "video/mp4" => ".mp4",
        "application/msword" => ".doc",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document" => ".docx",
        "application/vnd.ms-excel" => ".xls",
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" => ".xlsx",
        "application/vnd.ms-powerpoint" => ".ppt",
        "application/vnd.openxmlformats-officedocument.presentationml.presentation" => ".pptx",
        _ => ""
    };

    internal static string StorageIdentity(ServerConfig config) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(
        $"{config.Id}|{config.Protocol}|{config.ServerURL}|{config.Username}|{config.BucketName}|{config.SmbShareName}")));

    internal string CachePath(string remotePath, string fileName)
    {
        try { WorkingCache.Trim(WorkingCache.LimitBytes, minimumAge: TimeSpan.FromMinutes(5)); }
        catch (Exception error) { System.Diagnostics.Debug.WriteLine("Cache maintenance: " + error.Message); }
        var identity = $"{_config.Id}|{_config.Protocol}|{_config.ServerURL}|{remotePath}";
        var key = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(identity)));
        // A new working copy preserves local edits and always fetches the current remote version.
        return Path.Combine(Path.GetTempPath(), "HDriveCache", key, Guid.NewGuid().ToString("N"), SafeFileName(fileName));
    }

    internal static string NativeFileName(string name, string mime)
    {
        var extension = mime switch {
            "application/vnd.google-apps.document" => ".docx",
            "application/vnd.google-apps.spreadsheet" => ".xlsx",
            "application/vnd.google-apps.presentation" => ".pptx",
            "application/vnd.google-apps.drawing" => ".pdf",
            _ => ""
        };
        if (extension.Length == 0 || name.EndsWith(extension, StringComparison.OrdinalIgnoreCase) || name.EndsWith(".pdf", StringComparison.OrdinalIgnoreCase)) return name;
        if (Path.GetExtension(name).ToLowerInvariant() is ".gdoc" or ".gsheet" or ".gslides") name = Path.GetFileNameWithoutExtension(name);
        return name + extension;
    }

    private async Task<(string Mime, string Name)> GoogleMetadataAsync(string path, CancellationToken ct = default)
    {
        var id = Uri.EscapeDataString(path.Trim('/'));
        var url = $"https://www.googleapis.com/drive/v3/files/{id}?fields=mimeType,name&supportsAllDrives=true";
        using var response = await SendAuthorizedAsync(() => new HttpRequestMessage(HttpMethod.Get, url), ct).ConfigureAwait(false);
        response.EnsureSuccessStatusCode();
        using var document = JsonDocument.Parse(await response.Content.ReadAsStringAsync(ct).ConfigureAwait(false));
        return (document.RootElement.GetProperty("mimeType").GetString() ?? "", document.RootElement.TryGetProperty("name", out var name) ? name.GetString() ?? "" : "");
    }

    private async Task<Uri> DownloadUriAsync(string path, string? fileName, CancellationToken ct)
    {
        var id = Uri.EscapeDataString(path.Trim('/'));
        if (_config.Protocol == StorageProtocol.OneDrive)
            return new Uri($"https://graph.microsoft.com/v1.0/me/drive/items/{id}/content");
        if (_config.Protocol == StorageProtocol.GoogleDrive)
        {
            var info = await GoogleMetadataAsync(path, ct).ConfigureAwait(false);
            if (info.Mime.StartsWith("application/vnd.google-apps.", StringComparison.Ordinal))
            {
                var exportMime = info.Mime switch
                {
                    "application/vnd.google-apps.document" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
                    "application/vnd.google-apps.spreadsheet" => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                    "application/vnd.google-apps.presentation" => "application/vnd.openxmlformats-officedocument.presentationml.presentation",
                    _ => "application/pdf"
                };
                if (string.Equals(Path.GetExtension(fileName), ".pdf", StringComparison.OrdinalIgnoreCase)) exportMime = "application/pdf";
                return new Uri($"https://www.googleapis.com/drive/v3/files/{id}/export?mimeType={Uri.EscapeDataString(exportMime)}");
            }
            return new Uri($"https://www.googleapis.com/drive/v3/files/{id}?alt=media&supportsAllDrives=true");
        }
        return _config.Protocol == StorageProtocol.S3 ? S3ObjectUri(path) : BuildUri(path);
    }

    private record ResumeInfo(string Validator, long Total);

    public async Task DownloadToAsync(string remotePath, string destination, IProgress<TransferProgress>? progress = null,
        CancellationToken ct = default, string? fileName = null, bool allowResume = false)
    {
        var parent = Path.GetDirectoryName(Path.GetFullPath(destination))!;
        Directory.CreateDirectory(parent);
        var resumable = allowResume && _config.Protocol is not (StorageProtocol.SMB or StorageProtocol.SFTP or StorageProtocol.FTP);
        var identity = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(StorageIdentity(_config) + "|" + remotePath + "|" + Path.GetFullPath(destination))));
        var staging = Path.Combine(parent, resumable ? ".hdrive-resume-" + identity + ".part" : ".hdrive-" + Guid.NewGuid().ToString("N") + ".part");
        var metadata = staging + ".json";
        var installed = false;
        try
        {
            if (_config.Protocol == StorageProtocol.SFTP)
            {
                await DownloadSftpAsync(remotePath, staging, progress, ct).ConfigureAwait(false);
            }
            else if (_config.Protocol == StorageProtocol.FTP)
            {
                await DownloadFtpAsync(remotePath, staging, progress, ct).ConfigureAwait(false);
            }
            else if (_config.Protocol == StorageProtocol.SMB)
            {
                if (!await EnsureSmbConnectedAsync()) throw new IOException("SMB bağlantısı kurulamadı.");
                await using var input = new FileStream(GetUncPath(remotePath), FileMode.Open, FileAccess.Read, FileShare.Read, 81920, true);
                await CopyToStagingAsync(input, staging, input.Length, progress, ct).ConfigureAwait(false);
            }
            else
            {
                var uri = await DownloadUriAsync(remotePath, fileName, ct).ConfigureAwait(false);
                ResumeInfo? resume = null;
                long offset = 0;
                if (resumable && File.Exists(staging) && File.Exists(metadata))
                {
                    try {
                        resume = JsonSerializer.Deserialize<ResumeInfo>(await File.ReadAllTextAsync(metadata, ct));
                        offset = new FileInfo(staging).Length;
                        if (resume == null || string.IsNullOrEmpty(resume.Validator) || offset <= 0 || (resume.Total >= 0 && offset > resume.Total)) { offset = 0; resume = null; }
                    } catch (JsonException) { offset = 0; }
                }
                HttpRequestMessage Request()
                {
                    var request = new HttpRequestMessage(HttpMethod.Get, uri);
                    if (offset > 0 && resume != null) {
                        request.Headers.Range = new RangeHeaderValue(offset, null);
                        request.Headers.TryAddWithoutValidation("If-Range", resume.Validator);
                    }
                    return request;
                }
                var response = await SendAuthorizedAsync(Request, ct).ConfigureAwait(false);
                if (response.StatusCode == HttpStatusCode.RequestedRangeNotSatisfiable) {
                    response.Dispose(); offset = 0; resume = null;
                    response = await SendAuthorizedAsync(Request, ct).ConfigureAwait(false);
                }
                using (response)
                {
                    response.EnsureSuccessStatusCode();
                    var partial = response.StatusCode == HttpStatusCode.PartialContent;
                    var range = response.Content.Headers.ContentRange;
                    if (partial && (offset <= 0 || range?.From != offset || range.Length == null))
                        throw new IOException("Sunucu geçersiz bir kısmi dosya yanıtı gönderdi; mevcut dosya korundu.");
                    if (!partial) offset = 0; // If-Range mismatch: restart with the new complete representation.
                    var total = partial ? range!.Length!.Value : response.Content.Headers.ContentLength ?? -1;
                    var validator = response.Headers.ETag is { IsWeak: false } etag ? etag.ToString()
                        : response.Content.Headers.LastModified?.ToString("R");
                    if (resumable && !string.IsNullOrEmpty(validator))
                        AtomicFile.WriteAllText(metadata, JsonSerializer.Serialize(new ResumeInfo(validator, total)));
                    else if (File.Exists(metadata)) File.Delete(metadata);
                    await using var input = await response.Content.ReadAsStreamAsync(ct).ConfigureAwait(false);
                    await CopyToStagingAsync(input, staging, total, progress, ct, offset).ConfigureAwait(false);
                }
            }
            ct.ThrowIfCancellationRequested();
            File.Move(staging, destination, overwrite: true);
            installed = true;
        }
        finally
        {
            var keepPartial = !installed && resumable && File.Exists(metadata);
            if (!keepPartial && File.Exists(staging)) File.Delete(staging);
            if (!keepPartial && File.Exists(metadata)) File.Delete(metadata);
        }
    }

    private static async Task CopyToStagingAsync(Stream input, string staging, long total,
        IProgress<TransferProgress>? progress, CancellationToken ct, long offset = 0)
    {
        await using var output = new FileStream(staging, offset > 0 ? FileMode.Open : FileMode.Create, FileAccess.Write, FileShare.None, 81920, true);
        if (offset > 0) { output.SetLength(offset); output.Position = offset; }
        var buffer = new byte[81920];
        long transferred = offset;
        int count;
        while ((count = await input.ReadAsync(buffer.AsMemory(), ct).ConfigureAwait(false)) != 0)
        {
            await output.WriteAsync(buffer.AsMemory(0, count), ct).ConfigureAwait(false);
            transferred += count;
            progress?.Report(new TransferProgress(transferred, total));
        }
        if (total >= 0 && transferred != total) throw new IOException("İndirme tamamlanmadı; mevcut dosya korundu.");
        await output.FlushAsync(ct).ConfigureAwait(false);
    }

    public async Task UploadAsync(string localPath, string remoteDirectory, IProgress<TransferProgress>? progress = null,
        CancellationToken ct = default, string? existingRemotePath = null)
    {
        var name = SafeFileName(Path.GetFileName(localPath));
        var remotePath = existingRemotePath ?? remoteDirectory.TrimEnd('/') + "/" + name;
        if (_config.Protocol == StorageProtocol.SFTP)
        {
            await UploadSftpAsync(localPath, remotePath, progress, ct).ConfigureAwait(false);
            return;
        }
        if (_config.Protocol == StorageProtocol.FTP)
        {
            await UploadFtpAsync(localPath, remotePath, progress, ct).ConfigureAwait(false);
            return;
        }
        if (_config.Protocol == StorageProtocol.SMB)
        {
            if (!await EnsureSmbConnectedAsync()) throw new IOException("SMB bağlantısı kurulamadı.");
            var destination = GetUncPath(remotePath);
            Directory.CreateDirectory(Path.GetDirectoryName(destination)!);
            var staging = destination + "." + Guid.NewGuid().ToString("N") + ".part";
            try
            {
                await using (var input = File.OpenRead(localPath))
                    await CopyToStagingAsync(input, staging, input.Length, progress, ct).ConfigureAwait(false);
                ct.ThrowIfCancellationRequested();
                File.Move(staging, destination, true);
            }
            finally { if (File.Exists(staging)) File.Delete(staging); }
            return;
        }

        HttpRequestMessage Request()
        {
            var stream = new FileStream(localPath, FileMode.Open, FileAccess.Read, FileShare.Read, 81920, true);
            var content = new ProgressStreamContent(stream, count => progress?.Report(new TransferProgress(count, stream.Length)), ct);
            content.Headers.ContentType = new MediaTypeHeaderValue("application/octet-stream");
            if (_config.Protocol == StorageProtocol.GoogleDrive)
            {
                if (existingRemotePath != null)
                    return new HttpRequestMessage(HttpMethod.Patch, $"https://www.googleapis.com/upload/drive/v3/files/{Uri.EscapeDataString(existingRemotePath.Trim('/'))}?uploadType=media&supportsAllDrives=true") { Content = content };
                var parent = string.IsNullOrEmpty(remoteDirectory.Trim('/')) ? "root" : remoteDirectory.Trim('/');
                var multipart = new MultipartContent("related");
                multipart.Add(new StringContent(JsonSerializer.Serialize(new { name, parents = new[] { parent } }), Encoding.UTF8, "application/json"));
                multipart.Add(content);
                return new HttpRequestMessage(HttpMethod.Post, "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&supportsAllDrives=true") { Content = multipart };
            }
            if (_config.Protocol == StorageProtocol.OneDrive)
            {
                var parent = remoteDirectory.Trim('/');
                var target = string.IsNullOrEmpty(parent) || parent == "root" ? "root" : "items/" + Uri.EscapeDataString(parent);
                var url = existingRemotePath != null
                    ? $"https://graph.microsoft.com/v1.0/me/drive/items/{Uri.EscapeDataString(existingRemotePath.Trim('/'))}/content"
                    : $"https://graph.microsoft.com/v1.0/me/drive/{target}:/{Uri.EscapeDataString(name)}:/content";
                return new HttpRequestMessage(HttpMethod.Put, url) { Content = content };
            }
            return new HttpRequestMessage(HttpMethod.Put, _config.Protocol == StorageProtocol.S3 ? S3ObjectUri(remotePath) : BuildUri(remotePath)) { Content = content };
        }
        using var response = await SendAuthorizedAsync(Request, ct).ConfigureAwait(false);
        response.EnsureSuccessStatusCode();
    }
}
