package io.github.hsfzxjy.p4player

import android.content.pm.ActivityInfo
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    private var credentialChannel: MethodChannel? = null
    private var privatePreviewChannel: MethodChannel? = null
    private var orientationBeforeFullscreen: Int? = null
    private var fullscreenOrientation: Int? = null
    private var fullscreenRotationLocked = false

    private fun rememberOrientation() {
        if (orientationBeforeFullscreen == null) {
            orientationBeforeFullscreen = requestedOrientation
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        credentialChannel = ServerCredentialProtection.configure(flutterEngine.dartExecutor.binaryMessenger)
        privatePreviewChannel = PrivateFavoritesPreview.configure(window, flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "p4player/fullscreen_orientation",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setOrientation" -> {
                    val orientation = when (call.arguments) {
                        "landscape" -> ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
                        "portrait" -> ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
                        else -> {
                            result.error("invalid_orientation", "Unknown fullscreen orientation", null)
                            return@setMethodCallHandler
                        }
                    }
                    rememberOrientation()
                    fullscreenOrientation = orientation
                    if (!fullscreenRotationLocked) requestedOrientation = orientation
                    result.success(null)
                }
                "setRotationLocked" -> {
                    val locked = call.arguments as? Boolean
                    if (locked == null) {
                        result.error("invalid_lock", "Expected a Boolean lock state", null)
                        return@setMethodCallHandler
                    }
                    rememberOrientation()
                    fullscreenRotationLocked = locked
                    requestedOrientation = if (locked) {
                        ActivityInfo.SCREEN_ORIENTATION_LOCKED
                    } else {
                        fullscreenOrientation ?: checkNotNull(orientationBeforeFullscreen)
                    }
                    result.success(null)
                }
                "restoreOrientation" -> {
                    orientationBeforeFullscreen?.let { requestedOrientation = it }
                    orientationBeforeFullscreen = null
                    fullscreenOrientation = null
                    fullscreenRotationLocked = false
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        credentialChannel?.setMethodCallHandler(null)
        credentialChannel = null
        privatePreviewChannel?.setMethodCallHandler(null)
        privatePreviewChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
