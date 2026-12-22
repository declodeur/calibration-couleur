package fr.calibration.calibration_couleur

import android.Manifest
import android.content.ContentUris
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Size
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.Executors
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "calibration_couleur/camera"
        private const val CAPTURE_REQUEST = 7301
        private const val MEDIA_CHANNEL = "calibration_couleur/media"
        private const val MEDIA_PERMISSION_REQUEST = 7302

        /** For the camera screen, to look for the chart with the Dart code. */
        var camera: MethodChannel? = null
            private set
    }

    private var pending: MethodChannel.Result? = null
    private var pendingList: MethodChannel.Result? = null
    private var media: MethodChannel? = null

    /** Photos sent by another app, until the interface asks for them. */
    private var shared: List<Map<String, String?>> = emptyList()
    private val io = Executors.newFixedThreadPool(3)
    private val main = Handler(Looper.getMainLooper())

    private fun mediaPermission(): String =
        if (Build.VERSION.SDK_INT >= 33) Manifest.permission.READ_MEDIA_IMAGES
        else Manifest.permission.READ_EXTERNAL_STORAGE

    private fun hasMediaAccess(): Boolean {
        if (checkSelfPermission(mediaPermission()) == PackageManager.PERMISSION_GRANTED) return true
        // Android 14: access to the photos the user picked only.
        return Build.VERSION.SDK_INT >= 34 &&
            checkSelfPermission("android.permission.READ_MEDIA_VISUAL_USER_SELECTED") ==
            PackageManager.PERMISSION_GRANTED
    }

    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        io.execute {
            try {
                val v = work()
                main.post { result.success(v) }
            } catch (e: Exception) {
                main.post { result.error("media", e.message, null) }
            }
        }
    }

    /** JPEG, TIFF and RAW photos, most recent first (at most 600). */
    private fun listMedia(): List<Map<String, Any?>> {
        val collection = if (Build.VERSION.SDK_INT >= 29)
            MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL)
        else MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        val projection = arrayOf(
            MediaStore.Images.Media._ID,
            MediaStore.Images.Media.DISPLAY_NAME,
            MediaStore.Images.Media.MIME_TYPE,
            MediaStore.Images.Media.DATE_TAKEN,
            MediaStore.Images.Media.DATE_MODIFIED,
        )
        val selection = "${MediaStore.Images.Media.MIME_TYPE} IN ('image/jpeg', 'image/tiff', 'image/x-adobe-dng', 'image/x-canon-cr2') " +
            "OR ${MediaStore.Images.Media.DISPLAY_NAME} LIKE '%.dng' " +
            "OR ${MediaStore.Images.Media.DISPLAY_NAME} LIKE '%.cr2'"
        val out = mutableListOf<Map<String, Any?>>()
        contentResolver.query(
            collection, projection, selection, null,
            "${MediaStore.Images.Media.DATE_MODIFIED} DESC",
        )?.use { c ->
            val id = c.getColumnIndexOrThrow(MediaStore.Images.Media._ID)
            val name = c.getColumnIndexOrThrow(MediaStore.Images.Media.DISPLAY_NAME)
            val mime = c.getColumnIndexOrThrow(MediaStore.Images.Media.MIME_TYPE)
            val taken = c.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_TAKEN)
            val modified = c.getColumnIndexOrThrow(MediaStore.Images.Media.DATE_MODIFIED)
            while (c.moveToNext() && out.size < 600) {
                out.add(mapOf(
                    "uri" to ContentUris.withAppendedId(collection, c.getLong(id)).toString(),
                    "name" to c.getString(name),
                    "mime" to c.getString(mime),
                    "taken" to (if (c.isNull(taken)) 0L else c.getLong(taken)),
                    "modified" to (if (c.isNull(modified)) 0L else c.getLong(modified)),
                ))
            }
        }
        return out
    }

    private fun thumbnail(uri: Uri, size: Int): ByteArray? {
        val bmp: Bitmap? = if (Build.VERSION.SDK_INT >= 29) {
            contentResolver.loadThumbnail(uri, Size(size, size), null)
        } else {
            @Suppress("DEPRECATION")
            MediaStore.Images.Thumbnails.getThumbnail(
                contentResolver, ContentUris.parseId(uri),
                MediaStore.Images.Thumbnails.MINI_KIND, null,
            )
        }
        bmp ?: return null
        val out = ByteArrayOutputStream()
        bmp.compress(Bitmap.CompressFormat.JPEG, 80, out)
        return out.toByteArray()
    }

    private fun displayName(uri: Uri): String? =
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null }

    /** Photos in an intent: "Partager" or "Ouvrir avec" from another app. */
    @Suppress("DEPRECATION")
    private fun readShared(intent: Intent?): List<Map<String, String?>> {
        intent ?: return emptyList()
        // Started again from the recent apps: already handled.
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return emptyList()
        val uris: List<Uri> = when (intent.action) {
            Intent.ACTION_SEND -> listOfNotNull(intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))
            Intent.ACTION_SEND_MULTIPLE ->
                intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM) ?: emptyList()
            Intent.ACTION_VIEW -> listOfNotNull(intent.data)
            else -> emptyList()
        }
        return uris.filter { it.scheme == "content" }.map {
            mapOf("uri" to it.toString(), "name" to (try { displayName(it) } catch (_: Exception) { null }))
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        if (savedInstanceState == null) shared = readShared(intent)
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        val items = readShared(intent)
        if (items.isNotEmpty()) media?.invokeMethod("shared", items)
    }

    /** Copies a finished photo to Images / Calibration couleur. */
    private fun saveToGallery(path: String, name: String, mime: String, original: Boolean): Uri {
        if (Build.VERSION.SDK_INT < 29) {
            throw IllegalStateException("Android 10 ou plus récent est nécessaire.")
        }
        val collection = MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        val uri = contentResolver.insert(collection, ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, mime)
            put(MediaStore.MediaColumns.RELATIVE_PATH,
                (if (original) Environment.DIRECTORY_DCIM else Environment.DIRECTORY_PICTURES) +
                    "/Calibration couleur")
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }) ?: throw IllegalStateException("La galerie refuse la photo.")
        try {
            val out = contentResolver.openOutputStream(uri)
                ?: throw IllegalStateException("La galerie refuse la photo.")
            out.use { o -> File(path).inputStream().use { it.copyTo(o) } }
            contentResolver.update(uri,
                ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null)
        } catch (e: Exception) {
            contentResolver.delete(uri, null, null)
            throw e
        }
        return uri
    }

    private fun share(uri: Uri, mime: String) {
        startActivity(Intent.createChooser(
            Intent(Intent.ACTION_SEND).apply {
                type = mime
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }, "Partager la photo"))
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val cameraChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        camera = cameraChannel
        cameraChannel.setMethodCallHandler { call, result ->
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
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, MEDIA_CHANNEL)
        media = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "list" -> {
                    if (hasMediaAccess()) {
                        background(result) { listMedia() }
                    } else if (pendingList == null) {
                        pendingList = result
                        val perms = if (Build.VERSION.SDK_INT >= 34)
                            arrayOf(mediaPermission(), "android.permission.READ_MEDIA_VISUAL_USER_SELECTED")
                        else arrayOf(mediaPermission())
                        requestPermissions(perms, MEDIA_PERMISSION_REQUEST)
                    } else {
                        result.error("busy", "Demande d'accès déjà en cours.", null)
                    }
                }
                "thumbnail" -> {
                    val uri = Uri.parse(call.argument<String>("uri"))
                    val size = call.argument<Int>("size") ?: 256
                    background(result) { thumbnail(uri, size) }
                }
                "read" -> {
                    val uri = Uri.parse(call.argument<String>("uri"))
                    background(result) {
                        contentResolver.openInputStream(uri)?.use { it.readBytes() }
                    }
                }
                "takeShared" -> {
                    result.success(shared)
                    shared = emptyList()
                }
                "save" -> {
                    val path = call.argument<String>("path")!!
                    val name = call.argument<String>("name")!!
                    val mime = call.argument<String>("mime")!!
                    val send = call.argument<Boolean>("share") ?: false
                    val original = call.argument<Boolean>("original") ?: false
                    background(result) {
                        val uri = saveToGallery(path, name, mime, original)
                        if (send) main.post { share(uri, mime) }
                        uri.toString()
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        camera = null
        media = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onRequestPermissionsResult(code: Int, perms: Array<out String>, grants: IntArray) {
        super.onRequestPermissionsResult(code, perms, grants)
        if (code != MEDIA_PERMISSION_REQUEST) return
        val result = pendingList ?: return
        pendingList = null
        if (hasMediaAccess()) background(result) { listMedia() } else result.success(null)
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
                    "burst" to data.getStringArrayListExtra(CameraActivity.RESULT_BURST),
                )
            )
            error != null -> result.error("camera", error, null)
            else -> result.success(null)
        }
    }
}
