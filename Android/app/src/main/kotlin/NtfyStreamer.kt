package ark.remote

import okhttp3.Call
import okhttp3.ConnectionPool
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/// The ntfy `/json` stream for Live.swift's NtfyStream (Android), read with OkHttp's blocking socket reader: one
/// thread per stream blocks in BufferedSource.readUtf8Line() on the socket, so an idle open stream costs no CPU.
///
/// Before 0.5.2 the stream was a FoundationNetworking URLSessionDataTask (libcurl's multi interface driven by
/// libdispatch sources). With the stream open and quiet, libdispatch's worker threads woke its event-manager thread
/// thousands of times a second (eventfd_write → epoll_pwait, 23-32 % of a core on ark37; ~0 with no stream), measured
/// in 0.5.2 r3 (BOARD/app-work/0.5.2/r3/idle-cpu, r4). A blocking read has no event loop to spin.
///
/// Uses OkHttp (`com.squareup.okhttp3:okhttp`, already bundled via SkipFoundation) rather than `HttpURLConnection`:
/// `Call.cancel()` is thread-safe and closes the raw socket immediately without acquiring any stream read lock,
/// fixing both `HttpURLConnection.disconnect()` races during connect/headers and the OpenJDK
/// `ChunkedInputStream.readLock` deadlock where `disconnect()` → `inputStream.close()` blocks behind `readLine()`.
///
/// Swift opens and closes streams through the closures registered at startup (registerStreamer); each stream has the
/// generation number Swift gave it, and its lines and its end go back with that number (onStreamLine / onStreamEnd)
/// on the stream's own thread.
internal object NtfyStreamer {
    private val open = ConcurrentHashMap<Int, StreamReader>()

    /// AndroidAppMain.onCreate.
    fun start() {
        ArkRemoteAppDelegate.shared.registerStreamer(
            open = { gen, url -> open(gen, url) },
            close = { gen -> open.remove(gen)?.close() })
    }

    private fun open(gen: Int, url: String) {
        val delegate = ArkRemoteAppDelegate.shared
        val reader = StreamReader(url,
            onLine = { line -> delegate.onStreamLine(gen = gen, line = line) },
            onEnd = { error -> open.remove(gen); delegate.onStreamEnd(gen = gen, error = error) })
        open[gen] = reader
        thread(name = "ark-ntfy-stream-${gen}", isDaemon = true) { reader.run() }
    }
}

/// One HTTP GET read line by line until the server ends it, the connection fails, or close() is called (from any
/// thread: Call.cancel() closes the raw socket, which ends the blocked read immediately). onEnd is called exactly
/// once, with "" for a clean end of the body and the failure's message otherwise; a close() before the end still ends
/// with onEnd("closed").
internal class StreamReader(
    private val url: String,
    private val onLine: (String) -> Unit,
    private val onEnd: (String) -> Unit,
) {
    @Volatile private var call: Call? = null
    @Volatile private var closed = false

    fun close() {
        closed = true
        val c = call ?: return
        call = null
        // cancel() closes the underlying socket; never block Android's main Looper when Live.stopLive() runs.
        thread(name = "ark-ntfy-close", isDaemon = true) {
            runCatching { c.cancel() }
        }
    }

    fun run() {
        var error = ""
        try {
            val request = Request.Builder()
                .url(url)
                // a live stream: no transparent gzip, which would hold lines back until a compressed block fills
                .header("Accept-Encoding", "identity")
                .header("Cache-Control", "no-store")
                .build()
            val c = sharedClient.newCall(request)
            call = c
            if (closed) { c.cancel(); throw IOException("closed") }
            c.execute().use { resp ->
                if (!resp.isSuccessful) throw IOException("HTTP ${resp.code}")
                if (closed) throw IOException("closed")
                val source = resp.body.source()
                while (true) {
                    val line = source.readUtf8Line() ?: break
                    if (closed) break
                    if (line.isNotEmpty()) onLine(line)
                }
            }
        } catch (e: Exception) {
            error = if (closed) "closed" else (e.message ?: e.toString())
        } finally {
            call = null
        }
        if (closed) error = "closed"
        onEnd(error)
    }

    companion object {
        // One blocking HTTP/1.1 socket thread per stream (no extra HTTP/2 reader thread, no idle pooled sockets).
        // Idle read timeout matches iOS Live.swift (24 h); ntfy writes a keepalive every 45 s.
        private val sharedClient: OkHttpClient by lazy {
            OkHttpClient.Builder()
                .protocols(listOf(Protocol.HTTP_1_1))
                .connectionPool(ConnectionPool(0, 1, TimeUnit.SECONDS))
                .connectTimeout(15, TimeUnit.SECONDS)
                .readTimeout(24, TimeUnit.HOURS)
                .retryOnConnectionFailure(false)
                .build()
        }
    }
}
