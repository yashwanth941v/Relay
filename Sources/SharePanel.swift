import SwiftUI

/// The status item. Symbol choice is the primary signal: a glance should
/// answer "is my iPhone online?" without opening the panel.
///
/// Only two symbols are ever used - `network` and `network.slash` - and both
/// measure exactly 19pt wide, so the status item width can never change and
/// neighbouring menu bar items never get shoved sideways.
///
/// No animation here on purpose: a MenuBarExtra label is rendered as a single
/// static image, so neither `withAnimation`, `.contentTransition(.symbolEffect)`
/// nor `.symbolEffect(.breathe)` has any visible effect (all three were tried
/// and produced no change on screen). The slash toggles in one step.
struct MenuBarLabel: View {
    let state: ShareState

    /// Wider than both symbols at this size (~21pt) so neither is clipped, and
    /// identical for every state so the status item width is constant.
    private static let slotWidth: CGFloat = 24

    /// A touch larger and heavier than the default symbol rendering, which read
    /// as too faint against the menu bar. Semibold rather than bold: at 17pt the
    /// bold globe's grid fills in and stops looking like a globe.
    private static let symbolSize: CGFloat = 17
    private static let symbolWeight: Font.Weight = .semibold

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: Self.symbolSize, weight: Self.symbolWeight))
            .symbolRenderingMode(.hierarchical)
            .frame(width: Self.slotWidth)
            .accessibilityLabel(accessibilityText)
    }

    /// The glyph only loses its slash once the phone actually has internet, so
    /// a glance says "ready" only when it is true. Connecting keeps the slash:
    /// the link exists but the phone has not taken an address yet, which is not
    /// the same as being online.
    private var symbol: String {
        state.phase == .connected ? "network" : "network.slash"
    }

    private var accessibilityText: String {
        switch state.phase {
        case .noPhone: "No iPhone connected"
        case .notSharing: "Not sharing"
        case .connecting: "Connecting"
        case .connected: "Sharing internet"
        case .degraded: "Connected but not routing"
        case .loop: "Not needed, using your phone's hotspot"
        }
    }
}

