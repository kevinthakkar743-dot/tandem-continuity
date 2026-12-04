# Tandem

A Pixel ↔ Mac continuity app meant to match Apple's ecosystem feature for feature: an encrypted link
between a Pixel (Android 17) and a Mac (macOS 26), with file transfer, notifications, calls (phone
and WhatsApp), clipboard, Handoff, mirroring, phone-as-trackpad, Instant Hotspot, Wi-Fi sharing
and security codes.

`PLAN.md` is the spec and changelog: the wire protocol, then one section per version (v1.1 to v1.11).
Read the section for the area you're touching, and add to it when you change behaviour.
`DESIGN-STATES.md` is the visual language for empty, working, done and error states.

## Layout

```
android/   phone app: Kotlin, Jetpack Compose, Material 3 Expressive (package com.tandem.app)
shared/    Protocol.kt (every link message, kotlinx.serialization), Google Sans Flex font
mac-app/   native Mac app: Swift, AppKit + SwiftUI, SwiftPM (Sources/Tandem/)
hotspot/   TandemHotspot.java: a helper that runs on the phone as the shell user (via adb)
tools/     make-icon.swift (renders the app icon)
```

Key files:
- **Link:** `android/.../Link.kt`, `LinkCrypto.kt`; `mac-app/.../Link.swift`, `Model.swift` (the `Phone`
  object: link, messages, transfers), `Devices.swift` (several phones)
- **Bluetooth backup link:** `Ble.kt`, `BleBackup.swift`, `L2CAPTransport.swift`
- **Hotspot, Wi-Fi, adb:** `MacState.swift` (also the Mac's state for the phone), `AdbBridge.swift`,
  `WifiSync.swift`, `HotspotHelper.kt`
- **Features:** `Calls.kt` / `Calls.swift`, `HandsFree.swift` (call audio), `Handoff.*`,
  `SecurityCodes.*`, `Mirror.swift` / `Stream.swift`, `Transfers.kt`, `NotificationListener.kt`

## Build and install

- **Mac app:** `./build.sh --no-apk` builds, signs with the local "Tandem Local Signing" identity, installs
  to `~/Applications/Tandem.app` and relaunches it. Always use the stable identity: ad-hoc signatures
  make macOS forget Accessibility and other grants.
- **Phone app:** `./gradlew -q :android:assembleRelease` (about 10 minutes; run it in the background), then
  `adb -s <device> install -r android/build/outputs/apk/release/android-release.apk`. The Mac app
  bundles the last APK and reinstalls it over adb when it changes, keyed by the phone's `ro.serialno`.
  Build the APK before `./build.sh --no-apk` so the bundled APK matches.
- **Quick compile checks:** `./gradlew -q :android:compileReleaseKotlin`, and `swift build` in `mac-app/`.
- **Helper jar:** `hotspot/build.sh` (build.sh runs it too). The Mac pushes it to the phone and restarts
  the helper when the jar changes.
- **Unit tests:** `./gradlew :android:testDebugUnitTest` (crypto, protocol, file paths).
- **Mac log:** `~/Library/Logs/Tandem.log`. Phone diagnostics arrive there as `phone: …` lines (`Msg.Debug`).
- **Design check:** `~/Applications/Tandem.app/Contents/MacOS/Tandem --snapshot <dir>` renders the Mac
  surfaces to PNGs. Screen-control tools can't see the Tandem app.

## Architecture in brief

- **Link:** after a one-time QR pairing (a pre-shared key), the phone finds the Mac over Bonjour
  (`_tandem._tcp`, port 47801). Handshake `TDM1`, then ChaCha20-Poly1305 frames carrying JSON messages
  (`"t"` key) and binary file chunks. Over Bluetooth LE (L2CAP) when there's no shared Wi-Fi.
- **Lanes:** the Mac opens 4 extra connections to the phone for file data, carrying positioned 1 MB
  pieces (`0x02`). Connections the Mac's NWListener *accepts* send at only about 4 MB/s, so the Mac always
  dials. Measured 70-76 MB/s Mac → phone and about 65 MB/s phone → Mac; more lanes don't help.
- **Hotspot helper:** apps can't switch the hotspot, but the shell user can. `TandemHotspot daemon`
  runs via adb, survives adb dropping, and listens on 127.0.0.1:47809 only, behind a key the Mac makes.
  It handles hotspot start/stop/status, lock, screenshot, mirroring without adb, joining a saved Wi-Fi
  network, and reading a notification's unredacted text. The phone app relays Mac requests to it.
- **Mac secrets:** the link key is in `~/Library/Application Support/Tandem/pairing.json` and the hotspot
  details and helper key in `hotspot.json` (both 0600). Don't use the keychain: the app has no team
  ID, so macOS ties items to one exact build, prompts after every update, and blocks the app.

## Rules

- **Feel genuinely Android / Material 3 Expressive / Googlebook** on both devices, not a look-alike: real
  M3 components on the phone; on the Mac, native blur, a wallpaper-tinted palette and Android layouts.
- **Copy:** short, plain and warm. The phone's copy matches the Mac's wording.
- **Never interrupt on the phone:** silent notifications (low-importance channels), no overlays or
  full-screen moments over other apps.
- **Zero setup for core features.** Wireless debugging is an optional extra; everything core must work
  without it (the helper takes over once adb has started it).
- **Privacy:**
  - Never print or log Wi-Fi passwords, hotspot passphrases, helper keys, security codes, or contact
    names and numbers.
  - Never capture the Mac's screen to get its wallpaper: use the wallpaper file only.
  - The Bluetooth backup channel stays silent: no pairing prompts.
  - No repeated pairing prompts.
- **Testing on the real devices:** ask before taking over the user's phone screen, switching its Wi-Fi
  network, or doing anything visible on it. Put things back afterwards (Wi-Fi, clipboard, hotspot off).
  Test triggers on the Mac are off unless `defaults write com.tandem.mac debugHooks -bool true`
  (see PLAN.md v1.10). Turn them off again after testing.
- **Commits:** small, descriptive messages; the user pushes to `main` on GitHub (private repo).

## Gotchas learned the hard way

- **macOS Wi-Fi scans:** an app gets about one real scan every ~10 s; in between, scans return cached
  results with "busy". Scan only once the hotspot is up, and scan just its channel when known
  (private `scanForNetworksWithChannels:ssid:bssid:error:`). Pass the error pointer as
  `AutoreleasingUnsafeMutablePointer`: a plain pointer over-released it and crashed the app.
- **WPA3 joins** to the phone's hotspot often fail with -3912 in its first seconds: retry the join,
  don't fall back to `networksetup` (15-25 s).
- **Disassociating from Wi-Fi in code** stops macOS from rejoining that network on its own. Don't.
- **On the hotspot the Mac dials the phone;** a connection from a new address replaces the link, while one
  from the same address is a lane. The phone's search loop must not report "Looking" while an inbound
  link is up.
- **Android 15+ may hide one-time codes** from notification listeners; the helper reads them instead.
- **Call audio:** IOBluetooth HFP connects, but SCO audio has been refused by macOS (still open). Pairing
  must start from the phone (`createBond`), because the Mac-side pairing confirmation doesn't work on
  macOS 26.
