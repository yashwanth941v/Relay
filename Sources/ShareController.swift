import Foundation
import Observation

/// How the link should behave when nothing explicit is overriding it.
enum SharingMode: String, Sendable {
    /// Share with whatever phone appears.
    case automatic
    /// Stay down until the user presses Connect for this session.
    case onDemand
}

/// A one-shot user decision that outranks the mode until it is cleared.
enum ShareOverride: String, Sendable {
    case none
    case on
    case off
}

/// Everything the panel needs to draw itself.
struct ShareState: Sendable {
    var link: LinkSnapshot = .empty
    var mode: SharingMode = .automatic
    var override: ShareOverride = .none
    var trafficFlowing: Bool = false

    enum Phase: Sendable {
        case noPhone
        case notSharing
        case connecting
        case connected
    }

    /// True when the user has deliberately stopped sharing.
    var manuallyOff: Bool { override == .off }

    var phase: Phase {
        guard link.interface != nil else { return .noPhone }
        if override == .off { return .notSharing }
        if override == .none && mode == .onDemand { return .notSharing }
        guard link.provisioned else { return .connecting }
        return .connected
    }
}

/// Owns the shared state directory and the sampling loop.
///
/// The app never runs as root. It publishes *desired state* (a mode and an
/// optional override) plus a session PID; the LaunchDaemon reconciles the
/// kernel to match. Because desired state is persistent rather than a
/// transient "please do it now" marker, there is no cleanup step that could
/// accidentally re-trigger a connection.
@Observable
@MainActor
final class ShareController {
    private(set) var state = ShareState()

    private var lastSnapshot = LinkSnapshot.empty
    private var sampler: Task<Void, Never>?

    private let directory = URL(fileURLWithPath: "/usr/local/var/hostelshare", isDirectory: true)
    private var stateURL: URL { directory.appendingPathComponent("state.json") }
    private var sessionURL: URL { directory.appendingPathComponent("session") }

    init() {
        let saved = readPersisted()
        state.mode = saved.mode
        state.override = saved.override
        state.link = StatusReader.read()
        lastSnapshot = state.link
    }

    // MARK: - Session lifetime

    /// Declares this process as the owner of the share. The daemon tears the
    /// link down as soon as this PID is no longer alive, so quitting the app
    /// always turns sharing off.
    func beginSession() {
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        try? Data(pid.utf8).write(to: sessionURL, options: .atomic)

        // Retained while the app lives; removes the file on quit.
        sessionHeartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard let url = self?.sessionURL else { return }
                if !FileManager.default.fileExists(atPath: url.path) {
                    try? Data(pid.utf8).write(to: url, options: .atomic)
                }
            }
        }
    }

    /// Called on quit: remove the session then force a reconcile so the link
    /// goes down immediately rather than on the next event.
    func endSession() {
        sessionHeartbeat?.cancel()
        sessionHeartbeat = nil
        try? FileManager.default.removeItem(at: sessionURL)

        // A write to the watched directory wakes the daemon, which will find
        // the session gone and tear everything down.
        writeState()
    }

    private var sessionHeartbeat: Task<Void, Never>?

    func startSampling() {
        guard sampler == nil else { return }
        sampler = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                let probeDevices = tick % 3 == 0
                await self?.sample(probeDevices: probeDevices)
                tick &+= 1
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stopSampling() {
        sampler?.cancel()
        sampler = nil
    }

    func refresh() {
        Task { await sample(probeDevices: true) }
    }

    /// Interface state is cheap (`getifaddrs`) and read every second. The device
    /// probe blocks for up to ~120ms, so it runs off the main actor every third
    /// tick - enough to notice a phone being unplugged without costing a frame.
    private func sample(probeDevices: Bool) async {
        let current = StatusReader.readInterfaceOnly()
        var devices = state.link.devices

        if probeDevices && current.provisioned {
            devices = await Task.detached(priority: .utility) {
                StatusReader.liveDevices()
            }.value
        } else if !current.provisioned {
            devices = []
        }

        var snapshot = current
        snapshot.devices = devices

        let countersSane = snapshot.rxBytes >= lastSnapshot.rxBytes
            && snapshot.txBytes >= lastSnapshot.txBytes
        let moved = countersSane
            && (snapshot.rxBytes - lastSnapshot.rxBytes)
             + (snapshot.txBytes - lastSnapshot.txBytes) > 0

        state.link = snapshot
        state.trafficFlowing = snapshot.provisioned && moved
        lastSnapshot = snapshot
    }

    // MARK: - User intents

    /// Bring the link up now and keep it up for this session.
    func connect() {
        state.override = .on
        writeState()
    }

    /// Drop the link and keep it down until the user asks again. Persisted, so
    /// nothing reconnects behind the user's back — including across relaunches.
    func disconnect() {
        state.override = .off
        writeState()
    }

    /// A relaunch is a fresh intent: clear a previous "off" so opening the app
    /// does not leave it silently doing nothing. An "on" grant is also cleared
    /// so a one-off manual connect does not silently persist forever.
    func resumeIfDisconnected() {
        guard state.override != .none else { return }
        state.override = .none
        writeState()
    }

    func setMode(_ mode: SharingMode) {
        guard mode != state.mode else { return }
        state.mode = mode
        // Changing mode clears a manual override: the new mode takes effect now.
        state.override = .none
        writeState()
    }

    // MARK: - Persistence

    private func writeState() {
        let json = #"{"mode":"\#(state.mode.rawValue)","override":"\#(state.override.rawValue)"}"#
        try? Data(json.utf8).write(to: stateURL, options: .atomic)
    }

    private func readPersisted() -> (mode: SharingMode, override: ShareOverride) {
        guard let data = try? Data(contentsOf: stateURL),
              let text = String(data: data, encoding: .utf8) else {
            return (.automatic, .none)
        }
        let mode: SharingMode = text.contains("\"onDemand\"") ? .onDemand : .automatic
        var override = ShareOverride.none
        if text.contains("\"override\":\"on\"") { override = .on }
        if text.contains("\"override\":\"off\"") { override = .off }
        return (mode, override)
    }
}
