using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Linq;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace HDriveWin.Services;

public sealed class DiscoveredWebDavDevice
{
    public string Id { get; init; } = "";
    public string Name { get; init; } = "";
    public string HostName { get; init; } = "";
    public int Port { get; init; } = 80;
    public string IpAddress { get; init; } = "";
    public string Kind { get; init; } = "webdav";

    public string ConnectionUrl
    {
        get
        {
            var host = !string.IsNullOrEmpty(IpAddress) ? IpAddress : HostName;
            if (Kind == "smb") return $"smb://{host}";
            return $"http://{host}:{Port}";
        }
    }

    public string DisplaySubtitle => Kind == "smb"
        ? $"(\\\\{(!string.IsNullOrEmpty(IpAddress) ? IpAddress : HostName)})"
        : $"({ConnectionUrl})";
}

/// <summary>
/// Yerel ağdaki WebDAV (_webdav._tcp.local) ve Windows/SMB (WS-Discovery, NetBIOS, mDNS _smb._tcp, TCP 445) cihazlarını keşfeder.
/// macOS BonjourBrowser sınıfının Windows karşılığıdır.
/// </summary>
public sealed class BonjourBrowserService : IDisposable
{
    public static BonjourBrowserService Instance { get; } = new();

    public ObservableCollection<DiscoveredWebDavDevice> DiscoveredDevices { get; } = new();
    public bool IsSearching { get; private set; }
    public event EventHandler? DevicesUpdated;

    private CancellationTokenSource? _cts;

    public void StartSearching(Action<Action>? uiDispatcher = null, bool smbMode = false)
    {
        StopSearching();
        DiscoveredDevices.Clear();
        IsSearching = true;
        DevicesUpdated?.Invoke(this, EventArgs.Empty);

        _cts = new CancellationTokenSource();
        var token = _cts.Token;

        _ = Task.Run(() => smbMode
            ? SearchSmbLoopAsync(uiDispatcher, token)
            : SearchMdnsLoopAsync("_webdav._tcp.local", "webdav", uiDispatcher, token), token);
    }

    public void StopSearching()
    {
        IsSearching = false;
        try { _cts?.Cancel(); } catch { }
        try { _cts?.Dispose(); } catch { }
        _cts = null;
        DevicesUpdated?.Invoke(this, EventArgs.Empty);
    }

    private void PublishDevice(DiscoveredWebDavDevice device, ConcurrentDictionary<string, byte> seen, Action<Action>? uiDispatcher)
    {
        var key = $"{device.Kind}:{(!string.IsNullOrEmpty(device.IpAddress) ? device.IpAddress : device.HostName)}";
        if (!seen.TryAdd(key, 0)) return;

        void AddDevice()
        {
            DiscoveredDevices.Add(device);
            DevicesUpdated?.Invoke(this, EventArgs.Empty);
        }

        if (uiDispatcher != null) uiDispatcher(AddDevice);
        else AddDevice();
    }

    private async Task SearchMdnsLoopAsync(string serviceName, string kind, Action<Action>? uiDispatcher, CancellationToken ct)
    {
        var seen = new ConcurrentDictionary<string, byte>(StringComparer.OrdinalIgnoreCase);
        try
        {
            await ProbeMdnsAsync(serviceName, kind, seen, uiDispatcher, ct).ConfigureAwait(false);
        }
        finally
        {
            CompleteSearch(uiDispatcher);
        }
    }

    private async Task SearchSmbLoopAsync(Action<Action>? uiDispatcher, CancellationToken ct)
    {
        var seen = new ConcurrentDictionary<string, byte>(StringComparer.OrdinalIgnoreCase);
        try
        {
            await Task.WhenAll(
                ProbeMdnsAsync("_smb._tcp.local", "smb", seen, uiDispatcher, ct),
                ProbeWSDiscoveryAsync(seen, uiDispatcher, ct),
                ScanSmbSubnetAsync(seen, uiDispatcher, ct)
            ).ConfigureAwait(false);
        }
        catch
        {
            // Ignore cancellation or transient network probe errors.
        }
        finally
        {
            CompleteSearch(uiDispatcher);
        }
    }

    private void CompleteSearch(Action<Action>? uiDispatcher)
    {
        void Finish()
        {
            IsSearching = false;
            DevicesUpdated?.Invoke(this, EventArgs.Empty);
        }

        if (uiDispatcher != null) uiDispatcher(Finish);
        else Finish();
    }

