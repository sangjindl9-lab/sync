package kr.eumsoft.baroieum

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors

/**
 * 시스템 공유 메뉴(단일·다중, 콘텐츠 URI)를 받는다.
 *
 * 공유로 받은 URI의 읽기 권한은 이 액티비티가 살아 있는 동안만 유효하므로,
 * 인텐트를 받자마자 앱 캐시의 share_inbox/ 로 복사한다. 복사에 성공한 항목만 경로를 넘기고,
 * 실패한 항목은 error 를 담아 따로 표시하게 한다. 여기서는 네트워크를 쓰지 않는다.
 */
class MainActivity : FlutterActivity() {
    private val pending = ArrayList<Map<String, Any?>>()
    private val worker = Executors.newSingleThreadExecutor()
    private var channel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kr.eumsoft.baroieum/share")
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                // 복사 작업과 같은 단일 스레드 큐에 넣어, 진행 중인 복사가 끝난 뒤에 답한다.
                "takePending" -> worker.execute {
                    val out = synchronized(pending) {
                        val copy = ArrayList(pending)
                        pending.clear()
                        copy
                    }
                    runOnUiThread { result.success(out) }
                }
                else -> result.notImplemented()
            }
        }
        channel = ch
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 화면 회전 등으로 다시 만들어질 때는 같은 인텐트를 또 처리하지 않는다.
        if (savedInstanceState == null) handleShare(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleShare(intent)
    }

    private fun handleShare(intent: Intent?) {
        if (intent == null) return
        val action = intent.action
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return

        val uris = ArrayList<Uri>()
        @Suppress("DEPRECATION")
        if (action == Intent.ACTION_SEND) {
            (intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))?.let { uris.add(it) }
        } else {
            intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.let { uris.addAll(it) }
        }
        val text = intent.getStringExtra(Intent.EXTRA_TEXT)
        val declaredType = intent.type

        worker.execute {
            val batch = ArrayList<Map<String, Any?>>()
            val dir = File(cacheDir, "share_inbox/${UUID.randomUUID()}")
            for (uri in uris) batch.add(copyUri(uri, dir, declaredType))
            if (uris.isEmpty() && !text.isNullOrBlank()) batch.add(mapOf("type" to "text", "text" to text))
            synchronized(pending) { pending.addAll(batch) }
            runOnUiThread { channel?.invokeMethod("onShare", null) }
        }
    }

    private fun copyUri(uri: Uri, dir: File, declaredType: String?): Map<String, Any?> {
        var name = "공유 파일"
        try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst() && !c.isNull(0)) name = c.getString(0)
            }
        } catch (_: Exception) {
            uri.lastPathSegment?.let { name = it.substringAfterLast('/') }
        }
        val mime = try { contentResolver.getType(uri) } catch (_: Exception) { null } ?: declaredType
        return try {
            if (!dir.exists() && !dir.mkdirs()) throw IllegalStateException("mkdir")
            // 이름은 표시용이고, 저장 경로에는 구분자를 뺀 안전한 이름만 쓴다.
            val safe = name.replace(Regex("[\\\\/:*?\"<>|\\u0000-\\u001f]"), "_").ifBlank { "shared" }
            val target = File(dir, "${UUID.randomUUID().toString().take(8)}_$safe")
            val input = contentResolver.openInputStream(uri) ?: throw IllegalStateException("open")
            input.use { src -> target.outputStream().use { dst -> src.copyTo(dst, 1 shl 16) } }
            mapOf("type" to "file", "path" to target.absolutePath, "name" to name, "mime" to mime)
        } catch (e: Exception) {
            val full = e.message?.contains("ENOSPC") == true
            mapOf(
                "type" to "file", "path" to "", "name" to name, "mime" to mime,
                "error" to if (full) "기기 저장 공간이 부족해 복사하지 못했습니다." else "공유된 항목을 읽을 수 없습니다.",
            )
        }
    }
}
