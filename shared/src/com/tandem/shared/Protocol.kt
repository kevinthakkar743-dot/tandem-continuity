package com.tandem.shared

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/**
 * Tandem Link v1 messages (see PLAN.md). The transport (handshake, encrypted frames,
 * binary file chunks) lives in the phone app's LinkCrypto.kt; these are the JSON
 * plaintexts of the frames that start with `{`.
 */
const val LINK_PORT = 47801
const val SERVICE_TYPE = "_tandem._tcp"

val LinkJson = Json {
    ignoreUnknownKeys = true
    encodeDefaults = true
    classDiscriminator = "t"
}

@Serializable
sealed class Msg {
    // ---- phone → Mac ----

    @Serializable @SerialName("hello")
    data class Hello(
        val name: String,
        val model: String,
        val sdk: Int,
        val appVersion: String,
        val notificationAccess: Boolean,
        /** Wireless debugging is on, so the Mac can also use adb (no-tap mirroring). */
        val adbWifi: Boolean,
        val secureSettings: Boolean,
        /** "phone" or "tablet" (smallest width ≥ 600 dp), so the Mac shows the right device. */
        val kind: String = "phone",
    ) : Msg()

    @Serializable @SerialName("status")
    data class Status(
        val battery: Int,
        val charging: Boolean,
        val network: String? = null,
        /** The Wi-Fi network's name (null: not on Wi-Fi, or unknown). */
        val wifi: String? = null,
        /** Bluetooth switched on. */
        val bluetooth: Boolean? = null,
        /** Mobile signal, 0-4 bars, and its radio as the status bar shows it ("5G", "LTE"…). */
        val signal: Int? = null,
        val radio: String? = null,
        /** Wi-Fi signal, 0-4 bars. */
        val wifiLevel: Int? = null,
    ) : Msg()

    @Serializable @SerialName("app_icon")
    data class AppIcon(val pkg: String, val png: String) : Msg()

    @Serializable @SerialName("notif")
    data class Notif(
        val key: String,
        val pkg: String,
        val app: String,
        val title: String,
        val text: String,
        val time: Long,
        val picture: String? = null,
        val actions: List<NotifAction> = emptyList(),
        /** An update of one already shown, or low importance: the Mac shouldn't pop a card. */
        val silent: Boolean = false,
        /** Messaging style notification. */
        val conversation: Boolean = false,
    ) : Msg()

    /**
     * Phone → Mac: a one-time code found in a new notification ([key]), sent just before the
     * notification itself. The Mac offers Copy / Fill instead of a plain card.
     */
    @Serializable @SerialName("security_code")
    data class SecurityCode(val code: String, val key: String, val pkg: String, val app: String, val title: String = "") : Msg()

    @Serializable @SerialName("notif_removed")
    data class NotifRemoved(val key: String) : Msg()

    /** Newest camera photo, JPEG with its longest side at 720 px. */
    @Serializable @SerialName("photo")
    data class Photo(val id: Long, val time: Long, val jpeg: String) : Msg()

    /** The phone's home screen wallpaper, JPEG ≤ 720 px. */
    @Serializable @SerialName("phone_wallpaper")
    data class PhoneWallpaper(val jpeg: String) : Msg()

    @Serializable @SerialName("mirror_request")
    data object MirrorRequest : Msg()

    @Serializable @SerialName("shared_text")
    data class SharedText(val text: String) : Msg()

    /** Sent on connect and whenever any of these changes. ringer: "normal", "vibrate", "silent". */
    @Serializable @SerialName("phone_state")
    data class PhoneState(
        val volume: Int,
        val ringer: String,
        val dnd: Boolean,
        val dndAccess: Boolean,
        val torch: Boolean,
        /** The phone's Wi-Fi hotspot is on (or turning on). */
        val hotspot: Boolean = false,
        /** The phone's IPv4 addresses; on the hotspot, the Mac's gateway is one of them. */
        val ips: List<String> = emptyList(),
    ) : Msg()

