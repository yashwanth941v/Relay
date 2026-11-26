# HostelShare

Share a Mac's internet connection with an iPhone over USB — including on
**WPA2/WPA3 Enterprise (802.1X)** networks, where macOS Internet Sharing refuses
to work.

Built for a hostel Wi-Fi that allows one device at a time and has no usable
mobile data indoors: the Mac stays the single authenticated device, and the
iPhone gets online through the cable.

## The problem

macOS blocks this two ways:

1. **802.1X.** `Internet Sharing` refuses a WPA2-Enterprise source outright —
   *"Your Internet connection cannot be shared because it is protected by
   802.1X."*
2. **One radio.** A Mac cannot be a Wi-Fi client and an access point at the same
   time, so Wi-Fi → Wi-Fi rebroadcast is impossible.

Native "share Wi-Fi to iPhone over USB" hits the same 802.1X wall.

## How this works

Instead of Internet Sharing, this sets up a small NAT gateway over the USB link:

```
iPhone ──USB──▶ en6 (192.168.2.1)
                 │
                 ├─ bootpd ........ hands the phone 192.168.2.2
                 ├─ IP forwarding . sysctl net.inet.ip.forwarding=1
                 └─ pf NAT ........ 192.168.2.0/24 → en0 (and any utun)
```

The iPhone is told to use the Mac as its router and DNS, so it never touches the
Wi-Fi network directly. The hostel sees exactly one device.

## Components

| Path | Role |
|---|---|
| `Sources/` | SwiftUI menu bar app (status, Connect/Disconnect, mode) |
| `daemon/hostel-share` | Root script that reconciles the kernel to desired state |
| `daemon/com.local.hostelshare.plist` | LaunchDaemon, event-driven via `WatchPaths` |

The app never runs privileged. It writes small files into
`/usr/local/var/hostelshare/` and the LaunchDaemon reacts:

```
session      PID of the running app; not running ⇒ sharing OFF
state.json   {"mode":"automatic|onDemand","override":"none|on|off"}
```

Desired state is *persistent*, not a transient "do it now" marker, so there is no
cleanup step that can re-trigger a connection behind your back.

**Quitting the app stops sharing** — the daemon tears the link down as soon as
the PID is gone, and a 30s watchdog catches crashes too.

## Install

Requires macOS 14+, Xcode command line tools, and an admin account.

```bash
# 1. Build and install the app (ad-hoc signed; fine for local use)
./build.sh

# 2. Install the daemon (needs sudo)
sudo install -m 755 daemon/hostel-share /usr/local/bin/hostel-share
sudo install -m 644 -o root -g wheel \
     daemon/com.local.hostelshare.plist /Library/LaunchDaemons/
sudo mkdir -p /usr/local/var/hostelshare
sudo chown "$(id -un)":staff /usr/local/var/hostelshare

sudo launchctl bootstrap system /Library/LaunchDaemons/com.local.hostelshare.plist
```

Then open **HostelShare** from `/Applications`.

## Using it

1. Plug the iPhone in with a USB cable, unlock, tap **Trust**.
2. On the iPhone turn **Wi-Fi off** and **Mobile Data off**.

Step 2 is required, not optional: iOS treats the USB tether as the *lowest*
priority route, so any other live path wins and the cable sits idle.

The menu bar icon shows state at a glance. Click it for the device name, its IP,
byte counts, and:

- **Automatic** — share with whatever iPhone appears
- **On demand** — nothing is shared until you press Connect (useful when you only
  want to charge, or don't want to share with someone else's phone)

Quitting the app stops sharing entirely.

## Notes and limits

- **Sleep kills it.** Closing the lid suspends the USB data path. Use
  `caffeinate -s` if you need it to survive the lid being shut.
- **Ad-hoc signed.** Runs locally, but is not distributable — that needs a
  Developer ID.
- **Local Network permission.** macOS asks once; without it the app shows the
  DHCP hostname (`AlexsiPhone`) instead of the real name (`Alex's iPhone`).
- iOS sanitises DHCP hostnames to 16 characters with punctuation stripped, so the
  real device name is read from Bluetooth instead.

## Uninstall

```bash
sudo launchctl bootout system/com.local.hostelshare
sudo rm /Library/LaunchDaemons/com.local.hostelshare.plist /usr/local/bin/hostel-share
rm -rf /Applications/HostelShare.app /usr/local/var/hostelshare
```

`/etc/bootpd.plist`, `/etc/pf.anchors/hostelshare` and `/etc/sysctl.conf` are left
behind; they are inert once the daemon is gone.
