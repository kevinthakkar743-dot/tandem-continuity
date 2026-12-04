# Contributing to Tandem

Thanks for your interest in contributing to **Tandem**!

## Repository Layout

```text
tandem/
├── android/    Phone app (Kotlin, Jetpack Compose, Material 3 Expressive)
├── shared/     Shared wire protocol (Protocol.kt) + Google Sans Flex font
├── mac-app/    Native Mac app (Swift, AppKit + SwiftUI, SwiftPM)
├── hotspot/    TandemHotspot.java (optional shell-user helper daemon via adb)
├── tools/      App icon generator (make-icon.swift)
└── docs/       Brand assets & screenshots
```

## Development Workflow

1. **Read `PLAN.md` and `DESIGN-STATES.md`** before changing wire messages or UI states, and update `PLAN.md` whenever protocol behavior changes.
2. **Quick compile & test checks:**
   ```bash
   # Mac app
   swift build --package-path mac-app

   # Android unit tests + Kotlin release compile
   ./gradlew :android:testDebugUnitTest :android:compileReleaseKotlin
   ```
3. **Full build & local install:**
   ```bash
   ./build.sh            # Builds Android APK + hotspot helper + Mac app and installs ~/Applications/Tandem.app
   ./build.sh --no-apk   # Fast Mac-only rebuild reusing the last APK
   ```
4. **Visual design verification:**
   ```bash
   mkdir -p /tmp/tandem-snaps
   ~/Applications/Tandem.app/Contents/MacOS/Tandem --snapshot /tmp/tandem-snaps
   ```

## Design & Privacy Principles

- **Native on both sides:** Real Material 3 Expressive on Android; native AppKit/SwiftUI blur, wallpaper-tinted Material You palette, and Apple Dynamic Island physics on macOS.
- **Zero-cloud & private by default:** Never log Wi-Fi passwords, hotspot passphrases, helper keys, one-time security codes, private-browsing URLs, or contact names/numbers.
- **Quiet on the phone:** Use low-importance channels for background sync and transfers; never interrupt the user with full-screen overlays over other apps.
