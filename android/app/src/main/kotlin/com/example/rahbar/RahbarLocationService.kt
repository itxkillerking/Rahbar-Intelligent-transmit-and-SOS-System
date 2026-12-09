package com.example.rahbar

import android.Manifest
import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.location.LocationRequest
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import androidx.core.location.LocationCompat
import androidx.core.location.LocationManagerCompat
import androidx.core.os.CancellationSignal
import android.util.Log

/**
 * Dedicated location foreground service for RahbAR trip tracking.
 * Strictly isolated from RahbarProtectionService (specialUse) to comply with Android 14-17 FGS rules.
 */
class RahbarLocationService : Service() {

    companion object {
        const val ACTION_START = "com.example.rahbar.location.ACTION_START"
        const val ACTION_PAUSE = "com.example.rahbar.location.ACTION_PAUSE"
        const val ACTION_RESUME = "com.example.rahbar.location.ACTION_RESUME"
        const val ACTION_STOP = "com.example.rahbar.location.ACTION_STOP"

        private const val TAG = "RAHBAR_LOCATION"
        private const val LEGACY_CHANNEL_ID = "RahbarLocationChannel"
        private const val CHANNEL_ID = "RahbarLocationChannel_v2"
        private const val NOTIFICATION_ID = 1002
        private const val MIN_TIME_MS = 2000L
        private const val MIN_DISTANCE_METERS = 1.0f
        private const val STALL_THRESHOLD_MS = 8_000L
        private const val RECOVERY_INTERVAL_MS = 4_000L
        const val LAST_KNOWN_MAX_AGE_MS = 30_000L
        const val LAST_KNOWN_MAX_ACCURACY_METERS = 35.0f

        @Volatile
        var isRunning: Boolean = false
            private set

        @Volatile
        var isPaused: Boolean = false
            private set

        @Volatile
        var onEventCallback: ((Map<String, Any?>) -> Unit)? = null

        fun serializeLocation(location: Location): Map<String, Any?> {
            return mapOf(
                "type" to "location",
                "latitude" to location.latitude,
                "longitude" to location.longitude,
                "accuracyMeters" to if (location.hasAccuracy()) location.accuracy.toDouble() else null,
                "altitudeMeters" to if (location.hasAltitude()) location.altitude else null,
                "speedMetersPerSec" to if (location.hasSpeed()) location.speed.toDouble() else null,
                "headingDegrees" to if (location.hasBearing()) location.bearing.toDouble() else null,
                "timestampMs" to if (location.time > 0L) location.time else System.currentTimeMillis(),
                "provider" to (location.provider ?: "unknown"),
                "isMock" to LocationCompat.isMock(location),
            )
        }
    }

    private lateinit var locationManager: LocationManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private var updatesRegistered = false
    private var lastFixElapsedMs = 0L
    private var lastRecoveryRequestElapsedMs = 0L
    private var activeRecoverySignal: CancellationSignal? = null

    private val stallRecoveryRunnable = object : Runnable {
        override fun run() {
            if (!isRunning || isPaused) return
            val now = SystemClock.elapsedRealtime()
            val stalledForMs = now - lastFixElapsedMs
            if (stalledForMs > STALL_THRESHOLD_MS &&
                now - lastRecoveryRequestElapsedMs >= RECOVERY_INTERVAL_MS
            ) {
                lastRecoveryRequestElapsedMs = now
                triggerActiveLocationRecovery()
            }
            mainHandler.postDelayed(this, 2000L)
        }
    }

    private val locationListener = object : LocationListener {
        override fun onLocationChanged(location: Location) {
            if (!isRunning || isPaused) return
            lastFixElapsedMs = SystemClock.elapsedRealtime()
            dispatchEvent(serializeLocation(location))
        }

        @Deprecated("Deprecated in Java")
        override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {
            // No-op kept for pre-API 29 compatibility.
        }

        override fun onProviderEnabled(provider: String) {
            emitStatusEvent()
        }

        override fun onProviderDisabled(provider: String) {
            emitStatusEvent()
        }
    }