    /** The active media session; active=false means nothing is playing. `time` is when `position` was sampled. */
    @Serializable @SerialName("media")
    data class Media(
        val active: Boolean,
        val pkg: String = "",
        val app: String = "",
        val title: String = "",
        val artist: String = "",
        val art: String? = null,
        val playing: Boolean = false,
        val position: Long = 0,
        val duration: Long = 0,
        val time: Long = 0,
    ) : Msg()

    /**
     * Controls the Mac: "brightness"/"volume" (value 0-100), "mute" (on), "lock",
     * "sleep_display", "hotspot" (on: join this phone's hotspot over ADB / leave it).
     */
    @Serializable @SerialName("mac_cmd")
    data class MacCmd(val cmd: String, val value: Int? = null, val on: Boolean? = null) : Msg()

    // ---- phone → Mac: trackpad (units are Mac points, acceleration already applied) ----

    @Serializable @SerialName("tp_move")
    data class TpMove(val dx: Double, val dy: Double) : Msg()

    /** button: "left" or "right". */
    @Serializable @SerialName("tp_button")
    data class TpButton(val button: String, val down: Boolean) : Msg()

    @Serializable @SerialName("tp_click")
    data class TpClick(val button: String, val count: Int) : Msg()

    /** Natural direction: content follows the fingers. */
    @Serializable @SerialName("tp_scroll")
    data class TpScroll(val dx: Double, val dy: Double) : Msg()

    /** "mission_control", "app_expose", "space_left", "space_right", "show_desktop". */
    @Serializable @SerialName("tp_gesture")
    data class TpGesture(val name: String) : Msg()

    /** "return", "delete", "escape", "tab", "left", "right", "up", "down", "space". */
    @Serializable @SerialName("tp_key")
    data class TpKey(val key: String) : Msg()

    @Serializable @SerialName("tp_text")
    data class TpText(val text: String) : Msg()

    // ---- Mac → phone ----

    /** index −1 = tap the notification itself. */
    @Serializable @SerialName("notif_action")
    data class DoNotifAction(val key: String, val index: Int, val reply: String? = null) : Msg()

    @Serializable @SerialName("notif_dismiss")
    data class DismissNotif(val key: String) : Msg()

    @Serializable @SerialName("ring")
    data class Ring(val on: Boolean) : Msg()

    @Serializable @SerialName("request_status")
    data object RequestStatus : Msg()

    /**
     * The Mac's own state, for the phone's Mac tab. kind: "laptop"/"desktop". netType:
     * "wifi", "ethernet", "hotspot", "none". brightness is null when the Mac can't read it.
     */
    @Serializable @SerialName("mac_state")
    data class MacState(
        val name: String,
        val kind: String = "laptop",
        val battery: Int? = null,
        val charging: Boolean = false,
        val brightness: Int? = null,
        val volume: Int = 0,
        val muted: Boolean = false,
        val netType: String = "none",
        val netName: String? = null,
        val hotspotAvailable: Boolean = false,
        val onHotspot: Boolean = false,
        /** Instant Hotspot on the Mac: "off", "joining", "on" or "leaving". */
        val hotspotState: String = "off",
        /** The Mac's Bluetooth address, so the phone can pair with it for call audio. */
        val btAddress: String? = null,
    ) : Msg()

    /** The Mac's desktop wallpaper, JPEG ≤ 640 px; null when the Mac can't get it (drop any saved one). */
    @Serializable @SerialName("mac_wallpaper")
    data class MacWallpaper(val jpeg: String? = null) : Msg()

    /** cmd: "toggle", "play", "pause", "next", "prev", "seek" (with position in ms). */
    @Serializable @SerialName("media_cmd")
    data class MediaCmd(val cmd: String, val position: Long = 0) : Msg()

    @Serializable @SerialName("set_volume")
    data class SetVolume(val value: Int) : Msg()

    @Serializable @SerialName("set_ringer")
    data class SetRinger(val mode: String) : Msg()

