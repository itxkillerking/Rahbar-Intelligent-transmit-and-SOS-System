package com.example.rahbar

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.core.location.LocationManagerCompat
import androidx.core.os.CancellationSignal
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Platform channel bridge between Flutter location services and RahbarLocationService.
 */
class RahbarLocationChannel private constructor(
    private val appContext: Context,
) : MethodChannel.MethodCallHandler {

    companion object {
        private const val TAG = "RAHBAR_LOCATION"
        private const val METHOD_CHANNEL = "rahbar/location_service"
        private const val EVENT_CHANNEL = "rahbar/location_service/updates"
        private const val SINGLE_FIX_TIMEOUT_MS = 5000L

        fun registerWith(context: Context, messenger: BinaryMessenger) {
            val channelHandler = RahbarLocationChannel(context.applicationContext)
            MethodChannel(messenger, METHOD_CHANNEL).setMethodCallHandler(channelHandler)

            EventChannel(messenger, EVENT_CHANNEL).setStreamHandler(
                object : EventChannel.StreamHandler {
                    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                        channelHandler.setEventSink(events)
                    }

                    override fun onCancel(arguments: Any?) {
                        channelHandler.setEventSink(null)
                    }
                },
            )
        }
    }

    private val locationManager: LocationManager =
        appContext.getSystemService(Context.LOCATION_SERVICE) as LocationManager
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    private fun setEventSink(sink: EventChannel.EventSink?) {
        eventSink = sink
        if (sink != null) {
            RahbarLocationService.onEventCallback = { event ->
                mainHandler.post {
                    eventSink?.success(event)
                }
            }
        } else {
            RahbarLocationService.onEventCallback = null
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "checkReadiness" -> result.success(buildReadinessMap())
            "getSingleFix" -> handleGetSingleFix(result)
            "startTrackingService" -> handleStartTracking(result)
            "pauseTrackingService" -> handlePauseTracking(result)
            "resumeTrackingService" -> handleResumeTracking(result)
            "stopTrackingService" -> handleStopTracking(result)
            "openLocationSettings" -> handleOpenLocationSettings(result)
            else -> result.notImplemented()
        }
    }

    private fun buildReadinessMap(): Map<String, Any?> {
        val fineGranted = hasFineLocation()
        val coarseGranted = hasCoarseLocation()
        val notifGranted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(
                appContext,
                Manifest.permission.POST_NOTIFICATIONS,
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }

        val areNotifsEnabled = NotificationManagerCompat.from(appContext).areNotificationsEnabled()

        return mapOf(
            "hasFineLocation" to fineGranted,
            "hasCoarseLocation" to coarseGranted,
            "hasNotificationPermission" to (notifGranted && areNotifsEnabled),
            "areNotificationsEnabled" to areNotifsEnabled,
            "isLocationEnabled" to LocationManagerCompat.isLocationEnabled(locationManager),
            "isServiceRunning" to RahbarLocationService.isRunning,
            "isPaused" to RahbarLocationService.isPaused,
        )
    }

    @SuppressLint("MissingPermission")
    private fun handleGetSingleFix(result: MethodChannel.Result) {
        if (!hasFineLocation() && !hasCoarseLocation()) {
            result.success(null)
            return
        }
        if (!LocationManagerCompat.isLocationEnabled(locationManager)) {
            result.success(null)
            return
        }

        val recent = findBestLastKnownLocation(maxAgeMs = RahbarLocationService.LAST_KNOWN_MAX_AGE_MS)
        if (recent != null) {
            result.success(RahbarLocationService.serializeLocation(recent))
            return
        }

        val provider = selectSingleFixProvider()
        if (provider == null) {
            val fallback = findBestLastKnownLocation(maxAgeMs = null)
            result.success(fallback?.let { RahbarLocationService.serializeLocation(it) })
            return
        }

        val completed = AtomicBoolean(false)
        val cancellationSignal = CancellationSignal()

        val timeoutRunnable = Runnable {
            if (completed.compareAndSet(false, true)) {
                cancellationSignal.cancel()
                val fallback = findBestLastKnownLocation(maxAgeMs = null)
                result.success(fallback?.let { RahbarLocationService.serializeLocation(it) })
            }
        }
        mainHandler.postDelayed(timeoutRunnable, SINGLE_FIX_TIMEOUT_MS)

        try {
            LocationManagerCompat.getCurrentLocation(
                locationManager,
                provider,
                cancellationSignal,
                ContextCompat.getMainExecutor(appContext),
            ) { location ->
                mainHandler.removeCallbacks(timeoutRunnable)
                if (completed.compareAndSet(false, true)) {
                    val chosen = location ?: findBestLastKnownLocation(maxAgeMs = null)
                    result.success(chosen?.let { RahbarLocationService.serializeLocation(it) })
                }
            }
        } catch (_: Exception) {
            mainHandler.removeCallbacks(timeoutRunnable)
            if (completed.compareAndSet(false, true)) {
                val fallback = findBestLastKnownLocation(maxAgeMs = null)
                result.success(fallback?.let { RahbarLocationService.serializeLocation(it) })
            }
        }
    }

    private fun handleStartTracking(result: MethodChannel.Result) {
        if (!hasFineLocation() && !hasCoarseLocation()) {
            result.error("PERMISSION_DENIED", "Location permission is required to start tracking.", null)
            return
        }
        if (!LocationManagerCompat.isLocationEnabled(locationManager)) {
            result.error("LOCATION_DISABLED", "Location services are disabled on this device.", null)
            return
        }

        val intent = Intent(appContext, RahbarLocationService::class.java).apply {
            action = RahbarLocationService.ACTION_START
        }

        try {
            Log.d(
                TAG,
                "Dispatching startTrackingService (fine=${hasFineLocation()}, notifEnabled=${NotificationManagerCompat.from(appContext).areNotificationsEnabled()})",
            )
            ContextCompat.startForegroundService(appContext, intent)
            result.success(true)
        } catch (se: SecurityException) {
            Log.e(TAG, "startTrackingService SecurityException: ${se.message}", se)
            result.error("FGS_SECURITY_ERROR", se.message ?: "Unable to start location service.", null)
        } catch (ise: IllegalStateException) {
            Log.e(TAG, "startTrackingService IllegalStateException: ${ise.message}", ise)
            result.error("FGS_STATE_ERROR", ise.message ?: "Foreground service start blocked.", null)
        }
    }

    private fun handlePauseTracking(result: MethodChannel.Result) {
        if (!RahbarLocationService.isRunning) {
            result.success(false)
            return
        }

        val intent = Intent(appContext, RahbarLocationService::class.java).apply {
            action = RahbarLocationService.ACTION_PAUSE
        }

        try {
            Log.d(TAG, "Dispatching pauseTrackingService")
            appContext.startService(intent)
            result.success(true)
        } catch (e: Exception) {
            Log.e(TAG, "pauseTrackingService error: ${e.message}", e)
            result.error("PAUSE_ERROR", e.message ?: "Unable to pause location service.", null)
        }
    }

    private fun handleResumeTracking(result: MethodChannel.Result) {
        if (!hasFineLocation() && !hasCoarseLocation()) {
            result.error("PERMISSION_DENIED", "Location permission is required to resume tracking.", null)
            return
        }
        if (!LocationManagerCompat.isLocationEnabled(locationManager)) {
            result.error("LOCATION_DISABLED", "Location services are disabled on this device.", null)
            return
        }

        val intent = Intent(appContext, RahbarLocationService::class.java).apply {
            action = RahbarLocationService.ACTION_RESUME
        }

        try {
            Log.d(TAG, "Dispatching resumeTrackingService (isRunning=${RahbarLocationService.isRunning})")
            if (RahbarLocationService.isRunning) {
                appContext.startService(intent)
            } else {
                ContextCompat.startForegroundService(appContext, intent)
            }
            result.success(true)
        } catch (se: SecurityException) {
            Log.e(TAG, "resumeTrackingService SecurityException: ${se.message}", se)
            result.error("FGS_SECURITY_ERROR", se.message ?: "Unable to resume location service.", null)
        } catch (ise: IllegalStateException) {
            Log.e(TAG, "resumeTrackingService IllegalStateException: ${ise.message}", ise)
            result.error("FGS_STATE_ERROR", ise.message ?: "Foreground service resume blocked.", null)
        }
    }

    private fun handleStopTracking(result: MethodChannel.Result) {
        try {
            if (RahbarLocationService.isRunning || RahbarLocationService.isPaused) {
                Log.d(TAG, "Dispatching stopTrackingService")
                appContext.stopService(Intent(appContext, RahbarLocationService::class.java))
            }
            result.success(true)
        } catch (e: Exception) {
            Log.e(TAG, "stopTrackingService error: ${e.message}", e)
            result.error("STOP_ERROR", e.message ?: "Unable to stop location service.", null)
        }
    }

    private fun handleOpenLocationSettings(result: MethodChannel.Result) {
        try {
            val intent = Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            appContext.startActivity(intent)
            result.success(true)
        } catch (e: Exception) {
            result.success(false)
        }
    }

    private fun selectSingleFixProvider(): String? {
        val allProviders = try {
            locationManager.allProviders
        } catch (_: Exception) {
            emptyList()
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            allProviders.contains(LocationManager.FUSED_PROVIDER) &&
            isProviderEnabledSafe(LocationManager.FUSED_PROVIDER)
        ) {
            return LocationManager.FUSED_PROVIDER
        }
        if (hasFineLocation() &&
            allProviders.contains(LocationManager.GPS_PROVIDER) &&
            isProviderEnabledSafe(LocationManager.GPS_PROVIDER)
        ) {
            return LocationManager.GPS_PROVIDER
        }
        if (allProviders.contains(LocationManager.NETWORK_PROVIDER) &&
            isProviderEnabledSafe(LocationManager.NETWORK_PROVIDER)
        ) {
            return LocationManager.NETWORK_PROVIDER
        }
        return null
    }

    @SuppressLint("MissingPermission")
    private fun findBestLastKnownLocation(maxAgeMs: Long?): Location? {
        val allProviders = try {
            locationManager.allProviders
        } catch (_: Exception) {
            emptyList()
        }

        val candidates = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            allProviders.contains(LocationManager.FUSED_PROVIDER)
        ) {
            candidates.add(LocationManager.FUSED_PROVIDER)
        }
        if (hasFineLocation() && allProviders.contains(LocationManager.GPS_PROVIDER)) {
            candidates.add(LocationManager.GPS_PROVIDER)
        }
        if (allProviders.contains(LocationManager.NETWORK_PROVIDER)) {
            candidates.add(LocationManager.NETWORK_PROVIDER)
        }
        if (allProviders.contains(LocationManager.PASSIVE_PROVIDER)) {
            candidates.add(LocationManager.PASSIVE_PROVIDER)
        }

        val now = System.currentTimeMillis()
        var best: Location? = null
        for (provider in candidates) {
            val loc = try {
                locationManager.getLastKnownLocation(provider)
            } catch (_: SecurityException) {
                null
            } catch (_: IllegalArgumentException) {
                null
            }
            if (loc != null) {
                if (maxAgeMs != null) {
                    val age = now - loc.time
                    if (age !in -5_000L..maxAgeMs) continue
                }
                if (best == null || loc.time > best.time) {
                    best = loc
                }
            }
        }
        return best
    }

    private fun isProviderEnabledSafe(provider: String): Boolean {
        return try {
            locationManager.isProviderEnabled(provider)
        } catch (_: Exception) {
            false
        }
    }

    private fun hasFineLocation(): Boolean {
        return ContextCompat.checkSelfPermission(
            appContext,
            Manifest.permission.ACCESS_FINE_LOCATION,
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun hasCoarseLocation(): Boolean {
        return ContextCompat.checkSelfPermission(
            appContext,
            Manifest.permission.ACCESS_COARSE_LOCATION,
        ) == PackageManager.PERMISSION_GRANTED
    }
}
