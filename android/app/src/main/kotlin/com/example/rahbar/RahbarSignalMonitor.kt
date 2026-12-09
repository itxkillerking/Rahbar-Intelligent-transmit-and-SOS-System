package com.example.rahbar

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.telephony.PhoneStateListener
import android.telephony.SignalStrength
import android.telephony.TelephonyCallback
import android.telephony.TelephonyManager
import io.flutter.plugin.common.EventChannel

/**
 * Streams Android cellular signal strength bars (0..4, or -1 if unavailable)
 * over an EventChannel using TelephonyCallback on Android 12+ with PhoneStateListener
 * fallback on older APIs.
 */
class RahbarSignalMonitor(
    private val appContext: Context,
) : EventChannel.StreamHandler {

    private val telephonyManager: TelephonyManager? =
        appContext.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    private var telephonyCallback: Any? = null
    @Suppress("DEPRECATION")
    private var legacyListener: PhoneStateListener? = null

    fun getCurrentSignalLevel(): Int {
        return try {
            val manager = telephonyManager ?: return -1
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                manager.signalStrength?.level?.coerceIn(0, 4) ?: -1
            } else {
                -1
            }
        } catch (_: Exception) {
            -1
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        stopListeningInternal()
        eventSink = events
        if (events == null) return

        // Emit immediate initial level snapshot.
        mainHandler.post {
            eventSink?.success(getCurrentSignalLevel())
        }

        val manager = telephonyManager ?: return
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val callback = object : TelephonyCallback(),
                    TelephonyCallback.SignalStrengthsListener {
                    override fun onSignalStrengthsChanged(signalStrength: SignalStrength) {
                        val level = signalStrength.level.coerceIn(0, 4)
                        mainHandler.post {
                            eventSink?.success(level)
                        }
                    }
                }
                manager.registerTelephonyCallback(appContext.mainExecutor, callback)
                telephonyCallback = callback
            } else {
                @Suppress("DEPRECATION")
                val listener = object : PhoneStateListener() {
                    @Deprecated("Deprecated in Java")
                    override fun onSignalStrengthsChanged(signalStrength: SignalStrength?) {
                        val level = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && signalStrength != null) {
                            signalStrength.level.coerceIn(0, 4)
                        } else {
                            -1
                        }
                        mainHandler.post {
                            eventSink?.success(level)
                        }
                    }
                }
                @Suppress("DEPRECATION")
                manager.listen(listener, PhoneStateListener.LISTEN_SIGNAL_STRENGTHS)
                legacyListener = listener
            }
        } catch (_: SecurityException) {
            // Permission or telephony unavailability leaves stream silent safely.
        } catch (_: Exception) {
            // Ignore emulator/tablet telephony gaps cleanly.
        }
    }

    override fun onCancel(arguments: Any?) {
        stopListeningInternal()
    }

    fun dispose() {
        stopListeningInternal()
    }

    private fun stopListeningInternal() {
        val manager = telephonyManager
        if (manager != null) {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && telephonyCallback != null) {
                    manager.unregisterTelephonyCallback(telephonyCallback as TelephonyCallback)
                } else if (legacyListener != null) {
                    @Suppress("DEPRECATION")
                    manager.listen(legacyListener, PhoneStateListener.LISTEN_NONE)
                }
            } catch (_: Exception) {
                // Best-effort unregister.
            }
        }
        telephonyCallback = null
        legacyListener = null
        eventSink = null
    }
}
