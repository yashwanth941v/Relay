# Relay

Share a Mac's internet connection with an iPhone over USB — including on
**WPA2/WPA3 Enterprise (802.1X)** networks, where macOS Internet Sharing refuses
to work.

It is network-agnostic: whatever interface carries the default route becomes the
uplink, so it behaves the same on home Wi-Fi, hotel or campus networks, and
Ethernet.

## The problem

macOS blocks the obvious approaches two ways:

1. **802.1X.** `Internet Sharing` refuses a WPA2-Enterprise source outright —
   *"Your Internet connection cannot be shared because it is protected by
   802.1X."*
2. **One radio.** A Mac cannot be a Wi-Fi client and an access point at the same
   time, so Wi-Fi → Wi-Fi rebroadcast is impossible.

Native "share Wi-Fi to iPhone over USB" hits the same 802.1X wall.

## How it works

Instead of Internet Sharing, Relay sets up a small NAT gateway over the USB link:

```
iPhone ──USB──▶ en6 (192.168.2.1)
                 │
                 ├─ bootpd ........ hands the phone 192.168.2.2
                 ├─ IP forwarding . sysctl net.inet.ip.forwarding=1
                 └─ pf NAT ........ 192.168.2.0/24 → default-route interface
```

The iPhone is told to use the Mac as its router and DNS, so it never touches the
Wi-Fi network directly. The network sees exactly one device.

Configuration alone is not treated as proof. After reconciling the kernel, the
daemon opens TCP connections to several public anycast endpoints and publishes
the verdict in a health beacon (`1 <epoch>` verified, `0 <epoch>` tried and
failed, `loop <epoch>` deliberately idle). The panel only says **Sharing
internet** once a probe has actually succeeded — `pfctl` printing rules is not
evidence they are being evaluated.

**The pointless-loop case:** if the Mac's own internet comes from the same
iPhone's Personal Hotspot, relaying would send traffic phone → USB → Mac → Wi-Fi
→ back to the same phone. The daemon detects this from the default route and
stands down with **Not needed** rather than burning data through an extra hop.
In On demand mode you can still press **Force Connect** to override it.

## Components

| Path | Role |
|---|---|
| `Sources/` | SwiftUI menu bar app: status, modes, live rates, settings |
| `Resources/AppIcon.icon` | Icon Composer document: glass iPhone glyph on a blue background (blue glyph in dark mode), with light, dark and tinted variants |
| `daemon/relay` | Root script that reconciles the kernel to desired state |
| `daemon/com.local.relay.plist` | LaunchDaemon, event-driven via `WatchPaths` |
| `build.sh` | Compiles, signs and installs the app; installs the daemon when it changed |

The app never runs privileged. It writes small files into `/usr/local/var/relay/`
and the LaunchDaemon reacts:

```
session      PID of the running app; not running ⇒ sharing OFF
state.json   {"mode":"automatic|onDemand","override":"none|on|off"}
health       last probe verdict: 1 / 0 / loop, with its timestamp
nudge        touch-to-wake marker, so plugging a phone in reconciles immediately
```

Desired state is *persistent*, not a transient "do it now" marker, so there is no
cleanup step that can re-trigger a connection behind your back.

**Quitting the app stops sharing** — the daemon tears the link down as soon as
the PID is gone, and a 30s watchdog catches crashes too.

## Install

Requires macOS 14+, Xcode 26 or later (for `actool` and Icon Composer), and an
admin account.

```bash
git clone git@github.com:yashwanth941v/Relay.git
cd Relay

# Build, sign, and install the app to /Applications. Also installs the
# daemon binary if it changed (asks for sudo when it does).
./build.sh

# First time only: register the LaunchDaemon.
sudo install -m 644 -o root -g wheel \
     daemon/com.local.relay.plist /Library/LaunchDaemons/
sudo mkdir -p /usr/local/var/relay
sudo chown "$(id -un)":staff /usr/local/var/relay
sudo launchctl bootstrap system /Library/LaunchDaemons/com.local.relay.plist
```

After the first install, `./build.sh` is enough to update both halves.

## Using it

1. Plug the iPhone in with a USB cable, unlock, tap **Trust**.
2. On the iPhone turn **Wi-Fi off** and **Mobile Data off**.

Step 2 is required, not optional: iOS treats the USB tether as the *lowest*
priority route, so any other live path wins and the cable sits idle.

The menu bar item is a single dot, so the state is readable at a glance:

| Dot | Meaning |
|---|---|
| Filled | Sharing, and the path is verified |
| Ring | Idle — not sharing, connecting, or no phone |
| Dimmed ring | No iPhone attached |

Click it to open the panel: a headline, the phone's hostname, live upload and
download rates, and the controls.

**Modes** (pick one with the segmented control):

- **Automatic** — share with whatever iPhone appears. The button reads
  **Pause** and **Resume**: pausing holds the link off until you resume, and
  resuming hands control back to the mode so the next phone that appears is
  shared on its own.
- **On demand** — nothing is shared until you press **Connect** (useful when you
  only want to charge, or don't want to share with someone else's phone). Press
  **Disconnect** to stop.

**Settings:**

- **Hide icon when idle** (Automatic only) — removes the menu bar icon after a
  minute with no iPhone attached. The icon comes back by itself when a phone is
  plugged in or when you open the app again. The setting is remembered.
- **Open at login** — registers the app with the system's login items.

There is a single primary button, worded for the current mode and state:
Pause/Resume in Automatic, Connect/Disconnect in On demand, and Force Connect
when the relay would otherwise be redundant. Quitting the app stops sharing
entirely.

## Notes and limits

- **Sleep kills it.** Closing the lid suspends the USB data path. Use
  `caffeinate -s` if you need it to survive the lid being shut.
- **Ad-hoc signed.** Runs locally, but is not distributable — that needs a
  Developer ID.
- **Device names are DHCP hostnames.** iOS sanitises them to 16 characters with
  spaces and punctuation stripped, so "Yashwanth's iPhone 17" arrives as
  `YashwaniPhone17`. Relay shows it as-is: recovering the "real" name from
  pairing records describes paired devices rather than the one actually
  connected, and can mislabel a stranger's phone.
- **Health probes need a reachable network.** A network that blocks every probe
  target can make a working link show **Phone has no internet**; the daemon
  retries across several providers before reporting failure.

## Uninstall

```bash
sudo launchctl bootout system/com.local.relay
sudo rm /Library/LaunchDaemons/com.local.relay.plist /usr/local/bin/relay
rm -rf /Applications/Relay.app /usr/local/var/relay
```

`/etc/bootpd.plist`, `/etc/pf.anchors/relay` and `/etc/sysctl.conf` are left
behind; they are inert once the daemon is gone.
