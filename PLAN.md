# Tandem: Pixel ↔ Mac, Continuity-grade (v2)

Mac: macOS 26.6 (Apple silicon) · Phone: Pixel 11 Pro XL (Android 17)

## What changed from v1

v1 ran everything over ADB Wireless Debugging and used a Compose Desktop (JVM) window
on the Mac. Feedback: it looked like a copy of Android rather than Android, and needing
Wireless Debugging isn't seamless.

v2:
- **Tandem Link**: a direct, encrypted Wi-Fi connection between the phone app and the
  Mac app. Pair once by scanning a QR code; after that they find each other on their own.
  No Developer options needed.
- **ADB is optional extra power**: if Wireless Debugging happens to be on (the phone app
  keeps it on once granted), the Mac also uses it for no-tap mirroring and background
  clipboard reads. Everything else works without it.
- **Mac app is native Swift** (`mac-app/`): menu bar icon, a Googlebook-style
  notification shade, heads-up cards, desktop widgets, translucent blurred panels tinted
  from the wallpaper (Material You on the Mac), Google Sans Flex, Material 3 Expressive
  shapes and morphs, Fast Pair-style connection sheet, opens at login.
- **Phone app** uses Android's own Material 3 Expressive components (LoadingIndicator,
  MaterialShapes, dynamic color).

## Android platform limits (honest)

| Thing | Without ADB | With ADB (optional) |
|---|---|---|
| Notifications, reply, dismiss | ✅ | ✅ |
| Mac → phone clipboard | ✅ automatic | ✅ |
| Phone → Mac clipboard | When Tandem is open, from the Quick Settings tile, or Share → Copy to Mac (Android blocks background clipboard reads) | ✅ automatic |
| Files both ways | ✅ | ✅ |
| Mirroring | Later: MediaProjection needs one tap on the phone per session (Android rule) | ✅ no tap (scrcpy) |

---

## Tandem Link v1: protocol spec

Both sides MUST follow this exactly.

### Discovery and transport
- The **Mac listens** on TCP port **47801** and advertises Bonjour/NSD service type
  **`_tandem._tcp`**, instance name `Tandem on <Mac name>`, TXT record `id=<macId>`.
- The **phone connects** (client). It finds the Mac via NSD (`_tandem._tcp`, matching
  `id`), falling back to the host/port stored at pairing. Retry every 3 s while not
  connected.
- `macId`: 8 lowercase hex chars, random, fixed per Mac install.

### Pairing (one time)
The Mac shows a QR code containing:
```
tandem://pair?id=<macId>&k=<key>&h=<mac LAN IPv4>&p=47801&n=<url-encoded Mac name>
```
- `k` = 32 random bytes, **base64url without padding**. This is the pre-shared key (PSK).
- The phone scans it, stores `id, k, h, p, n`, and connects. The Mac stores the same key.
  One paired phone per Mac (re-pairing replaces the key).

### Handshake (on every TCP connection)
1. Phone → Mac: 4 bytes ASCII `TDM1` + 16 random bytes `nonceP`.
2. Mac → Phone: 4 bytes ASCII `TDM1` + 16 random bytes `nonceM`.
3. Both derive two 32-byte keys with HKDF-SHA256 (RFC 5869):
   - `salt = nonceP || nonceM` (32 bytes), `ikm = PSK`
   - `kPM = HKDF(ikm, salt, info = "tandem p2m", L = 32)` (phone → Mac)
   - `kMP = HKDF(ikm, salt, info = "tandem m2p", L = 32)` (Mac → phone)

### Frames
- Each frame: `u32 big-endian N` then `N` bytes of `ciphertext || 16-byte tag`.
- AEAD: **ChaCha20-Poly1305** (IETF, 12-byte nonce), no associated data.
- Nonce: 4 zero bytes + **u64 big-endian counter**, starting at 0, separate counter per
  direction, +1 per frame.
- A frame that fails to decrypt closes the connection (wrong key = not paired).
- Max N = 4 MiB.

### Plaintext
- Starts with `{` → one UTF-8 JSON message (below).
- Starts with byte `0x01` → file data chunk: `0x01`, `u32 BE transferId`, then raw bytes
  (≤ 256 KiB per chunk).

### JSON messages
kotlinx.serialization style: class discriminator field `"t"`, unknown keys ignored,
defaults encoded. The phone's **first message must be `hello`**.