    @Serializable @SerialName("set_dnd")
    data class SetDnd(val on: Boolean) : Msg()

    @Serializable @SerialName("set_torch")
    data class SetTorch(val on: Boolean) : Msg()

    @Serializable @SerialName("open_url")
    data class OpenUrl(val url: String) : Msg()

    /** Mac → phone: ask the user to turn the hotspot on (Tandem can't without adb); the Mac then joins it. */
    @Serializable @SerialName("hotspot_prompt")
    data object HotspotPrompt : Msg()

    /**
     * Mac → phone: the key for the hotspot helper the Mac started on the phone over adb. The
     * helper keeps running after adb goes away; the phone app talks to it on loopback.
     */
    @Serializable @SerialName("hotspot_key")
    data class HotspotKey(val token: String) : Msg()

    /** Mac → phone: "start", "stop" or "status" the hotspot, through the helper. */
    @Serializable @SerialName("hotspot_ctl")
    data class HotspotCtl(val action: String) : Msg()

    /**
     * Mac → phone: "lock" or "screenshot" through the helper, for when the Mac has no adb
     * (the phone is the hotspot and has no Wi-Fi, so Wireless debugging is off). A screenshot
     * comes back as a file named "Phone Screenshot …". "mirror <scrcpy-version> <codec> <fps>
     * <max-size> <audio 0|1>" starts screen mirroring through the helper; the reply is
     * "mirror <port> <key-hex>": the Mac connects to the phone's link address on that port
     * and seals the streams with the key (see the helper's Mirror class).
     */
    @Serializable @SerialName("phone_ctl")
    data class PhoneCtl(val action: String) : Msg()

    /** Phone → Mac: how a [PhoneCtl] went: "ok", "sent", "mirror …", "unavailable" or "error …". */
    @Serializable @SerialName("phone_ctl_reply")
    data class PhoneCtlReply(val action: String, val result: String) : Msg()

    /** Phone → Mac: the helper's answer ("on <ssid-hex> <pass-hex>", "off", "error …"), or "unavailable". */
    @Serializable @SerialName("hotspot_reply")
    data class HotspotReply(val action: String, val result: String) : Msg()

    /** Phone → Mac: the user is turning the hotspot on from the phone; join it when it's up. */
    @Serializable @SerialName("hotspot_wanted")
    data object HotspotWanted : Msg()

    // ---- Calls (v1.7) ----

    @Serializable
    data class ContactNumber(val number: String, val label: String = "")

    /** waVoice / waVideo: the contact's WhatsApp call entries (Android contacts data row ids), if they use WhatsApp. */
    @Serializable
    data class Contact(
        val name: String,
        val numbers: List<ContactNumber>,
        val starred: Boolean = false,
        val waVoice: Long? = null,
        val waVideo: Long? = null,
    )

    /** Phone → Mac: the phone's contacts (names and numbers only), on connect and when they change. */
    @Serializable @SerialName("contacts")
    data class Contacts(val list: List<Contact>) : Msg()

    /** type: "in", "out", "missed", "rejected"; at: epoch ms; duration in seconds. */
    @Serializable
    data class RecentCall(
        val number: String,
        val name: String? = null,
        val type: String,
        val at: Long,
        val duration: Long = 0,
        /** null: a phone call; "whatsapp": a WhatsApp call (from its notifications). */
        val app: String? = null,
        val video: Boolean = false,
    )

    /** Phone → Mac: the latest calls, on connect and after each call. */
    @Serializable @SerialName("recents")
    data class Recents(val list: List<RecentCall>) : Msg()

    /** Phone → Mac: the call right now. state: "ringing", "dialing", "active", "idle"; since: epoch ms. */
    @Serializable @SerialName("call")
    data class CallState(
        val state: String,
        val number: String? = null,
        val name: String? = null,
        val since: Long = 0,
        /** null: a phone call; "whatsapp": a WhatsApp call, answered / ended through its notification. */
        val app: String? = null,
        val video: Boolean = false,
    ) : Msg()

