package fr.calibration.calibration_couleur

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "calibration_couleur/camera"
        private const val CAPTURE_REQUEST = 7301
    }

    private var pending: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "capture" -> {
                    if (pending != null) {
                        result.error("busy", "Une prise de vue est déjà en cours.", null)
                        return@setMethodCallHandler
                    }
                    pending = result
                    val raw = call.argument<Boolean>("raw") ?: false
                    @Suppress("DEPRECATION")
                    startActivityForResult(
                        Intent(this, CameraActivity::class.java).putExtra(CameraActivity.EXTRA_RAW, raw),
                        CAPTURE_REQUEST,
                    )
                }
                else -> result.notImplemented()
            }
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != CAPTURE_REQUEST) return
        val result = pending ?: return
        pending = null
        val path = data?.getStringExtra(CameraActivity.RESULT_PATH)
        val error = data?.getStringExtra(CameraActivity.RESULT_ERROR)
        when {
            resultCode == RESULT_OK && path != null -> result.success(
                mapOf(
                    "path" to path,
                    "raw" to data.getBooleanExtra(CameraActivity.RESULT_RAW, false),
                    "note" to data.getStringExtra(CameraActivity.RESULT_NOTE),
                )
            )
            error != null -> result.error("camera", error, null)
            else -> result.success(null)
        }
    }
}