    override fun onCreate() {
        super.onCreate()
        locationManager = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action ?: ACTION_START
        Log.d(TAG, "onStartCommand action=$action, isRunning=$isRunning, isPaused=$isPaused")

        when (action) {
            ACTION_STOP -> {
                stopTrackingInternal()
                stopSelf()
                return START_NOT_STICKY
            }

            ACTION_PAUSE -> {
                if (!isRunning) {
                    Log.d(TAG, "ACTION_PAUSE ignored; service not running")
                    stopSelf()
                    return START_NOT_STICKY
                }
                isPaused = true
                stopLocationUpdates()
                updateNotification(paused = true)
                emitStatusEvent()
                return START_NOT_STICKY
            }

            ACTION_START, ACTION_RESUME -> {
                if (!hasAnyLocationPermission()) {
                    Log.w(TAG, "$action aborted: missing location permission")
                    emitStatusEvent(error = "permission_denied")
                    stopTrackingInternal()
                    stopSelf()
                    return START_NOT_STICKY
                }

                if (!promoteToForeground(paused = false)) {
                    Log.e(TAG, "$action failed: unable to promote service to foreground")
                    emitStatusEvent(error = "foreground_start_failed")
                    stopTrackingInternal()
                    stopSelf()
                    return START_NOT_STICKY
                }

                isRunning = true
                isPaused = false
                emitStatusEvent()

                if (!LocationManagerCompat.isLocationEnabled(locationManager)) {
                    Log.w(TAG, "$action notice: device location services disabled")
                    emitStatusEvent(error = "location_disabled")
                    return START_NOT_STICKY
                }

                emitRecentLastKnownFix()
                startLocationUpdates()
                return START_NOT_STICKY
            }

            else -> return START_NOT_STICKY
        }
    }

