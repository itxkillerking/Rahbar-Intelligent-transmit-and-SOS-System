package com.example.rahbar

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.speech.tts.TextToSpeech
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import java.util.Locale

object SosAlarmController {
    private const val TAG = "SosAlarmController"
    const val CHANNEL_ID = "rahbar_sos_critical"
    const val RESOLVED_CHANNEL_ID = "rahbar_sos_resolved"
    const val NOTIFICATION_ID = 9911
    const val RESOLVED_NOTIFICATION_ID = 9915
    const val ACTION_SOS_RESOLVED = "com.example.rahbar.ACTION_SOS_RESOLVED"
    const val ACTION_SILENCE_ALERT = "com.example.rahbar.ACTION_SILENCE_ALERT"

    const val EXTRA_WARD_ID = "open_ward_id"
    const val EXTRA_WARD_NAME = "open_ward_name"
    const val EXTRA_WARD_LABEL = "open_ward_label"
    const val EXTRA_TRIP_ID = "sos_trip_id"
    const val EXTRA_TRIGGERED_AT = "sos_triggered_at"

    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var isAlertActive = false

    private var mediaPlayer: MediaPlayer? = null
    private var vibrator: Vibrator? = null
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var priorAlarmVolume: Int? = null

    private val ttsLoopRunnable = object : Runnable {
        override fun run() {
            if (!isAlertActive) return
            speakAlertPhrase()
            mainHandler.postDelayed(this, 4500L)
        }
    }

    @Synchronized
    fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return

