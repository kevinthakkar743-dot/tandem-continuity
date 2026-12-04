<div align="center">
  <img src="docs/assets/icon.png" alt="Tandem App Icon" width="112" height="112" />
  <h1>Tandem</h1>
  <p><strong>Apple-grade Continuity between Pixel &amp; Mac — native, encrypted, and local-first.</strong></p>

  <p>
    <img src="https://img.shields.io/badge/macOS-14%2B-000000?style=flat-square&logo=apple&logoColor=white" alt="macOS 14+" />
    <img src="https://img.shields.io/badge/Android-12%2B-3DDC84?style=flat-square&logo=android&logoColor=white" alt="Android 12+" />
    <img src="https://img.shields.io/badge/Swift-5.9-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 5.9" />
    <img src="https://img.shields.io/badge/Kotlin-2.3-7F52FF?style=flat-square&logo=kotlin&logoColor=white" alt="Kotlin 2.3" />
    <img src="https://img.shields.io/badge/Encryption-ChaCha20--Poly1305-4285F4?style=flat-square" alt="ChaCha20-Poly1305" />
    <img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="MIT License" />
  </p>

  <br />
  <img src="docs/assets/hero-banner.png" alt="Tandem — Pixel and MacBook Pro Continuity" width="100%" />
</div>

---

**Tandem** brings the full Apple Continuity experience to **Android (Pixel) + macOS** without cloud servers, accounts, or subscriptions. Built natively in **Swift (AppKit + SwiftUI)** on macOS and **Kotlin (Jetpack Compose + Material 3 Expressive)** on Android, Tandem connects your devices directly over an end-to-end encrypted local link — with automatic Bluetooth LE L2CAP fallback when you're on different networks.

---

## ✨ The Notch Island

Everything that matters flows smoothly out of your MacBook's hardware notch with bouncy Dynamic Island spring physics, strict localized hover detection, and Material You accents derived from your desktop wallpaper.

<div align="center">
  <img src="docs/assets/notch-hover.gif" alt="Tandem Notch Hover Spring Animation" width="880" />
  <br />
  <sub><em>Localized hardware-notch hover with bouncy Dynamic Island spring physics</em></sub>
  <br /><br />
  <img src="docs/assets/notch-moments.gif" alt="Tandem Live Continuity Moments in the Notch" width="880" />
  <br />
  <sub><em>Connected celebration, 7-second security code peek, browser Handoff, and live 4-lane wavy transfer progress</em></sub>
</div>

<br />

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/assets/notch-open.png" alt="Notch Hover Preview" width="100%" /><br />
      <sub><strong>Hover Preview</strong> — Now Playing, quick actions &amp; Phone/Drop tabs</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/assets/notch-code.png" alt="Security Code in Notch" width="100%" /><br />
      <sub><strong>Security Codes</strong> — 7-second temporary peek with one-click Copy</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/assets/notch-drop.png" alt="Drag and Drop to Pixel" width="100%" /><br />
      <sub><strong>Drop to Share</strong> — Drag files from Finder straight to your Pixel</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/assets/notch-handoff.png" alt="Browser Handoff" width="100%" /><br />
      <sub><strong>Browser Handoff</strong> — Continue tabs &amp; YouTube across devices</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/assets/notch-transfer.png" alt="4-Lane Transfer Progress" width="100%" /><br />
      <sub><strong>70+ MB/s Transfers</strong> — 4 parallel Wi-Fi lanes with Material 3 wavy progress</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/assets/notch-connected.png" alt="Phone Connected" width="100%" /><br />
      <sub><strong>Instant Reconnect</strong> — Fast Pair-style celebration with live battery</sub>
    </td>
  </tr>
</table>

---

## 🚀 Feature Set

