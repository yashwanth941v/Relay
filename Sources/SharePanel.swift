import SwiftUI
import AppKit

/// The status item, reduced to a single dot: filled while the phone is
/// actually online, hollow otherwise. One shape, so a glance still answers
/// "is it working?" without the thin globe glyphs, and the status item never
/// changes width between states.
struct MenuBarLabel: View {
    let state: ShareState

    /// Same outer diameter for the filled dot and the ring, so switching states
    /// cannot change the item's footprint.
    private static let dotSize: CGFloat = 10

    /// Transparent margin baked into the image on each side. A SwiftUI frame
    /// around the label did not reliably widen the status item, but the image's
    /// own bounds do, and this keeps the dot from crowding its neighbours.
    private static let sidePadding: CGFloat = 4

    /// SF Symbols' `circle` tops out at a hairline stroke even at black weight,
    /// which reads as too faint in the menu bar. Drawing the ring gives a real
    /// 2pt outline at this size.
    private static let ringWidth: CGFloat = 2

    /// Template images, so the menu bar supplies the foreground colour (light,
    /// dark, highlighted). A SwiftUI Shape draws with its own colour here and
    /// ends up invisible against the menu bar.
    private static let filledDot = dotImage(filled: true)
    private static let hollowDot = dotImage(filled: false)
    /// Dimming has to be part of the template's alpha: `.opacity` on the label
    /// is ignored when the menu bar renders it.
    private static let dimmedHollowDot = dotImage(filled: false, alpha: 0.45)

    var body: some View {
        Image(nsImage: icon)
            .accessibilityLabel(accessibilityText)
    }

    private var icon: NSImage {
        switch state.phase {
        // Filled only for proven success, matching the panel: "ready" is
        // claimed only when it is true.
        case .connected: return Self.filledDot
        // Dimmed when there is nothing to share with, so the idle icon reads
        // as inactive and hints that it is the one that goes away.
        case .noPhone: return Self.dimmedHollowDot
        default: return Self.hollowDot
        }
    }