    /** Mac → phone: pair with the Mac over Bluetooth for call audio (the phone asks the user). */
    @Serializable @SerialName("bt_pair")
    data class BtPair(val address: String) : Msg()

    /** Phone → Mac: the phone is paired with the Mac; [name] is its Bluetooth name, to find it. */
    @Serializable @SerialName("bt_paired")
    data class BtPaired(val name: String) : Msg()

    /**
     * Mac → phone, while the link runs over Bluetooth: join the Mac's Wi-Fi so the link can
     * move to it (the phone asks with one tap). No password: the Mac only knows ones it got
     * from the phone's own saved networks, so the phone switches to its saved copy.
     */
    @Serializable @SerialName("join_wifi")
    data class JoinWifi(val ssid: String) : Msg()

    /**
     * Phone → Mac, as the first frame on an extra connection: this is data lane [index] for
     * the link, not a new link. File pieces are spread across lanes (one TCP connection is
     * capped well below the Wi-Fi link by many routers; several in parallel aren't).
     */
    @Serializable @SerialName("lane")
    data class Lane(val index: Int) : Msg()

    /** Phone → Mac: a diagnostic line for the Mac's log (no personal data). */
    @Serializable @SerialName("debug")
    data class Debug(val text: String) : Msg()

    /** Mac → phone. action: "dial" (with number), "answer", "end", "silence", "wa_call" (with dataId, video). */
    @Serializable @SerialName("call_cmd")
    data class CallCmd(val action: String, val number: String? = null, val dataId: Long? = null, val video: Boolean = false) : Msg()

    // ---- Handoff (v1.5), both directions ----

    /**
     * What the user is doing on the sending device that the other one could continue: the
     * page open in the frontmost browser. url null = nothing to continue. title may be null
     * (the receiver can fetch it); app is the browser's name. Your place on the page:
     * quote = the start of the line at the top of the screen (opened as a text fragment),
     * time = seconds into the video (YouTube's t=), both optional.
     */
    @Serializable @SerialName("handoff")
    data class Handoff(
        val url: String? = null,
        val title: String? = null,
        val app: String? = null,
        val quote: String? = null,
        val time: Int? = null,
    ) : Msg()

    /**
     * The page in the sender's frontmost browser is in an incognito/private window. Sent
     * instead of [Handoff] (which then goes out with url null): the receiver must not show,
     * log or store the address, only offer to open it in a private window there. Its own
     * type, so a receiver that doesn't know it drops it rather than showing it. url null =
     * no private page any more. app: the browser it's in ("Chrome", "Brave"…), so the
     * receiver opens it privately in the same browser when it has it.
     */
    @Serializable @SerialName("handoff_private")
    data class PrivateHandoff(val url: String? = null, val app: String? = null) : Msg()

    /**
     * Whether someone is using the sending device right now (phone: unlocked and screen on;
     * Mac: input in the last 15 s and not locked). Handoff offers itself on the device you
     * pick up only when the other one has just been put down.
     */
    @Serializable @SerialName("presence")
    data class Presence(val active: Boolean) : Msg()

    // ---- Mac → phone: browsing the phone's shared storage (paths are absolute, under /storage/emulated/0) ----

    @Serializable @SerialName("fs_list")
    data class FsList(val req: Int, val path: String) : Msg()

    @Serializable @SerialName("fs_get")
    data class FsGet(val req: Int, val path: String) : Msg()

    @Serializable @SerialName("fs_thumb")
    data class FsThumb(val req: Int, val path: String, val size: Int = 256) : Msg()

    @Serializable @SerialName("fs_mkdir")
    data class FsMkdir(val req: Int, val path: String) : Msg()

    @Serializable @SerialName("fs_delete")
    data class FsDelete(val req: Int, val path: String) : Msg()

    @Serializable @SerialName("fs_rename")
    data class FsRename(val req: Int, val path: String, val to: String) : Msg()

