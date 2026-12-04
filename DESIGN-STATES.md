# Tandem state language

Every moment where Tandem is waiting, empty, done, or stuck uses one visual system on both
the Mac and the phone. It is built from Material 3 Expressive pieces: shape, colour role,
motion, and a strict copy pattern.

## The state orb

A single shape-in-a-container sits at the heart of every state. **Its shape carries the
meaning**, and it *morphs* from one state's shape to the next (spring), so a state change
reads as one object transforming rather than content swapping.

| Tone | When | Shape | Colours | Motion | Icon |
|---|---|---|---|---|---|
| **Idle / zero** | Nothing here yet, not set up | Circle | surfaceContainerHigh / onSurfaceVariant | Slow breathe (scale 0.97↔1.0, 3 s) | Subject icon (phone, bell, folder…) |
| **Working** | Looking, connecting, loading, sending | Morphing sequence (LoadingIndicator) | primaryContainer / primary | Continuous morph + rotation | None (the shape is the message) |
| **Success** | Connected, sent, saved, done | Cookie 9 | primary / onPrimary | Pop: scale 0.6 → 1.08 → 1 (bouncy spring) + haptic | Check |
| **Attention** | Needs the user: a permission, a setting | Sunny (8-point) | tertiaryContainer / onTertiaryContainer | Gentle tilt wobble once on appear | The thing needed (lock, bluetooth, wifi…) |
| **Error** | Failed, unreachable, mismatch | Soft burst | errorContainer / onErrorContainer | Shake: 3 damped horizontal oscillations | Exclamation or a specific glyph |
| **Offline** | Link down for a while, device away | Circle, dashed outline | outline / onSurfaceVariant | Static, dimmed to 70 % | wifi.slash / link-off |

Sizes: **hero** 120, **panel** 88, **inline** 40, **chip** 20.

## Layout patterns

1. **State panel** (full page or card): orb, then title (headline small), then body (body
   medium, at most two lines), then actions (one filled primary, optional tonal secondary),
   all centred with 16 / 8 / 20 spacing. Used for zero states, connection states, and
   errors that block a page.
2. **State banner** (inline, top of a page that still has content): an inline orb, a
   one-line title, and an optional trailing action, on a tonal surface with large corners.
   Used for "Reconnecting…" while stale content stays visible but dimmed.
3. **State chip** (status rows and headers): a chip-size orb and a short label.

## Copy rules

- **Title** says what is happening, in plain words: "Looking for Alex's MacBook Pro".
- **Body** says why, or what will happen next. No blame.
- **Action** is a verb: "Try again", "Pair again", "Turn on Bluetooth".
- Never show raw error codes; log them.

## Connection lifecycle (both apps)

| State | Trigger | Pattern | Title / body | Actions |
|---|---|---|---|---|
| Not set up | No pairing | Panel, idle | "Connect your phone/Mac" / one-line value | Set up |
| Looking 0–10 s | Paired, link down | Panel or chip, working | "Looking for <name>…" | none |
| Looking 10–30 s | still down | + body hint | "…" / "Make sure Tandem is open on <name> and you're on the same Wi-Fi" | none |
| Reconnecting | Was connected < 20 s ago | Banner over stale content | "Reconnecting…" | none |
| Can't reach | Down ≥ 30 s | Panel, offline, + **diagnostics checklist** | "Can't reach <name>" / "Here's what Tandem checked" | Try again · Use hotspot (if possible) |
| Pairing mismatch | Handshake fails to decrypt | Panel, error | "<name> was paired with another device" / "Pair again to reconnect" | Pair again |
| Connected | Link up | Success pop once, then a steady chip | "Connected" | n/a |

**Diagnostics checklist**: rows with a chip orb (success, error, or idle) for each
check, so the user sees exactly where it breaks:
- Wi-Fi on this device
- Bluetooth backup: "<name> is nearby" / "not seen"
- Wireless debugging: connected / off (optional, only affects extras)
- Last connected: "5 min ago"

## Feature states

| Surface | Zero | Working | Success | Error / attention |
|---|---|---|---|---|
| Notifications | "You're all caught up" (bell, idle) | — | — | Phone: "Notification access is off" (attention) + Allow |
| Phone files | "This folder is empty" (folder, idle) | Loading folder | — | "Allow All files access" (attention) · "Couldn't open folder" (error) + Try again |
| Transfers | "Nothing sent yet" / "Nothing received yet" | Wavy progress | Check pop | "Didn't finish" (error) + Retry · "Cancelled" (idle) |
| Clipboard | "Copy something on either device" | — | "Copied" chip | — |
| Mirroring | — | "Starting…" | First frame fades in | "Needs Wireless debugging" (attention) · "Phone screen locked" (attention) · "Mirroring stopped" (error) + Try again |
| Hotspot | "Use phone's internet" | "Connecting…" | "Connected" | "Couldn't start hotspot" (error) |
| Media | "Nothing playing" (music note, idle) | — | — | — |
| Trackpad (phone) | "Connect to your Mac to use it as a trackpad" (idle) | — | — | Mac: "Allow Accessibility" (attention) |
