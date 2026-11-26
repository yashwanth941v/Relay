import Foundation

/// A device that currently holds a DHCP lease on the share subnet.
struct LeasedDevice: Sendable, Equatable, Identifiable {
    var name: String
    var ip: String
    var id: String { ip }
}

/// A point-in-time reading of the USB share link.
///
/// A value type on purpose: the view layer only sees immutable snapshots, so
/// the sampler and the UI never share mutable state.
struct LinkSnapshot: Sendable, Equatable {
    var interface: String?
    var provisioned: Bool
    var rxBytes: UInt64
    var txBytes: UInt64
    var devices: [LeasedDevice]

    static let empty = LinkSnapshot(
        interface: nil, provisioned: false,
        rxBytes: 0, txBytes: 0, devices: []
    )

    var primaryDevice: LeasedDevice? { devices.first }
}

/// Reads interface state from the kernel, and lease state from bootpd.
///
/// `getifaddrs` replaces shelling out to `ifconfig`: microseconds, no
/// privileges, no subprocess per sample. ARP cannot help here because the NCM
/// link never populates it.
///
/// `dhcpd_leases` is world-readable and gives the device names, but it is a
/// *lease history*: a phone that unplugged keeps an unexpired lease for up to
/// `lease_max` (24h here), so the file alone lists phones that are long gone.
/// Each leased address is therefore probed for liveness before being reported.
nonisolated enum StatusReader {
    static let gateway = "192.168.2.1"
    static let subnetPrefix = "192.168.2."

    /// iOS lockdownd. Any reply - open port or refusal - proves the host is up.
    private static let probePort: UInt16 = 62078

    private static let exactSkip: Set<String> = [
        "lo0", "gif0", "stf0", "en0", "en1", "en2", "en3", "en4",
        "bridge0", "ap1", "awdl0", "llw0", "nan0"
    ]
    private static let prefixSkip = ["anpi", "utun", "anri"]

    private static func isSkipped(_ name: String) -> Bool {
        if exactSkip.contains(name) { return true }
        return prefixSkip.contains { name.hasPrefix($0) }
    }

    static func read() -> LinkSnapshot {
        var snapshot = readInterface()
        // Only probe when the link is actually up: an unreachable subnet just
        // burns a timeout per lease.
        if snapshot.provisioned {
            snapshot.devices = liveDevices()
        }
        return snapshot
    }

    /// Cheap read with no device probing - safe to call every second.
    static func readInterfaceOnly() -> LinkSnapshot {
        readInterface()
    }

    /// Devices confirmed reachable right now. Blocks for up to ~120ms, so call
    /// it off the main actor.
    static func liveDevices() -> [LeasedDevice] {
        readLiveDevices()
    }

    private static func readInterface() -> LinkSnapshot {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return .empty }
        defer { freeifaddrs(head) }

        var snapshot = LinkSnapshot.empty
        var cursor: UnsafeMutablePointer<ifaddrs>? = first

        while let entry = cursor {
            let ifa = entry.pointee
            cursor = ifa.ifa_next

            let name = String(cString: ifa.ifa_name)
            if isSkipped(name) { continue }

            let flags = Int32(bitPattern: ifa.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_RUNNING) != 0 else { continue }

            if snapshot.interface == nil {
                snapshot.interface = name
            }
            guard snapshot.interface == name else { continue }

            if let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let result = getnameinfo(
                    addr, socklen_t(addr.pointee.sa_len),
                    &host, socklen_t(host.count),
                    nil, 0, NI_NUMERICHOST
                )
                if result == 0, String(cString: host) == gateway {
                    snapshot.provisioned = true
                }
            }

            if let data = ifa.ifa_data {
                let stats = data.assumingMemoryBound(to: if_data.self).pointee
                snapshot.rxBytes = UInt64(stats.ifi_ibytes)
                snapshot.txBytes = UInt64(stats.ifi_obytes)
            }
        }

        return snapshot
    }

    /// Parses bootpd's lease database. The format is a sequence of brace
    /// blocks with `key=value` lines - close enough to a plist to be tempting,
    /// but not one, so it is parsed directly.
    private static func readLeases() -> [LeasedDevice] {
        guard let data = FileManager.default.contents(atPath: "/var/db/dhcpd_leases"),
              let text = String(data: data, encoding: .utf8) else {
            return []
        }

        var devices: [LeasedDevice] = []
        var currentName: String?
        var currentIP: String?

        func flush() {
            if let ip = currentIP, ip.hasPrefix(subnetPrefix) {
                devices.append(LeasedDevice(name: currentName ?? "iPhone", ip: ip))
            }
            currentName = nil
            currentIP = nil
        }

        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "{" {
                flush()
            } else if trimmed == "}" {
                flush()
            } else if let range = trimmed.range(of: "=") {
                let key = String(trimmed[trimmed.startIndex..<range.lowerBound])
                let value = String(trimmed[range.upperBound...])
                switch key {
                case "name": currentName = value
                case "ip_address": currentIP = value
                default: break
                }
            }
        }
        flush()

        // Stable order so the UI does not reshuffle between samples.
        return devices.sorted { $0.ip < $1.ip }
    }

    /// Leases filtered to addresses that actually answer. Probed in parallel so
    /// the whole check costs about one timeout rather than N of them.
    ///
    /// The DHCP hostname is not a display name: iOS sends a sanitised,
    /// 16-character hostname with spaces and punctuation stripped, so
    /// "Alex's iPhone" arrives as "AlexsiPhone". Bluetooth keeps the real name,
    /// but it lists every paired device rather than the connected one, so a name
    /// is only borrowed when it actually corresponds to this lease.
    private static func readLiveDevices() -> [LeasedDevice] {
        let leased = readLeases()
        guard !leased.isEmpty else { return [] }

        var alive = [Bool](repeating: false, count: leased.count)
        let lock = NSLock()

        DispatchQueue.concurrentPerform(iterations: leased.count) { index in
            let reachable = isReachable(leased[index].ip, timeoutMs: 120)
            lock.lock()
            alive[index] = reachable
            lock.unlock()
        }

        let live = zip(leased, alive).filter { $0.1 }.map { $0.0 }
        guard !live.isEmpty else { return [] }

        let pairedNames = pairedIPhoneNames()
        return live.map { device in
            var copy = device
            if let better = pairedNames.first(where: { corresponds($0, toLease: device.name) }) {
                copy.name = better
            }
            return copy
        }
    }

    /// True when a Bluetooth name plausibly describes the same device as this
    /// DHCP hostname.
    ///
    /// The DHCP name is the device name with spaces and punctuation removed and
    /// truncated to 16 characters, so it survives as a subsequence of the real
    /// name: "Yashwanth's iPhone 17" -> "yashwaniphone17".
    ///
    /// Without this check the lookup returned whichever iPhone Bluetooth listed
    /// first, which mislabelled a different phone with the wrong person's name.
    private static func corresponds(_ bluetoothName: String, toLease leaseName: String) -> Bool {
        let short = normalized(leaseName)
        let long = normalized(bluetoothName)
        guard !short.isEmpty, !long.isEmpty else { return false }

        var cursor = long.startIndex
        for character in short {
            guard let found = long[cursor...].firstIndex(of: character) else { return false }
            cursor = long.index(after: found)
        }
        return true
    }

    private static func normalized(_ value: String) -> String {
        String(value.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// The real names of every iPhone Bluetooth knows about, which preserve
    /// spacing and punctuation. Returns all of them, not just the first, because
    /// Bluetooth lists paired devices rather than the one currently connected -
    /// the caller matches each name against the actual lease.
    private static func pairedIPhoneNames() -> [String] {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        task.arguments = ["SPBluetoothDataType"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice

        do {
            try task.run()
        } catch {
            return []
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()

        guard let text = String(data: data, encoding: .utf8) else { return [] }

        // Device names are indented and end with ':'; the following line is
        // their "Address:" entry.
        var names: [String] = []
        for rawLine in text.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasSuffix(":"), line.contains("iPhone") else { continue }
            // Drop the trailing colon; keep apostrophes and spacing intact.
            let name = String(line.dropLast()).trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { names.append(name) }
        }
        return names
    }

    /// Non-blocking connect. An open port or a refusal both mean the host
    /// answered; only silence means it is gone.
    private static func isReachable(_ host: String, timeoutMs: Int32) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(probePort.bigEndian)
        inet_pton(AF_INET, host, &addr.sin_addr)

        let result = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result == 0 { return true }
        if errno == ECONNREFUSED { return true }
        guard errno == EINPROGRESS else { return false }

        var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&descriptor, 1, timeoutMs) > 0 else { return false }

        var error: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length)
        return error == 0 || error == ECONNREFUSED
    }
}
