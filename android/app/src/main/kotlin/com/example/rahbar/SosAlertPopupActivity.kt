package com.example.rahbar

import android.app.Activity
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import android.window.OnBackInvokedCallback
import android.window.OnBackInvokedDispatcher
import androidx.core.content.ContextCompat
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

class SosAlertPopupActivity : Activity() {

    private var wakeLock: PowerManager.WakeLock? = null
    private var receiverRegistered = false
    private var backCallback: Any? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val autoCloseRunnable = Runnable {
        if (!isFinishing) {
            finish()
        }
    }
    private var isResolvedState = false

    private var wardId: String = ""
    private var wardName: String = "Protected Member"
    private var wardLabel: String = ""
    private var triggeredAtText: String = "Just now"

    private lateinit var cardBg: GradientDrawable
    private lateinit var headerBg: GradientDrawable
    private lateinit var badgeView: TextView
    private lateinit var titleView: TextView
    private lateinit var wardNameView: TextView
    private lateinit var wardLabelView: TextView
    private lateinit var timeView: TextView
    private lateinit var trackBtn: Button
    private lateinit var silenceBtn: Button

    private val sosResolvedReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == SosAlarmController.ACTION_SOS_RESOLVED) {
                SosAlarmController.stopAlert(this@SosAlertPopupActivity)
                val resolvedName = intent.getStringExtra(SosAlarmController.EXTRA_WARD_NAME)?.trim().orEmpty()
                val resolvedLabel = intent.getStringExtra(SosAlarmController.EXTRA_WARD_LABEL)?.trim().orEmpty()
                if (resolvedName.isEmpty() && !intent.hasExtra(SosAlarmController.EXTRA_WARD_ID)) {
                    // User tapped notification "Silence" directly: close popup immediately.
                    finish()
                    return
                }
                showResolvedConfirmation(
                    resolvedWardName = resolvedName.ifEmpty { wardName },
                    resolvedWardLabel = resolvedLabel.ifEmpty { wardLabel },
                )
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        configureLockScreenWindow()
        acquireWakeLockWithTimeout()
        setFinishOnTouchOutside(false)
        registerBackSuppression()

        parseAlertExtras(intent)
        setContentView(buildPopupCardView())

        ContextCompat.registerReceiver(
            this,
            sosResolvedReceiver,
            IntentFilter(SosAlarmController.ACTION_SOS_RESOLVED),
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        receiverRegistered = true
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        parseAlertExtras(intent)
        if (::wardNameView.isInitialized) {
            wardNameView.text = wardName
            wardLabelView.text = if (wardLabel.isNotBlank()) wardLabel else "RAHBAR Protected Contact"
            timeView.text = "Triggered: $triggeredAtText"
        }
    }

    @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
    override fun onBackPressed() {
        if (isResolvedState) {
            finish()
        }
        // Non-dismissible while SOS is active: Guardians must acknowledge or Track Live Now.
    }

    override fun onDestroy() {
        mainHandler.removeCallbacks(autoCloseRunnable)
        if (receiverRegistered) {
            try {
                unregisterReceiver(sosResolvedReceiver)
            } catch (_: Exception) {
            }
            receiverRegistered = false
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            (backCallback as? OnBackInvokedCallback)?.let { callback ->
                try {
                    onBackInvokedDispatcher.unregisterOnBackInvokedCallback(callback)
                } catch (_: Exception) {
                }
            }
            backCallback = null
        }

        wakeLock?.let { lock ->
            try {
                if (lock.isHeld) {
                    lock.release()
                }
            } catch (_: Exception) {
            }
        }
        wakeLock = null

        super.onDestroy()
    }

    private fun configureLockScreenWindow() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        }
        @Suppress("DEPRECATION")
        window.addFlags(
            WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON or
                WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
        )
    }

    private fun acquireWakeLockWithTimeout() {
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
            @Suppress("DEPRECATION")
            val lock = pm.newWakeLock(
                PowerManager.SCREEN_BRIGHT_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP,
                "Rahbar:SosAlertPopupWakeLock"
            )
            lock.setReferenceCounted(false)
            lock.acquire(15_000L)
            wakeLock = lock
        } catch (_: Exception) {
        }
    }

    private fun registerBackSuppression() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val callback = OnBackInvokedCallback {
                if (isResolvedState) {
                    finish()
                }
            }
            onBackInvokedDispatcher.registerOnBackInvokedCallback(
                OnBackInvokedDispatcher.PRIORITY_DEFAULT,
                callback,
            )
            backCallback = callback
        }
    }

    private fun showResolvedConfirmation(
        resolvedWardName: String,
        resolvedWardLabel: String,
    ) {
        isResolvedState = true
        setFinishOnTouchOutside(true)

        val safeGreen = Color.parseColor("#1B7F4B")
        if (::cardBg.isInitialized) {
            cardBg.setStroke(dp(2), safeGreen)
        }
        if (::headerBg.isInitialized) {
            headerBg.setColor(safeGreen)
        }
        if (::badgeView.isInitialized) {
            badgeView.text = "MARKED SAFE"
            badgeView.setTextColor(Color.parseColor("#DCFCE7"))
        }
        if (::titleView.isInitialized) {
            titleView.text = "SOS RESOLVED"
        }
        if (::wardNameView.isInitialized) {
            wardNameView.text = "$resolvedWardName has stopped the emergency alert"
        }
        if (::wardLabelView.isInitialized) {
            wardLabelView.text = if (resolvedWardLabel.isNotBlank()) {
                "$resolvedWardLabel • Marked safe"
            } else {
                "Marked safe"
            }
        }
        if (::timeView.isInitialized) {
            timeView.text = "This alert window will close automatically."
            timeView.setTextColor(Color.parseColor("#166534"))
        }
        if (::trackBtn.isInitialized) {
            trackBtn.visibility = View.GONE
        }
        if (::silenceBtn.isInitialized) {
            silenceBtn.text = "OK"
            silenceBtn.setTextColor(Color.WHITE)
            silenceBtn.background = GradientDrawable().apply {
                setColor(safeGreen)
                cornerRadius = dp(12).toFloat()
            }
            silenceBtn.setOnClickListener { finish() }
        }

        mainHandler.removeCallbacks(autoCloseRunnable)
        mainHandler.postDelayed(autoCloseRunnable, 5000L)
    }

    private fun parseAlertExtras(intent: Intent?) {
        wardId = intent?.getStringExtra(SosAlarmController.EXTRA_WARD_ID).orEmpty().trim()
        val rawName = intent?.getStringExtra(SosAlarmController.EXTRA_WARD_NAME).orEmpty().trim()
        wardName = if (rawName.isNotEmpty()) rawName else "Protected Member"
        wardLabel = intent?.getStringExtra(SosAlarmController.EXTRA_WARD_LABEL).orEmpty().trim()
        val rawTime = intent?.getStringExtra(SosAlarmController.EXTRA_TRIGGERED_AT).orEmpty().trim()
        triggeredAtText = formatTriggeredAt(rawTime)
    }

    private fun formatTriggeredAt(rawIso: String): String {
        if (rawIso.isEmpty()) return "Just now"
        val patterns = listOf(
            "yyyy-MM-dd'T'HH:mm:ss.SSSSSSXXX",
            "yyyy-MM-dd'T'HH:mm:ss.SSSXXX",
            "yyyy-MM-dd'T'HH:mm:ssXXX",
            "yyyy-MM-dd'T'HH:mm:ss'Z'",
        )
        for (pattern in patterns) {
            try {
                val parser = SimpleDateFormat(pattern, Locale.US).apply {
                    timeZone = TimeZone.getTimeZone("UTC")
                }
                val parsed: Date? = parser.parse(rawIso)
                if (parsed != null) {
                    val out = SimpleDateFormat("hh:mm a", Locale.getDefault())
                    return out.format(parsed)
                }
            } catch (_: Exception) {
            }
        }
        return rawIso.take(19)
    }

    private fun handleTrackLiveNow() {
        SosAlarmController.stopAlert(this)
        val trackIntent = SosAlarmController.buildTrackLiveMainIntent(
            context = this,
            wardId = wardId,
            wardName = wardName,
            wardLabel = wardLabel,
        )

        val keyguardManager = getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && keyguardManager?.isKeyguardLocked == true) {
            var launched = false
            fun openAndFinish() {
                if (launched) return
                launched = true
                startActivity(trackIntent)
                finish()
            }
            keyguardManager.requestDismissKeyguard(
                this,
                object : KeyguardManager.KeyguardDismissCallback() {
                    override fun onDismissSucceeded() {
                        openAndFinish()
                    }

                    override fun onDismissError() {
                        openAndFinish()
                    }

                    override fun onDismissCancelled() {
                        openAndFinish()
                    }
                },
            )
            return
        }

        startActivity(trackIntent)
        finish()
    }

    private fun handleAcknowledgeAndSilence() {
        SosAlarmController.stopAlert(this)
        finish()
    }

    private fun dp(value: Int): Int =
        TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            value.toFloat(),
            resources.displayMetrics
        ).toInt()

    private fun buildPopupCardView(): ViewGroup {
        val root = FrameLayout(this).apply {
            setBackgroundColor(Color.parseColor("#88000000"))
            setPadding(dp(20), dp(24), dp(20), dp(24))
            isClickable = true
            isFocusable = true
        }

        cardBg = GradientDrawable().apply {
            setColor(Color.WHITE)
            cornerRadius = dp(20).toFloat()
            setStroke(dp(2), Color.parseColor("#B91C1C"))
        }

        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = cardBg
            elevation = dp(16).toFloat()
            clipToOutline = true
        }

        headerBg = GradientDrawable().apply {
            setColor(Color.parseColor("#B91C1C"))
            cornerRadii = floatArrayOf(
                dp(18).toFloat(), dp(18).toFloat(),
                dp(18).toFloat(), dp(18).toFloat(),
                0f, 0f, 0f, 0f,
            )
        }

        val header = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = headerBg
            setPadding(dp(20), dp(16), dp(20), dp(14))
        }

        badgeView = TextView(this).apply {
            text = "SOS • LIVE EMERGENCY"
            setTextColor(Color.parseColor("#FEE2E2"))
            textSize = 11f
            typeface = Typeface.DEFAULT_BOLD
            letterSpacing = 0.08f
        }

        titleView = TextView(this).apply {
            text = "RAHBAR EMERGENCY ALERT"
            setTextColor(Color.WHITE)
            textSize = 17f
            typeface = Typeface.DEFAULT_BOLD
            setPadding(0, dp(4), 0, 0)
        }

        header.addView(badgeView)
        header.addView(titleView)

        val body = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(18), dp(20), dp(20))
        }

        wardNameView = TextView(this).apply {
            text = wardName
            setTextColor(Color.parseColor("#111827"))
            textSize = 20f
            typeface = Typeface.DEFAULT_BOLD
        }

        wardLabelView = TextView(this).apply {
            text = if (wardLabel.isNotBlank()) wardLabel else "RAHBAR Protected Contact"
            setTextColor(Color.parseColor("#4B5563"))
            textSize = 14f
            setPadding(0, dp(4), 0, 0)
        }

        timeView = TextView(this).apply {
            text = "Triggered: $triggeredAtText"
            setTextColor(Color.parseColor("#991B1B"))
            textSize = 13f
            typeface = Typeface.DEFAULT_BOLD
            setPadding(0, dp(10), 0, dp(18))
        }

        val trackBg = GradientDrawable().apply {
            setColor(Color.parseColor("#1B7F4B"))
            cornerRadius = dp(12).toFloat()
        }
        trackBtn = Button(this).apply {
            text = "Track Live Now"
            isAllCaps = false
            setTextColor(Color.WHITE)
            textSize = 15f
            typeface = Typeface.DEFAULT_BOLD
            background = trackBg
            setPadding(dp(16), dp(12), dp(16), dp(12))
            setOnClickListener { handleTrackLiveNow() }
        }

        val silenceBg = GradientDrawable().apply {
            setColor(Color.parseColor("#F9FAFB"))
            cornerRadius = dp(12).toFloat()
            setStroke(dp(1), Color.parseColor("#D1D5DB"))
        }
        silenceBtn = Button(this).apply {
            text = "Acknowledge & Silence"
            isAllCaps = false
            setTextColor(Color.parseColor("#374151"))
            textSize = 14f
            typeface = Typeface.DEFAULT_BOLD
            background = silenceBg
            setPadding(dp(16), dp(12), dp(16), dp(12))
            setOnClickListener { handleAcknowledgeAndSilence() }
        }

        val spacer = LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT
        ).apply {
            topMargin = dp(10)
        }

        body.addView(wardNameView)
        body.addView(wardLabelView)
        body.addView(timeView)
        body.addView(
            trackBtn,
            LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT
            )
        )
        body.addView(silenceBtn, spacer)

        card.addView(header)
        card.addView(body)

        val cardParams = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
            Gravity.CENTER
        )
        root.addView(card, cardParams)
        return root
    }
}
