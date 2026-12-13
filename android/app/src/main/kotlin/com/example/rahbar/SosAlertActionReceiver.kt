package com.example.rahbar

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class SosAlertActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action == SosAlarmController.ACTION_SILENCE_ALERT) {
            SosAlarmController.stopAlert(context)
            context.sendBroadcast(
                Intent(SosAlarmController.ACTION_SOS_RESOLVED).apply {
                    setPackage(context.packageName)
                }
            )
        }
    }
}
