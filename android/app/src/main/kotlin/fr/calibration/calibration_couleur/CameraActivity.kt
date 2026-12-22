package fr.calibration.calibration_couleur

import android.Manifest
import android.app.Activity
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.SurfaceTexture
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.hardware.camera2.CameraAccessException
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.hardware.camera2.CaptureFailure
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.DngCreator
import android.hardware.camera2.TotalCaptureResult
import android.graphics.ImageFormat
import android.media.ExifInterface
import android.media.Image
import android.media.ImageReader
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.provider.MediaStore
import android.util.Size
import android.util.TypedValue
import android.view.Gravity
import android.view.OrientationEventListener
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Full-screen camera that takes one photo, as a JPEG or as a RAW DNG
 * (Camera2 RAW_SENSOR written with DngCreator), and returns its path.
 * The photo is also copied to DCIM/Calibration couleur so that the original
 * stays in the gallery.
 *
 * While framing, small copies of the viewfinder feed a histogram and the search
 * for the chart (done by the Dart code). With the chart in view, the exposure
 * is set on its white patch. In RAW, a burst of pictures can be taken, for the
 * Dart code to average.
 */
class CameraActivity : Activity() {
    companion object {
        const val EXTRA_RAW = "raw"
        const val RESULT_PATH = "path"
        const val RESULT_RAW = "isRaw"
        const val RESULT_NOTE = "note"
        const val RESULT_BURST = "burst"
        const val RESULT_ERROR = "error"
        private const val PERMISSION_REQUEST = 41
        private const val START_HINT = "Cadre la mire dans le rectangle, bien éclairée et sans reflet.\n" +
            "Elle est facultative : sans elle, le profil actif sera appliqué."
        private const val PREFS = "camera"
        private const val BURST = 6
        private const val BURST_TIMEOUT_MS = 8000L
        private const val LOOK_EVERY_MS = 250L
        /** Time for the preview to follow an exposure change. */
        private const val EXPOSURE_DELAY_MS = 700L
        /** Without the chart for that long, the exposure is automatic again. */
        private const val CHART_LOST_MS = 4000L
    }

    private val ui = Handler(Looper.getMainLooper())
    private lateinit var worker: HandlerThread
    private lateinit var bg: Handler

    private lateinit var previewBox: FrameLayout
    private lateinit var texture: TextureView
    private lateinit var formatLabel: TextView
    private lateinit var jpegButton: TextView
    private lateinit var rawButton: TextView
    private lateinit var shutter: View
    private lateinit var hint: TextView
    private lateinit var guide: GuideView
    private lateinit var histogram: HistogramView
    private lateinit var burstChip: TextView
    private lateinit var exposureChip: TextView

    private var cameraId: String? = null
    private var characteristics: CameraCharacteristics? = null
    private var device: CameraDevice? = null
    private var session: CameraCaptureSession? = null
    private var jpegReader: ImageReader? = null
    private var rawReader: ImageReader? = null
    private var previewSize = Size(1440, 1080)
    private var jpegSize = Size(4000, 3000)
    private var rawSize: Size? = null
    private var sensorOrientation = 90
    private var deviceOrientation = 0
    private var orientationListener: OrientationEventListener? = null

    private var useRaw = false
    private var capturing = false
    // Viewfinder checks (all on the main thread).
    private var looking = false
    private var frame: Bitmap? = null
    private var checkRunning = false
    private var chartSeenAt = 0L
    private var exposureOnChart = true
    private var exposureSteps = 0
    private var exposureChangedAt = 0L
    private var previewSurface: Surface? = null

    // Burst (on the camera thread).
    private var useBurst = true
    private var burstExpected = 1
    private var burstSeen = 0
    private var burstFile: File? = null
    private val burstFrames = ArrayList<String>()
    private var finished = false

    private var rawResult: TotalCaptureResult? = null
    private var rawImage: Image? = null
    private var shotOrientation = 0

