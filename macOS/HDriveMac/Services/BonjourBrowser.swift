//
//  BonjourBrowser.swift
//  HDriveMac
//

import Foundation
import Darwin

public enum DiscoveryKind: String, Hashable {
    case webdav
    case smb
}

public struct DiscoveredDevice: Identifiable, Hashable {
    public let id: String
    public let name: String
    public let hostName: String
    public let port: Int
    public let addresses: [String]
    public let kind: DiscoveryKind

    public init(id: String, name: String, hostName: String, port: Int, addresses: [String], kind: DiscoveryKind = .webdav) {
        self.id = id
        self.name = name
        self.hostName = hostName
        self.port = port
        self.addresses = addresses
        self.kind = kind
    }

    public var connectionURL: String {
        let host = addresses.first ?? hostName
        if kind == .smb {
            return "smb://\(host)"
        }
        return "http://\(host):\(port)"
    }
}

public final class BonjourBrowser: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    public static let shared = BonjourBrowser()

    @Published public var discoveredDevices: [DiscoveredDevice] = []
    @Published public var isSearching: Bool = false

    private var browser: NetServiceBrowser?
    private var resolvingServices: [NetService] = []
    private var activeKind: DiscoveryKind = .webdav
    private var activeScanToken = UUID()
    private var activeProbesRemaining = 0

    private override init() {
        super.init()
    }

    public func startSearching(kind: DiscoveryKind = .webdav) {
        stopSearching()
        activeKind = kind
        let token = UUID()
        activeScanToken = token
        discoveredDevices.removeAll()
        resolvingServices.removeAll()

        browser = NetServiceBrowser()
        browser?.delegate = self
        let serviceType = (kind == .smb) ? "_smb._tcp." : "_webdav._tcp."
        browser?.searchForServices(ofType: serviceType, inDomain: "local.")
        isSearching = true

        if kind == .smb {
            activeProbesRemaining = 2
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.runWSDiscoveryProbe(token: token)
                self?.finishProbe(token: token)
            }
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.runSmbSubnetScan(token: token)
                self?.finishProbe(token: token)
            }
        } else {
            activeProbesRemaining = 0
        }
    }

    public func stopSearching() {
        activeScanToken = UUID()
        activeProbesRemaining = 0
        browser?.stop()
        browser = nil
        isSearching = false
    }

    private func finishProbe(token: UUID) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.activeScanToken == token else { return }
            self.activeProbesRemaining = max(0, self.activeProbesRemaining - 1)
            if self.activeProbesRemaining == 0 {
                self.isSearching = false
            }
        }
    }

    private func appendDiscoveredDevice(_ device: DiscoveredDevice, token: UUID) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.activeScanToken == token else { return }
            let hostKey = device.addresses.first ?? device.hostName
            if let idx = self.discoveredDevices.firstIndex(where: {
                $0.id == device.id || ($0.kind == device.kind && ($0.addresses.first ?? $0.hostName).caseInsensitiveCompare(hostKey) == .orderedSame)
            }) {
                // Prefer descriptive NetBIOS/Bonjour name over raw IP fallback.
                if self.discoveredDevices[idx].name == hostKey && device.name != hostKey {
                    self.discoveredDevices[idx] = device
                }
                return
            }
            self.discoveredDevices.append(device)
        }
    }

    // MARK: - NetServiceBrowserDelegate
    public func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        service.delegate = self
        resolvingServices.append(service)
        service.resolve(withTimeout: 5.0)
    }

    public func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        DispatchQueue.main.async {
            self.discoveredDevices.removeAll { $0.name == service.name }
        }
    }

    // MARK: - NetServiceDelegate
    public func netServiceDidResolveAddress(_ sender: NetService) {
        var ipAddresses: [String] = []

        if let addresses = sender.addresses {
            for data in addresses {
                data.withUnsafeBytes { ptr in
                    let sockaddrPtr = ptr.baseAddress?.assumingMemoryBound(to: sockaddr.self)
                    if let family = sockaddrPtr?.pointee.sa_family, family == UInt8(AF_INET) {
                        var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        getnameinfo(
                            sockaddrPtr,
                            socklen_t(data.count),
                            &hostname,
                            socklen_t(hostname.count),
                            nil,
                            0,
                            NI_NUMERICHOST
                        )
                        let ip = String(cString: hostname)
                        if !ip.isEmpty && ip != "127.0.0.1" {
                            ipAddresses.append(ip)
                        }
                    }
                }
            }
        }

        let token = activeScanToken
        let device = DiscoveredDevice(
            id: "\(activeKind.rawValue):\(sender.name)",
            name: sender.name,
            hostName: sender.hostName ?? "\(sender.name).local",
            port: sender.port,
            addresses: ipAddresses,
            kind: activeKind
        )
        appendDiscoveredDevice(device, token: token)
    }

    // MARK: - WS-Discovery (UDP 3702) for Windows 10/11 PCs
    private func runWSDiscoveryProbe(token: UUID) {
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
        while Date() < deadline && activeScanToken == token {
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
            // Confirm SMB port 445 is actually open before listing as an SMB host.
            guard isTcpPortOpen(ip: ip, port: 445, timeoutMs: 300) else { continue }
            let name = resolveNetBIOSName(ip: ip) ?? reverseDnsName(ip: ip) ?? ip
            appendDiscoveredDevice(
                DiscoveredDevice(id: "smb:\(ip)", name: name, hostName: ip, port: 445, addresses: [ip], kind: .smb),
                token: token
            )
        }
    }

    // MARK: - Local /24 Subnet TCP 445 + NetBIOS NBSTAT (UDP 137) Scan
    private func runSmbSubnetScan(token: UUID) {
        let localIPs = activeIPv4Addresses()
        guard let primary = localIPs.first else { return }
        let parts = primary.split(separator: ".")
        guard parts.count == 4 else { return }
        let prefix = "\(parts[0]).\(parts[1]).\(parts[2])."
        let localSet = Set(localIPs)

        let group = DispatchGroup()
        let limit = DispatchSemaphore(value: 32)

        for host in 1...254 {
            if activeScanToken != token { break }
            let ip = "\(prefix)\(host)"
            if localSet.contains(ip) { continue }
            limit.wait()
            group.enter()
            DispatchQueue.global(qos: .utility).async { [weak self] in
                defer {
                    limit.signal()
                    group.leave()
                }
                guard let self = self, self.activeScanToken == token else { return }
                if self.isTcpPortOpen(ip: ip, port: 445, timeoutMs: 280) {
                    let name = self.resolveNetBIOSName(ip: ip) ?? self.reverseDnsName(ip: ip) ?? ip
                    self.appendDiscoveredDevice(
                        DiscoveredDevice(id: "smb:\(ip)", name: name, hostName: ip, port: 445, addresses: [ip], kind: .smb),
                        token: token
                    )
                }
            }
        }
        group.wait()
    }

    private func activeIPv4Addresses() -> [String] {
        var result: [String] = []
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return result }
        defer { freeifaddrs(first) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING)
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let sa = current.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if !ip.hasPrefix("169.254.") && ip != "127.0.0.1" {
                        result.append(ip)
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return result
    }

    private func isTcpPortOpen(ip: String, port: UInt16, timeoutMs: Int32) -> Bool {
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

    private func resolveNetBIOSName(ip: String) -> String? {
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

        // NetBIOS Node Status (NBSTAT) request for wildcard '*'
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

    private func reverseDnsName(ip: String) -> String? {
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
