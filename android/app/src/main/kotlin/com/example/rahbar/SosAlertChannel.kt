package com.example.rahbar

import android.Manifest
import android.app.Activity
import android.app.KeyguardManager
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

class SosAlertChannel private constructor(
    private val appContext: Context,
) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL_NAME = "com.rahbar/sos_alert"

        @Volatile
        private var activeInstance: WeakReference<SosAlertChannel>? = null

        @Volatile
        private var pendingNavigation: Map<String, String>? = null

        fun registerWith(
            context: Context,
            activity: Activity,
            messenger: BinaryMessenger,
        ): SosAlertChannel {
            val instance = SosAlertChannel(context.applicationContext)
            instance.attachActivity(activity)
            val channel = MethodChannel(messenger, CHANNEL_NAME)
            instance.channel = channel
            channel.setMethodCallHandler(instance)
            activeInstance = WeakReference(instance)
            return instance
        }

        fun notifyTokenRefreshed(token: String) {
            val inst = activeInstance?.get() ?: return
            inst.mainHandler.post {
                inst.channel?.invokeMethod("onFcmTokenRefreshed", token)
            }
        }

        fun notifySosResolved(
            wardId: String,
            wardName: String,
            wardLabel: String,
        ) {
            val inst = activeInstance?.get() ?: return
            val payload = mapOf(
                "wardId" to wardId,
                "wardName" to wardName.ifEmpty { "Protected Member" },
                "wardLabel" to wardLabel,
            )
            inst.mainHandler.post {
                inst.channel?.invokeMethod("onSosResolved", payload)
            }
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var activityRef: WeakReference<Activity>? = null
    private var channel: MethodChannel? = null

    fun attachActivity(activity: Activity) {
        activityRef = WeakReference(activity)
    }

    fun handleLaunchIntent(intent: Intent?) {
        val wardId = intent?.getStringExtra(SosAlarmController.EXTRA_WARD_ID)?.trim().orEmpty()
        if (wardId.isEmpty()) return

        val wardName = intent?.getStringExtra(SosAlarmController.EXTRA_WARD_NAME)?.trim().orEmpty()
        val wardLabel = intent?.getStringExtra(SosAlarmController.EXTRA_WARD_LABEL)?.trim().orEmpty()

        // Consume extras so repeated configuration changes don't re-trigger navigation.
        intent?.removeExtra(SosAlarmController.EXTRA_WARD_ID)
        intent?.removeExtra(SosAlarmController.EXTRA_WARD_NAME)
        intent?.removeExtra(SosAlarmController.EXTRA_WARD_LABEL)

        SosAlarmController.stopAlert(appContext)
        dismissKeyguardIfLocked()

        val payload = mapOf(
            "wardId" to wardId,
            "wardName" to wardName.ifEmpty { "Protected Member" },
            "wardLabel" to wardLabel,
        )
        pendingNavigation = payload

        mainHandler.post {
            channel?.invokeMethod("openWardLiveViewer", payload)
        }
    }

    private fun dismissKeyguardIfLocked() {
        val activity = activityRef?.get() ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val km = activity.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager ?: return
            if (km.isKeyguardLocked) {
                try {
                    km.requestDismissKeyguard(activity, null)
                } catch (_: Exception) {
                }
            }
        }
    }

    fun dispose() {
        channel?.setMethodCallHandler(null)
        channel = null
        activityRef = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getPendingAlertNavigation" -> {
                val payload = pendingNavigation
                pendingNavigation = null
                result.success(payload)
            }

            "getCachedFcmToken" -> {
                result.success(RahbarFirebaseMessagingService.getCachedToken(appContext))
            }

            "checkAlertPermissions" -> {
                result.success(buildPermissionStatusMap())
            }

            "openPermissionSettings" -> {
                val target = call.argument<String>("target").orEmpty()
                result.success(openTargetSettings(target))
            }

            "triggerTestSosPopup" -> {
                val wardId = call.argument<String>("wardId")?.trim().orEmpty().ifEmpty { "test-ward-001" }
                val wardName = call.argument<String>("wardName")?.trim().orEmpty().ifEmpty { "Test Ward Alert" }
                val wardLabel = call.argument<String>("wardLabel")?.trim().orEmpty().ifEmpty { "Protected Member" }
                val isoNow = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US).apply {
                    timeZone = TimeZone.getTimeZone("UTC")
                }.format(Date())

                SosAlarmController.startAlert(
                    context = appContext,
                    wardId = wardId,
                    wardName = wardName,
                    wardLabel = wardLabel,
                    tripId = "test-sos-trip",
                    triggeredAt = isoNow,
                )

                val popupIntent = SosAlarmController.buildPopupIntent(
                    context = appContext,
                    wardId = wardId,
                    wardName = wardName,
                    wardLabel = wardLabel,
                    tripId = "test-sos-trip",
                    triggeredAt = isoNow,
                )
                val hostActivity = activityRef?.get()
                if (hostActivity != null) {
                    hostActivity.startActivity(popupIntent)
                } else {
                    appContext.startActivity(popupIntent)
                }
                result.success(true)
            }

            "stopSosAlarm" -> {
                SosAlarmController.stopAlert(appContext)
                appContext.sendBroadcast(
                    Intent(SosAlarmController.ACTION_SOS_RESOLVED).apply {
                        setPackage(appContext.packageName)
                    }
                )
                result.success(true)
            }

            else -> result.notImplemented()
        }
    }

    private fun buildPermissionStatusMap(): Map<String, Any> {
        val notificationsGranted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(
                appContext,
                Manifest.permission.POST_NOTIFICATIONS,
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }

        val overlayGranted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Settings.canDrawOverlays(appContext)
        } else {
            true
        }

        val fullScreenIntentGranted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val nm = appContext.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            nm?.canUseFullScreenIntent() ?: true
        } else {
            true
        }

        val batteryOptimizationIgnored = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val pm = appContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
            pm?.isIgnoringBatteryOptimizations(appContext.packageName) ?: false
        } else {
            true
        }

        return mapOf(
            "notifications" to notificationsGranted,
            "overlay" to overlayGranted,
            "fullScreenIntent" to fullScreenIntentGranted,
            "batteryOptimization" to batteryOptimizationIgnored,
            "manufacturer" to Build.MANUFACTURER.lowercase(Locale.US),
            "sdkInt" to Build.VERSION.SDK_INT,
        )
    }

    private fun openTargetSettings(target: String): Boolean {
        val packageUri = Uri.parse("package:${appContext.packageName}")
        val intent: Intent? = when (target) {
            "overlay" -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, packageUri)
                } else {
                    null
                }
            }

            "full_screen_intent" -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                    Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT, packageUri)
                } else {
                    Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                        putExtra(Settings.EXTRA_APP_PACKAGE, appContext.packageName)
                    }
                }
            }

            "battery_optimization" -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, packageUri)
                } else {
                    null
                }
            }

            "notifications" -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                        putExtra(Settings.EXTRA_APP_PACKAGE, appContext.packageName)
                    }
                } else {
                    Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, packageUri)
                }
            }

            "xos_autostart" -> resolveOemAutoStartIntent()
                ?: Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, packageUri)

            else -> Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, packageUri)
        }

        val targetIntent = intent ?: Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, packageUri)
        return tryLaunch(targetIntent) ||
            tryLaunch(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, packageUri))
    }

    private fun resolveOemAutoStartIntent(): Intent? {
        val candidates = listOf(
            ComponentName("com.transsion.phonemaster", "com.transsion.phonemaster.autorun.AutoRunActivity"),
            ComponentName("com.transsion.phonemaster", "com.cyin.himgr.autostart.AutoStartActivity"),
            ComponentName("com.iqoo.secure", "com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity"),
            ComponentName("com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity"),
            ComponentName("com.samsung.android.lool", "com.samsung.android.sm.battery.ui.BatteryActivity"),
        )
        val pm = appContext.packageManager
        for (component in candidates) {
            val probe = Intent().setComponent(component)
            if (pm.resolveActivity(probe, PackageManager.MATCH_DEFAULT_ONLY) != null) {
                return probe
            }
        }
        return null
    }

    private fun tryLaunch(intent: Intent): Boolean {
        return try {
            val host = activityRef?.get()
            if (host != null) {
                host.startActivity(intent)
            } else {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                appContext.startActivity(intent)
            }
            true
        } catch (_: Exception) {
            false
        }
    }
}