struct SharePanel: View {
    @Bindable var controller: ShareController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            detail
            Divider()
            controls
            Divider()
            footer
        }
        .frame(width: 330)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: headerSymbol)
                .font(.system(size: 24))
                .foregroundStyle(headerTint)
                .symbolRenderingMode(.hierarchical)
                .frame(width: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text(headline).font(.headline)
                Text(subhead)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    // Device names are user-visible text, not data: let them
                    // wrap rather than truncate mid-word.
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    private var headerSymbol: String {
        switch controller.state.phase {
        case .noPhone: "iphone.slash"
        case .notSharing: "pause.circle"
        case .connecting: "arrow.triangle.2.circlepath"
        case .connected: "checkmark.circle.fill"
        case .degraded: "exclamationmark.triangle.fill"
        case .loop: "wifi.slash"
        }
    }

    private var headerTint: Color {
        switch controller.state.phase {
        case .connected: .green
        case .connecting, .degraded: .orange
        // Neutral, not a warning: standing down here is correct behaviour.
        case .loop, .notSharing, .noPhone: .secondary
        }
    }

    private var headline: String {
        switch controller.state.phase {
        case .noPhone: "No iPhone connected"
        case .notSharing: controller.state.isPaused ? "Paused" : "Not sharing"
        case .connecting: "Connecting…"
        case .connected: "Sharing internet"
        case .degraded: "Not routing yet"
        case .loop: "Not needed right now"
        }
    }

    private var subhead: String {
        switch controller.state.phase {
        case .noPhone:
            // Reachable with no phone regardless of mode, since `phase` tests
            // the interface first - so this already covers On demand with
            // nothing attached, where Connect is disabled.
            return "Connect an iPhone with a USB cable."
        case .notSharing:
            if controller.state.mode == .onDemand {
                return "On demand. Press Connect to share."
            }
            return "Paused. Press Resume to share again."
        case .connecting:
            // Provisioned with no verdict yet means the daemon is mid-check, not
            // that the phone is still waiting for an address. Distinguish them
            // so a slow first check does not look like a stuck connection.
            return controller.state.link.provisioned
                ? "Checking the connection…"
                : "Waiting for the phone to take an address."
        case .connected:
            return deviceSummary
        case .degraded:
            // Address is in place but the daemon's probe says nothing gets out.
            // Saying "connected" here is exactly the lie that hid the NAT bug.
            return "Phone has an address but no internet through the Mac."
        case .loop:
            // Explain the reasoning, not just the outcome: "not needed" alone
            // looks like the app gave up. The double data use is the useful part
            // - that is what this is saving.
            //
            // Only On demand has an explicit Connect, so only mention it there.
            // Automatic mode's button toggles Pause/Resume and never sets a
            // force-on override, so telling an Automatic user to "Press Connect"
            // would send them looking for a button that is not on screen.
            if controller.state.mode == .onDemand {
                return "The Mac is already online through this iPhone's hotspot, so relaying would loop traffic back through the same phone. Press Connect to force it."
            }
            return "The Mac is already online through this iPhone's hotspot, so relaying would loop traffic back through the same phone. Switch to On demand to force it."
        }
    }

    /// The connected device is more useful here than a status sentence that
    /// keeps changing shape while traffic fluctuates.
    ///
    /// The string is the hostname the device reported over DHCP, which is why a
    /// phone called "Yashwanth's iPhone 17" appears as "YashwaniPhone17": iOS
    /// strips spaces and punctuation and truncates to 16 characters before
    /// sending it. Left as-is rather than prettified, because every source of a
    /// "nicer" name describes paired devices rather than the one connected.
    private var deviceSummary: String {
        let devices = controller.state.link.devices
        switch devices.count {
        case 0:
            return "Waiting for the phone to take an address."
        case 1:
            return "Hostname: \(devices[0].name)"
        default:
            return "\(devices.count) devices connected"
        }
    }

    // MARK: Detail

    private var detail: some View {
        VStack(alignment: .leading, spacing: 6) {
            row("Interface", controller.state.link.interface ?? "—")
            row("Download", rate(controller.state.smoothedDownPerSecond))
            row("Upload", rate(controller.state.smoothedUpPerSecond))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// A live rate, relative to the phone: download is what the Mac sends it.
    /// Rates rather than running totals, because a total only ever grows and
    /// says nothing about what is happening now.
    private func rate(_ bytesPerSecond: Double) -> String {
        guard controller.state.link.interface != nil else { return "—" }
        guard bytesPerSecond > 1 else { return "0 KB/s" }
        let formatted = ByteCountFormatter.string(
            fromByteCount: Int64(bytesPerSecond), countStyle: .binary
        )
        return "\(formatted)/s"
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.callout)
    }

    // MARK: Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Connection", selection: modeBinding) {
                Text("Automatic").tag(SharingMode.automatic)
                Text("On demand").tag(SharingMode.onDemand)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text(modeExplanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button(primaryActionLabel) { controller.toggleSharing() }
                    .disabled(isPrimaryActionDisabled)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    /// Disabled only when the action could not possibly do anything *and* would
    /// not leave the app in a state the user can undo.
    ///
    /// - Connect (On demand, nothing attached): the daemon requires a USB
    ///   interface, so pressing it would silently do nothing. Disabled.
    /// - Resume (Automatic, paused, nothing attached): deliberately left
    ///   enabled. It is the only way out of a pause taken while a phone was
    ///   plugged in; disabling it would strand the user with no phone attached
    ///   and no way to resume until they plug one back in.
    /// - Disconnect and Pause stay live regardless: they only take the link
    ///   down, which is always possible.
    private var isPrimaryActionDisabled: Bool {
        controller.state.mode == .onDemand
            && !controller.state.linkWanted
            && controller.state.link.interface == nil
    }

    /// One control whose wording follows the mode. It moves desired state
    /// rather than acting on the link directly.
    ///
    /// Automatic reads Pause/Resume: the mode is the default, so the button
    /// only ever holds it off or lets it run again. On demand has no default to
    /// fall back on, so it is an explicit Connect/Disconnect.
    private var primaryActionLabel: String {
        let on = controller.state.linkWanted
        switch controller.state.mode {
        case .automatic: return on ? "Pause" : "Resume"
        case .onDemand:
            if on { return "Disconnect" }
            // Only call it Force Connect when there is actually something to
            // force past. Naming the action after the override is honest: the
            // user knowingly pushes through a condition the app flagged.
            return controller.state.phase == .loop ? "Force Connect" : "Connect"
        }
    }

    private var modeBinding: Binding<SharingMode> {
        Binding(get: { controller.state.mode }, set: { controller.setMode($0) })
    }

    private var modeExplanation: String {
        switch controller.state.mode {
        case .automatic:
            return "Shares with any iPhone you plug in. Turn off Wi-Fi and mobile data on the phone."
        case .onDemand:
            // Only mention pressing Connect when that is actually possible.
            if controller.state.link.interface == nil {
                return "Nothing is shared until you connect an iPhone and press Connect."
            }
            return "Nothing is shared until you press Connect — useful when you only want to charge."
        }
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Open at login", isOn: loginBinding)
                .toggleStyle(.checkbox)
                .font(.callout)

            HStack(spacing: 8) {
                Text("Quitting stops sharing")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var loginBinding: Binding<Bool> {
        Binding(get: { LoginItem.isEnabled }, set: { LoginItem.setEnabled($0) })
    }
}