    private async Task ProbeMdnsAsync(string serviceName, string kind, ConcurrentDictionary<string, byte> seen, Action<Action>? uiDispatcher, CancellationToken ct)
    {
        try
        {
            using var udp = new UdpClient(AddressFamily.InterNetwork);
            udp.Client.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
            udp.Client.Bind(new IPEndPoint(IPAddress.Any, 0));

            var multicastEndpoint = new IPEndPoint(IPAddress.Parse("224.0.0.251"), 5353);
            var queryPacket = BuildMdnsPtrQuery(serviceName);
            await udp.SendAsync(queryPacket, queryPacket.Length, multicastEndpoint).ConfigureAwait(false);

            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeoutCts.CancelAfter(TimeSpan.FromSeconds(3.5));

            while (!timeoutCts.IsCancellationRequested)
            {
                var result = await udp.ReceiveAsync(timeoutCts.Token).ConfigureAwait(false);
                var device = kind == "smb"
                    ? TryParseSmbMdnsResponse(result.Buffer, result.RemoteEndPoint.Address)
                    : TryParseMdnsResponse(result.Buffer, result.RemoteEndPoint.Address);
                if (device != null)
                {
                    if (kind == "smb" && device.Name == device.IpAddress && !string.IsNullOrEmpty(device.IpAddress))
                    {
                        var resolvedName = await ResolveWindowsHostNameAsync(device.IpAddress, timeoutCts.Token).ConfigureAwait(false);
                        device = new DiscoveredWebDavDevice
                        {
                            Id = device.Id,
                            Name = resolvedName,
                            HostName = device.HostName,
                            IpAddress = device.IpAddress,
                            Port = device.Port,
                            Kind = device.Kind
                        };
                    }
                    PublishDevice(device, seen, uiDispatcher);
                }
            }
        }
        catch { }
    }

    private async Task ProbeWSDiscoveryAsync(ConcurrentDictionary<string, byte> seen, Action<Action>? uiDispatcher, CancellationToken ct)
    {
        try
        {
            using var udp = new UdpClient(AddressFamily.InterNetwork);
            udp.Client.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
            udp.Client.Bind(new IPEndPoint(IPAddress.Any, 0));

            var multicastEndpoint = new IPEndPoint(IPAddress.Parse("239.255.255.250"), 3702);
            var probeXml = $@"<?xml version=""1.0"" encoding=""utf-8""?>
<soap:Envelope xmlns:soap=""http://www.w3.org/2003/05/soap-envelope"" xmlns:wsa=""http://schemas.xmlsoap.org/ws/2004/08/addressing"" xmlns:wsd=""http://schemas.xmlsoap.org/ws/2005/04/discovery"" xmlns:wsdp=""http://schemas.xmlsoap.org/ws/2006/02/devprof"">
  <soap:Header>
    <wsa:To>urn:schemas-xmlsoap-org:ws:2005:04:discovery</wsa:To>
    <wsa:Action>http://schemas.xmlsoap.org/ws/2005/04/discovery/Probe</wsa:Action>
    <wsa:MessageID>urn:uuid:{Guid.NewGuid():D}</wsa:MessageID>
  </soap:Header>
  <soap:Body>
    <wsd:Probe><wsd:Types>wsdp:Device</wsd:Types></wsd:Probe>
  </soap:Body>
</soap:Envelope>";
            var payload = Encoding.UTF8.GetBytes(probeXml);
            await udp.SendAsync(payload, payload.Length, multicastEndpoint).ConfigureAwait(false);

            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeoutCts.CancelAfter(TimeSpan.FromSeconds(2.5));

            while (!timeoutCts.IsCancellationRequested)
            {
                var result = await udp.ReceiveAsync(timeoutCts.Token).ConfigureAwait(false);
                var ip = result.RemoteEndPoint.Address;
                if (IPAddress.IsLoopback(ip)) continue;
                var ipStr = ip.ToString();
                if (!await IsTcpPortOpenAsync(ipStr, 445, 300, ct).ConfigureAwait(false)) continue;
                var hostName = await ResolveWindowsHostNameAsync(ipStr, ct).ConfigureAwait(false);
                PublishDevice(new DiscoveredWebDavDevice
                {
                    Id = $"smb:{ipStr}",
                    Name = hostName,
                    HostName = ipStr,
                    IpAddress = ipStr,
                    Port = 445,
                    Kind = "smb"
                }, seen, uiDispatcher);
            }
        }
        catch { }
    }