    private static func dotImage(filled: Bool, alpha: CGFloat = 1) -> NSImage {
        let size = NSSize(width: dotSize + sidePadding * 2, height: dotSize)
        let dotRect = NSRect(x: sidePadding, y: 0, width: dotSize, height: dotSize)
        let image = NSImage(size: size, flipped: false) { _ in
            // Template images ignore the colour and use the alpha channel, so
            // this is what controls the dimming.
            NSColor.black.withAlphaComponent(alpha).set()
            if filled {
                NSBezierPath(ovalIn: dotRect).fill()
            } else {
                // Inset by half the line width so the stroke's outer edge
                // matches the filled dot's diameter.
                let inset = ringWidth / 2
                let ring = NSBezierPath(ovalIn: dotRect.insetBy(dx: inset, dy: inset))
                ring.lineWidth = ringWidth
                ring.stroke()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private var accessibilityText: String {
        switch state.phase {
        case .noPhone: "No iPhone connected"
        case .notSharing: "Not sharing"
        case .connecting: "Connecting"
        case .connected: "Sharing internet"
        case .degraded: "Phone has no internet"
        case .loop: "Not needed"
        }
    }
}

struct SharePanel: View {
    @Bindable var controller: ShareController

    /// The login item lives in the system and its status is not observable, so
    /// a Toggle bound straight to `LoginItem.isEnabled` kept showing the old
    /// checkmark after a click. Keep the state here and re-read the system
    /// whenever the panel appears.
    @State private var openAtLogin = LoginItem.isEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            // Only shown when there is a link to describe. Two rows of dashes
            // in the idle states is furniture pretending to be information.
            if controller.state.link.interface != nil {
                Divider()
                detail
            }
            Divider()
            controls
            Divider()
            footer
        }
        .frame(width: 330)
        .onAppear { controller.panelOpened() }
        .onDisappear { controller.panelClosed() }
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
                // Omitted entirely rather than shown as an empty line, so states
                // with nothing to add keep the header compact instead of leaving
                // a blank gap below the headline.
                if !subhead.isEmpty {
                    Text(subhead)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        // Device names are user-visible text, not data: let them
                        // wrap rather than truncate mid-word.
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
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

    // Copy rules for the whole panel: the headline says what is happening, the
    // subhead says what to do (or names the device). Never both saying the same
    // thing - "Paused / Press Resume" not "Paused / Paused. Press Resume to
    // share again." A subhead may be empty when the headline is the whole story.

    private var headline: String {
        switch controller.state.phase {
        case .noPhone: "No iPhone connected"
        case .notSharing: controller.state.isPaused ? "Paused" : "Not sharing"
        case .connecting: "Connecting…"
        // Plain words, no jargon: "routing" is meaningless outside this file.
        // Naming the phone also stops it reading as the Mac being offline.
        case .connected: "Sharing internet"
        case .degraded: "Phone has no internet"
        case .loop: "Not needed"
        }
    }

    private var subhead: String {
        switch controller.state.phase {
        case .noPhone:
            // Reachable with no phone regardless of mode, since `phase` tests
            // the interface first - so this already covers On demand with
            // nothing attached, where Connect is disabled.
            return "Connect one with a USB cable."
        case .notSharing:
            // The headline already says paused/not sharing, so this only needs
            // the action, and only for the mode that has one.
            return controller.state.mode == .onDemand
                ? "Press Connect to share."
                : "Press Resume to share."
        case .connecting:
            // Transient. The headline carries it; a second line would only
            // restate it, and the panel would jump height as it appears.
            return ""
        case .connected:
            return deviceSummary
        case .degraded:
            // The headline already names the problem, so say what still works
            // and what is worth trying. Repeating "phone has no internet" here
            // would waste the second line.
            return "Replug the cable, or check the Mac's connection."
        case .loop:
            // One short sentence naming the actual reason. No instruction: in
            // On demand the button beside it already reads Force Connect, and in
            // Automatic there is nothing to press, so telling the user to press
            // something would send them looking for a control that is not there.
            return "Mac is already online through this iPhone's hotspot."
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
            // Reached only in the instant between proving the link and the
            // first device probe landing. The headline already says
            // "Sharing internet", so a second line restating "waiting" would
            // contradict it.
            return ""
        case 1:
            return "Hostname: \(devices[0].name)"
        default:
            return "\(devices.count) devices connected"
        }
    }

    // MARK: Detail

    private var detail: some View {
        VStack(alignment: .leading, spacing: 6) {
            // No "Interface" row: it shows a kernel name like "en6", which means
            // nothing outside this codebase and is the kind of internal detail
            // that made the panel feel busier than it is.
            row("Download", rate(controller.state.smoothedDownPerSecond))
            row("Upload", rate(controller.state.smoothedUpPerSecond))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// A live rate, relative to the phone: download is what the Mac sends it.
    /// Rates rather than running totals, because a total only ever grows and
    /// says nothing about what is happening now.
    ///
    /// No nil-interface case: the detail block is only rendered when a link
    /// exists, so there is no idle state to draw here.
    private func rate(_ bytesPerSecond: Double) -> String {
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
            PillSegmentedPicker(options: [
                ("Automatic", SharingMode.automatic),
                ("On demand", SharingMode.onDemand),
            ], selection: modeBinding)

            Text(modeExplanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button(primaryActionLabel) { controller.toggleSharing() }
                    // Pill shape only, on the stock button style. No glass: a
                    // menu bar popover is already a material layer, so glass
                    // inside it would be two translucencies stacked. No custom
                    // fill or border either - the system style already tracks
                    // appearance, accent colour, focus ring and disabled state.
                    //
                    // Regular control size, not .large: .large is the toolbar
                    // size and looks oversized at this panel's 330pt width.
                    .buttonBorderShape(.capsule)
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

    /// One line under the picker explaining what the mode does. Kept short: it
    /// sits above a button that already names the action, so it only needs to
    /// say what Automatic and On demand mean, not how to use them.
    private var modeExplanation: String {
        switch controller.state.mode {
        case .automatic:
            return "Shares whenever an iPhone is plugged in."
        case .onDemand:
            return "Shares only when you press Connect."
        }
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                // The icon is never hidden in On demand, so the option is
                // meaningless there. Hide it rather than show a checkbox that
                // cannot change anything.
                if controller.state.mode == .automatic {
                    Toggle("Hide icon when idle", isOn: hideIconBinding)
                        .toggleStyle(.checkbox)
                        .font(.callout)
                }

                Toggle("Open at login", isOn: $openAtLogin)
                    .toggleStyle(.checkbox)
                    .font(.callout)
                    .onChange(of: openAtLogin) { _, enabled in
                        LoginItem.setEnabled(enabled)
                    }
                    .onAppear { openAtLogin = LoginItem.isEnabled }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            // Full-width, like the separators above it, so Quit reads as the
            // panel's last action rather than another setting.
            Divider()

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Text("Quit")
                    .frame(maxWidth: .infinity)
            }
            .buttonBorderShape(.capsule)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private var hideIconBinding: Binding<Bool> {
        Binding(
            get: { controller.hideIconWhenNoPhone },
            set: { controller.setHideIconWhenNoPhone($0) }
        )
    }
}

// MARK: Segmented control

/// A segmented control in the macOS 27 style: a capsule track, hairline
/// separators between the segments, and a capsule of accent colour on the
/// selected segment, rather than the stock inset selection rectangle.
///
/// The track is a capsule, not a lightly rounded rectangle: the selection is
/// a capsule too, and any other radius leaves square track corners showing
/// behind its rounded ends. The radii have to match concentrically.
private struct PillSegmentedPicker<Option: Hashable>: View {
    let options: [(label: String, option: Option)]
    @Binding var selection: Option

    @Environment(\.colorScheme) private var colorScheme

    /// One regular control height, so it lines up with the bordered buttons
    /// elsewhere in the panel instead of reading as a toolbar-sized control.
    private static var height: CGFloat { 24 }
    /// Separator insets scale with the control: the design's 18pt separator in
    /// a 28pt control, kept proportional here.
    private static var separatorHeight: CGFloat { 16 }

    /// A faint fill, like the system's own track. Opaque enough to read as a
    /// control on the popover material, faint enough not to look like a box.
    private var trackColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { index in
                if index > 0 {
                    separator(between: options[index - 1].option, and: options[index].option)
                }
                segment(options[index])
            }
        }
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .background(Capsule(style: .continuous).fill(trackColor))
    }

    private func segment(_ item: (label: String, option: Option)) -> some View {
        let isSelected = item.option == selection
        return Button {
            selection = item.option
        } label: {
            Text(item.label)
                .font(.system(size: 13))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .frame(maxWidth: .infinity)
                .frame(height: Self.height)
                .background {
                    if isSelected {
                        Capsule(style: .continuous)
                            .fill(Color.accentColor)
                    }
                }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.label)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func separator(between left: Option, and right: Option) -> some View {
        Rectangle()
            .fill(Color.primary.opacity(0.14))
            .frame(width: 1, height: Self.separatorHeight)
            // Layout stays fixed when the capsule arrives, so the segments do
            // not re-flow around a vanished separator.
            .opacity(left == selection || right == selection ? 0 : 1)
    }
}