| Category | What Tandem Does |
|---|---|
| **MacBook Notch Island** | Hardware-matched quad-curve notch surface with closed live wings, localized hover preview, magnetic drag-and-drop shelf, and live activities (connected, codes, handoff, calls, transfers). |
| **4-Lane File Transfers** | Bidirectional file sharing at **70–76 MB/s Mac → Phone** and **50–65 MB/s Phone → Mac** over 4 parallel encrypted TCP lanes, plus full `/storage/emulated/0` phone file browsing from Mac. |
| **Rich Clipboard** | Bidirectional **text and image** clipboard sync (screenshots & copied images automatically scale/compress, deduplicate by SHA-256, and show thumbnails in history). |
| **Continuity Camera** | Trigger your Pixel's native camera from your Mac to **Take a photo** or **Scan a multi-page enhanced PDF** straight to `~/Desktop` and your Mac clipboard. |
| **Security Codes (OTP)** | Detects one-time codes in incoming texts/emails (including Android 15+ sensitive-content notifications via the local helper), peeks in the notch, auto-copies privately, and clears after 2 min. |
| **Handoff (+ Private & YouTube)** | Pick up browser tabs and YouTube videos (with timestamps) the moment you switch devices. Private/Incognito tabs use a separate `handoff_private` channel — never logged, stored, or shown. |
| **Mac AI Agent Approvals** | When **Claude Code, Antigravity, Codex, Groq, or Cursor** needs approval on your Mac, an actionable **Approve / Deny** notification pops on your Android phone (via AX watcher + local `127.0.0.1:47810` hook API). |
| **Notifications (App-Level Control)** | Mirror notifications with inline reply & dismiss, with a dedicated Android Settings-style **Notifications** page offering a master switch and per-app toggles. |
| **Instant Hotspot & BLE Backup** | One-tap Instant Hotspot with targeted CoreWLAN channel scanning. When on different Wi-Fi networks, Tandem seamlessly fails over to an encrypted **Bluetooth LE L2CAP** link (~28 KB/s) and returns to Wi-Fi automatically. |
| **Calls, Mirroring & Trackpad** | Sync contacts & call history, place/answer/end Phone & WhatsApp calls, mirror your Pixel screen via `scrcpy`, and use your Pixel as a multi-touch Mac trackpad with gestures & keyboard. |
| **Multi-Device Ready** | Pair multiple phones, tablets, and Macs with per-device pre-shared keys and quick device switching. |

---

## 🖼️ Mac Dashboard & Menu Bar Shade

<table>
  <tr>
    <td align="center" width="60%">
      <img src="docs/assets/window-phone.png" alt="Tandem Mac Dashboard" width="100%" /><br />
      <sub><strong>Mac Dashboard</strong> — Wallpaper-tinted Material You bento with live Pixel art, Continuity Camera, calls, and controls</sub>
    </td>
    <td align="center" width="40%">
      <img src="docs/assets/shade.png" alt="Tandem Menu Bar Shade" width="100%" /><br />
      <sub><strong>Menu Bar Shade</strong> — Android Quick Settings tiles + grouped notifications</sub>
    </td>
  </tr>
</table>

---

## 🔐 Architecture & Security

Tandem is **100% local-first** — no accounts, no relay servers, no telemetry.

```mermaid
flowchart LR
    Pixel["Pixel (Kotlin / Compose)"]
    Mac["Mac (Swift / AppKit + SwiftUI)"]
    Helper["TandemHotspot (127.0.0.1:47809)"]
    Hooks["AI Agent Hooks (127.0.0.1:47810)"]

    Pixel <-- "Wi-Fi _tandem._tcp:47801\nTDM1 + HKDF-SHA256 + ChaCha20-Poly1305" --> Mac
    Pixel <-- "4 Parallel Data Lanes (1 MB pieces)" --> Mac
    Pixel <-- "BLE L2CAP Backup (Rotating HMAC Token)" --> Mac
    Pixel -. "Loopback + 24B key" .-> Helper
    Hooks -. "Loopback + Bearer token" .-> Mac
```