    // ------------------------------------------------------------ lifecycle

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        useRaw = intent.getBooleanExtra(EXTRA_RAW, false)
        val prefs = getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        useBurst = prefs.getBoolean("burst", true)
        exposureOnChart = prefs.getBoolean("exposureOnChart", true)
        buildUi()
        worker = HandlerThread("camera").also { it.start() }
        bg = Handler(worker.looper)
        orientationListener = object : OrientationEventListener(this) {
            override fun onOrientationChanged(o: Int) {
                if (o == ORIENTATION_UNKNOWN) return
                deviceOrientation = ((o + 45) / 90 * 90) % 360
            }
        }
    }

    override fun onResume() {
        super.onResume()
        orientationListener?.enable()
        looking = true
        ui.postDelayed(look, LOOK_EVERY_MS)
        if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(Manifest.permission.CAMERA), PERMISSION_REQUEST)
            return
        }
        startWhenReady()
    }

    override fun onPause() {
        orientationListener?.disable()
        looking = false
        ui.removeCallbacks(look)
        closeCamera()
        super.onPause()
    }

    override fun onDestroy() {
        worker.quitSafely()
        super.onDestroy()
    }

    override fun onRequestPermissionsResult(code: Int, perms: Array<out String>, grants: IntArray) {
        super.onRequestPermissionsResult(code, perms, grants)
        if (code != PERMISSION_REQUEST) return
        if (grants.isNotEmpty() && grants[0] == PackageManager.PERMISSION_GRANTED) {
            startWhenReady()
        } else {
            fail("L'accès à l'appareil photo a été refusé.")
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        setResult(RESULT_CANCELED)
        finish()
    }

    // ------------------------------------------------------------------- UI

    private fun dp(v: Float): Int =
        TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, resources.displayMetrics).toInt()

    private fun pill(color: Int, radius: Float): GradientDrawable =
        GradientDrawable().apply { setColor(color); cornerRadius = dp(radius).toFloat() }

    private fun buildUi() {
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(Color.BLACK)
        }

        // Top bar: close, current format.
        val top = FrameLayout(this)
        val close = TextView(this).apply {
            text = "✕"
            setTextColor(Color.WHITE)
            textSize = 22f
            gravity = Gravity.CENTER
            contentDescription = "Fermer l'appareil photo"
            setOnClickListener { setResult(RESULT_CANCELED); finish() }
        }
        top.addView(close, FrameLayout.LayoutParams(dp(56f), dp(56f), Gravity.START or Gravity.CENTER_VERTICAL))
        formatLabel = TextView(this).apply {
            setTextColor(Color.WHITE)
            textSize = 13f
            typeface = Typeface.DEFAULT_BOLD
            background = pill(0xFF26282C.toInt(), 14f)
            setPadding(dp(12f), dp(5f), dp(12f), dp(5f))
        }
        top.addView(formatLabel, FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.CENTER))
        root.addView(top, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(56f)))

        // Viewfinder with the chart guide.
        previewBox = FrameLayout(this).apply { setBackgroundColor(0xFF111111.toInt()) }
        texture = TextureView(this)
        previewBox.addView(texture, FrameLayout.LayoutParams(1, 1, Gravity.CENTER))
        guide = GuideView(this)
        previewBox.addView(guide, FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        histogram = HistogramView(this)
        previewBox.addView(histogram, FrameLayout.LayoutParams(dp(132f), dp(76f),
            Gravity.TOP or Gravity.END).apply { topMargin = dp(12f); rightMargin = dp(12f) })
        hint = TextView(this).apply {
            text = START_HINT
            setTextColor(0xFFE4E6EA.toInt())
            textSize = 13f
            gravity = Gravity.CENTER
            background = pill(0x99000000.toInt(), 12f)
            setPadding(dp(12f), dp(8f), dp(12f), dp(8f))
        }
        previewBox.addView(hint, FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT,
            Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL).apply { bottomMargin = dp(16f); leftMargin = dp(16f); rightMargin = dp(16f) })
        previewBox.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> fitPreview() }
        root.addView(previewBox, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))

        // Bottom: JPEG / RAW switch, shutter.
        val bottom = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(0, dp(16f), 0, dp(28f))
        }
        val segment = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            background = pill(0xFF1E1F22.toInt(), 24f)
            setPadding(dp(4f), dp(4f), dp(4f), dp(4f))
        }
        jpegButton = segmentButton("JPEG") { setRaw(false) }
        rawButton = segmentButton("RAW") { setRaw(true) }
        segment.addView(jpegButton, LinearLayout.LayoutParams(dp(96f), dp(44f)))
        segment.addView(rawButton, LinearLayout.LayoutParams(dp(96f), dp(44f)))
        bottom.addView(segment, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        val chips = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
        }
        exposureChip = chip { setExposureOnChart(!exposureOnChart) }
        burstChip = chip { setBurst(!useBurst) }
        for (c in listOf(exposureChip, burstChip)) {
            chips.addView(c, LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, dp(40f)).apply {
                leftMargin = dp(4f); rightMargin = dp(4f)
            })
        }
        bottom.addView(chips, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            .apply { topMargin = dp(12f) })
        shutter = View(this).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(0xFFF2F3F5.toInt())
                setStroke(dp(4f), 0xFF000000.toInt())
            }
            contentDescription = "Prendre la photo"
            setOnClickListener { takePicture() }
        }
        val ring = FrameLayout(this).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(0xFFF2F3F5.toInt())
            }
        }
        ring.addView(shutter, FrameLayout.LayoutParams(dp(68f), dp(68f), Gravity.CENTER))
        bottom.addView(ring, LinearLayout.LayoutParams(dp(78f), dp(78f)).apply { topMargin = dp(12f) })
        root.addView(bottom, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

        setContentView(root)
        refreshFormat()
    }

    private fun segmentButton(label: String, onClick: () -> Unit) = TextView(this).apply {
        text = label
        textSize = 14f
        typeface = Typeface.DEFAULT_BOLD
        gravity = Gravity.CENTER
        setOnClickListener { onClick() }
    }

    private fun chip(onClick: () -> Unit) = TextView(this).apply {
        textSize = 13f
        gravity = Gravity.CENTER
        setPadding(dp(14f), 0, dp(14f), 0)
        setOnClickListener { onClick() }
    }

    private fun showChip(c: TextView, label: String, on: Boolean) {
        c.text = if (on) "✓ $label" else label
        c.background = pill(if (on) 0xFF34507A.toInt() else 0xFF1E1F22.toInt(), 20f)
        c.setTextColor(if (on) Color.WHITE else 0xFFB9BDC5.toInt())
        c.isSelected = on
    }

    private fun setBurst(on: Boolean) {
        useBurst = on
        getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean("burst", on).apply()
        refreshFormat()
    }

    private fun setExposureOnChart(on: Boolean) {
        exposureOnChart = on
        getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putBoolean("exposureOnChart", on).apply()
        if (!on) changeExposure(0)
        refreshFormat()
    }

    private fun setRaw(raw: Boolean) {
        if (raw && rawSize == null) {
            hint.text = "Ce capteur ne fournit pas de RAW : seule la prise en JPEG est possible."
            return
        }
        useRaw = raw
        refreshFormat()
    }

    private fun refreshFormat() {
        for ((button, on) in listOf(jpegButton to !useRaw, rawButton to useRaw)) {
            button.background = if (on) pill(0xFFF2F3F5.toInt(), 20f) else null
            button.setTextColor(if (on) 0xFF111214.toInt() else 0xFFE4E6EA.toInt())
            button.isSelected = on
        }
        rawButton.alpha = if (characteristics != null && rawSize == null) 0.4f else 1f
        val size = if (useRaw) rawSize else jpegSize
        val mpx = if (size == null) "" else " " + Math.round(size.width * size.height / 1e6) + " Mpx"
        showChip(exposureChip, "Exposition sur la mire", exposureOnChart)
        showChip(burstChip, "Rafale ×$BURST", useBurst)
        burstChip.visibility = if (useRaw) View.VISIBLE else View.GONE
        formatLabel.text = if (useRaw) "RAW · DNG$mpx" else "JPEG$mpx"
    }

    /** Letterboxes the preview so that it keeps the sensor's aspect ratio. */
    private fun fitPreview() {
        val w = previewBox.width
        val h = previewBox.height
        if (w == 0 || h == 0) return
        // The activity is portrait only: the preview buffer is turned a
        // quarter, so its long side is vertical.
        val long = maxOf(previewSize.width, previewSize.height).toFloat()
        val short = minOf(previewSize.width, previewSize.height).toFloat()
        var vw = w.toFloat()
        var vh = vw * long / short
        if (vh > h) { vh = h.toFloat(); vw = vh * short / long }
        val lp = texture.layoutParams as FrameLayout.LayoutParams
        if (lp.width != vw.toInt() || lp.height != vh.toInt()) {
            lp.width = vw.toInt(); lp.height = vh.toInt(); lp.gravity = Gravity.CENTER
            texture.post { texture.layoutParams = lp }
        }
    }

    /**
     * The frame the chart should fill (7 × 4 patches, landscape), or the
     * outline of the chart once it is found.
     */
    private inner class GuideView(c: Context) : View(c) {
        private val stroke = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeJoin = Paint.Join.ROUND
        }
        private var corners: List<Double>? = null
        private var good = true

        /** Centres of patches 1, 7, 22, 28, as shares of the viewfinder. */
        fun show(c: List<Double>?, good: Boolean) {
            corners = c
            this.good = good
            invalidate()
        }

        override fun onDraw(canvas: Canvas) {
            val c = corners
            if (c == null || c.size < 8) {
                stroke.color = 0xE6FFFFFF.toInt()
                stroke.strokeWidth = dp(2f).toFloat()
                val gw = width * 0.82f
                val gh = gw * 0.62f
                val l = (width - gw) / 2
                val t = (height - gh) / 2
                val r = dp(12f).toFloat()
                canvas.drawRoundRect(RectF(l, t, l + gw, t + gh), r, r, stroke)
                return
            }
            // From patch centres to the edge of the patches.
            fun x(i: Int) = texture.left + c[2 * i].toFloat() * texture.width
            fun y(i: Int) = texture.top + c[2 * i + 1].toFloat() * texture.height
            fun at(i: Int, across: Int, down: Int): Pair<Float, Float> {
                val ax = (x(i) - x(across)) / 12f
                val ay = (y(i) - y(across)) / 12f
                val dx = (x(i) - x(down)) / 6f
                val dy = (y(i) - y(down)) / 6f
                return Pair(x(i) + ax + dx, y(i) + ay + dy)
            }
            val p = listOf(at(0, 1, 2), at(1, 0, 3), at(3, 2, 1), at(2, 3, 0))
            val path = Path()
            path.moveTo(p[0].first, p[0].second)
            for (q in p.drop(1)) path.lineTo(q.first, q.second)
            path.close()
            stroke.color = if (good) 0xFF7FE3A3.toInt() else 0xFFFFC46B.toInt()
            stroke.strokeWidth = dp(3f).toFloat()
            canvas.drawPath(path, stroke)
        }
    }

    /** Brightness of the viewfinder, dark to light, and the burnt share. */
    private inner class HistogramView(c: Context) : View(c) {
        private val bars = FloatArray(64)
        private var burnt = 0f
        private val back = Paint().apply { color = 0x99000000.toInt() }
        private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
        private val text = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            textSize = dp(11f).toFloat(); color = 0xFFFF9A8A.toInt()
        }

        fun show(counts: IntArray, burnt: Float) {
            // The tallest bars hide the others: square root.
            val top = Math.sqrt((counts.maxOrNull() ?: 1).coerceAtLeast(1).toDouble())
            for (i in bars.indices) bars[i] = (Math.sqrt(counts[i].toDouble()) / top).toFloat()
            this.burnt = burnt
            contentDescription = "Histogramme, ${Math.round(burnt * 100)} % de zones brûlées"
            invalidate()
        }

        override fun onDraw(canvas: Canvas) {
            val r = dp(8f).toFloat()
            canvas.drawRoundRect(RectF(0f, 0f, width.toFloat(), height.toFloat()), r, r, back)
            val m = dp(6f).toFloat()
            val warn = burnt >= 0.01f
            val top = if (warn) m + dp(14f) else m
            val bw = (width - 2 * m) / bars.size
            for (i in bars.indices) {
                fill.color = if (warn && i >= bars.size - 2) 0xFFFF6B57.toInt() else 0xFFE4E6EA.toInt()
                val h = bars[i] * (height - top - m)
                canvas.drawRect(m + i * bw, height - m - h, m + (i + 1) * bw, height - m, fill)
            }
            if (warn) canvas.drawText("Brûlé : ${Math.round(burnt * 100)} %", m, m + dp(9f), text)
        }
    }

    // --------------------------------------------------- viewfinder checks

    private val look = object : Runnable {
        override fun run() {
            if (!looking) return
            try {
                if (!capturing && session != null) lookAtPreview()
            } catch (_: Exception) {
                // Only a help: the camera works without it.
            }
            ui.postDelayed(this, LOOK_EVERY_MS)
        }
    }

    private fun lookAtPreview() {
        if (!texture.isAvailable || texture.width == 0) return
        val w = 600
        val h = w * texture.height / texture.width
        var b = frame
        if (b == null || b.width != w || b.height != h) {
            b = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            frame = b
        }
        texture.getBitmap(b)
        val px = IntArray(w * h)
        b.getPixels(px, 0, w, 0, 0, w, h)

        val counts = IntArray(64)
        var burnt = 0
        var n = 0
        for (i in px.indices step 7) {
            val c = px[i]
            val r = c shr 16 and 255
            val g = c shr 8 and 255
            val v = c and 255
            counts[(r * 77 + g * 151 + v * 28) shr 10]++
            if (maxOf(r, g, v) >= 254) burnt++
            n++
        }
        histogram.show(counts, burnt.toFloat() / n)

        val now = System.currentTimeMillis()
        if (chartSeenAt != 0L && now - chartSeenAt > CHART_LOST_MS) {
            chartSeenAt = 0
            changeExposure(0)
        }
        val channel = MainActivity.camera ?: return
        if (checkRunning || now - exposureChangedAt < EXPOSURE_DELAY_MS) return
        checkRunning = true
        val rgb = ByteArray(w * h * 3)
        var o = 0
        for (c in px) {
            rgb[o++] = (c shr 16).toByte()
            rgb[o++] = (c shr 8).toByte()
            rgb[o++] = c.toByte()
        }
        channel.invokeMethod("check", mapOf("rgb" to rgb, "width" to w, "height" to h),
            object : MethodChannel.Result {
                override fun success(result: Any?) {
                    checkRunning = false
                    if (looking && !capturing) showCheck(result as? Map<*, *>)
                }
                override fun error(code: String, message: String?, details: Any?) { checkRunning = false }
                override fun notImplemented() { checkRunning = false }
            })
    }

    private fun showCheck(r: Map<*, *>?) {
        if (r == null) {
            guide.show(null, true)
            hint.text = START_HINT
            return
        }
        chartSeenAt = System.currentTimeMillis()
        val corners = (r["corners"] as? List<*>)?.mapNotNull { it as? Double }
        val warnings = (r["warnings"] as? List<*>)?.mapNotNull { it as? String } ?: emptyList()
        guide.show(corners, warnings.isEmpty())
        hint.text = if (warnings.isEmpty()) "Mire trouvée, prête à photographier."
            else warnings.take(2).joinToString("\n")
        val ev = (r["exposure"] as? Double) ?: return
        if (exposureOnChart && Math.abs(ev) > 0.2) {
            val step = characteristics?.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP)?.toDouble() ?: 0.0
            // Most of the way only, not to swing around the right value.
            if (step > 0) changeExposure(exposureSteps + Math.round(ev * 0.75 / step).toInt())
        }
    }

    private fun changeExposure(steps: Int) {
        val range = characteristics?.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE) ?: return
        val v = steps.coerceIn(range.lower, range.upper)
        if (v == exposureSteps) return
        exposureSteps = v
        exposureChangedAt = System.currentTimeMillis()
        val d = device ?: return
        val surface = previewSurface ?: return
        try {
            session?.setRepeatingRequest(previewRequest(d, surface), null, bg)
        } catch (_: Exception) {}
    }

    // --------------------------------------------------------------- camera

    private fun startWhenReady() {
        if (texture.isAvailable) {
            openCamera()
        } else {
            texture.surfaceTextureListener = object : TextureView.SurfaceTextureListener {
                override fun onSurfaceTextureAvailable(s: SurfaceTexture, w: Int, h: Int) = openCamera()
                override fun onSurfaceTextureSizeChanged(s: SurfaceTexture, w: Int, h: Int) {}
                override fun onSurfaceTextureDestroyed(s: SurfaceTexture) = true
                override fun onSurfaceTextureUpdated(s: SurfaceTexture) {}
            }
        }
    }

    private fun largest(sizes: Array<Size>?): Size? = sizes?.maxByOrNull { it.width.toLong() * it.height }

    private fun chooseCamera(manager: CameraManager): String? {
        var fallback: String? = null
        for (id in manager.cameraIdList) {
            val c = manager.getCameraCharacteristics(id)
            if (c.get(CameraCharacteristics.LENS_FACING) != CameraMetadata.LENS_FACING_BACK) continue
            if (fallback == null) fallback = id
            val caps = c.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES) ?: continue
            if (caps.contains(CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_RAW)) return id
        }
        return fallback ?: manager.cameraIdList.firstOrNull()
    }

    private fun openCamera() {
        if (device != null) return
        val manager = getSystemService(Context.CAMERA_SERVICE) as CameraManager
        try {
            val id = chooseCamera(manager) ?: return fail("Aucun appareil photo trouvé.")
            val c = manager.getCameraCharacteristics(id)
            val map = c.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
                ?: return fail("Appareil photo inutilisable.")
            cameraId = id
            characteristics = c
            sensorOrientation = c.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
            jpegSize = largest(map.getOutputSizes(ImageFormat.JPEG)) ?: jpegSize
            val caps = c.get(CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES) ?: IntArray(0)
            rawSize = if (caps.contains(CameraMetadata.REQUEST_AVAILABLE_CAPABILITIES_RAW))
                largest(map.getOutputSizes(ImageFormat.RAW_SENSOR)) else null
            if (rawSize == null) useRaw = false
            val ratio = jpegSize.width.toDouble() / jpegSize.height
            previewSize = map.getOutputSizes(SurfaceTexture::class.java)
                .filter { it.width <= 1920 && it.height <= 1440 &&
                    Math.abs(it.width.toDouble() / it.height - ratio) < 0.02 }
                .maxByOrNull { it.width.toLong() * it.height }
                ?: largest(map.getOutputSizes(SurfaceTexture::class.java)) ?: previewSize
            refreshFormat()
            fitPreview()

            jpegReader = ImageReader.newInstance(jpegSize.width, jpegSize.height, ImageFormat.JPEG, 2).apply {
                setOnImageAvailableListener({ r -> r.acquireNextImage()?.let { saveJpeg(it) } }, bg)
            }
            rawReader = rawSize?.let { s ->
                ImageReader.newInstance(s.width, s.height, ImageFormat.RAW_SENSOR, BURST + 1).apply {
                    setOnImageAvailableListener({ r ->
                        r.acquireNextImage()?.let { rawArrived(it) }
                    }, bg)
                }
            }
            manager.openCamera(id, object : CameraDevice.StateCallback() {
                override fun onOpened(d: CameraDevice) { device = d; startPreview() }
                override fun onDisconnected(d: CameraDevice) { d.close(); device = null }
                override fun onError(d: CameraDevice, error: Int) {
                    d.close(); device = null
                    fail("L'appareil photo a renvoyé l'erreur $error.")
                }
            }, bg)
        } catch (e: SecurityException) {
            fail("L'accès à l'appareil photo a été refusé.")
        } catch (e: CameraAccessException) {
            fail("Appareil photo indisponible : ${e.message}")
        }
    }

    private fun previewRequest(d: CameraDevice, surface: Surface): CaptureRequest =
        d.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
            addTarget(surface)
            set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
            set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
            set(CaptureRequest.CONTROL_AWB_MODE, CaptureRequest.CONTROL_AWB_MODE_AUTO)
            set(CaptureRequest.CONTROL_AE_EXPOSURE_COMPENSATION, exposureSteps)
        }.build()

    @Suppress("DEPRECATION")
    private fun startPreview() {
        val d = device ?: return
        val st = texture.surfaceTexture ?: return
        st.setDefaultBufferSize(previewSize.width, previewSize.height)
        val surface = Surface(st)
        previewSurface = surface
        val targets = mutableListOf(surface, jpegReader!!.surface)
        rawReader?.let { targets.add(it.surface) }
        try {
            d.createCaptureSession(targets, object : CameraCaptureSession.StateCallback() {
                override fun onConfigured(s: CameraCaptureSession) {
                    session = s
                    try {
                        s.setRepeatingRequest(previewRequest(d, surface), null, bg)
                    } catch (e: Exception) {
                        fail("Aperçu impossible : ${e.message}")
                    }
                }
                override fun onConfigureFailed(s: CameraCaptureSession) {
                    fail("L'appareil photo n'accepte pas cette configuration.")
                }
            }, bg)
        } catch (e: CameraAccessException) {
            fail("Appareil photo indisponible : ${e.message}")
        }
    }

    private fun closeCamera() {
        try { session?.close() } catch (_: Exception) {}
        session = null
        device?.close()
        device = null
        jpegReader?.close(); jpegReader = null
        rawReader?.close(); rawReader = null
    }

    private fun takePicture() {
        val d = device ?: return
        val s = session ?: return
        if (capturing) return
        capturing = true
        shutter.alpha = 0.4f
        hint.text = "Prise de vue…"
        shotOrientation = (sensorOrientation + deviceOrientation) % 360
        val raw = useRaw && rawReader != null
        val count = if (raw && useBurst) BURST else 1
        bg.post {
            rawResult = null
            rawImage = null
            burstExpected = count
            burstSeen = 0
            burstFile = null
            burstFrames.clear()
        }
        if (count > 1) hint.text = "Rafale de $count photos : ne bouge pas…"
        try {
            val req = d.createCaptureRequest(CameraDevice.TEMPLATE_STILL_CAPTURE).apply {
                addTarget(if (raw) rawReader!!.surface else jpegReader!!.surface)
                set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
                set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
                set(CaptureRequest.CONTROL_AWB_MODE, CaptureRequest.CONTROL_AWB_MODE_AUTO)
                set(CaptureRequest.CONTROL_AE_EXPOSURE_COMPENSATION, exposureSteps)
                if (count > 1) {
                    // The same exposure for every picture.
                    set(CaptureRequest.CONTROL_AE_LOCK, true)
                    set(CaptureRequest.CONTROL_AWB_LOCK, true)
                }
                if (!raw) {
                    set(CaptureRequest.JPEG_ORIENTATION, shotOrientation)
                    set(CaptureRequest.JPEG_QUALITY, 97.toByte())
                }
            }.build()
            val callback = object : CameraCaptureSession.CaptureCallback() {
                override fun onCaptureCompleted(
                    session: CameraCaptureSession, request: CaptureRequest, result: TotalCaptureResult
                ) {
                    // The first picture of a burst is the one kept as a DNG.
                    if (raw && rawResult == null && burstFile == null) {
                        rawResult = result
                        saveRawIfReady()
                    }
                }

                override fun onCaptureFailed(
                    session: CameraCaptureSession, request: CaptureRequest, failure: CaptureFailure
                ) {
                    if (count == 1) {
                        fail("La prise de vue a échoué.")
                    } else {
                        burstExpected--
                        finishBurstIfReady()
                    }
                }
            }
            if (count > 1) {
                s.captureBurst(List(count) { req }, callback, bg)
                bg.postDelayed({
                    // Go on with what has come.
                    if (!finished) {
                        burstExpected = burstSeen
                        if (burstFile != null) finishBurstIfReady()
                        else fail("La rafale a échoué. Réessaie sans la rafale.")
                    }
                }, BURST_TIMEOUT_MS)
            } else {
                s.capture(req, callback, bg)
            }
        } catch (e: Exception) {
            fail("La prise de vue a échoué : ${e.message}")
        }
    }

    // --------------------------------------------------------------- saving

    private fun newFile(ext: String): File {
        val dir = getExternalFilesDir(Environment.DIRECTORY_PICTURES) ?: filesDir
        dir.mkdirs()
        val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
        return File(dir, "IMG_$stamp.$ext")
    }

    private fun saveJpeg(image: Image) {
        try {
            val buf = image.planes[0].buffer
            val bytes = ByteArray(buf.remaining())
            buf.get(bytes)
            val file = newFile("jpg")
            FileOutputStream(file).use { it.write(bytes) }
            finishWith(file, false, copyToGallery(file, "image/jpeg"))
        } catch (e: Exception) {
            fail("Enregistrement impossible : ${e.message}")
        } finally {
            image.close()
        }
    }

    private fun exifOrientation(degrees: Int) = when (degrees) {
        90 -> ExifInterface.ORIENTATION_ROTATE_90
        180 -> ExifInterface.ORIENTATION_ROTATE_180
        270 -> ExifInterface.ORIENTATION_ROTATE_270
        else -> ExifInterface.ORIENTATION_NORMAL
    }

    /** Camera thread. */
    private fun rawArrived(image: Image) {
        burstSeen++
        if (burstSeen == 1) {
            rawImage = image
            saveRawIfReady()
            return
        }
        try {
            val f = File(cacheDir, "rafale_$burstSeen.raw")
            writePlane(image, f)
            burstFrames.add(f.absolutePath)
        } catch (_: Exception) {
            // One picture less in the average.
        } finally {
            image.close()
        }
        finishBurstIfReady()
    }

    /** 16-bit sensor values, without the padding at the end of the rows. */
    private fun writePlane(image: Image, file: File) {
        val plane = image.planes[0]
        val buf = plane.buffer
        val row = image.width * 2
        val bytes = ByteArray(row)
        BufferedOutputStream(FileOutputStream(file), 1 shl 20).use { out ->
            for (y in 0 until image.height) {
                buf.position(y * plane.rowStride)
                buf.get(bytes, 0, row)
                out.write(bytes)
            }
        }
    }

    private fun finishBurstIfReady() {
        val file = burstFile ?: return
        if (finished || burstSeen < burstExpected) return
        finished = true
        if (burstFrames.isEmpty()) {
            finishWith(file, true, copyToGallery(file, "image/x-adobe-dng"))
        } else {
            // Merged, then copied to the gallery, by the Dart code.
            finishWith(file, true, null, burstFrames)
        }
    }

    private fun saveRawIfReady() {
        val image = rawImage ?: return
        val result = rawResult ?: return
        val c = characteristics ?: return
        rawImage = null
        rawResult = null
        try {
            val file = newFile("dng")
            DngCreator(c, result).use { dng ->
                dng.setOrientation(exifOrientation(shotOrientation))
                FileOutputStream(file).use { dng.writeImage(it, image) }
            }
            burstFile = file
            finishBurstIfReady()
        } catch (e: Exception) {
            fail("Enregistrement du DNG impossible : ${e.message}")
        } finally {
            image.close()
        }
    }

    /** Keeps the original in the gallery. Returns a note when it failed. */
    private fun copyToGallery(file: File, mime: String): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            return "Original conservé dans le dossier de l'application."
        }
        return try {
            val values = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, file.name)
                put(MediaStore.MediaColumns.MIME_TYPE, mime)
                put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DCIM + "/Calibration couleur")
            }
            val uri = contentResolver.insert(
                MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), values)
                ?: return "L'original n'a pas pu être copié dans la galerie."
            contentResolver.openOutputStream(uri)?.use { out -> file.inputStream().use { it.copyTo(out) } }
            null
        } catch (e: Exception) {
            "L'original n'a pas pu être copié dans la galerie (${e.message})."
        }
    }

    private fun finishWith(file: File, raw: Boolean, note: String?, burst: ArrayList<String>? = null) {
        ui.post {
            setResult(RESULT_OK, Intent().apply {
                putExtra(RESULT_PATH, file.absolutePath)
                putExtra(RESULT_RAW, raw)
                if (note != null) putExtra(RESULT_NOTE, note)
                if (burst != null) putStringArrayListExtra(RESULT_BURST, burst)
            })
            finish()
        }
    }

    private fun fail(message: String) {
        ui.post {
            setResult(RESULT_CANCELED, Intent().putExtra(RESULT_ERROR, message))
            finish()
        }
    }
}
