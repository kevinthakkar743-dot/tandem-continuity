package com.tandem.app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import com.tandem.shared.Msg
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * Mac agent approvals (PLAN.md v1.13): when Claude, Antigravity, Codex, Groq, etc. need
 * approval on the Mac, Tandem posts an actionable notification with Approve / Deny buttons
 * and surfaces pending prompts inside the app.
 */
object AgentApprovals {
    private const val CHANNEL = "approvals"
    const val EXTRA_ID = "approval_id"
    const val EXTRA_APPROVED = "approved"

    private val _pending = MutableStateFlow<List<Msg.AgentApproval>>(emptyList())
    val pending: StateFlow<List<Msg.AgentApproval>> = _pending

    private fun notifId(id: String): Int = 0x7b00 + (id.hashCode() and 0x0fff)

    fun show(c: Context, msg: Msg.AgentApproval) {
        _pending.value = listOf(msg) + _pending.value.filter { it.id != msg.id }
        if (!NotificationManagerCompat.from(c).areNotificationsEnabled()) return
        val nm = c.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(
            NotificationChannel(CHANNEL, "Mac agent approvals", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "Approve or deny AI agent prompts from your Mac"
            },
        )
        val nid = notifId(msg.id)
        val allowIntent = Intent(c, ApprovalReceiver::class.java).apply {
            action = "com.tandem.app.APPROVAL_ALLOW.${msg.id}"
            putExtra(EXTRA_ID, msg.id)
            putExtra(EXTRA_APPROVED, true)
        }
        val denyIntent = Intent(c, ApprovalReceiver::class.java).apply {
            action = "com.tandem.app.APPROVAL_DENY.${msg.id}"
            putExtra(EXTRA_ID, msg.id)
            putExtra(EXTRA_APPROVED, false)
        }
        val allowPi = PendingIntent.getBroadcast(c, nid * 2, allowIntent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val denyPi = PendingIntent.getBroadcast(c, nid * 2 + 1, denyIntent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val openPi = PendingIntent.getActivity(
            c,
            nid,
            Intent(c, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val header = if (msg.agent.isNotBlank()) "${msg.agent} needs approval" else "Approval needed on your Mac"
        val summary = msg.title.ifBlank { msg.detail }.ifBlank { "Waiting for your approval" }
        val fullBody = listOf(msg.title, msg.detail).filter { it.isNotBlank() }.distinct().joinToString("\n")

        val builder = NotificationCompat.Builder(c, CHANNEL)
            .setSmallIcon(R.drawable.ic_tandem)
            .setContentTitle(header)
            .setContentText(summary)
            .setContentIntent(openPi)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_STATUS)
            .setAutoCancel(true)
            .setTimeoutAfter(180_000)
            .addAction(0, msg.allowLabel.ifBlank { "Approve" }, allowPi)
            .addAction(0, msg.denyLabel.ifBlank { "Deny" }, denyPi)
        if (fullBody.isNotBlank()) {
            builder.setStyle(NotificationCompat.BigTextStyle().bigText(fullBody))
        }
        nm.notify(nid, builder.build())
    }

    fun dismiss(c: Context, id: String) {
        _pending.value = _pending.value.filter { it.id != id }
        c.getSystemService(NotificationManager::class.java).cancel(notifId(id))
    }

    fun reply(c: Context, id: String, approved: Boolean) {
        dismiss(c, id)
        Link.send(Msg.AgentApprovalReply(id = id, approved = approved))
    }

    fun clearAll(c: Context) {
        val nm = c.getSystemService(NotificationManager::class.java)
        _pending.value.forEach { nm.cancel(notifId(it.id)) }
        _pending.value = emptyList()
    }
}

class ApprovalReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val id = intent.getStringExtra(AgentApprovals.EXTRA_ID) ?: return
        val approved = intent.getBooleanExtra(AgentApprovals.EXTRA_APPROVED, false)
        Link.start(context)
        AgentApprovals.reply(context, id, approved)
    }
}
