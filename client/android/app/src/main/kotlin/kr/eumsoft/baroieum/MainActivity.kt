package kr.eumsoft.baroieum

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.util.UUID
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "kr.eumsoft.baroieum/transfer"
        private const val MAX_FILE = 1073741824L
        private const val MAX_BATCH = 2147483648L
        private const val MAX_STAGED = 5368709120L
        private const val MAX_PENDING = 500
        private val idFormat = Regex("[0-9a-f-]{36}")
        private val worker = Executors.newSingleThreadExecutor()
    }
    private var channel: MethodChannel? = null
    private val dir get() = File(filesDir, "baro-share").apply { mkdirs() }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enqueue(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        enqueue(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).also { ch ->
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "takeSharedItems" -> worker.execute {
                        try {
                            val items = dir.listFiles().orEmpty()
                                .filter { it.extension == "json" && idFormat.matches(it.nameWithoutExtension) }
                                .sortedBy { it.lastModified() }
                                .map { file ->
                                    val json = JSONObject(file.readText())
                                    json.keys().asSequence().associateWith { json.getString(it) }
                                }
                            runOnUiThread { result.success(items) }
                        } catch (_: Exception) {
                            runOnUiThread { result.error("SHARE_READ", "공유 항목 목록을 읽지 못했습니다.", null) }
                        }
                    }
                    "ackSharedItems" -> worker.execute {
                        val ids = call.argument<List<*>>("ids").orEmpty().filterIsInstance<String>()
                        var ok = true
                        for (id in ids) if (idFormat.matches(id)) {
                            val payload = File(dir, "$id.payload")
                            val index = File(dir, "$id.json")
                            if (payload.exists() && !payload.delete()) ok = false
                            else if (index.exists() && !index.delete()) ok = false
                        }
                        runOnUiThread {
                            if (ok) result.success(null)
                            else result.error("SHARE_ACK", "공유 항목 확인을 저장하지 못했습니다.", null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun enqueue(incoming: Intent?) {
        if (incoming?.action != Intent.ACTION_SEND && incoming?.action != Intent.ACTION_SEND_MULTIPLE) return
        val share = incoming ?: return
        // Do not process the same Activity intent again on configuration recreation.
        setIntent(Intent(Intent.ACTION_MAIN))
        worker.execute {
            try {
                val uris = linkedSetOf<Uri>()
                if (share.action == Intent.ACTION_SEND) {
                    val uri = if (Build.VERSION.SDK_INT >= 33) {
                        share.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                    } else {
                        @Suppress("DEPRECATION")
                        share.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
                    }
                    if (uri != null) uris.add(uri)
                } else {
                    val list = if (Build.VERSION.SDK_INT >= 33) {
                        share.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
                    } else {
                        @Suppress("DEPRECATION")
                        share.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
                    }
                    uris.addAll(list.orEmpty())
                }
                share.clipData?.let { clip ->
                    for (i in 0 until minOf(clip.itemCount, 101)) clip.getItemAt(i).uri?.let { uris.add(it) }
                }
                stage(uris.take(100), share.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString(), share.type, uris.size > 100)
            } catch (_: Exception) {
                try { record(mapOf("error" to "공유 항목을 준비하지 못했습니다.")) } catch (_: Exception) {}
            }
            runOnUiThread { channel?.invokeMethod("sharesAvailable", null) }
        }
    }

    private fun stage(uris: List<Uri>, text: String?, mediaType: String?, excess: Boolean) {
        val existing = dir.listFiles().orEmpty()
        val oldPartCutoff = System.currentTimeMillis() - 86_400_000L
        existing.filter { (it.extension == "part" || it.extension == "index-part") &&
            idFormat.matches(it.nameWithoutExtension) && it.lastModified() < oldPartCutoff }.forEach { it.delete() }
        val slots = (MAX_PENDING - existing.count { it.extension == "json" }).coerceAtLeast(0)
        if (slots == 0) return
        val headroom = (MAX_STAGED - existing.filter { it.extension == "payload" }.sumOf { it.length() }).coerceAtLeast(0)
        var total = 0L
        for (uri in uris.take(slots)) {
            var name = "공유 파일"
            val id = UUID.randomUUID().toString()
            val partial = File(dir, "$id.part")
            val payload = File(dir, "$id.payload")
            try {
                require(uri.scheme == "content")
                contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
                    if (it.moveToFirst()) name = it.getString(0)?.take(240) ?: name
                }
                val entriesLeft = minOf(MAX_FILE, MAX_BATCH - total, headroom - total)
                require(entriesLeft >= 0)
                var length = 0L
                contentResolver.openInputStream(uri)?.use { input ->
                    FileOutputStream(partial).use { out ->
                        val chunk = ByteArray(65536)
                        while (true) {
                            val count = input.read(chunk)
                            if (count < 0) break
                            length += count
                            require(length <= entriesLeft)
                            out.write(chunk, 0, count)
                        }
                        out.fd.sync()
                    }
                } ?: error("source unavailable")
                check(partial.renameTo(payload))
                record(mapOf("path" to payload.absolutePath, "name" to name,
                    "mediaType" to (contentResolver.getType(uri) ?: mediaType ?: "application/octet-stream")), id)
                total += length
            } catch (_: Exception) {
                partial.delete()
                payload.delete()
                record(mapOf("error" to "${name}: 파일을 읽지 못했거나 전송 용량을 초과했습니다."), id)
            }
        }
        if (!text.isNullOrBlank() && uris.size < slots) {
            record(if (text.toByteArray(Charsets.UTF_8).size <= 65536) mapOf("text" to text)
                else mapOf("error" to "공유 텍스트는 64KiB까지 지원합니다."))
        }
        if ((excess || uris.size > slots) && uris.size < slots) record(mapOf("error" to "한 번에 최대 100개 파일을 공유할 수 있습니다."))
    }

    private fun record(fields: Map<String, String>, id: String = UUID.randomUUID().toString()) {
        val partial = File(dir, "$id.index-part")
        try {
            FileOutputStream(partial).use {
                it.write(JSONObject(fields + ("shareId" to id)).toString().toByteArray(Charsets.UTF_8))
                it.fd.sync()
            }
            check(partial.renameTo(File(dir, "$id.json")))
        } finally {
            partial.delete()
        }
    }
}