        val channel = NotificationChannel(
            CHANNEL_ID,
            "RAHBAR SOS Emergency Alerts",
            NotificationManager.IMPORTANCE_HIGH
        ).apply {
            description = "Critical guardian SOS wake alerts"
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            setBypassDnd(true)
            // Alarm sound and vibration waveform are controlled directly by SosAlarmController
            // so acknowledgment silences both immediately without fighting notification chimes.
            setSound(null, null)
            enableVibration(false)
        }
        manager.createNotificationChannel(channel)
    }

    @Synchronized
    fun startAlert(
        context: Context,
        wardId: String,
        wardName: String,
        wardLabel: String,
        tripId: String,
        triggeredAt: String,
    ) {
        val appCtx = context.applicationContext
        ensureChannel(appCtx)

        try {
            NotificationManagerCompat.from(appCtx).cancel(RESOLVED_NOTIFICATION_ID)
        } catch (_: Exception) {
        }

        isAlertActive = true
        boostAlarmVolume(appCtx)
        startAlarmMediaPlayer(appCtx)
        startContinuousVibration(appCtx)
        startAsyncTtsLoop(appCtx)
        postOngoingAlarmNotification(
            context = appCtx,
            wardId = wardId,
            wardName = wardName,
            wardLabel = wardLabel,
            tripId = tripId,
            triggeredAt = triggeredAt,
        )
    }

    @Synchronized
    fun stopAlert(context: Context) {
        val appCtx = context.applicationContext
        isAlertActive = false
        mainHandler.removeCallbacks(ttsLoopRunnable)

        try {
            mediaPlayer?.let { player ->
                if (player.isPlaying) {
                    player.stop()
                }
                player.reset()
                player.release()
            }
        } catch (exc: Exception) {
            Log.w(TAG, "Error stopping alarm media player", exc)
        } finally {
            mediaPlayer = null
        }

        try {
            vibrator?.cancel()
        } catch (exc: Exception) {
            Log.w(TAG, "Error cancelling vibration", exc)
        }

        try {
            tts?.stop()
            tts?.shutdown()
        } catch (exc: Exception) {
            Log.w(TAG, "Error shutting down TTS", exc)
        } finally {
            tts = null
            ttsReady = false
        }

        restoreAlarmVolume(appCtx)

        try {
            NotificationManagerCompat.from(appCtx).cancel(NOTIFICATION_ID)
        } catch (exc: Exception) {
            Log.w(TAG, "Error cancelling SOS notification", exc)
        }
    }

    fun postSosResolvedNotification(
        context: Context,
        wardId: String,
        wardName: String,
        wardLabel: String,
    ) {
        val appCtx = context.applicationContext
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager =
                appCtx.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            if (manager != null && manager.getNotificationChannel(RESOLVED_CHANNEL_ID) == null) {
                val resolvedChannel = NotificationChannel(
                    RESOLVED_CHANNEL_ID,
                    "RAHBAR SOS Updates",
                    NotificationManager.IMPORTANCE_DEFAULT,
                ).apply {
                    description = "Confirmation notices when a protected member stops SOS"
                    lockscreenVisibility = Notification.VISIBILITY_PUBLIC
                }
                manager.createNotificationChannel(resolvedChannel)
            }
        }

        val displayWard = wardName.trim().ifEmpty { "Protected Member" }
        val message = "$displayWard has stopped the emergency alert"
        val subText = if (wardLabel.isNotBlank()) "$wardLabel • Marked safe" else "Marked safe"

        val openIntent = buildTrackLiveMainIntent(
            context = appCtx,
            wardId = wardId,
            wardName = displayWard,
            wardLabel = wardLabel,
        )
        val openPendingIntent = PendingIntent.getActivity(
            appCtx,
            9916,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val notification = NotificationCompat.Builder(appCtx, RESOLVED_CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle("SOS Resolved — Marked safe")
            .setContentText(message)
            .setSubText(subText)
            .setStyle(NotificationCompat.BigTextStyle().bigText("$message ($subText)"))
            .setCategory(NotificationCompat.CATEGORY_STATUS)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setOngoing(false)
            .setAutoCancel(true)
            .setContentIntent(openPendingIntent)
            .build()

        try {
            NotificationManagerCompat.from(appCtx).notify(RESOLVED_NOTIFICATION_ID, notification)
        } catch (exc: SecurityException) {
            Log.w(TAG, "POST_NOTIFICATIONS permission not granted", exc)
        } catch (exc: Exception) {
            Log.w(TAG, "Failed to post SOS resolved notification", exc)
        }
    }

    private fun boostAlarmVolume(context: Context) {
        try {
            val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
            if (priorAlarmVolume == null) {
                priorAlarmVolume = audioManager.getStreamVolume(AudioManager.STREAM_ALARM)
            }
            val maxVol = audioManager.getStreamMaxVolume(AudioManager.STREAM_ALARM)
            audioManager.setStreamVolume(AudioManager.STREAM_ALARM, maxVol, 0)
        } catch (exc: Exception) {
            Log.w(TAG, "Unable to boost alarm volume (DND/OEM policy): ${exc.message}")
        }
    }

    private fun restoreAlarmVolume(context: Context) {
        val saved = priorAlarmVolume ?: return
        priorAlarmVolume = null
        try {
            val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
            audioManager.setStreamVolume(AudioManager.STREAM_ALARM, saved, 0)
        } catch (exc: Exception) {
            Log.w(TAG, "Unable to restore alarm volume: ${exc.message}")
        }
    }

    private fun startAlarmMediaPlayer(context: Context) {
        if (mediaPlayer?.isPlaying == true) return
        try {
            mediaPlayer?.release()
            mediaPlayer = null

            val alarmUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
                ?: return

            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ALARM)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()

            val player = MediaPlayer().apply {
                setAudioAttributes(attrs)
                setDataSource(context, alarmUri)
                isLooping = true
                setVolume(1.0f, 1.0f)
                prepare()
                start()
            }
            mediaPlayer = player
        } catch (exc: Exception) {
            Log.w(TAG, "Failed to start MediaPlayer alarm tone", exc)
        }
    }

    private fun startContinuousVibration(context: Context) {
        try {
            val vib = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager
                vm?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            } ?: return
            vibrator = vib

            val pattern = longArrayOf(0L, 700L, 300L)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val effect = VibrationEffect.createWaveform(pattern, 0)
                val vAttrs = VibrationAttributes.Builder()
                    .setUsage(VibrationAttributes.USAGE_ALARM)
                    .build()
                vib.vibrate(effect, vAttrs)
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val effect = VibrationEffect.createWaveform(pattern, 0)
                val aAttrs = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ALARM)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
                @Suppress("DEPRECATION")
                vib.vibrate(effect, aAttrs)
            } else {
                @Suppress("DEPRECATION")
                vib.vibrate(pattern, 0)
            }
        } catch (exc: Exception) {
            Log.w(TAG, "Failed to start alarm vibration", exc)
        }
    }

    private fun startAsyncTtsLoop(context: Context) {
        if (tts != null) {
            if (ttsReady) {
                mainHandler.removeCallbacks(ttsLoopRunnable)
                mainHandler.post(ttsLoopRunnable)
            }
            return
        }

        try {
            tts = TextToSpeech(context) { status ->
                if (status == TextToSpeech.SUCCESS && isAlertActive) {
                    ttsReady = true
                    tts?.setLanguage(Locale.US)
                    tts?.setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_ALARM)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                            .build()
                    )
                    mainHandler.removeCallbacks(ttsLoopRunnable)
                    mainHandler.post(ttsLoopRunnable)
                }
            }
        } catch (exc: Exception) {
            Log.w(TAG, "Failed to initialize TTS", exc)
        }
    }

    private fun speakAlertPhrase() {
        val engine = tts ?: return
        if (!ttsReady || !isAlertActive) return
        try {
            val params = Bundle().apply {
                putInt(TextToSpeech.Engine.KEY_PARAM_STREAM, AudioManager.STREAM_ALARM)
                putFloat(TextToSpeech.Engine.KEY_PARAM_VOLUME, 1.0f)
            }
            engine.speak("Rahbar Emergency Alert", TextToSpeech.QUEUE_FLUSH, params, "rahbar_sos_tts")
        } catch (exc: Exception) {
            Log.w(TAG, "Error speaking TTS emergency alert", exc)
        }
    }

    fun buildPopupIntent(
        context: Context,
        wardId: String,
        wardName: String,
        wardLabel: String,
        tripId: String,
        triggeredAt: String,
    ): Intent {
        return Intent(context, SosAlertPopupActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_SINGLE_TOP or
                Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(EXTRA_WARD_ID, wardId)
            putExtra(EXTRA_WARD_NAME, wardName)
            putExtra(EXTRA_WARD_LABEL, wardLabel)
            putExtra(EXTRA_TRIP_ID, tripId)
            putExtra(EXTRA_TRIGGERED_AT, triggeredAt)
        }
    }

    fun buildTrackLiveMainIntent(
        context: Context,
        wardId: String,
        wardName: String,
        wardLabel: String,
    ): Intent {
        return Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_SINGLE_TOP or
                Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(EXTRA_WARD_ID, wardId)
            putExtra(EXTRA_WARD_NAME, wardName)
            putExtra(EXTRA_WARD_LABEL, wardLabel)
        }
    }

    private fun postOngoingAlarmNotification(
        context: Context,
        wardId: String,
        wardName: String,
        wardLabel: String,
        tripId: String,
        triggeredAt: String,
    ) {
        val popupIntent = buildPopupIntent(
            context = context,
            wardId = wardId,
            wardName = wardName,
            wardLabel = wardLabel,
            tripId = tripId,
            triggeredAt = triggeredAt,
        )
        val popupPendingIntent = PendingIntent.getActivity(
            context,
            9912,
            popupIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val trackIntent = buildTrackLiveMainIntent(
            context = context,
            wardId = wardId,
            wardName = wardName,
            wardLabel = wardLabel,
        )
        val trackPendingIntent = PendingIntent.getActivity(
            context,
            9913,
            trackIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val silenceIntent = Intent(context, SosAlertActionReceiver::class.java).apply {
            action = ACTION_SILENCE_ALERT
        }
        val silencePendingIntent = PendingIntent.getBroadcast(
            context,
            9914,
            silenceIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val subtitle = if (wardLabel.isNotBlank()) {
            "$wardName ($wardLabel) needs immediate help!"
        } else {
            "$wardName needs immediate help!"
        }

        val notification = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_dialog_alert)
            .setContentTitle("RAHBAR EMERGENCY ALERT")
            .setContentText(subtitle)
            .setStyle(NotificationCompat.BigTextStyle().bigText(subtitle))
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .setAutoCancel(false)
            .setContentIntent(trackPendingIntent)
            .setFullScreenIntent(popupPendingIntent, true)
            .addAction(android.R.drawable.ic_menu_mylocation, "Track Live", trackPendingIntent)
            .addAction(android.R.drawable.ic_lock_silent_mode, "Silence", silencePendingIntent)
            .build()

        try {
            NotificationManagerCompat.from(context).notify(NOTIFICATION_ID, notification)
        } catch (exc: SecurityException) {
            Log.w(TAG, "POST_NOTIFICATIONS permission not granted", exc)
        } catch (exc: Exception) {
            Log.w(TAG, "Failed to post SOS notification", exc)
        }
    }
}