Phone → Mac
| `t` | fields |
|---|---|
| `hello` | `name`, `model`, `sdk` (int), `appVersion`, `notificationAccess` (bool), `adbWifi` (bool: Wireless debugging is on), `secureSettings` (bool) |
| `status` | `battery` (int 0-100), `charging` (bool), `network` (string or null) |
| `app_icon` | `pkg`, `png` (base64 PNG, 96 px) |
| `notif` | `key`, `pkg`, `app`, `title`, `text`, `time` (epoch ms), `picture` (base64 PNG or null), `actions` ([{`index`,`title`,`reply`}]), `silent` (bool), `conversation` (bool: messaging style) |
| `notif_removed` | `key` |
| `photo` | `id` (long), `time`, `jpeg` (base64, longest side 720 px): newest camera photo |
| `mirror_request` | — |
| `shared_text` | `text` |

Mac → Phone
| `t` | fields |
|---|---|
| `notif_action` | `key`, `index` (int, −1 = tap the notification), `reply` (string or null) |
| `notif_dismiss` | `key` |
| `ring` | `on` (bool) |
| `request_status` | — |

Both directions
| `t` | fields |
|---|---|
| `clipboard` | `text`: set the receiver's clipboard (receiver must not echo it back) |
| `file_start` | `id` (int), `name`, `size` (long), `mime` |
| `file_end` | `id` |
| `file_cancel` | `id` |
| `ping` | — (send every 20 s; receiver replies `pong`; drop the link after 60 s of silence) |
| `pong` | — |

### v1.1 additions (2026-11-28)

**Phone → Mac: phone state and media**
| `t` | fields |
|---|---|
| `phone_state` | `volume` (int 0-100, music stream), `ringer` (`"normal"`, `"vibrate"`, `"silent"`), `dnd` (bool), `dndAccess` (bool: the app may change DND), `torch` (bool). Sent on connect and whenever any of them changes. |
| `media` | `active` (bool), `pkg`, `app`, `title`, `artist`, `art` (base64 JPEG ≤ 256 px, or null), `playing` (bool), `position` (long ms), `duration` (long ms, 0 if unknown), `time` (epoch ms when `position` was sampled). Sent on connect and when the active media session or its state changes. `active=false` means nothing is playing. |

**Mac → Phone: controls**
| `t` | fields |
|---|---|
| `media_cmd` | `cmd`: `"toggle"`, `"play"`, `"pause"`, `"next"`, `"prev"`, `"seek"`; `position` (long ms, for seek) |
| `set_volume` | `value` (int 0-100) |
| `set_ringer` | `mode` (`"normal"`, `"vibrate"`, `"silent"`) |
| `set_dnd` | `on` (bool) |
| `set_torch` | `on` (bool) |
| `open_url` | `url`: open it on the phone (the app may start activities from the background because it holds SYSTEM_ALERT_WINDOW) |

**Phone → Mac: trackpad (the phone controls the Mac)**
Units are Mac points; the phone applies its own acceleration before sending. Coalesce
moves to ≤ 120 messages/s.
| `t` | fields |
|---|---|
| `tp_move` | `dx`, `dy` (double) |
| `tp_button` | `button` (`"left"`, `"right"`), `down` (bool): press/release (for drag: left down, moves, left up) |
| `tp_click` | `button` (`"left"`, `"right"`), `count` (int: 1 click, 2 double click) |
| `tp_scroll` | `dx`, `dy` (double, pixels, natural direction: content follows fingers) |
| `tp_gesture` | `name`: `"mission_control"`, `"app_expose"`, `"space_left"`, `"space_right"`, `"show_desktop"` (three-finger swipes) |
| `tp_key` | `key`: `"return"`, `"delete"`, `"escape"`, `"tab"`, `"left"`, `"right"`, `"up"`, `"down"`, `"space"` |
| `tp_text` | `text` (string to type) |

### v1.2 additions (2026-11-28): the Mac, seen and controlled from the phone

