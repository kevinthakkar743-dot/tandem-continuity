package com.tandem.app

import com.tandem.shared.Msg
import com.tandem.shared.decodeMsg
import com.tandem.shared.encode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ProtocolTest {
    @Test fun wireNames() {
        assertEquals("""{"t":"ping"}""", Msg.Ping.encode())
        assertEquals("""{"t":"file_start","id":3,"name":"a.txt","size":5,"mime":"text/plain","req":null,"dir":null}""", Msg.FileStart(3, "a.txt", 5, "text/plain").encode())
        assertEquals(Msg.FsRename(7, "/storage/emulated/0/a", "/storage/emulated/0/b"), decodeMsg("""{"t":"fs_rename","req":7,"path":"/storage/emulated/0/a","to":"/storage/emulated/0/b"}"""))
        assertEquals(Msg.FileStart(4, "x.pdf", 9, "application/pdf", dir = "/storage/emulated/0/Documents"), decodeMsg("""{"t":"file_start","id":4,"name":"x.pdf","size":9,"mime":"application/pdf","dir":"/storage/emulated/0/Documents"}"""))
        assertEquals(Msg.DoNotifAction("k", -1, null), decodeMsg("""{"t":"notif_action","key":"k","index":-1,"reply":null,"extra":1}"""))
        assertEquals(Msg.MacWallpaper(null), decodeMsg("""{"t":"mac_wallpaper","jpeg":null}"""))
        assertEquals(Msg.Clipboard("hi"), decodeMsg("""{"t":"clipboard","text":"hi"}"""))
        assertEquals(
            """{"t":"clipboard_image","data":"AA==","mime":"image/png","hash":"abc"}""",
            Msg.ClipboardImage("AA==", "image/png", "abc").encode(),
        )
        assertEquals(
            Msg.ClipboardImage("AA==", "image/jpeg", "deadbeef"),
            decodeMsg("""{"t":"clipboard_image","data":"AA==","mime":"image/jpeg","hash":"deadbeef"}"""),
        )
        assertEquals(
            """{"t":"camera_request","req":42,"mode":"document"}""",
            Msg.CameraRequest(42, "document").encode(),
        )
        assertEquals(
            Msg.CameraRequest(7, "photo"),
            decodeMsg("""{"t":"camera_request","req":7}"""),
        )
        assertEquals(
            """{"t":"camera_result","req":42,"status":"cancelled","error":null}""",
            Msg.CameraResult(42, "cancelled").encode(),
        )
        assertEquals(
            """{"t":"agent_approval","id":"a1","agent":"Claude","title":"Run command","detail":"git push","allowLabel":"Approve","denyLabel":"Deny"}""",
            Msg.AgentApproval("a1", "Claude", "Run command", "git push").encode(),
        )
        assertEquals(
            Msg.AgentApprovalReply("a1", true),
            decodeMsg("""{"t":"agent_approval_reply","id":"a1","approved":true}"""),
        )
        assertEquals(
            Msg.AgentApprovalDismiss("a1"),
            decodeMsg("""{"t":"agent_approval_dismiss","id":"a1"}"""),
        )
        assertEquals("""{"t":"tp_move","dx":1.5,"dy":-2.0}""", Msg.TpMove(1.5, -2.0).encode())
        assertEquals(
            """{"t":"phone_state","volume":40,"ringer":"vibrate","dnd":false,"dndAccess":true,"torch":false,"hotspot":false,"ips":[]}""",
            Msg.PhoneState(40, "vibrate", dnd = false, dndAccess = true, torch = false).encode(),
        )
        assertEquals(
            """{"t":"security_code","code":"482913","key":"k","pkg":"p","app":"Messages","title":""}""",
            Msg.SecurityCode("482913", "k", "p", "Messages").encode(),
        )
        assertEquals(Msg.MediaCmd("seek", 61_000), decodeMsg("""{"t":"media_cmd","cmd":"seek","position":61000}"""))
        assertEquals(Msg.SetRinger("silent"), decodeMsg("""{"t":"set_ringer","mode":"silent"}"""))
        assertEquals("""{"t":"mac_cmd","cmd":"volume","value":40,"on":null}""", Msg.MacCmd("volume", value = 40).encode())
        assertEquals(
            Msg.MacState("Mac", "laptop", 81, true, null, 30, false, "wifi", "Home", hotspotAvailable = true, onHotspot = false),
            decodeMsg(
                """{"t":"mac_state","name":"Mac","kind":"laptop","battery":81,"charging":true,"brightness":null,"volume":30,""" +
                    """"muted":false,"netType":"wifi","netName":"Home","hotspotAvailable":true,"onHotspot":false}""",
            ),
        )
    }

    @Test fun pairingUri() {
        val key = ByteArray(32) { it.toByte() }
        val k = java.util.Base64.getUrlEncoder().withoutPadding().encodeToString(key)
        val p = Pairing.parse("tandem://pair?id=0a1b2c3d&k=$k&h=192.168.1.20&p=47801&n=Alex%27s%20MacBook%20Pro")!!
        assertEquals(Pairing("0a1b2c3d", key, "192.168.1.20", 47801, "Alex's MacBook Pro"), p)
        assertNull(Pairing.parse("tandem://pair?id=XYZ&k=$k&h=1.2.3.4&p=47801&n=x"))
        assertNull(Pairing.parse("https://example.com/?id=0a1b2c3d"))
    }
}