    // ---- phone → Mac: replies ----

    /** error: null, "no_access" (All files access not granted), "not_found", "bad_path", "truncated", … */
    @Serializable @SerialName("fs_list_result")
    data class FsListResult(val req: Int, val path: String, val entries: List<FsEntry> = emptyList(), val error: String? = null) : Msg()

    @Serializable @SerialName("fs_thumb_result")
    data class FsThumbResult(val req: Int, val jpeg: String? = null) : Msg()

    @Serializable @SerialName("fs_result")
    data class FsResult(val req: Int, val ok: Boolean, val error: String? = null) : Msg()

    // ---- Continuity Camera (v1.12) ----

    /**
     * Mac → phone: ask the phone to take a photo ("photo") or scan a document ("document")
     * and stream the result back as a normal file transfer carrying [req].
     */
    @Serializable @SerialName("camera_request")
    data class CameraRequest(val req: Int, val mode: String = "photo") : Msg()

    /** Phone → Mac: status for a [CameraRequest]: "opened", "cancelled", or "error". */
    @Serializable @SerialName("camera_result")
    data class CameraResult(val req: Int, val status: String, val error: String? = null) : Msg()

    // ---- Agent Approvals (v1.13) ----

    /**
     * Mac → phone: an AI agent on the Mac (Claude, Antigravity, Codex, Groq, …) is waiting for
     * approval. The phone shows an actionable notification with Approve / Deny buttons.
     */
    @Serializable @SerialName("agent_approval")
    data class AgentApproval(
        val id: String,
        val agent: String,
        val title: String,
        val detail: String = "",
        val allowLabel: String = "Approve",
        val denyLabel: String = "Deny",
    ) : Msg()

    /** Mac → phone: the approval was already resolved on the Mac (or timed out); dismiss it. */
    @Serializable @SerialName("agent_approval_dismiss")
    data class AgentApprovalDismiss(val id: String) : Msg()

    /** Phone → Mac: user tapped Approve or Deny on the phone. */
    @Serializable @SerialName("agent_approval_reply")
    data class AgentApprovalReply(val id: String, val approved: Boolean) : Msg()

    // ---- both ----

    /** Sets the receiver's clipboard. The receiver must not echo it back. */
    @Serializable @SerialName("clipboard")
    data class Clipboard(val text: String) : Msg()

    /**
     * Rich clipboard (v1.12): an image (PNG or JPEG, base64, ≤ ~2 MiB raw) copied on the
     * sender. [hash] is the SHA-256 hex of the image bytes so neither side echoes it back.
     */
    @Serializable @SerialName("clipboard_image")
    data class ClipboardImage(val data: String, val mime: String = "image/png", val hash: String = "") : Msg()

    /**
     * [req] marks a reply to `fs_get` (phone → Mac). To the phone, [dir] means "save into
     * this folder" (a browsed upload: no animation, reply `fs_result` with [req], or the id
     * when there's no req).
     */
    @Serializable @SerialName("file_start")
    data class FileStart(
        val id: Int,
        val name: String,
        val size: Long,
        val mime: String,
        val req: Int? = null,
        val dir: String? = null,
    ) : Msg()

    @Serializable @SerialName("file_end")
    data class FileEnd(val id: Int) : Msg()

    @Serializable @SerialName("file_cancel")
    data class FileCancel(val id: Int) : Msg()

    @Serializable @SerialName("ping")
    data object Ping : Msg()

    @Serializable @SerialName("pong")
    data object Pong : Msg()
}

@Serializable
data class FsEntry(val name: String, val dir: Boolean, val size: Long, val mtime: Long, val mime: String? = null)

@Serializable
data class NotifAction(val index: Int, val title: String, val reply: Boolean)

fun Msg.encode(): String = LinkJson.encodeToString(Msg.serializer(), this)
fun decodeMsg(text: String): Msg? = runCatching { LinkJson.decodeFromString(Msg.serializer(), text) }.getOrNull()
