package fr.calibration.calibration_couleur

import android.Manifest
import android.app.Activity
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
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
 */
class CameraActivity : Activity() {
    companion object {
        const val EXTRA_RAW = "raw"
        const val RESULT_PATH = "path"
        const val RESULT_RAW = "isRaw"
        const val RESULT_NOTE = "note"
        const val RESULT_ERROR = "error"
        private const val PERMISSION_REQUEST = 41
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
    private var rawResult: TotalCaptureResult? = null
    private var rawImage: Image? = null
    private var shotOrientation = 0

    // ------------------------------------------------------------ lifecycle

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        useRaw = intent.getBooleanExtra(EXTRA_RAW, false)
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
        if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(Manifest.permission.CAMERA), PERMISSION_REQUEST)
            return
        }
        startWhenReady()
    }

    override fun onPause() {
        orientationListener?.disable()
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
        previewBox.addView(GuideView(this), FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        hint = TextView(this).apply {
            text = "Cadre la mire dans le rectangle, bien éclairée et sans reflet.\n" +
                "Elle est facultative : sans elle, le profil actif sera appliqué."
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
        bottom.addView(ring, LinearLayout.LayoutParams(dp(78f), dp(78f)).apply { topMargin = dp(20f) })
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

    /** The frame the chart should fill: 7 × 4 patches, landscape. */
    private inner class GuideView(c: Context) : View(c) {
        private val stroke = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; color = 0xE6FFFFFF.toInt(); strokeWidth = dp(2f).toFloat()
        }
        override fun onDraw(canvas: Canvas) {
            val gw = width * 0.82f
            val gh = gw * 0.62f
            val l = (width - gw) / 2
            val t = (height - gh) / 2
            val r = dp(12f).toFloat()
            canvas.drawRoundRect(RectF(l, t, l + gw, t + gh), r, r, stroke)
        }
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
                ImageReader.newInstance(s.width, s.height, ImageFormat.RAW_SENSOR, 2).apply {
                    setOnImageAvailableListener({ r ->
                        r.acquireNextImage()?.let { rawImage = it; saveRawIfReady() }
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
        }.build()

    @Suppress("DEPRECATION")
    private fun startPreview() {
        val d = device ?: return
        val st = texture.surfaceTexture ?: return
        st.setDefaultBufferSize(previewSize.width, previewSize.height)
        val surface = Surface(st)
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
        rawResult = null
        rawImage = null
        try {
            val req = d.createCaptureRequest(CameraDevice.TEMPLATE_STILL_CAPTURE).apply {
                addTarget(if (raw) rawReader!!.surface else jpegReader!!.surface)
                set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
                set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
                set(CaptureRequest.CONTROL_AWB_MODE, CaptureRequest.CONTROL_AWB_MODE_AUTO)
                if (!raw) {
                    set(CaptureRequest.JPEG_ORIENTATION, shotOrientation)
                    set(CaptureRequest.JPEG_QUALITY, 97.toByte())
                }
            }.build()
            s.capture(req, object : CameraCaptureSession.CaptureCallback() {
                override fun onCaptureCompleted(
                    session: CameraCaptureSession, request: CaptureRequest, result: TotalCaptureResult
                ) {
                    if (raw) { rawResult = result; saveRawIfReady() }
                }
            }, bg)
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
            finishWith(file, true, copyToGallery(file, "image/x-adobe-dng"))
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

    private fun finishWith(file: File, raw: Boolean, note: String?) {
        ui.post {
            setResult(RESULT_OK, Intent().apply {
                putExtra(RESULT_PATH, file.absolutePath)
                putExtra(RESULT_RAW, raw)
                if (note != null) putExtra(RESULT_NOTE, note)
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