    private async Task ScanSmbSubnetAsync(ConcurrentDictionary<string, byte> seen, Action<Action>? uiDispatcher, CancellationToken ct)
    {
        var localIps = GetActiveLocalIPv4Addresses();
        if (localIps.Count == 0) return;

        var primary = localIps[0];
        var parts = primary.Split('.');
        if (parts.Length != 4) return;
        var prefix = $"{parts[0]}.{parts[1]}.{parts[2]}.";
        var localSet = new HashSet<string>(localIps, StringComparer.OrdinalIgnoreCase);

        using var gate = new SemaphoreSlim(32, 32);
        var tasks = new List<Task>(254);

        for (int host = 1; host <= 254; host++)
        {
            if (ct.IsCancellationRequested) break;
            var ip = prefix + host;
            if (localSet.Contains(ip)) continue;

            tasks.Add(Task.Run(async () =>
            {
                await gate.WaitAsync(ct).ConfigureAwait(false);
                try
                {
                    if (ct.IsCancellationRequested) return;
                    if (await IsTcpPortOpenAsync(ip, 445, 280, ct).ConfigureAwait(false))
                    {
                        var hostName = await ResolveWindowsHostNameAsync(ip, ct).ConfigureAwait(false);
                        PublishDevice(new DiscoveredWebDavDevice
                        {
                            Id = $"smb:{ip}",
                            Name = hostName,
                            HostName = ip,
                            IpAddress = ip,
                            Port = 445,
                            Kind = "smb"
                        }, seen, uiDispatcher);
                    }
                }
                catch { }
                finally
                {
                    gate.Release();
                }
            }, ct));
        }

        await Task.WhenAll(tasks).ConfigureAwait(false);
    }

