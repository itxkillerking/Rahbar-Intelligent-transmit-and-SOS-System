package com.example.rahbar

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.telephony.SmsManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

/**
 * Platform channel bridge exposing runtime SMS permissions, single-part SMS batch
 * sending, buffered incoming `RHB|` SMS recovery, and live cellular signal strength.
 */
class RahbarSmsBridge private constructor(
    private val appContext: Context,
) : MethodChannel.MethodCallHandler {

    companion object {
        const val METHOD_CHANNEL = "rahbar/offline_sms"
        const val INCOMING_EVENT_CHANNEL = "rahbar/offline_sms/incoming"
        const val SIGNAL_EVENT_CHANNEL = "rahbar/offline_sms/signal"
        const val REQUEST_CODE_SMS_PERMISSIONS = 4401
        private const val MAX_SMS_CHARS = 160

        fun registerWith(
            context: Context,
            activity: Activity,
            messenger: BinaryMessenger,
        ): RahbarSmsBridge {
            val bridge = RahbarSmsBridge(context.applicationContext)
            bridge.attachActivity(activity)

            MethodChannel(messenger, METHOD_CHANNEL).setMethodCallHandler(bridge)

            EventChannel(messenger, INCOMING_EVENT_CHANNEL).setStreamHandler(
                object : EventChannel.StreamHandler {
                    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                        bridge.setIncomingSmsSink(events)
                    }

                    override fun onCancel(arguments: Any?) {
                        bridge.setIncomingSmsSink(null)
                    }
                },
            )

            EventChannel(messenger, SIGNAL_EVENT_CHANNEL)
                .setStreamHandler(bridge.signalMonitor)

            return bridge
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val signalMonitor = RahbarSignalMonitor(appContext)
    private var activityRef: WeakReference<Activity>? = null

    @Volatile
    private var incomingSmsSink: EventChannel.EventSink? = null

    @Volatile
    private var pendingPermissionResult: MethodChannel.Result? = null

    fun attachActivity(activity: Activity) {
        activityRef = WeakReference(activity)
    }

    private fun setIncomingSmsSink(sink: EventChannel.EventSink?) {
        incomingSmsSink = sink
        if (sink != null) {
            RahbarSmsReceiver.liveSmsSink = { payload ->
                mainHandler.post {
                    incomingSmsSink?.success(payload)
                }
            }
        } else {
            RahbarSmsReceiver.liveSmsSink = null
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "hasSmsPermissions" -> result.success(hasSmsPermissions())
            "requestSmsPermissions" -> handleRequestSmsPermissions(result)
            "sendSmsBatch" -> handleSendSmsBatch(call, result)
            "getCurrentSignalLevel" -> result.success(signalMonitor.getCurrentSignalLevel())
            "drainBufferedIncomingSms" -> result.success(RahbarSmsBuffer.drainAll(appContext))
            else -> result.notImplemented()
        }
    }

    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != REQUEST_CODE_SMS_PERMISSIONS) return false
        val pending = pendingPermissionResult
        pendingPermissionResult = null
        pending?.success(hasSmsPermissions())
        return true
    }

    fun dispose() {
        RahbarSmsReceiver.liveSmsSink = null
        incomingSmsSink = null
        signalMonitor.dispose()
        pendingPermissionResult = null
    }

    private fun hasSendSmsPermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            appContext,
            Manifest.permission.SEND_SMS,
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun hasReceiveSmsPermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            appContext,
            Manifest.permission.RECEIVE_SMS,
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun hasSmsPermissions(): Boolean {
        return hasSendSmsPermission() && hasReceiveSmsPermission()
    }

    private fun handleRequestSmsPermissions(result: MethodChannel.Result) {
        if (hasSmsPermissions()) {
            result.success(true)
            return
        }
        val activity = activityRef?.get()
        if (activity == null) {
            result.success(false)
            return
        }

        // Complete any stale prior request cleanly.
        pendingPermissionResult?.success(false)
        pendingPermissionResult = result

        ActivityCompat.requestPermissions(
            activity,
            arrayOf(
                Manifest.permission.SEND_SMS,
                Manifest.permission.RECEIVE_SMS,
            ),
            REQUEST_CODE_SMS_PERMISSIONS,
        )
    }

    private fun handleSendSmsBatch(call: MethodCall, result: MethodChannel.Result) {
        val rawRecipients = call.argument<List<*>>("recipients") ?: emptyList<Any>()
        val recipients = rawRecipients.mapNotNull { it?.toString()?.trim() }
            .filter { it.isNotEmpty() }
        val message = call.argument<String>("message") ?: ""

        if (message.isEmpty() ||
            message.length > MAX_SMS_CHARS ||
            !message.all { it.code in 0x20..0x7E }
        ) {
            result.success(
                mapOf(
                    "sentCount" to 0,
                    "failedRecipients" to recipients,
                    "error" to "invalid_sms_payload",
                ),
            )
            return
        }

        if (!hasSendSmsPermission()) {
            result.success(
                mapOf(
                    "sentCount" to 0,
                    "failedRecipients" to recipients,
                    "error" to "missing_send_sms_permission",
                ),
            )
            return
        }

        val smsManager: SmsManager? = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                appContext.getSystemService(SmsManager::class.java)
            } else {
                @Suppress("DEPRECATION")
                SmsManager.getDefault()
            }
        } catch (_: Exception) {
            null
        }

        if (smsManager == null) {
            result.success(
                mapOf(
                    "sentCount" to 0,
                    "failedRecipients" to recipients,
                    "error" to "sms_manager_unavailable",
                ),
            )
            return
        }

        var sentCount = 0
        val failedRecipients = mutableListOf<String>()
        for (recipient in recipients) {
            try {
                smsManager.sendTextMessage(recipient, null, message, null, null)
                sentCount++
            } catch (_: SecurityException) {
                failedRecipients.add(recipient)
            } catch (_: Exception) {
                failedRecipients.add(recipient)
            }
        }

        result.success(
            mapOf(
                "sentCount" to sentCount,
                "failedRecipients" to failedRecipients,
                "error" to null,
            ),
        )
    }
}
