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

    /// The daemon's own verdict on whether forwarded traffic actually works.
    /// Defaults to `unknown` so the panel never claims success before it is
    /// proven, and never claims failure before it has evidence.
    var pathHealth: PathHealth = .unknown

    /// What the daemon last managed to prove about the phone's path.
    ///
    /// Three states, not a Bool, because "no evidence" is not the same as
    /// "evidence of failure". Collapsing them made the panel cry wolf whenever
    /// the beacon was merely unreadable or not written yet, which teaches the
    /// user to ignore a warning that is supposed to be trustworthy.
    enum PathHealth: Sendable, Equatable {
        /// The daemon put a packet through the phone's path recently.
        case verified
        /// The daemon tried and could not get out. Actionable.
        case failed
        /// Deliberately idle: the Mac's uplink is this same phone's hotspot, so
        /// relaying would send traffic back through the phone it came from.
        /// Nothing is broken, so this must not read as a fault.
        case loop
        /// No fresh verdict: daemon mid-run, just plugged in, sharing off.
        case unknown
    }

    /// Throughput attributable to the phone, in bytes per second.
    ///
    /// Direction is from the phone's point of view: `downPerSecond` is data the
    /// phone received (which the Mac transmitted on `en6`), `upPerSecond` is
    /// data the phone sent (which the Mac received).
    var downPerSecond: Double = 0
    var upPerSecond: Double = 0

    /// Smoothed values, so a one-second dip does not make the number flicker.
    var smoothedDownPerSecond: Double = 0
    var smoothedUpPerSecond: Double = 0

    enum Phase: Sendable {
        case noPhone
        case notSharing
        case connecting
        /// Provisioned, and the daemon has proven the phone can reach the
        /// internet through this Mac.
        case connected
        /// Provisioned, but the daemon's own probe says traffic is not getting
        /// out. The link is up and the phone has an address; the internet is
        /// not actually working.
        case degraded
        /// Standing down on purpose: the Mac's own connection is this same
        /// phone's hotspot, so relaying would send traffic back through the
        /// phone it came from. Nothing is wrong - the relay is just pointless.
        case loop
    }

    /// Whether the app is currently trying to keep the link up, whether or not
    /// a phone has appeared yet. Matches the daemon's own decision, and drives
    /// the single control's wording.
    var linkWanted: Bool {
        switch override {
        case .on: true
        case .off: false
        case .none: mode == .automatic
        }
    }

    /// Automatic mode, held down by the user. Distinct from On demand's idle
    /// state: the mode still wants the link, the user does not.
    var isPaused: Bool { mode == .automatic && !linkWanted }

    var phase: Phase {
        guard link.interface != nil else { return .noPhone }
        // An explicit Pause/Disconnect wins the label: the user asked for this.
        if override == .off { return .notSharing }

        // A recognised loop only governs while the user is NOT forcing it.
        //
        // The daemon writes "loop" when it stands down, but after pressing
        // Force Connect it keeps that old value until its next run rewrites the
        // beacon. Reading it unguarded made the panel flash "Not needed right
        // now" for a moment before settling on "Sharing internet".
        let health: ShareState.PathHealth =
            (pathHealth == .loop && override == .on) ? .unknown : pathHealth

        if health == .loop { return .loop }

        if override == .none && mode == .onDemand { return .notSharing }
        guard link.provisioned else { return .connecting }
        // Provisioned is necessary but not sufficient: the address can be in
        // place while NAT translates nothing. Only report success when the
        // daemon has actually put a packet through; only report failure when it
        // has actually tried and failed. An absent beacon is not evidence.
        switch health {
        case .verified: return .connected
        case .failed: return .degraded
        // Masked to .unknown above whenever we are forcing, so this is only
        // reachable if a future caller forgets to. Kept explicit so adding a
        // health case fails to compile rather than falling through silently.
        case .loop: return .loop
        case .unknown: return .connecting
        }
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

    /// Whether the status item belongs in the menu bar right now. Owned here
    /// rather than in the view so the sampler, the mode picker and reopening
    /// the app all agree on a single answer.
    private(set) var isIconVisible = true

    /// Opt-in, persisted across launches: with nothing plugged in, remove the
    /// icon instead of leaving an idle glyph sitting in the menu bar.
    private(set) var hideIconWhenNoPhone = false

    /// Long enough that unplugging for a moment — to swap cables, say — does
    /// not make the icon flicker out and back.
    private static let hideDelay: Duration = .seconds(60)
    private static let hideKey = "hideIconWhenNoPhone"

    /// When the current run of "nothing attached" began, in Automatic mode with
    /// hiding enabled. Nil means the countdown is not running.
    private var idleSince: ContinuousClock.Instant?

    /// True while the panel is on screen. Opening the panel is using the app,
    /// so the icon must stay put and the countdown must not run.
    private var isPanelOpen = false

    private var lastSnapshot = LinkSnapshot.empty
    private var lastSampleTime: ContinuousClock.Instant?
    private var sampler: Task<Void, Never>?

    private let directory = URL(fileURLWithPath: "/usr/local/var/relay", isDirectory: true)
    private var stateURL: URL { directory.appendingPathComponent("state.json") }
    private var sessionURL: URL { directory.appendingPathComponent("session") }
    private var healthURL: URL { directory.appendingPathComponent("health") }

    init() {
        let saved = readPersisted()
        state.mode = saved.mode
        state.override = saved.override
        state.link = StatusReader.read()
        lastSnapshot = state.link
        hideIconWhenNoPhone = UserDefaults.standard.bool(forKey: Self.hideKey)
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
                guard let self else { return }
                let probeDevices = tick % 3 == 0
                await self.sample(probeDevices: probeDevices)
                tick &+= 1
                // One second only while there is a link to describe; with
                // nothing attached the screen cannot change between ticks, so
                // doing half the work costs nothing the user can see.
                try? await Task.sleep(for: self.sampleInterval)
            }
        }
    }

    /// A phone that is plugged in still shows up within two seconds: the
    /// interface read is what notices it, and the daemon is nudged on the same
    /// tick.
    private var sampleInterval: Duration {
        state.link.interface != nil ? .seconds(1) : .seconds(2)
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

        // Rates come from the delta between samples, divided by the real
        // elapsed time rather than the nominal one-second tick.
        let now = ContinuousClock.now
        let elapsed = lastSampleTime.map { now - $0 } ?? .zero

        let countersSane = snapshot.rxBytes >= lastSnapshot.rxBytes
            && snapshot.txBytes >= lastSnapshot.txBytes
            && snapshot.interface == lastSnapshot.interface
        let seconds = Double(elapsed.components.seconds)
            + Double(elapsed.components.attoseconds) / 1e18

        if !countersSane || !snapshot.provisioned {
            // A replug renames the interface and resets its counters, so the
            // previous totals are meaningless; drop the rates rather than
            // reporting a spike from a bogus delta.
            set(\.downPerSecond, 0)
            set(\.upPerSecond, 0)
            set(\.smoothedDownPerSecond, 0)
            set(\.smoothedUpPerSecond, 0)
        } else if seconds > 0.2 {
            let receivedByMac = Double(snapshot.rxBytes - lastSnapshot.rxBytes)
            let sentByMac = Double(snapshot.txBytes - lastSnapshot.txBytes)

            // The phone's upload is what the Mac receives; its download is what
            // the Mac sends. ifi_ibytes/ifi_obytes are named from the Mac's
            // side, so this assignment is the direction swap.
            let up = receivedByMac / seconds
            let down = sentByMac / seconds

            set(\.upPerSecond, up)
            set(\.downPerSecond, down)

            // Light exponential smoothing: responsive, but readable.
            let alpha = 0.4
            let smoothedDown = state.smoothedDownPerSecond
                + (down - state.smoothedDownPerSecond) * alpha
            let smoothedUp = state.smoothedUpPerSecond
                + (up - state.smoothedUpPerSecond) * alpha
            set(\.smoothedDownPerSecond, smoothedDown)
            set(\.smoothedUpPerSecond, smoothedUp)
        }

        let moved = state.smoothedDownPerSecond + state.smoothedUpPerSecond > 0

        let interfaceChanged = snapshot.interface != lastSnapshot.interface

        set(\.link, snapshot)
        set(\.trafficFlowing, snapshot.provisioned && moved)

        // The beacon only matters while a link exists: with no interface the
        // phase is .noPhone regardless, so there is no file to read and no
        // stale verdict worth keeping.
        if snapshot.interface != nil {
            set(\.pathHealth, Self.readHealth(from: healthURL))
        } else {
            set(\.pathHealth, .unknown)
        }
        lastSnapshot = snapshot
        lastSampleTime = now

        updateIconVisibility(hasPhone: snapshot.interface != nil)

        // Launchd wakes the daemon for writes into the state directory, plus a
        // 30-second watchdog. Plugging a phone in touches no files, so without
        // this the link could sit down for up to 30s waiting for the watchdog -
        // which is why pressing Pause/Resume felt faster: that writes a file.
        // Nudging on an interface change makes plugging in immediate.
        if interfaceChanged {
            nudgeDaemon()
        }
    }

    /// Assign only when the value actually changes. Observation notifies on
    /// every write, even an identical one, and each notification redraws the
    /// status item - which is most of this app's idle CPU.
    private func set<Value: Equatable>(
        _ keyPath: WritableKeyPath<ShareState, Value>,
        _ value: Value
    ) {
        guard state[keyPath: keyPath] != value else { return }
        state[keyPath: keyPath] = value
    }

    /// Touch a file in the watched directory to wake the LaunchDaemon now.
    /// Deliberately not `state.json`: this is a notification, not a change of
    /// intent, and rewriting intent here could race with a button press.
    private func nudgeDaemon() {
        let nonce = String(Int(Date().timeIntervalSince1970 * 1000))
        try? Data(nonce.utf8)
            .write(to: directory.appendingPathComponent("nudge"), options: .atomic)
    }

    // MARK: - Menu bar visibility

    /// The icon comes back the instant a phone appears, and stays put while the
    /// app is in On demand mode: that mode exists to be pressed, so its icon
    /// has to stay reachable even while nothing is attached. An open panel
    /// counts as use too, so the icon cannot vanish underneath the user.
    ///
    /// `hasPhone` is interface presence, not traffic. A plugged-in phone that
    /// is merely charging still counts as in use — hiding then would take the
    /// icon away exactly when the user might open it to check.
    private func updateIconVisibility(hasPhone: Bool) {
        let countingDown = hideIconWhenNoPhone
            && state.mode == .automatic
            && !hasPhone
            && !isPanelOpen

        guard countingDown else {
            idleSince = nil
            if !isIconVisible { isIconVisible = true }
            return
        }

        guard let started = idleSince else {
            // First quiet sample: start the minute, keep the icon for now.
            idleSince = ContinuousClock.now
            return
        }

        if isIconVisible, ContinuousClock.now - started >= Self.hideDelay {
            isIconVisible = false
        }
    }

    /// The panel appearing is the user actively using the app. Never take the
    /// icon away while the thing it opens is on screen.
    func panelOpened() {
        isPanelOpen = true
        idleSince = nil
        if !isIconVisible { isIconVisible = true }
    }

    /// The countdown starts when the panel closes, not while it is in use.
    func panelClosed() {
        isPanelOpen = false
        idleSince = .now
    }

    /// Reopening the app is an explicit "I want it back", so the icon returns
    /// even if it was hidden a second ago, and the one-minute countdown starts
    /// over rather than hiding it again on the next sample.
    func revealIcon() {
        idleSince = .now
        isIconVisible = true
    }

    func setHideIconWhenNoPhone(_ enabled: Bool) {
        guard enabled != hideIconWhenNoPhone else { return }
        hideIconWhenNoPhone = enabled
        UserDefaults.standard.set(enabled, forKey: Self.hideKey)
        updateIconVisibility(hasPhone: state.link.interface != nil)
    }

    /// The daemon writes "1 <epoch>" once it has proven a packet can traverse
    /// the phone's path, and "0 <epoch>" when it tried and failed.
    ///
    /// Split on any whitespace rather than on spaces alone. The daemon ends the
    /// file with a newline, and `split(separator: " ")` keeps it attached, so
    /// `Double("1795724637\n")` is nil - that guard failed on every single read
    /// and the panel reported "not routing" permanently while the phone was
    /// fine. A false negative is still a wrong answer, and it trains the user to
    /// ignore the indicator.
    ///
    /// A missing or old file yields `unknown`, never `failed`: not having a
    /// verdict is not a verdict.
    private static func readHealth(from url: URL) -> ShareState.PathHealth {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return .unknown }
        let parts = text.split(whereSeparator: \.isWhitespace)
        guard parts.count >= 2, let epoch = Double(parts[1]) else { return .unknown }
        // The daemon runs every 30s; allow generous slack for a busy machine.
        guard Date().timeIntervalSince1970 - epoch < 120 else { return .unknown }
        switch parts[0] {
        case "1": return .verified
        case "0": return .failed
        case "loop": return .loop
        default: return .unknown
        }
    }

    // MARK: - User intents

    /// The single primary control, in whatever direction the current mode
    /// implies.
    ///
    /// Resuming deliberately clears the override instead of latching "on": in
    /// Automatic that hands control back to the mode, so the link comes up on
    /// its own when a phone appears rather than needing another press. On
    /// demand is the one mode where "on" must latch, since nothing else would
    /// ever start the link.
    func toggleSharing() {
        switch state.mode {
        case .automatic: state.override = state.linkWanted ? .off : .none
        case .onDemand: state.override = state.linkWanted ? .none : .on
        }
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
        // Switching to On demand must put the icon back at once, not on the
        // next one-second sample.
        updateIconVisibility(hasPhone: state.link.interface != nil)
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
