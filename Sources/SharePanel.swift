import SwiftUI

/// The status item. Symbol choice is the primary signal: a glance should
/// answer "is my iPhone online?" without opening the panel.
///
/// Only two symbols are ever used - `network` and `network.slash` - and both
/// measure exactly 19pt wide. Because the width never changes, the status item
/// never resizes and neighbouring menu bar items never get shoved sideways.
/// The fixed frame is kept as a guarantee rather than relying on the metrics
/// of whatever symbol is chosen later.
struct MenuBarLabel: View {
    let state: ShareState

    /// Wider than both symbols at this size (~21pt) so neither is clipped, and
    /// identical for every state so the status item width is constant.
    private static let slotWidth: CGFloat = 24

    /// A touch larger and heavier than the default symbol rendering, which read
    /// as too faint against the menu bar. Semibold rather than bold: at 17pt the
    /// bold globe's grid fills in and stops reading as a globe.
    private static let symbolSize: CGFloat = 17
    private static let symbolWeight: Font.Weight = .semibold

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: Self.symbolSize, weight: Self.symbolWeight))
            .symbolRenderingMode(.hierarchical)
            .frame(width: Self.slotWidth)
            .modifier(BreathingEffect(active: state.phase == .connecting))
            .accessibilityLabel(accessibilityText)
    }

    private var symbol: String {
        switch state.phase {
        case .noPhone, .notSharing: "network.slash"
        case .connecting, .connected: "network"
        }
    }

    private var accessibilityText: String {
        switch state.phase {
        case .noPhone: "No iPhone connected"
        case .notSharing: "Not sharing"
        case .connecting: "Connecting"
        case .connected: "Sharing internet"
        }
    }
}

/// A slow opacity breathe while a connection is being established. Uses
/// `.breathe` where available (macOS 15+) and falls back to `.pulse` on older
/// systems, so the minimum deployment target stays at 14.
private struct BreathingEffect: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        if active {
            if #available(macOS 15.0, *) {
                content.symbolEffect(.breathe, options: .repeating, isActive: true)
            } else {
                content.symbolEffect(.pulse, options: .repeating, isActive: true)
            }
        } else {
            content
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
        }
    }

    private var headerTint: Color {
        switch controller.state.phase {
        case .connected: .green
        case .connecting: .orange
        case .notSharing, .noPhone: .secondary
        }
    }

    private var headline: String {
        switch controller.state.phase {
        case .noPhone: "No iPhone connected"
        case .notSharing: "Not sharing"
        case .connecting: "Connecting…"
        case .connected: "Sharing internet"
        }
    }

    private var subhead: String {
        switch controller.state.phase {
        case .noPhone:
            "Connect an iPhone with a USB cable."
        case .notSharing:
            if controller.state.mode == .onDemand {
                "On demand. Press Connect to share."
            } else {
                "Disconnected. Press Connect to share."
            }
        case .connecting:
            "Waiting for the phone to take an address."
        case .connected:
            deviceSummary
        }
    }

    /// The connected device is more useful here than a status sentence that
    /// keeps changing shape while traffic fluctuates.
    private var deviceSummary: String {
        let devices = controller.state.link.devices
        switch devices.count {
        case 0:
            return "Waiting for the phone to take an address."
        case 1:
            return devices[0].name
        default:
            return "\(devices.count) devices connected"
        }
    }

    // MARK: Detail

    private var detail: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let device = controller.state.link.devices.first {
                row("iPhone IP", device.ip)
            }
            row("Interface", controller.state.link.interface ?? "—")
            row("Mode", controller.state.mode == .automatic ? "Automatic" : "On demand")
            row("Data", dataText)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var dataText: String {
        let link = controller.state.link
        guard link.interface != nil else { return "—" }
        let rx = ByteCountFormatter.string(fromByteCount: Int64(link.rxBytes), countStyle: .binary)
        let tx = ByteCountFormatter.string(fromByteCount: Int64(link.txBytes), countStyle: .binary)
        return "\(rx) down · \(tx) up"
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
                Button(connectLabel) { controller.connect() }
                    .disabled(!canConnect)

                Button("Disconnect") { controller.disconnect() }
                    .disabled(!canDisconnect)

                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    // Exactly one of these is ever active: you can only start a link that is
    // down, or stop one that is up. Both stay visible so the panel does not
    // reflow as state changes.
    private var canConnect: Bool {
        controller.state.link.interface != nil && !controller.state.link.provisioned
    }

    private var canDisconnect: Bool {
        controller.state.link.provisioned
    }

    /// In Automatic mode a phone connects on its own, so the button only exists
    /// to override a manual disconnect or retry a stalled link - "Force"
    /// describes that. In On demand it is the normal way to start sharing.
    private var connectLabel: String {
        controller.state.mode == .automatic ? "Force Connect" : "Connect"
    }

    private var modeBinding: Binding<SharingMode> {
        Binding(get: { controller.state.mode }, set: { controller.setMode($0) })
    }

    private var modeExplanation: String {
        switch controller.state.mode {
        case .automatic:
            "Shares with any iPhone you plug in. Turn off Wi-Fi and mobile data on the phone."
        case .onDemand:
            "Nothing is shared until you press Connect — useful when you only want to charge."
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
