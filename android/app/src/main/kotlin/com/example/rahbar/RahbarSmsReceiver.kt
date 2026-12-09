package com.example.rahbar

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.provider.Telephony

/**
 * Listens strictly for incoming `RHB|` protocol SMS packets and ignores all
 * unrelated personal, OTP, or banking SMS messages.
 */
class RahbarSmsReceiver : BroadcastReceiver() {

    companion object {
        private const val PROTOCOL_PREFIX = "RHB|"

        @Volatile
        var liveSmsSink: ((Map<String, Any>) -> Unit)? = null
    }

    override fun onReceive(context: Context?, intent: Intent?) {
        if (context == null || intent == null) return
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return

        val messages = Telephony.Sms.Intents.getMessagesFromIntent(intent)
        if (messages.isNullOrEmpty()) return

        // Group segments by sender in arrival order.
        val groupedBodies = LinkedHashMap<String, StringBuilder>()
        val latestTimestampBySender = HashMap<String, Long>()
        for (sms in messages) {
            val sender = sms.displayOriginatingAddress ?: sms.originatingAddress ?: ""
            val part = sms.displayMessageBody ?: sms.messageBody ?: ""
            val builder = groupedBodies.getOrPut(sender) { StringBuilder() }
            builder.append(part)
            val msgTs = sms.timestampMillis
            val prevTs = latestTimestampBySender[sender] ?: 0L
            if (msgTs > prevTs) {
                latestTimestampBySender[sender] = msgTs
            }
        }

        for ((sender, builder) in groupedBodies) {
            val trimmedBody = builder.toString().trim()
            if (!trimmedBody.startsWith(PROTOCOL_PREFIX)) {
                continue
            }
            val ts = latestTimestampBySender[sender]
                ?.takeIf { it > 0L }
                ?: System.currentTimeMillis()

            RahbarSmsBuffer.append(
                context = context,
                senderPhone = sender,
                body = trimmedBody,
                receivedAtUtcMs = ts,
            )

            liveSmsSink?.invoke(
                mapOf(
                    "senderPhone" to sender,
                    "body" to trimmedBody,
                    "receivedAtUtcMs" to ts,
                ),
            )
        }
    }
}