    override fun onDestroy() {
        stopTrackingInternal()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun stopTrackingInternal() {
        stopLocationUpdates()
        val wasActive = isRunning || isPaused
        isRunning = false
        isPaused = false
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        Log.d(TAG, "stopTrackingInternal completed (wasActive=$wasActive)")
        if (wasActive) {
            emitStatusEvent()
        }
    }

    private fun promoteToForeground(paused: Boolean): Boolean {
        val notification = buildNotification(paused = paused)
        val notificationsEnabled = NotificationManagerCompat.from(this).areNotificationsEnabled()
        Log.d(
            TAG,
            "promoteToForeground(paused=$paused, channel=$CHANNEL_ID, notificationsEnabled=$notificationsEnabled)",
        )
        return try {
            val fgsType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION
            } else {
                0
            }
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, fgsType)
            true
        } catch (se: SecurityException) {
            Log.e(TAG, "SecurityException in promoteToForeground: ${se.message}", se)
            false
        } catch (ise: IllegalStateException) {
            Log.e(TAG, "IllegalStateException in promoteToForeground: ${ise.message}", ise)
            false
        }
    }

    private fun updateNotification(paused: Boolean) {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        try {
            manager.notify(NOTIFICATION_ID, buildNotification(paused = paused))
            Log.d(TAG, "updateNotification(paused=$paused) dispatched")
        } catch (se: SecurityException) {
            Log.e(TAG, "SecurityException in updateNotification: ${se.message}", se)
        }
    }

    private fun buildNotification(paused: Boolean): Notification {
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
            ?: Intent(this, MainActivity::class.java)
        val pendingIntent = PendingIntent.getActivity(
            this,
            NOTIFICATION_ID,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val title = if (paused) {
            "RahbAR Location Tracking Paused"
        } else {
            "RahbAR Live Location Active"
        }
        val text = if (paused) {
            "Trip tracking is paused. Resume inside Tracking when ready."
        } else {
            "Recording foreground GPS location updates."
        }

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle(title)
            .setContentText(text)
            .setSmallIcon(R.drawable.ic_tracking_notification)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .setCategory(NotificationCompat.CATEGORY_NAVIGATION)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .setContentIntent(pendingIntent)
            .build()
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.deleteNotificationChannel(LEGACY_CHANNEL_ID)
            val channel = NotificationChannel(
                CHANNEL_ID,
                "RahbAR Live Location Tracking",
                NotificationManager.IMPORTANCE_DEFAULT,
            ).apply {
                description = "Foreground GPS updates during active safety trips"
                setSound(null, null)
                enableVibration(false)
                enableLights(false)
                setShowBadge(false)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            }
            manager.createNotificationChannel(channel)
            Log.d(
                TAG,
                "Created channel $CHANNEL_ID (importance=DEFAULT, silent) and removed legacy $LEGACY_CHANNEL_ID",
            )
        }
    }

    @SuppressLint("MissingPermission")
    private fun emitRecentLastKnownFix() {
        if (!hasAnyLocationPermission()) return
        val providers = getCandidateProvidersForLastKnown()
        val now = System.currentTimeMillis()
        var bestRecent: Location? = null

        for (provider in providers) {
            val candidate = try {
                locationManager.getLastKnownLocation(provider)
            } catch (_: SecurityException) {
                null
            } catch (_: IllegalArgumentException) {
                null
            }
            if (candidate != null) {
                val ageMs = now - candidate.time
                val isRecent = ageMs in -5_000L..LAST_KNOWN_MAX_AGE_MS
                val isAccurate = !candidate.hasAccuracy() ||
                    candidate.accuracy <= LAST_KNOWN_MAX_ACCURACY_METERS
                if (isRecent && isAccurate) {
                    if (bestRecent == null || candidate.time > bestRecent.time) {
                        bestRecent = candidate
                    }
                }
            }
        }

        if (bestRecent != null && isRunning && !isPaused) {
            lastFixElapsedMs = SystemClock.elapsedRealtime()
            dispatchEvent(serializeLocation(bestRecent))
        }
    }

    @SuppressLint("MissingPermission")
    private fun startLocationUpdates() {
        if (!hasAnyLocationPermission()) return
        stopLocationUpdates()

        val allProviders = try {
            locationManager.allProviders
        } catch (_: Exception) {
            emptyList()
        }

        var registeredAny = false

        // On API 31+, request explicit HIGH_ACCURACY FUSED_PROVIDER updates when fine
        // location is granted so outdoor trips lock GNSS/hardware Doppler speed quickly.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            hasFinePermission() &&
            allProviders.contains(LocationManager.FUSED_PROVIDER) &&
            isProviderEnabledSafe(LocationManager.FUSED_PROVIDER)
        ) {
            registeredAny = requestHighAccuracyFusedUpdates()
        }

        // Fall back cleanly to GPS_PROVIDER + NETWORK_PROVIDER when FUSED_PROVIDER is unavailable.
        if (!registeredAny) {
            if (hasFinePermission() &&
                allProviders.contains(LocationManager.GPS_PROVIDER) &&
                isProviderEnabledSafe(LocationManager.GPS_PROVIDER)
            ) {
                if (requestUpdatesSafe(LocationManager.GPS_PROVIDER)) {
                    registeredAny = true
                }
            }
            if (allProviders.contains(LocationManager.NETWORK_PROVIDER) &&
                isProviderEnabledSafe(LocationManager.NETWORK_PROVIDER)
            ) {
                if (requestUpdatesSafe(LocationManager.NETWORK_PROVIDER)) {
                    registeredAny = true
                }
            }
        }

        if (!registeredAny &&
            allProviders.contains(LocationManager.PASSIVE_PROVIDER) &&
            isProviderEnabledSafe(LocationManager.PASSIVE_PROVIDER)
        ) {
            registeredAny = requestUpdatesSafe(LocationManager.PASSIVE_PROVIDER)
        }

        updatesRegistered = registeredAny
        if (!registeredAny) {
            emitStatusEvent(error = "no_location_provider")
        } else {
            startStallRecoveryWatchdog()
        }
    }

    private fun startStallRecoveryWatchdog() {
        stopStallRecoveryWatchdog()
        lastFixElapsedMs = SystemClock.elapsedRealtime()
        lastRecoveryRequestElapsedMs = 0L
        mainHandler.postDelayed(stallRecoveryRunnable, RECOVERY_INTERVAL_MS)
    }

    private fun stopStallRecoveryWatchdog() {
        mainHandler.removeCallbacks(stallRecoveryRunnable)
        activeRecoverySignal?.cancel()
        activeRecoverySignal = null
    }

    @SuppressLint("MissingPermission")
    private fun triggerActiveLocationRecovery() {
        if (!hasAnyLocationPermission() || !isRunning || isPaused) return
        val provider = getCandidateProvidersForLastKnown().firstOrNull {
            isProviderEnabledSafe(it)
        } ?: return

        activeRecoverySignal?.cancel()
        val signal = CancellationSignal()
        activeRecoverySignal = signal
        try {
            LocationManagerCompat.getCurrentLocation(
                locationManager,
                provider,
                signal,
                ContextCompat.getMainExecutor(this),
            ) { location ->
                if (location != null && isRunning && !isPaused) {
                    lastFixElapsedMs = SystemClock.elapsedRealtime()
                    dispatchEvent(serializeLocation(location))
                }
            }
        } catch (_: Exception) {
            // Best-effort single-shot lock attempt while emerging from tunnel.
        }
    }

    @SuppressLint("MissingPermission")
    private fun requestHighAccuracyFusedUpdates(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return false
        return try {
            val request = LocationRequest.Builder(MIN_TIME_MS)
                .setQuality(LocationRequest.QUALITY_HIGH_ACCURACY)
                .setMinUpdateIntervalMillis(1000L)
                .setMaxUpdateDelayMillis(0L)
                .setMinUpdateDistanceMeters(MIN_DISTANCE_METERS)
                .build()
            locationManager.requestLocationUpdates(
                LocationManager.FUSED_PROVIDER,
                request,
                ContextCompat.getMainExecutor(this),
                locationListener,
            )
            true
        } catch (_: SecurityException) {
            false
        } catch (_: IllegalArgumentException) {
            false
        }
    }

    @SuppressLint("MissingPermission")
    private fun requestUpdatesSafe(provider: String): Boolean {
        return try {
            locationManager.requestLocationUpdates(
                provider,
                MIN_TIME_MS,
                MIN_DISTANCE_METERS,
                locationListener,
                Looper.getMainLooper(),
            )
            true
        } catch (_: SecurityException) {
            false
        } catch (_: IllegalArgumentException) {
            false
        }
    }

    private fun stopLocationUpdates() {
        stopStallRecoveryWatchdog()
        if (!updatesRegistered) return
        try {
            locationManager.removeUpdates(locationListener)
        } catch (_: Exception) {
            // Best-effort cleanup.
        } finally {
            updatesRegistered = false
        }
    }

    private fun getCandidateProvidersForLastKnown(): List<String> {
        val allProviders = try {
            locationManager.allProviders
        } catch (_: Exception) {
            emptyList()
        }
        val list = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            allProviders.contains(LocationManager.FUSED_PROVIDER)
        ) {
            list.add(LocationManager.FUSED_PROVIDER)
        }
        if (hasFinePermission() && allProviders.contains(LocationManager.GPS_PROVIDER)) {
            list.add(LocationManager.GPS_PROVIDER)
        }
        if (allProviders.contains(LocationManager.NETWORK_PROVIDER)) {
            list.add(LocationManager.NETWORK_PROVIDER)
        }
        if (allProviders.contains(LocationManager.PASSIVE_PROVIDER)) {
            list.add(LocationManager.PASSIVE_PROVIDER)
        }
        return list
    }

    private fun isProviderEnabledSafe(provider: String): Boolean {
        return try {
            locationManager.isProviderEnabled(provider)
        } catch (_: Exception) {
            false
        }
    }

    private fun hasFinePermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.ACCESS_FINE_LOCATION,
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun hasAnyLocationPermission(): Boolean {
        val coarseGranted = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.ACCESS_COARSE_LOCATION,
        ) == PackageManager.PERMISSION_GRANTED
        return hasFinePermission() || coarseGranted
    }

    private fun emitStatusEvent(error: String? = null) {
        val hasNotif = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.POST_NOTIFICATIONS,
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
        val areNotifsEnabled = NotificationManagerCompat.from(this).areNotificationsEnabled()
        val payload = hashMapOf<String, Any?>(
            "type" to "status",
            "isServiceRunning" to isRunning,
            "isPaused" to isPaused,
            "isLocationEnabled" to LocationManagerCompat.isLocationEnabled(locationManager),
            "hasFineLocation" to hasFinePermission(),
            "hasCoarseLocation" to (
                ContextCompat.checkSelfPermission(
                    this,
                    Manifest.permission.ACCESS_COARSE_LOCATION,
                ) == PackageManager.PERMISSION_GRANTED
                ),
            "hasNotificationPermission" to (hasNotif && areNotifsEnabled),
            "areNotificationsEnabled" to areNotifsEnabled,
            "error" to error,
        )
        dispatchEvent(payload)
    }

    private fun dispatchEvent(event: Map<String, Any?>) {
        mainHandler.post {
            onEventCallback?.invoke(event)
        }
    }
}
