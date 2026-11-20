package ark.remote

import android.app.Activity
import android.content.Intent
import android.content.pm.ActivityInfo
import android.graphics.Color
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.TextView
import android.window.OnBackInvokedDispatcher
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

/// 触控板 (10-29): he plays 原神 on the iPhone's outer display in class with the iPhone shut, and wants the Redmi in his
/// hands as a touchpad with two fingers or more (walk + turn the camera / cast). The whole Redmi screen stands for the
/// game picture on the iPhone (plain black: he wants nothing on it, 10-29), and every finger goes out as one UDP packet the moment it
/// moves (~/Money/手机迁移/桌面整理/ios_touchpad.py has the format): to the Redmi's own Termux (tp_redmi.py, straight to
/// the iPhone over the Wi-Fi they share, ~6 ms) when it is up, else to the Mac (~34 ms, 10-29 measured), whichever
/// answers and can tap. Opening the page starts tp_redmi.py through Termux's RUN_COMMAND; it quits 15 min after the last
/// packet. Back twice to leave; the line at the top refreshes the picture.
///
/// 老板键 (10-29): three fingers swiped down together cover the game with the picture he chose (the receiver pulls the
/// iPhone's Notification Center over 原神, so the game is only inactive, never sent to the background, which would make
/// it reconnect and reload); three fingers swiped up take it off again. While it is on nothing else reaches the iPhone.
/// Three fingers swiped up with nothing covering the game go to the iPhone's home screen (the Home button).
///
/// Bottom edge (10-30): one finger that comes down in the Redmi's own gesture strip (the bottom 52 px in landscape) and
/// goes up goes to the iPhone's home screen too (the Home button, once, also in 原神 where the iPhone's own edge wants two
/// swipes). The Redmi lets the first swipe there through to the page and only shows its bars; a second swipe while they
/// show went to the Redmi's home screen (10-30 measured), which is how 原神's two swipes threw him out of the pad. So the
/// bars are put away again at once. Fingers that come down anywhere else go to the game as before.
class TouchpadActivity : Activity() {
    companion object {
        const val PORT = 8942
        // the Redmi itself, then the Mac: on its own Wi-Fi at home, over Tailscale when out
        // Local Termux receiver first; extra hosts come from BuildConfig.ARK_TOUCHPAD_HOSTS
        // (injected at build time from untracked local config) or runtime SharedPreferences("touchpad").
        val HOSTS: List<String> = buildList {
            add("127.0.0.1")
            BuildConfig.ARK_TOUCHPAD_HOSTS.split(',')
                .map { it.trim() }
                .filter { it.isNotEmpty() && it != "127.0.0.1" }
                .forEach { add(it) }
        }
        const val TP_DIR = "/data/data/com.termux/files/home/tp"
        // 老板键: three fingers down within this long of each other, then moved together this far (share of the pad height)
        const val BOSS_GATHER_MS = 350L
        const val BOSS_SWIPE = 0.15f
        // bottom edge: how far up (share of the pad height) a finger from the Redmi's gesture strip goes to mean home
        const val EDGE_SWIPE = 0.12f
    }