    private static List<string> GetActiveLocalIPv4Addresses()
    {
        var list = new List<string>();
        try
        {
            foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (ni.OperationalStatus != OperationalStatus.Up) continue;
                if (ni.NetworkInterfaceType is NetworkInterfaceType.Loopback or NetworkInterfaceType.Tunnel) continue;
                foreach (var ua in ni.GetIPProperties().UnicastAddresses)
                {
                    if (ua.Address.AddressFamily != AddressFamily.InterNetwork) continue;
                    var ip = ua.Address.ToString();
                    if (!ip.StartsWith("169.254.", StringComparison.Ordinal) && ip != "127.0.0.1")
                        list.Add(ip);
                }
            }
        }
        catch { }
        return list;
    }

    private static async Task<bool> IsTcpPortOpenAsync(string ip, int port, int timeoutMs, CancellationToken ct)
    {
        try
        {
            using var client = new TcpClient(AddressFamily.InterNetwork);
            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeoutCts.CancelAfter(timeoutMs);
            await client.ConnectAsync(ip, port, timeoutCts.Token).ConfigureAwait(false);
            return client.Connected;
        }
        catch
        {
            return false;
        }
    }

    private static async Task<string> ResolveWindowsHostNameAsync(string ip, CancellationToken ct)
    {
        var nbName = await QueryNetBiosNameAsync(ip, ct).ConfigureAwait(false);
        if (!string.IsNullOrWhiteSpace(nbName)) return nbName;
        try
        {
            var entry = await Dns.GetHostEntryAsync(ip).WaitAsync(TimeSpan.FromMilliseconds(350), ct).ConfigureAwait(false);
            if (!string.IsNullOrWhiteSpace(entry.HostName)) return entry.HostName;
        }
        catch { }
        return ip;
    }

    private static async Task<string?> QueryNetBiosNameAsync(string ip, CancellationToken ct)
    {
        try
        {
            using var udp = new UdpClient(AddressFamily.InterNetwork);
            var endpoint = new IPEndPoint(IPAddress.Parse(ip), 137);
            var query = new byte[50];
            query[0] = 0xAB; query[1] = 0xCD;
            query[5] = 0x01; // 1 question
            query[12] = 0x20; query[13] = 0x43; query[14] = 0x4B;
            for (int i = 15; i < 45; i++) query[i] = 0x41;
            query[47] = 0x21; // NBSTAT
            query[49] = 0x01; // IN

            await udp.SendAsync(query, query.Length, endpoint).ConfigureAwait(false);
            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
            timeoutCts.CancelAfter(250);
            var res = await udp.ReceiveAsync(timeoutCts.Token).ConfigureAwait(false);
            var buf = res.Buffer;
            if (buf.Length <= 57) return null;
            int count = buf[56];
            int offset = 57;
            for (int i = 0; i < count && offset + 18 <= buf.Length; i++)
            {
                var suffix = buf[offset + 15];
                var flags = (buf[offset + 16] << 8) | buf[offset + 17];
                bool isGroup = (flags & 0x8000) != 0;
                if (!isGroup && suffix is 0x20 or 0x00)
                {
                    var name = Encoding.ASCII.GetString(buf, offset, 15).Trim();
                    if (!string.IsNullOrEmpty(name)) return name;
                }
                offset += 18;
            }
        }
        catch { }
        return null;
    }

    internal static byte[] BuildMdnsPtrQuery(string serviceName)
    {
        var bytes = new List<byte>
        {
            0x00, 0x00, // Transaction ID
            0x00, 0x00, // Flags: standard query
            0x00, 0x01, // Questions: 1
            0x00, 0x00, // Answer RRs
            0x00, 0x00, // Authority RRs
            0x00, 0x00  // Additional RRs
        };

        foreach (var label in serviceName.Split('.', StringSplitOptions.RemoveEmptyEntries))
        {
            var labelBytes = Encoding.UTF8.GetBytes(label);
            bytes.Add((byte)labelBytes.Length);
            bytes.AddRange(labelBytes);
        }
        bytes.Add(0x00); // Root null label
        bytes.AddRange(new byte[] { 0x00, 0x0C }); // Type PTR (12)
        bytes.AddRange(new byte[] { 0x00, 0x01 }); // Class IN (1)
        return bytes.ToArray();
    }

    private static DiscoveredWebDavDevice? TryParseSmbMdnsResponse(byte[] buffer, IPAddress senderIp)
    {
        if (buffer == null || buffer.Length < 12) return null;
        int anCount = (buffer[6] << 8) | buffer[7];
        int arCount = (buffer[10] << 8) | buffer[11];
        if (anCount + arCount <= 0) return null;

        var ascii = Encoding.UTF8.GetString(buffer);
        if (!ascii.Contains("_smb", StringComparison.OrdinalIgnoreCase)) return null;

        var ipStr = senderIp.ToString();
        return new DiscoveredWebDavDevice
        {
            Id = $"smb:{ipStr}",
            Name = ipStr,
            HostName = ipStr,
            IpAddress = ipStr,
            Port = 445,
            Kind = "smb"
        };
    }

    internal static DiscoveredWebDavDevice? TryParseMdnsResponse(byte[] buffer, IPAddress senderIp)
    {
        if (buffer == null || buffer.Length < 12) return null;
        int anCount = (buffer[6] << 8) | buffer[7];
        int arCount = (buffer[10] << 8) | buffer[11];
        if (anCount + arCount <= 0) return null;

        var ascii = Encoding.UTF8.GetString(buffer);
        if (!ascii.Contains("_webdav", StringComparison.OrdinalIgnoreCase)) return null;

        int port = 80;
        string instanceName = $"WebDAV ({senderIp})";

        // Look for SRV record (Type 0x00 0x21, Class 0x00 0x01 or 0x80 0x01) to extract port
        for (int i = 12; i + 16 < buffer.Length; i++)
        {
            if (buffer[i] == 0x00 && buffer[i + 1] == 0x21 &&
                (buffer[i + 2] == 0x00 || buffer[i + 2] == 0x80) && buffer[i + 3] == 0x01)
            {
                int rdLength = (buffer[i + 8] << 8) | buffer[i + 9];
                if (rdLength >= 6 && i + 10 + 6 <= buffer.Length)
                {
                    int candidatePort = (buffer[i + 14] << 8) | buffer[i + 15];
                    if (candidatePort is > 0 and <= 65535)
                    {
                        port = candidatePort;
                        break;
                    }
                }
            }
        }

        return new DiscoveredWebDavDevice
        {
            Id = $"{senderIp}:{port}",
            Name = instanceName,
            HostName = senderIp.ToString(),
            IpAddress = senderIp.ToString(),
            Port = port,
            Kind = "webdav"
        };
    }

    public void Dispose() => StopSearching();
}
