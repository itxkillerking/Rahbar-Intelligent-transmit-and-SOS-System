package com.example.rahbar

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

/**
 * Lightweight SharedPreferences ring buffer (max 20 entries) retaining incoming
 * `RHB|` SMS packets that arrive while the Guardian UI is closed or backgrounded.
 */
object RahbarSmsBuffer {
    private const val PREFS_NAME = "rahbar_offline_sms_buffer_v1"
    private const val KEY_ITEMS = "incoming_packets_json"
    private const val MAX_ENTRIES = 20

    private val lock = Any()

    fun append(
        context: Context,
        senderPhone: String,
        body: String,
        receivedAtUtcMs: Long,
    ) {
        synchronized(lock) {
            val prefs = context.applicationContext.getSharedPreferences(
                PREFS_NAME,
                Context.MODE_PRIVATE,
            )
            val raw = prefs.getString(KEY_ITEMS, null)
            val array = if (!raw.isNullOrEmpty()) {
                try {
                    JSONArray(raw)
                } catch (_: Exception) {
                    JSONArray()
                }
            } else {
                JSONArray()
            }

            val entry = JSONObject().apply {
                put("senderPhone", senderPhone)
                put("body", body)
                put("receivedAtUtcMs", receivedAtUtcMs)
            }
            array.put(entry)

            // Trim oldest entries if above ring capacity.
            val trimmed = JSONArray()
            val startIdx = (array.length() - MAX_ENTRIES).coerceAtLeast(0)
            for (i in startIdx until array.length()) {
                trimmed.put(array.get(i))
            }

            prefs.edit().putString(KEY_ITEMS, trimmed.toString()).apply()
        }
    }

    fun drainAll(context: Context): List<Map<String, Any>> {
        synchronized(lock) {
            val prefs = context.applicationContext.getSharedPreferences(
                PREFS_NAME,
                Context.MODE_PRIVATE,
            )
            val raw = prefs.getString(KEY_ITEMS, null)
            if (raw.isNullOrEmpty()) {
                return emptyList()
            }

            val out = mutableListOf<Map<String, Any>>()
            try {
                val array = JSONArray(raw)
                for (i in 0 until array.length()) {
                    val obj = array.optJSONObject(i) ?: continue
                    val sender = obj.optString("senderPhone", "")
                    val body = obj.optString("body", "")
                    val ts = obj.optLong("receivedAtUtcMs", 0L)
                    if (body.isNotEmpty()) {
                        out.add(
                            mapOf(
                                "senderPhone" to sender,
                                "body" to body,
                                "receivedAtUtcMs" to ts,
                            ),
                        )
                    }
                }
            } catch (_: Exception) {
                // Ignore corrupted buffer entries cleanly.
            } finally {
                prefs.edit().remove(KEY_ITEMS).apply()
            }
            return out
        }
    }
}
