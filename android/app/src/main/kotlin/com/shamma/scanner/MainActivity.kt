package com.shamma.scanner

import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.res.Configuration
import android.graphics.drawable.Icon
import android.os.Build
import android.util.Rational
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    companion object {
        const val ACTION_PREV = "com.shamma.scanner.pip.PREV"
        const val ACTION_NEXT = "com.shamma.scanner.pip.NEXT"
    }

    private var pipEnabled = false
    private var pipEventSink: EventChannel.EventSink? = null
    private var pipActionsChannel: MethodChannel? = null
    private var receiverRegistered = false

    private val pipReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                ACTION_PREV -> pipActionsChannel?.invokeMethod("zap", -1)
                ACTION_NEXT -> pipActionsChannel?.invokeMethod("zap",  1)
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "com.shamma.scanner/pip_events")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) { pipEventSink = events }
                override fun onCancel(arguments: Any?) { pipEventSink = null }
            })

        pipActionsChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.shamma.scanner/pip_actions")

        // Canal cap thermique : température batterie en °C (anti-surchauffe scan).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.shamma.scanner/thermal")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "temp" -> {
                        try {
                            val intent = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
                            val tenthsC = intent?.getIntExtra("temperature", 0) ?: 0
                            // L'extra "temperature" est en dixièmes de °C (ex: 345 = 34.5°C).
                            result.success(if (tenthsC > 0) tenthsC / 10.0 else 0.0)
                        } catch (e: Exception) {
                            result.success(0.0)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.shamma.scanner/pip")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "enable"  -> { pipEnabled = true;  result.success(null) }
                    "disable" -> { pipEnabled = false; result.success(null) }
                    "enter"   -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            try {
                                enterPictureInPictureMode(buildPipParams())
                                result.success(null)
                            } catch (e: Exception) {
                                result.error("PIP_ERROR", e.message, null)
                            }
                        } else {
                            result.error("NOT_SUPPORTED", "PiP requires Android 8+", null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun buildPipParams(): PictureInPictureParams {
        val builder = PictureInPictureParams.Builder()
            .setAspectRatio(Rational(16, 9))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            val prevPi = PendingIntent.getBroadcast(this, 1, Intent(ACTION_PREV).setPackage(packageName), flags)
            val nextPi = PendingIntent.getBroadcast(this, 2, Intent(ACTION_NEXT).setPackage(packageName), flags)
            builder.setActions(listOf(
                RemoteAction(
                    Icon.createWithResource(this, android.R.drawable.ic_media_rew),
                    "Précédent", "Chaîne précédente", prevPi),
                RemoteAction(
                    Icon.createWithResource(this, android.R.drawable.ic_media_ff),
                    "Suivant", "Chaîne suivante", nextPi)
            ))
        }
        return builder.build()
    }

    override fun onPictureInPictureModeChanged(isInPip: Boolean, newConfig: Configuration) {
        super.onPictureInPictureModeChanged(isInPip, newConfig)
        pipEventSink?.success(isInPip)
        if (isInPip) {
            val filter = IntentFilter().apply { addAction(ACTION_PREV); addAction(ACTION_NEXT) }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(pipReceiver, filter, RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("UnspecifiedRegisterReceiverFlag")
                registerReceiver(pipReceiver, filter)
            }
            receiverRegistered = true
        } else {
            if (receiverRegistered) {
                try { unregisterReceiver(pipReceiver) } catch (_: Exception) {}
                receiverRegistered = false
            }
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (!pipEnabled) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try { enterPictureInPictureMode(buildPipParams()) } catch (_: Exception) {}
        }
    }
}