- **One-Time QR Pairing:** Exchanges a 32-byte pre-shared key (`tandem://pair?...`).
- **Authenticated Encryption:** Every connection runs a `TDM1` nonce handshake → **HKDF-SHA256** directional keys (`kPM`, `kMP`) → length-prefixed **ChaCha20-Poly1305** frames with monotonic `u64` nonces.
- **Zero-Leak Privacy:** Wi-Fi passwords, hotspot passphrases, helper keys, security codes, private-browsing URLs, and contact details are never written to logs.

---

## 🛠️ Quick Start

### Prerequisites
- **macOS 14+** (Apple Silicon recommended, Xcode Command Line Tools / Swift 5.9+)
- **Android 12+** (Android SDK + JDK 17 to build the APK)
- Optional: `brew install scrcpy android-platform-tools` (for no-tap mirroring and wireless ADB extras)

### Build & Install

```bash
git clone https://github.com/kevinthakkar743-dot/tandem-continuity.git
cd tandem-continuity

# Build Android release APK, hotspot helper, and native Mac app, then install ~/Applications/Tandem.app
./build.sh

# Fast Mac-only rebuild (reuses the last APK)
./build.sh --no-apk
```

Then open **Tandem** on your Mac, scan the QR code from the Tandem Android app, and you're connected.

### AI Agent Approvals Hook (Claude Code / Codex / Groq)
In **Tandem (Mac) → Settings → Agent approvals on phone**, click **Copy hook** and add it to `~/.claude/settings.json` under `hooks.PermissionRequest` (or any CLI agent's approval hook). GUI apps like Antigravity, Claude Desktop, and Cursor are also watched automatically via Accessibility.

### Unit Tests & Design Snapshots

```bash
# Android unit tests (crypto, BLE, protocol, path confinement)
./gradlew :android:testDebugUnitTest

# Render all Mac UI & Notch states to PNGs
mkdir -p /tmp/tandem-snaps
~/Applications/Tandem.app/Contents/MacOS/Tandem --snapshot /tmp/tandem-snaps
```

---

## 📋 Platform Limits (Honest)

| Feature | Without ADB | With Wireless ADB (Optional) |
|---|---|---|
| Notifications, reply, dismiss, per-app filter | ✅ | ✅ |
| Mac → Phone clipboard (text & images) | ✅ Automatic | ✅ Automatic |
| Phone → Mac clipboard (text & images) | App open / Quick Settings tile / Share | ✅ Automatic |
| High-speed 4-lane file transfers & browser | ✅ | ✅ |
| Continuity Camera (Photo & PDF Scan) | ✅ | ✅ |
| Security codes, Handoff, Calls, Agent Approvals | ✅ | ✅ (+ unredacted Android 15+ codes) |
| Instant Hotspot, Lock, Screenshot, Mirroring | One-tap prompt | ✅ Automatic via `TandemHotspot` / `scrcpy` |

---

## 🙏 Credits & Inspirations

Tandem stands on the shoulders of awesome open-source tools and design craftsmanship:

- **[scrcpy](https://github.com/Genymobile/scrcpy)** (Genymobile) — Powers low-latency screen mirroring and inspired the shell-user `app_process` helper architecture.
- **[boring.notch](https://github.com/TheBoredTeam/boring.notch)** & **[DynamicNotchKit](https://github.com/MrKai77/DynamicNotchKit)** — Inspired the hardware-matched `NotchShape` quad-curve geometry and spring physics.
- **[Alcove](https://tryalcove.com/)** — Inspiration for minimalist Dynamic Island live-activity wings and fluid motion.
- **[Glance](https://github.com/jonnyoo/glance)** — Inspiration for clean notch-integrated live status design on macOS.
- **[NotchNook](https://lo.cafe/notchnook/)** — Inspiration for the spacious tabbed notch workspace (`Phone` | `Drop`) flanking the hardware camera cutout.
- **[Material 3 Expressive](https://m3.material.io/)** & **[Google Sans Flex](shared/GOOGLE_SANS_FLEX_OFL.txt)** — Visual language, expressive shapes (`Cookie 9`, `WavyProgress`, `LoadingIndicator`), and typography.

---

## 📄 License

Released under the [MIT License](LICENSE).
