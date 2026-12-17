package io.github.hsfzxjy.p4player

import android.content.pm.ActivityInfo
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var orientationBeforeFullscreen: Int? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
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
                    if (orientationBeforeFullscreen == null) {
                        orientationBeforeFullscreen = requestedOrientation
                    }
                    requestedOrientation = orientation
                    result.success(null)
                }
                "restoreOrientation" -> {
                    orientationBeforeFullscreen?.let { requestedOrientation = it }
                    orientationBeforeFullscreen = null
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }
}