**Mac → Phone**
| `t` | fields |
|---|---|
| `mac_state` | `name`, `kind` (`"laptop"`/`"desktop"`), `battery` (int or null), `charging` (bool), `brightness` (int 0-100, or null if it can't be read), `volume` (int 0-100), `muted` (bool), `netType` (`"wifi"`, `"ethernet"`, `"hotspot"`, `"none"`), `netName` (string or null), `hotspotAvailable` (bool: the Mac can start the phone's hotspot itself, i.e. ADB is up), `onHotspot` (bool: the Mac is on the phone's hotspot). Sent on connect and when anything changes (checked every few seconds). |

**Phone → Mac**
| `t` | fields |
|---|---|
| `mac_cmd` | `cmd`: `"brightness"` (`value` 0-100), `"volume"` (`value` 0-100), `"mute"` (`on`), `"lock"`, `"sleep_display"`, `"hotspot"` (`on`: start the phone's hotspot over ADB and join it / leave it and stop it) |

Mac Wi-Fi on/off is deliberately not offered: turning it off from the phone would drop
the link needed to turn it back on.

### v1.3 additions (2026-11-28)

**Link over the phone's hotspot (Instant Hotspot).** When the Mac joins the phone's
hotspot, the phone can't find it by NSD. So the phone also **listens** on TCP 47801 (all
interfaces, while paired), and the Mac **dials the phone** at its hotspot gateway address.
TCP direction doesn't change the protocol roles: on an inbound socket the phone still
sends `TDM1 + nonceP` first and the Mac answers, exactly as in the normal handshake. The
phone ignores an inbound connection while a link is already up.

**Phone files (browse the whole shared storage from the Mac).** Needs the phone app to
hold "All files access" (MANAGE_EXTERNAL_STORAGE; the Mac grants it over ADB with
`appops set com.tandem.app MANAGE_EXTERNAL_STORAGE allow`, otherwise the app asks).
Paths are absolute, rooted at `/storage/emulated/0`. `req` is an int chosen by the Mac to
match replies to requests.

Mac → Phone
| `t` | fields |
|---|---|
| `fs_list` | `req`, `path` |
| `fs_get` | `req`, `path`: the phone streams it back as a normal transfer whose `file_start` also carries `req` (the Mac saves it where it asked, with no "received" animation) |
| `fs_thumb` | `req`, `path`, `size` (px, longest side) |
| `fs_mkdir` | `req`, `path` |
| `fs_delete` | `req`, `path` (files or folders, recursive) |
| `fs_rename` | `req`, `path`, `to` (new absolute path) |
| `file_start` (to phone) | may carry `dir`: save into that folder instead of Download/Tandem, no animation, reply `fs_result` when saved |

Phone → Mac
| `t` | fields |
|---|---|
| `fs_list_result` | `req`, `path`, `entries`: [{`name`, `dir` (bool), `size`, `mtime` (epoch ms), `mime` (or null)}], `error` (string or null; `"no_access"` when All files access isn't granted) |
| `fs_thumb_result` | `req`, `jpeg` (base64 or null) |
| `fs_result` | `req`, `ok` (bool), `error` (string or null) |

### v1.4 additions (2026-11-28)

**Wallpapers.** Each side shows the other's real wallpaper in its device art.
| `t` | direction | fields |
|---|---|---|
| `mac_wallpaper` | Mac → Phone | `jpeg` (base64, longest side ≤ 640 px), or **null** when the Mac can't get its real wallpaper: the phone then clears any saved one and shows its neutral gradient. Sent on connect and when the wallpaper changes. |
| `phone_wallpaper` | Phone → Mac | `jpeg` (base64, longest side ≤ 720 px, home screen wallpaper). Sent on connect and when it changes. |

**Bluetooth LE backup channel (silent).** Purpose: when the Wi-Fi link is down because the
devices are on different networks, the Mac finds the phone over BLE, learns which Wi-Fi
the phone is on, joins it if it knows it (Wi-Fi sync), and the normal link reconnects.
No UI, no notifications on either side.

- **Keys:** `kBle = HKDF-SHA256(ikm = PSK, salt = "tandem", info = "tandem ble", L = 32)`.
- **Phone = peripheral.** It advertises in the background (low power, connectable) with
  **no** device name and a single AD structure: 128-bit **service data** for UUID
  `7a1d0e2c-5b3f-4c6e-9a2b-1f0e7d3c4b5a` whose value is an 8-byte rotating token:
  `token = HMAC-SHA256(kBle, u64 BE floor(unixSeconds / 600))[0..8]`.
- **Mac = central.** It scans (no UUID filter, reads service data) and accepts a token for
  the current or previous 10-minute window.
- **GATT:** the same service UUID, with one characteristic
  `7a1d0e2c-5b3f-4c6e-9a2b-1f0e7d3c4b5b` (write + notify + read). The Mac subscribes, then
  writes a request; the phone prepares the sealed answer, sends a 1-byte "ready"
  notification, and the Mac **reads** the answer (long reads work at any MTU). Each message is
  `12-byte random nonce || ChaCha20-Poly1305(kBle, nonce, json)`, at most 500 bytes.
- **Requests (Mac → phone):** `{"t":"where"}`.
- **Answer (phone → Mac):** `{"t":"here","wifi":<ssid or null>,"ip":<phone's Wi-Fi IPv4 or null>,"hotspot":<bool>}`.
- The phone needs ACCESS_FINE_LOCATION (+ ACCESS_BACKGROUND_LOCATION) to read the SSID, and
  BLUETOOTH_ADVERTISE + BLUETOOTH_CONNECT. The Mac grants them over adb when it can.
- **Mac logic:** while the link is down and a valid token is seen, ask `where` (at most once
  a minute). If `wifi` is a network in the Mac's known list and the Mac isn't linked, join
  it (`networksetup -setairportnetwork`, password from the keychain), then dial `ip`.

**Transfers: cancelling from either side**
- Either side may send `file_cancel` for a transfer id. The sender stops sending chunks
  for it; the receiver deletes the partial file.
- Progress shown to the user must reflect bytes actually written to the socket.

### v1.5 additions (2026-11-28): Handoff

Pick up on one device what you were doing on the other. Each side reports the page in its
frontmost browser and whether someone is using it; the offer appears on the device you
pick up, **at the moment you switch**, and nowhere else.

| `t` | direction | fields |
|---|---|---|
| `handoff` | both | `url` (http/https, or absent = nothing to continue), `title` (optional; the Mac fetches it when the phone can't), `app` (browser name). Sent on connect and when the page changes. |
| `presence` | both | `active`: phone = screen on and unlocked; Mac = input in the last 8 s, not locked, displays awake. Sent on connect and on change. |
| `handoff_private` | both | `url` (absent = no private page), `app` (the browser it is in). The page is in an incognito/private window: sent instead of `handoff` (which goes out empty), never shown, logged or stored by the receiver. Its own type so an older receiver drops it. |

- **Reading the page.** Phone: an accessibility service that reads only the address bar
  (by view id) of known browsers; Tandem enables it itself with WRITE_SECURE_SETTINGS. Mac:
  the Accessibility API (`AXWebArea` → `AXURL`; Chromium needs `AXManualAccessibility`).
  Only recent pages are offered (2026-12-04): a page goes 2 minutes after leaving the
  browser while the device is in use, or 10 minutes after the device was put down on it,
  counted from when you were last on it (then an empty `handoff`).
- **The switch.** A device offers the other's page when it becomes active within 30 s of
  the other going inactive (either order of events), the other has been inactive for at
  most 10 minutes, and that URL hasn't been offered before.
- **Private windows (2026-12-04).** Phone: Chrome and its forks make incognito windows
  FLAG_SECURE, and the accessibility service's window screenshot (Android 14+,
  `canTakeScreenshot`; the image is dropped) fails with `ERROR_TAKE_SCREENSHOT_SECURE_WINDOW`
  for them. Checked once per new address; until the answer nothing is sent or read. Backup:
  "incognito"/"private tab" in the browser's own views. Mac: Chromium's AppleScript `mode of front window`
  ("incognito"), or through Accessibility a "(Incognito)"/"(Private)" window title. No
  title, place or favicon goes with it. The other side shows only "Private tab on <device>"
  (Mac: the pill at the switch, quietly, and the shade row; phone: a silent notification at
  the switch, hidden on the lock screen, and a card), whose button opens it privately: Mac,
  the default Chromium browser (or Firefox) with `--incognito`/`--private-window`; phone, an
  ephemeral Custom Tab in Chrome/Brave (`ENABLE_EPHEMERAL_BROWSING`; its window is secure,
  i.e. off the record). No Dock icon. Diagnostic: `tandem-mac://handoff?private` (Brave), `?private-chrome`. The offer carries the source browser (`app`); the receiver opens it in the same browser when installed (Chrome → Chrome, Brave → Brave), else as above.
- **YouTube (2026-12-04).** Phone: YouTube addresses from the Mac open in the YouTube app
  (music.youtube.com in YouTube Music) when installed, with `t=`. The YouTube (Music) app in
  front counts as a browser: its media session gives the title, channel and position; the
  address is `watch?v=<id>` when the session carries the video id, else a search for title +
  channel, which the Mac turns into the first result's `watch?v=` before offering it. Private
  pages still open in an incognito tab, never the app.
- **Surfaces.** Mac: a pill that grows out of the notch; the browser's icon with a phone
  badge in the Dock and Cmd-Tab while the phone's page is fresh (click = open); a row in
  the shade. Phone: a pill that grows out of the camera hole; a "Continue from Mac" card on
  the Mac page.

### v1.6 additions (2026-11-28): the link over Bluetooth

When the two aren't on the same network (the phone on mobile data, a different Wi-Fi),
the whole link runs over a Bluetooth LE **L2CAP channel**: the same `TDM1` handshake,
frames and messages, just a different byte stream. Wi-Fi takes over again by itself.

- **Phone:** listens with `listenUsingInsecureL2capChannel()` (no system pairing dialog;
  the link's own encryption protects it) and puts the channel's PSM in the sealed `here`
  answer: `{"t":"here", …, "psm":<int>}`. An accepted channel runs the same client session
  as a TCP socket (the phone speaks first). Bluetooth sockets have no read timeout, so a
  watchdog closes the session after 25 s of silence.
- **Mac:** when `here` says the phone isn't on its subnet, it keeps the BLE connection and
  opens the channel (`openL2CAPChannel`), then accepts it like a TCP link.
- **Beacon flag:** the service data is the 8-byte token plus 1 byte: 1 = the phone has no
  link. The Mac scans lightly (new advertisements only) while linked; a valid token with
  flag 1 while its Wi-Fi link looks up means that link is dead, so it drops it and opens
  the Bluetooth link at once (about 5 s from the phone losing Wi-Fi). The phone advertises
  in balanced mode while unlinked, low power while linked.
- **Heartbeat:** the Mac pings every 5 s and drops a link after 15 s of silence; the phone
  pings every 8 s and drops after 25 s.
- **Back to Wi-Fi:** while on Bluetooth the phone keeps dialing the Mac over Wi-Fi; when a
  TCP connection succeeds it closes the Bluetooth session and runs over Wi-Fi (about 6 s
  after Wi-Fi returns).
- **Hotspot offer:** while on Bluetooth both apps offer the phone's hotspot (much faster).
  Without adb Tandem can't switch it on, so: `hotspot_prompt` (Mac → phone) posts a
  heads-up "Turn on hotspot" that opens the hotspot switch; `hotspot_wanted` (phone → Mac)
  says the user is turning it on from the phone. Either way the Mac joins with the name and
  password it saved in the keychain (learned over adb earlier), dials the phone at the
  gateway, and that Wi-Fi link replaces the Bluetooth one.
- **Limits:** measured about 28 KB/s (a 1 MB file in ~35 s): fine for notifications,
  clipboard, Handoff and controls; slow for big files. Mirroring needs Wi-Fi (adb).

### v1.7 additions (2026-11-28): more devices, contacts and calls

**Several devices.** The Mac pairs any number of phones and tablets, each with its own PSK
(`pairing.json`: `devices: [{id, key, name, kind}]`, plus `pending`, the key the QR code
offers next). The handshake is unchanged; the Mac tries each paired key (then the pending
one) on the first frame, and whichever opens it says which device this is. A connection
on the pending key is a newly paired device. The first device is the primary (the menu
bar panel); the others appear on the Devices page, their notifications as heads-up cards
labelled with the device. Mac-wide messages (`mac_state`, `mac_wallpaper`, `presence`,
`handoff`) go to every connected device. The BLE beacon is checked against every device's
key. `hello` gains `kind`: "phone" or "tablet" (smallest width ≥ 600 dp).

**Contacts and calls.** The call itself stays on the phone; the Mac places, answers and
ends it.
| `t` | direction | fields |
|---|---|---|
| `contacts` | Phone → Mac | `list: [{name, numbers: [{number, label}], starred}]`, on connect and when contacts change |
| `recents` | Phone → Mac | `list: [{number, name?, type: in/out/missed/rejected, at (ms), duration (s)}]`, latest 60 |
| `call` | Phone → Mac | `state: ringing/dialing/active/idle`, `number?`, `name?`, `since` (ms) |
| `call_cmd` | Mac → Phone | `action: dial (with number) / answer / end / silence` |

**WhatsApp calls.** From WhatsApp's call notifications (no API exists): `recents` entries and
`call` states carry `app: "whatsapp"` and `video`; contacts carry `waVoice` / `waVideo` (their
WhatsApp "call" contact-data row ids); `call_cmd` `wa_call` (with `dataId`, `video`) starts one
on the phone. A live WhatsApp call is answered / ended through its notification's intents.

**Different Wi-Fi networks.** The link comes up over Bluetooth first (connection attempts
time out after 10 s so a stuck one can't block the next); then the Mac sends `join_wifi`
`{ssid, password?}` and the phone offers Android's one-tap Connect sheet for the Mac's
network. If the phone hasn't moved after 45 s and the Mac knows the phone's network, the
Mac joins that instead. `status` gains `wifi` (SSID) and `bluetooth` (on/off).

Needs READ_CONTACTS, READ_CALL_LOG, READ_PHONE_STATE, CALL_PHONE, ANSWER_PHONE_CALLS
(the Mac grants them over adb; the app asks otherwise).

### v1.8 additions (2026-11-29): lanes (fast transfers)

Measured on this Wi-Fi (both links > 2,100 Mbps): one Tandem connection moved ~5 MB/s.
The cause was on the Mac: connections that Network.framework *accepts* (NWListener) send at
~4 MB/s, while ones it *opens* send at ~52 MB/s (a plain BSD socket accepting: 37 MB/s).
- **Lanes:** once the link is up over Wi-Fi, the **Mac opens 4 more connections to the
  phone** (port 47801). Each does the normal `TDM1` handshake (the phone speaks first) and
  the phone's first frame is `{"t":"lane","index":n}`, so the Mac files it as a lane of that
  device's link. Lanes carry file pieces only and close with the link. Not over Bluetooth.
- **Positioned pieces:** `0x02 | u32 id | u64 offset | bytes` (1 MB pieces). Senders spread
  pieces across lanes round-robin (16 in flight); receivers write each at its offset, hold
  pieces that beat their `file_start` (≤ 64 MB), and finish a file once every byte is in and
  `file_end` has arrived. Uploads into a phone folder still use the link's `0x01` pieces.
- The phone holds a high-performance Wi-Fi lock while files move.
- Result: Mac → phone 200 MB in 2.7 s (~74 MB/s), phone → Mac ~50 MB/s (was ~5 MB/s).

- Lane count is tunable for testing: `defaults write com.tandem.mac laneCount N` (default 4).

### v1.9 additions (2026-11-29): quiet on the phone

Nothing Tandem does on the phone covers what you're doing:
- **Sending** (share sheet → Tandem): the invisible share activity copies the files out of
  the share grant (touches pass through meanwhile) and closes. Progress is a silent
  notification with Cancel, then "Sent to <Mac>" (clears itself) or "Didn't finish"
  (retry from Transfers). If the Mac isn't connected it waits up to 15 s for the link.
- **Receiving:** no overlay. A silent progress notification, then one "Received from your
  Mac" for the batch: one file opens in its app, several open Transfers.
- **Connected:** no card over other apps; the status notification says it. Inside the app
  the card still shows.
- Channel "File transfers" (`transfers`) is low importance: shade and status bar only,
  no sound or pop-up.

### v1.10 (2026-11-29): Instant Hotspot, end to end

One switch (phone: Mac controls → Instant Hotspot; Mac: Hotspot tile) and the Mac ends up
online through the phone with the link moved onto the hotspot; off puts everything back.
- **Hotspot helper daemon.** Apps can't switch the hotspot; the shell user can. Whenever
  adb connects, the Mac makes sure `TandemHotspot daemon <key> <version>` is running on
  the phone (`nohup app_process`, survives adb dropping). It listens on **127.0.0.1:47809
  only** and answers `"<key> status|start|stop|ping"` with one line; wrong key → denied.
  The key (24 random bytes) lives in the Mac keychain ("Tandem Hotspot"/"helper") and is
  sent to the phone app on every connect (`hotspot_key`, encrypted link), which keeps it
  in its private prefs. Lost on reboot until adb is around again.
- **On:** Mac → `hotspot_ctl start` over the link → phone app → helper → `hotspot_reply`
  ("on <ssid-hex> <pass-hex>"; name/passphrase only ever cross the encrypted link, never
  logged). In parallel the Mac already scans for the last-known hotspot (keychain), so
  joining overlaps the phone switching it on. No helper → runs it over adb; no adb either
  → the phone asks for one tap and the Mac joins with what it remembers.
- **Join:** CoreWLAN scan-for-name + associate (each 0.5 s, up to 40 s), `networksetup`
  fallback, wait for DHCP, then force-dial the phone at the new gateway at once (the old
  link is dead) and keep dialling every 3 s while on the hotspot and unlinked.
- **Phone:** an inbound connection from a **different address** than the live link
  replaces it (it used to be taken for a data lane). Same address = lane, as before.
- **"On the hotspot"** = the Mac's gateway is one of the phone's IPv4s (`phone_state.ips`),
  or the gateway it got when it joined, or the Wi-Fi name matches.
- `mac_state.hotspotState` = off | joining | on | leaving drives both switches (spinner
  while joining/leaving).
- **Off:** `hotspot_ctl stop` over the link (adb as fallback), the Mac forgets the network
  (cycling Wi-Fi only if it's still on it), then dials the phone at its usual address as
  soon as it has a network again.
- adb by address: the Mac remembers the phone's adb `ip:port` and connects to it directly
  when discovery can't see it. The phone app auto-update is keyed by `ro.serialno`.
- **Secrets on the Mac:** the hotspot name/passphrase and the helper key are in
  `~/Library/Application Support/Tandem/hotspot.json` (0600, like `pairing.json`), cached
  in memory. Not the keychain: the app's signing certificate has no team ID, so macOS
  binds keychain items to one exact build and prompts after every update (and the
  synchronous read blocked the main thread). Older keychain items are read once without
  UI, then left alone.
- Join details: the first scan waits 1.5 s (a cold macOS scan takes 5-10 s and results
  are then cached ~10 s, so scanning before the AP beacons costs ~10 s); WPA3 associate is
  retried up to 3× (-3912 challenge failures happen) before `networksetup` (15-25 s).
  Tried and dropped: disassociating first (no faster, and macOS then won't auto-rejoin
  home), reusing the last CWNetwork without a scan (rejected, -3912).
- Measured (4 cycles in a row): on → Mac online through the phone with the link moved:
  13-18 s (phone side ~1.6 s). Off → hotspot stopped, Mac back on home Wi-Fi with the link:
  5-6 s (once 18 s). Switching off mid-move retries over the new link.
- **Faster join (v1.10.1):** the helper's `status` also returns the hotspot's frequency
  (from `dumpsys wifi`, ~1-2 s, so `start` answers without it). The Mac saves it and scans
  just that channel (CoreWLAN's private `scanForNetworksWithChannels:ssid:bssid:error:`,
  falling back to a full scan if it's missing or finds nothing in 15 s). macOS gives an app
  about one real scan per ~10 s (otherwise "busy" + cached results), so scanning starts only
  after the phone says the hotspot is on; starting at the toggle made the Mac associate
  before the AP accepted WPA3 (-3912). Associate failures retry from a fresh look;
  `networksetup` only after 25 s. Measured: 7.5-21 s to joined (mostly 8-18), was 13-30.
- **Phone link flicker fixed:** with an inbound (Mac-opened) Wi-Fi link up, the phone's
  search loop no longer sets "Looking" or restarts discovery every 3 s.
- **Off:** the link that ran over the hotspot is closed at once on leaving.
- **Lock / Screenshot without adb:** `phone_ctl` → phone app → helper (`input keyevent
  KEYCODE_SLEEP`, `screencap -p`); the screenshot comes back as a file and lands on the
  Desktop. Dashboard buttons enabled whenever the link is up. Mirroring still needs adb.
- Testing aid: with `defaults write com.tandem.mac debugHooks -bool true`, the distributed
  notification `com.tandem.debug.hotspot` (object "on"/"off") flips the switch, and `com.tandem.debug.phonectl` ("lock"/"screenshot") runs those.
  Off by default.

Files: sender sends `file_start`, then binary chunks with that `id`, then `file_end`.
Phone saves incoming files to `Download/Tandem/` (MediaStore) and posts a notification.
The Mac saves to `~/Downloads`.

---

### v1.11 (2026-12-04): security codes

One-time codes texted or emailed to the phone show up on the Mac, ready to use.
- **Phone:** each new (not silent) notification's newest text is checked by
  `SecurityCodes.find`: it needs a code word (code, OTP, verification, PIN, sign in, …)
  and takes the code-like number nearest it (4-8 digits, "123 456", "123-456", "G-123456";
  not part of a longer number, amount, time, date, link or a bare year). It sends
  `security_code {code, key, pkg, app, title}` just before the notification.
- Android 15+ can hide a code from notification listeners ("sensitive content",
  `Ranking.hasSensitiveContent()`, looked up by name). Then the phone asks the helper
  (`notif:<key-hex>`), which reads the notification's full text as the shell user from
  `dumpsys notification --noredact` and answers `text <hex>` on loopback only.
- **Mac:** a code card at the top right (app icon, the code large, **Copy** and **Fill**).
  Fill types the code into the focused field of the app in front (the card never takes
  focus; needs Accessibility, else it copies and says so). The plain notification card is
  skipped for that notification. Setting "Copy security codes" (on by default) copies it
  on arrival, marked concealed/transient for clipboard managers, not sent back to the
  phone or kept in Tandem's clipboard history, and cleared after 2 min if unchanged.
  Codes are never logged.

### v1.12 (2026-12-04): rich clipboard and Continuity Camera

**Rich clipboard (images both ways).** Copying an image or screenshot on either device
makes it available to paste on the other (and shows a thumbnail in Clipboard history).
| `t` | direction | fields |
|---|---|---|
| `clipboard_image` | both | `data` (base64 PNG or JPEG, ≤ ~2 MiB raw so the frame stays well under 4 MiB), `mime` (`"image/png"` / `"image/jpeg"`), `hash` (SHA-256 hex of the image bytes, to prevent echo loops). |

- **Mac:** `watchPasteboard` watches for image types (PNG/TIFF) when there is no plain text
  on the pasteboard (or when an image is copied directly, e.g. screenshots / Copy Image),
  encodes to PNG (or JPEG if > 1.8 MiB; downscaled further over Bluetooth), and sends
  `clipboard_image`. Incoming images are written to `NSPasteboard` as PNG/TIFF and shown
  with a thumbnail in `ClipboardPage` (tap to re-copy).
- **Phone:** incoming `clipboard_image` is written to `cacheDir/clipboard/` and placed on
  `ClipboardManager` via `FileProvider` (`ClipData.newUri`, marked `EXTRA_IS_REMOTE_DEVICE`
  on Android 14+). `Clip.sendCurrent` reads image URIs on the clipboard (in addition to
  text) and sends `clipboard_image` off the main thread.

**Continuity Camera (photo & document capture).** Trigger the Pixel's camera from the Mac
to snap a photo or scan a multi-page document straight into the Mac's Desktop and clipboard.
| `t` | direction | fields |
|---|---|---|
| `camera_request` | Mac → Phone | `req` (int matching the reply/transfer), `mode` (`"photo"` or `"document"`). |
| `camera_result` | Phone → Mac | `req`, `status` (`"opened"`, `"cancelled"`, or `"error"`), `error` (optional string). |

- **Phone:** when unlocked, launches `ContinuityCameraActivity` directly (allowed via
  `SYSTEM_ALERT_WINDOW`); when locked, posts a high-priority tap-to-open notification.
  - `"photo"` opens the Pixel's native camera (`ACTION_IMAGE_CAPTURE`) and immediately
    streams the captured JPEG back as a `file_start` transfer carrying `req`.
  - `"document"` opens the camera for page 1, then shows a Material 3 Expressive review
    screen with **Enhance** (high-contrast document filter), **Add page**, **Retake**, and
    **Send PDF** (renders all pages into a `PdfDocument` and streams `Scan … .pdf` with `req`).
- **Mac:** Dashboard and menu bar Quick Settings offer **Take photo** and **Scan doc**
  actions. Incoming captures land on `~/Desktop`, are copied to the Mac clipboard (image for
  photos; file URL for PDFs), play a shutter sound, and show a heads-up card with
  **Show in Finder** / **Open**.

### v1.13 (2026-12-04): Mac agent approvals on the phone

When an AI agent on the Mac (**Claude**, **Antigravity**, **Codex**, **Groq**, or any CLI/IDE
tool) waits for user approval, the prompt appears immediately on the phone with **Approve**
and **Deny** actions—no need to walk back to the Mac.
| `t` | direction | fields |
|---|---|---|
| `agent_approval` | Mac → Phone | `id`, `agent` (`"Claude"`, `"Antigravity"`, `"Codex"`, `"Groq"`, …), `title`, `detail`, `allowLabel`, `denyLabel` |
| `agent_approval_dismiss` | Mac → Phone | `id`: already handled on the Mac or timed out; dismiss the phone notification |
| `agent_approval_reply` | Phone → Mac | `id`, `approved` (bool) |

- **Mac detection (two complementary paths):**
  1. **Accessibility UI watcher:** polls windows of known AI agent apps (Antigravity, Claude,
     Codex, Groq, Cursor, Terminal, iTerm2, Warp) when Accessibility is granted, detecting
     approval button pairs (`Allow`/`Approve`/`Accept`/`Run` + `Deny`/`Reject`/`Decline`/`Cancel`).
     Tapping Approve/Deny on the phone presses the corresponding `AXButton` (`AXPress`) on the Mac.
     When the prompt disappears on the Mac, `agent_approval_dismiss` clears it on the phone.
  2. **Local Hook HTTP API (`127.0.0.1:47810`):** authenticated with a 0600 bearer token at
     `~/Library/Application Support/Tandem/approval.token`. `POST /approve` (optional `?format=claude`
     for Claude Code `PermissionRequest` hooks) forwards the prompt to the phone and holds the
     response until the user taps Approve/Deny (or timeout).
- **Phone:** posts a high-priority notification (`approvals` channel) with inline **Approve** and
  **Deny** actions handled silently by `ApprovalReceiver` without opening the app.

### v1.14 (2026-12-04): MacBook notch preview & drop zone

An interactive Dynamic Island-style surface pinned to the MacBook hardware notch
(`NotchIsland.swift`), combining `boring.notch` spring physics and quad-curve `NotchShape`
geometry, Alcove/Glance minimal live-activity wings, and Material 3 Expressive accents:
- **Closed wings:** shows Pixel Material You badge or album art on the left, live battery or
  animated audio equalizer bars on the right.
- **Hover / click preview:** expands with spring physics (`response: 0.42, dampingFraction: 0.80`;
  critically damped close `dampingFraction: 1.0`) into a compact Mac app preview with Now Playing
  or latest notification, 2×2 Material 3 quick actions (Mirror, Photo, Scan, Clips), and an
  always-ready file drop strip.
- **Drag-and-drop to Pixel:** dragging files from Finder near the top-center notch magnetically
  expands the drop zone (`Drop to send to <Phone>`); dropping streams immediately over 4 lanes.
- **Live activities in the notch:** new security codes (with non-focus-stealing Copy / Fill),
  active file transfers (wavy progress → Cookie 9 check), calls (Answer / End), and Handoff
  expand automatically right out of the notch. Toggleable in Settings / menu bar ("Show in notch").

## Layout
```
tandem/
  android/    phone app (Kotlin, Compose, Material 3 Expressive)
  shared/     Kotlin protocol + theme used by the phone app; Google Sans Flex font
  mac-app/    native Mac app (Swift, AppKit + SwiftUI), includes mirroring
  hotspot/    TandemHotspot.java: shell-user helper on the phone (hotspot, lock, screenshot, …)
  tools/      app icon renderer
```
