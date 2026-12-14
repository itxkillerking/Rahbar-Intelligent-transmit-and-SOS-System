package com.example.rahbar

import android.content.Intent
import android.os.Build
import android.provider.Settings
import android.util.Log
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

class RahbarFirebaseMessagingService : FirebaseMessagingService() {

    companion object {
        private const val TAG = "RahbarFCMService"
        private const val PREFS_NAME = "rahbar_sos_alert_prefs"
        private const val KEY_FCM_TOKEN = "fcm_token"

        fun getCachedToken(context: android.content.Context): String? {
            return context.getSharedPreferences(PREFS_NAME, MODE_PRIVATE)
                .getString(KEY_FCM_TOKEN, null)
        }
    }

    override fun onNewToken(token: String) {
        super.onNewToken(token)
        val clean = token.trim()
        if (clean.isNotEmpty()) {
            getSharedPreferences(PREFS_NAME, MODE_PRIVATE)
                .edit()
                .putString(KEY_FCM_TOKEN, clean)
                .apply()
            SosAlertChannel.notifyTokenRefreshed(clean)
        }
    }

    override fun onMessageReceived(message: RemoteMessage) {
        super.onMessageReceived(message)
        val data = message.data
        val type = data["type"]?.trim() ?: return

        when (type) {
            "sos_alert" -> handleSosAlert(data)
            "sos_resolved" -> handleSosResolved(data)
        }
    }

    private fun handleSosAlert(data: Map<String, String>) {
        val wardId = data["ward_id"]?.trim().orEmpty()
        val wardName = data["ward_name"]?.trim().orEmpty().ifEmpty { "Protected Member" }
        val wardLabel = data["ward_label"]?.trim().orEmpty()
        val tripId = data["trip_id"]?.trim().orEmpty()
        val triggeredAt = data["triggered_at"]?.trim().orEmpty()

        SosAlarmController.startAlert(
            context = this,
            wardId = wardId,
            wardName = wardName,
            wardLabel = wardLabel,
            tripId = tripId,
            triggeredAt = triggeredAt,
        )

        val canOverlay = Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
            Settings.canDrawOverlays(this)
        if (canOverlay) {
            try {
                val popupIntent = SosAlarmController.buildPopupIntent(
                    context = this,
                    wardId = wardId,
                    wardName = wardName,
                    wardLabel = wardLabel,
                    tripId = tripId,
                    triggeredAt = triggeredAt,
                )
                startActivity(popupIntent)
            } catch (exc: Exception) {
                Log.w(TAG, "Direct popup launch fell back to fullScreenIntent: ${exc.message}")
            }
        }
    }

    private fun handleSosResolved(data: Map<String, String>) {
        val wardId = data["ward_id"]?.trim().orEmpty()
        val wardName = data["ward_name"]?.trim().orEmpty().ifEmpty { "Protected Member" }
        val wardLabel = data["ward_label"]?.trim().orEmpty()

        SosAlarmController.stopAlert(this)
        SosAlarmController.postSosResolvedNotification(
            context = this,
            wardId = wardId,
            wardName = wardName,
            wardLabel = wardLabel,
        )
        SosAlertChannel.notifySosResolved(
            wardId = wardId,
            wardName = wardName,
            wardLabel = wardLabel,
        )
        sendBroadcast(
            Intent(SosAlarmController.ACTION_SOS_RESOLVED).apply {
                setPackage(packageName)
                putExtra(SosAlarmController.EXTRA_WARD_ID, wardId)
                putExtra(SosAlarmController.EXTRA_WARD_NAME, wardName)
                putExtra(SosAlarmController.EXTRA_WARD_LABEL, wardLabel)
            }
        )
    }
}