    private val sock = DatagramSocket()
    private val sender = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val addrs = ConcurrentHashMap<String, InetSocketAddress>()
    // host → round trip in µs, when it last answered, whether it can tap now
    private class Seen(val us: Long, val at: Long, val ready: Boolean)
    private val seen = ConcurrentHashMap<String, Seen>()
    @Volatile private var target: String? = null
    @Volatile private var pictured: String? = null
    @Volatile private var lastAsk = 0L
    @Volatile private var alive = true
    @Volatile private var note = "正在连 iPhone…"
    private var seq = 0
    private var parts: Array<ByteArray?> = arrayOf()
    private var lastBack = 0L
    private lateinit var label: TextView
    // 老板键 state: on = the picture covers the game; gathering = three fingers came down together and are being watched
    // for the swipe (nothing goes to the iPhone until every finger is up again)
    @Volatile private var bossOn = false
    private var gathering = false
    private var gatherY = 0f
    private var gatherFired = false
    private var firstDownAt = 0L
    private var bossSeq = 0
    // bottom edge: pointer id → where it came down, for fingers that came down in the Redmi's gesture strip; homed = the
    // iPhone was sent home in this touch, nothing more goes to it until every finger is up
    private val edgeFrom = HashMap<Int, Float>()
    private var homed = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        if (Build.VERSION.SDK_INT >= 28) window.attributes = window.attributes.apply {
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }
        val root = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }
        val pad = View(this)
        label = TextView(this).apply {
            setTextColor(Color.WHITE); textSize = 12f; setBackgroundColor(0x88000000.toInt()); setPadding(24, 6, 24, 6)
            setOnClickListener { pictured = null; lastAsk = 0 }
        }
        root.addView(pad, FrameLayout.LayoutParams(-1, -1))
        root.addView(label, FrameLayout.LayoutParams(-2, -2, Gravity.TOP or Gravity.CENTER_HORIZONTAL))
        setContentView(root)
        if (Build.VERSION.SDK_INT >= 30) window.setDecorFitsSystemWindows(false)
        hideBars()
        // the thumbs sit low on both sides: keep the system's back swipe off the lower part of each edge
        pad.addOnLayoutChangeListener { v, l, t, r, b, _, _, _, _ ->
            val h = (200 * resources.displayMetrics.density).toInt()
            v.systemGestureExclusionRects = listOf(Rect(0, b - t - h, 80, b - t), Rect(r - l - 80, b - t - h, r - l, b - t))
        }
        pad.setOnTouchListener { v, ev -> touch(v, ev); true }
        if (Build.VERSION.SDK_INT >= 33) {
            onBackInvokedDispatcher.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_DEFAULT) { back() }
        }
        val configured = buildList {
            addAll(HOSTS)
            getSharedPreferences("touchpad", MODE_PRIVATE).getString("hosts", "")
                .orEmpty().split(',').map { it.trim() }.filter { it.isNotEmpty() }
                .forEach { if (it !in this) add(it) }
        }
        configured.forEach { h -> runCatching { addrs[h] = InetSocketAddress(InetAddress.getByName(h), PORT) } }
        Thread(::receive).start()
        Thread(::pinger).start()
    }

    // every time the page comes up, not only when it is first made: a page left open behind another App came back
    // without calling Termux (10-29 08:5x it stayed on the Mac). tp_redmi.py quits at once when one is already running
    override fun onResume() {
        super.onResume()
        startTermux()
    }

    private fun hideBars() {
        if (Build.VERSION.SDK_INT >= 30) window.insetsController?.let {
            it.hide(WindowInsets.Type.systemBars())
            it.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() = back()

    private fun back() {
        val now = SystemClock.elapsedRealtime()
        if (now - lastBack < 1500) finish() else { lastBack = now; note = "再返回一次就退出"; show() }
    }

    private fun startTermux() {
        try {
            val i = Intent().setClassName("com.termux", "com.termux.app.RunCommandService")
                .setAction("com.termux.RUN_COMMAND")
                .putExtra("com.termux.RUN_COMMAND_PATH", "/data/data/com.termux/files/usr/bin/bash")
                .putExtra("com.termux.RUN_COMMAND_ARGUMENTS", arrayOf("-c", "cd $TP_DIR && exec python tp_redmi.py >> tp.log 2>&1"))
                .putExtra("com.termux.RUN_COMMAND_WORKDIR", TP_DIR)
                .putExtra("com.termux.RUN_COMMAND_BACKGROUND", true)
            startForegroundService(i)
        } catch (e: Exception) {
            note = "拉不起红米上的直连程序（${e.message}），先走电脑"
        }
    }

    // every finger still on the glass, in one packet; a finger left out has been lifted
    private fun touch(v: View, ev: MotionEvent) {
        if (ev.actionMasked == MotionEvent.ACTION_DOWN && Build.VERSION.SDK_INT >= 30) v.requestUnbufferedDispatch(ev)
        val to = addrs[target ?: return] ?: return
        if (boss(v, ev, to)) return
        if (edge(v, ev, to)) return
        val gone = when (ev.actionMasked) {
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> -2
            MotionEvent.ACTION_POINTER_UP -> ev.actionIndex
            else -> -1
        }
        val b = ByteBuffer.allocate(3 + 6 * ev.pointerCount).order(ByteOrder.LITTLE_ENDIAN)
        b.put('T'.code.toByte()); b.putShort((seq++).toShort())
        for (i in 0 until ev.pointerCount) {
            if (gone == -2 || i == gone) continue
            // the whole pad is the game picture, one to one. (10-29 a band at the bottom stood for the iPhone's bottom
            // edge, so its home swipe could be made from here; it pinned every finger that came down low to the very
            // bottom of the iPhone, where 原神's stick and skill buttons are, 「触控板现在瞎控制游戏」: taken out.)
            b.put(ev.getPointerId(i).toByte()); b.put(1)
            b.putShort(((ev.getX(i) / v.width).coerceIn(0f, 1f) * 65535).toInt().toShort())
            b.putShort(((ev.getY(i) / v.height).coerceIn(0f, 1f) * 65535).toInt().toShort())
        }
        val data = b.array().copyOf(b.position())
        sender.execute { runCatching { sock.send(DatagramPacket(data, data.size, to)) } }
    }

    // 老板键: true when this event belongs to it and must not reach the iPhone as a touch
    private fun boss(v: View, ev: MotionEvent, to: InetSocketAddress): Boolean {
        when (ev.actionMasked) {
            MotionEvent.ACTION_DOWN -> { firstDownAt = ev.eventTime; gathering = false; gatherFired = false }
            MotionEvent.ACTION_POINTER_DOWN -> if (!gathering && ev.pointerCount >= 3 &&
                (bossOn || ev.eventTime - firstDownAt <= BOSS_GATHER_MS)) {
                gathering = true; gatherFired = false; gatherY = meanY(ev)
                // the first two fingers already went to the iPhone: lift them there
                val lift = ByteBuffer.allocate(3).order(ByteOrder.LITTLE_ENDIAN).put('T'.code.toByte()).putShort((seq++).toShort())
                sender.execute { runCatching { sock.send(DatagramPacket(lift.array(), 3, to)) } }
            }
            MotionEvent.ACTION_MOVE -> if (gathering && !gatherFired && ev.pointerCount >= 3) {
                val dy = (meanY(ev) - gatherY) / v.height
                if (dy > BOSS_SWIPE && !bossOn || dy < -BOSS_SWIPE && bossOn) {
                    gatherFired = true
                    bossOn = dy > 0
                    // B, sequence, 1 = cover / 0 = uncover; sent twice in case one is lost, the receiver acts once
                    val n = bossSeq++
                    val pkt = byteArrayOf('B'.code.toByte(), (n and 0xFF).toByte(), (n shr 8 and 0xFF).toByte(),
                        if (bossOn) '1'.code.toByte() else '0'.code.toByte())
                    sender.execute {
                        runCatching { sock.send(DatagramPacket(pkt, pkt.size, to)) }
                        Thread.sleep(30)
                        runCatching { sock.send(DatagramPacket(pkt, pkt.size, to)) }
                    }
                    note = if (bossOn) "老板键开着：三指上滑回游戏" else "回到游戏"
                    show()
                } else if (dy < -BOSS_SWIPE && !bossOn) {
                    // three fingers up with nothing covering the game: the iPhone's home screen
                    gatherFired = true
                    home(to)
                }
            }
        }
        val mine = gathering || bossOn
        // the system took the fingers away mid-swipe (MIUI's three-finger gestures do, 10-29): say so instead of nothing
        if (ev.actionMasked == MotionEvent.ACTION_CANCEL && gathering && !gatherFired) {
            note = "三指被红米系统截走了（Settings › Additional settings › Gesture shortcuts 里的三指手势）"; show()
        }
        if (ev.actionMasked == MotionEvent.ACTION_UP || ev.actionMasked == MotionEvent.ACTION_CANCEL) gathering = false
        return mine
    }

    // bottom edge: true when this event must not reach the iPhone as a touch (it has just been sent home)
    private fun edge(v: View, ev: MotionEvent, to: InetSocketAddress): Boolean {
        when (ev.actionMasked) {
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_POINTER_DOWN -> {
                if (ev.actionMasked == MotionEvent.ACTION_DOWN) { edgeFrom.clear(); homed = false }
                val strip = (if (Build.VERSION.SDK_INT >= 30)
                    v.rootWindowInsets?.getInsets(WindowInsets.Type.mandatorySystemGestures())?.bottom ?: 0 else 0)
                    .takeIf { it > 0 } ?: (24 * resources.displayMetrics.density).toInt()
                val i = ev.actionIndex
                if (ev.getY(i) >= v.height - strip) edgeFrom[ev.getPointerId(i)] = ev.getY(i) else edgeFrom -= ev.getPointerId(i)
            }
            MotionEvent.ACTION_POINTER_UP -> edgeFrom -= ev.getPointerId(ev.actionIndex)
            MotionEvent.ACTION_MOVE -> if (!homed) for (i in 0 until ev.pointerCount) {
                val from = edgeFrom[ev.getPointerId(i)] ?: continue
                if ((from - ev.getY(i)) / v.height >= EDGE_SWIPE) {
                    homed = true; home(to)
                    // the bars this swipe brought up stay for a while and do not go away on hide() alone (already
                    // asked hidden): show them for good, then hide them, so that the next swipe is a first one again
                    main.post {
                        if (Build.VERSION.SDK_INT >= 30) window.insetsController?.show(WindowInsets.Type.systemBars())
                        hideBars()
                    }
                    Log.i("Touchpad", "bottom edge swipe: iPhone home")
                    break
                }
            }
        }
        val mine = homed
        if (ev.actionMasked == MotionEvent.ACTION_UP || ev.actionMasked == MotionEvent.ACTION_CANCEL) {
            edgeFrom.clear(); homed = false
        }
        return mine
    }

    // the iPhone's home screen: H, sequence; sent twice, the receiver lifts the fingers still down, presses Home once
    private fun home(to: InetSocketAddress) {
        val n = bossSeq++
        val pkt = byteArrayOf('H'.code.toByte(), (n and 0xFF).toByte(), (n shr 8 and 0xFF).toByte())
        sender.execute {
            runCatching { sock.send(DatagramPacket(pkt, pkt.size, to)) }
            Thread.sleep(30)
            runCatching { sock.send(DatagramPacket(pkt, pkt.size, to)) }
        }
        note = "回 iPhone 桌面"
        show()
    }

    private fun meanY(ev: MotionEvent): Float = (0 until ev.pointerCount).map { ev.getY(it) }.average().toFloat()

    private fun receive() {
        val buf = ByteArray(65535)
        while (alive) {
            val p = DatagramPacket(buf, buf.size)
            try { sock.receive(p) } catch (_: Exception) { if (!alive) return else continue }
            val host = p.address.hostAddress ?: continue
            val d = buf.copyOf(p.length)
            when (d.firstOrNull()?.toInt()?.toChar()) {
                'P' -> if (d.size >= 10) {
                    val sent = ByteBuffer.wrap(d, 1, 8).order(ByteOrder.LITTLE_ENDIAN).long
                    seen[host] = Seen((System.nanoTime() - sent) / 1000, SystemClock.elapsedRealtime(), d[9] == '1'.code.toByte())
                }
                // the picture comes in 8000-byte parts (a Mac sends at most 9216 bytes a packet): I, part, of, bytes
                'I' -> if (d.size > 3) {
                    val n = d[2].toInt() and 0xFF
                    if (d[1].toInt() == 0 || parts.size != n) parts = arrayOfNulls(n)
                    parts[d[1].toInt() and 0xFF] = d.copyOfRange(3, d.size)
                    if (parts.all { it != null }) {
                        val blob = parts.fold(ByteArray(0)) { a, p -> a + p!! }
                        parts = arrayOf()
                        pictured = host
                    }
                }
                'E' -> { note = String(d, 1, d.size - 1); show() }
            }
        }
    }

    // once a second: ask everyone, go with the quickest that can tap (the Redmi itself as soon as it is up)
    private fun pinger() {
        while (alive) {
            for (a in addrs.values) {
                val b = ByteBuffer.allocate(9).order(ByteOrder.LITTLE_ENDIAN).put('P'.code.toByte()).putLong(System.nanoTime())
                sender.execute { runCatching { sock.send(DatagramPacket(b.array(), 9, a)) } }
            }
            try { Thread.sleep(1000) } catch (_: InterruptedException) { return }
            val now = SystemClock.elapsedRealtime()
            // the Redmi's own receiver whenever it can tap, else stay where we are while it answers, else the quickest.
            // Comparing round trips made it flap (10-29): one slow answer from the Redmi (it was fetching a screenshot)
            // sent everything to the Mac, then back, each switch asking for a fresh start
            val fresh = seen.filter { now - it.value.at < 2500 && it.value.ready }
            val best = when {
                "127.0.0.1" in fresh -> "127.0.0.1"
                target != null && target in fresh -> target
                else -> fresh.minByOrNull { it.value.us }?.key
            }
            if (best != target) { target = best; pictured = null; lastAsk = 0 }
            if (best != null && pictured != best && now - lastAsk > 4000) {
                lastAsk = now
                addrs[best]?.let { a -> sender.execute { runCatching { sock.send(DatagramPacket(byteArrayOf('S'.code.toByte()), 1, a)) } } }
            }
            note = when {
                bossOn -> "老板键开着：三指上滑回游戏"
                best == null -> "正在连 iPhone…"
                best == "127.0.0.1" -> "直连 iPhone"
                else -> "经电脑（来回 ${(seen[best]?.us ?: 0) / 1000} 毫秒）"
            } + "  · 返回两次退出"
            show()
        }
    }

    private fun show() = main.post { label.text = note }

    override fun onDestroy() {
        alive = false
        sock.close()
        sender.shutdownNow()
        super.onDestroy()
    }
}
