package ark.remote

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattServer
import android.bluetooth.BluetoothGattServerCallback
import android.bluetooth.BluetoothGattService
import android.bluetooth.BluetoothHidDevice
import android.bluetooth.BluetoothHidDeviceAppQosSettings
import android.bluetooth.BluetoothHidDeviceAppSdpSettings
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.ParcelUuid
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView
import java.util.UUID
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.roundToInt
import kotlin.math.sign

/// 蓝牙连点: the Redmi registers as a Bluetooth mouse (BluetoothHidDevice, Android 9+, no root) and moves
/// AssistiveTouch's pointer on the iPhone, so taps no longer go through the Mac, Wi-Fi or Tailscale. iOS reads a mouse as
/// relative motion only (developer reports: an absolute descriptor stops the pointer), so the pointer is pushed into a
/// corner once when clicking starts, and from there every move is counted.
///
/// 10-29 (Gemini's review of the 10-28 trial, which the owner forwarded):
/// - one push into the corner when clicking starts, left edge first and then along it, not one before every tap;
/// - every move that has to land somewhere goes STEP counts every TICK ms on one axis at a time: iOS scales pointer
///   motion by speed (10-28: 500-count jumps 8 ms apart went 1.6 to 2.4 points per count), so one fixed speed keeps
///   counts → points one ratio, measured per screen (outer display upright, inner display wide);
/// - a report the stack refuses is sent again; three refusals and the next tap starts from the corner again;
/// - a partial wake lock while clicking (the Redmi goes in his pocket, screen off), let go when clicking stops;
/// - a dropped iPhone is called back every 5 s; nothing clicking for 30 min and the service quits on its own, so a
///   forgotten switch doesn't keep the Bluetooth link up all day. He opens it by hand before playing (owner, 10-29).
/// Driven over adb until the iPhone's switch talks to it:
///   adb shell am start-foreground-service -n com.herclyon.arkremote/ark.remote.BtMouseService --es cmd "status"
/// cmd: status | screen w h | gain gx gy lead | corner sx sy | anchor | walk cx cy | goto x y | click
///      | run fx0 fy0 fx1 fy1 hz | stop | quit. Points are the iPhone screen's, from its top-left; fx/fy are 0~1.
class BtMouseService : Service() {
    companion object {
        const val TAG = "BtMouse"
        private const val CHANNEL = "btmouse"
        // 10-29 Gemini's second review: one fixed speed is what keeps the ratio, not a slow one, so a faster one lets
        // the first tap come within ~2 s of 开始 (he wants it to start as soon as he presses, 10-26)
        const val STEP = 12
        const val TICK = 12L
        private const val ANCHOR_STEP = 24
        private const val ANCHOR_REPORTS = 55
        private const val IDLE_QUIT = 30 * 60_000L
        private const val JUMP = 60.0
        @Volatile var state: String = "没开"
        @Volatile var alive = false
        // 开关: the iPhone's 连点开关 shortcut writes one command line to this characteristic over Bluetooth LE and
        // reads the answer back (Sources/ArkRemote/Pages/Phone/RedmiSwitch.swift), no Mac, Wi-Fi or Tailscale
        val SWITCH_SERVICE: UUID = UUID.fromString("7a3c0001-5b1e-4c8e-9f6a-2d1e0c0a11e1")
        val SWITCH_COMMAND: UUID = UUID.fromString("7a3c0002-5b1e-4c8e-9f6a-2d1e0c0a11e1")

        // Generic Desktop / Mouse, report id 1: 3 buttons, X and Y relative 16-bit, wheel 8-bit.
        val DESCRIPTOR = byteArrayOf(
            0x05, 0x01, 0x09, 0x02, 0xA1.toByte(), 0x01, 0x85.toByte(), 0x01,
            0x09, 0x01, 0xA1.toByte(), 0x00,
            0x05, 0x09, 0x19, 0x01, 0x29, 0x03, 0x15, 0x00, 0x25, 0x01, 0x95.toByte(), 0x03, 0x75, 0x01, 0x81.toByte(), 0x02,
            0x95.toByte(), 0x01, 0x75, 0x05, 0x81.toByte(), 0x03,
            0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x16, 0x01, 0x80.toByte(), 0x26, 0xFF.toByte(), 0x7F,
            0x75, 0x10, 0x95.toByte(), 0x02, 0x81.toByte(), 0x06,
            0x09, 0x38, 0x15, 0x81.toByte(), 0x25, 0x7F, 0x75, 0x08, 0x95.toByte(), 0x01, 0x81.toByte(), 0x06,
            0xC0.toByte(), 0xC0.toByte(),
        )
    }

    private var hid: BluetoothHidDevice? = null
    @Volatile private var host: BluetoothDevice? = null
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private lateinit var wake: PowerManager.WakeLock
    @Volatile private var quitting = false
    @Volatile private var clicking: Thread? = null
    @Volatile private var lastUse = SystemClock.elapsedRealtime()
    // taps since clicking started, so status read twice a minute apart shows the pace (screen off in his pocket too)
    @Volatile private var clicks = 0

    // where the pointer is thought to be, in iPhone points; only known after anchor()
    @Volatile private var anchored = false
    private var posX = 0.0
    private var posY = 0.0
    private var screenW = 951.0
    private var screenH = 669.0
    private var gainX = 1.0
    private var gainY = 1.0
    // points the pointer jumps on the first report after standing still (10-29 calibration on the outer display:
    // 48 counts went 44.7 pt and 204 went 173.3, i.e. 5.1 + 0.825 per count; the second axis of the same move had none)
    private var lead = 0.0
    private var cornerX = -1
    private var cornerY = -1

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        alive = true
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "蓝牙连点", NotificationManager.IMPORTANCE_LOW))
        val n = Notification.Builder(this, CHANNEL).setContentTitle("蓝牙连点").setContentText("红米当 iPhone 的蓝牙鼠标")
            .setSmallIcon(android.R.drawable.stat_sys_data_bluetooth).build()
        if (Build.VERSION.SDK_INT >= 29) startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        else startForeground(1, n)
        wake = getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "ArkRemote:btmouse")
        wake.setReferenceCounted(false)
        load()
        open()
        openSwitch()
        main.postDelayed(idleCheck, 60_000)
    }

    private val prefs get() = getSharedPreferences("btmouse", Context.MODE_PRIVATE)

    private fun load() {
        val p = prefs
        cornerX = p.getInt("cornerX", -1); cornerY = p.getInt("cornerY", -1)
        setScreen(p.getFloat("w", 951f).toDouble(), p.getFloat("h", 669f).toDouble())
    }

    // each screen keeps its own counts → points ratio
    private fun setScreen(w: Double, h: Double) {
        screenW = w; screenH = h
        val k = "${w.roundToInt()}x${h.roundToInt()}"
        // a screen not measured yet takes the last one measured, else the outer display's 10-29 numbers: the pointer's
        // speed is in points, the same on both (42 never wrote the .last ones, so the wide screens went 1.0 / 0, Gemini)
        gainX = prefs.getFloat("gx.$k", prefs.getFloat("gx.last", 0.825f)).toDouble()
        gainY = prefs.getFloat("gy.$k", prefs.getFloat("gy.last", 0.825f)).toDouble()
        lead = prefs.getFloat("lead.$k", prefs.getFloat("lead.last", 5.08f)).toDouble()
        prefs.edit().putFloat("w", w.toFloat()).putFloat("h", h.toFloat()).apply()
        anchored = false
    }

    @SuppressLint("MissingPermission")
    private fun lastHost(): BluetoothDevice? {
        val a = prefs.getString("host", null) ?: return null
        return getSystemService(BluetoothManager::class.java)?.adapter?.getRemoteDevice(a)
    }

    @SuppressLint("MissingPermission")
    private fun open() {
        val adapter = getSystemService(BluetoothManager::class.java)?.adapter ?: return say("这台手机没有蓝牙")
        adapter.getProfileProxy(this, object : BluetoothProfile.ServiceListener {
            override fun onServiceConnected(profile: Int, proxy: BluetoothProfile) {
                val h = proxy as BluetoothHidDevice
                hid = h
                val sdp = BluetoothHidDeviceAppSdpSettings("ArkRemote 连点", "红米当鼠标点 iPhone", "herclyon",
                    BluetoothHidDevice.SUBCLASS1_MOUSE, DESCRIPTOR)
                val qos = BluetoothHidDeviceAppQosSettings(BluetoothHidDeviceAppQosSettings.SERVICE_BEST_EFFORT,
                    800, 9, 0, 11250, BluetoothHidDeviceAppQosSettings.MAX)
                val ok = h.registerApp(sdp, null, qos, worker, object : BluetoothHidDevice.Callback() {
                    override fun onAppStatusChanged(pluggedDevice: BluetoothDevice?, registered: Boolean) {
                        say(if (registered) "已注册成蓝牙鼠标，等 iPhone 连" else "注册被取消")
                        // a host paired before reconnects by itself; else call the last iPhone
                        if (registered) (pluggedDevice ?: lastHost())?.let { h.connect(it) }
                    }

                    override fun onConnectionStateChanged(device: BluetoothDevice, st: Int) {
                        when (st) {
                            BluetoothProfile.STATE_CONNECTED -> {
                                host = device
                                prefs.edit().putString("host", device.address).apply()
                                say("已连上 ${device.name ?: device.address}")
                                worker.execute { ready() }
                            }
                            BluetoothProfile.STATE_DISCONNECTED -> {
                                if (host == device) host = null
                                // the iPhone may put the pointer anywhere when it comes back
                                anchored = false
                                say("断开了 ${device.name ?: device.address}，每 5 秒叫一次")
                                if (!quitting) { main.removeCallbacks(recall); main.postDelayed(recall, 5000) }
                            }
                        }
                    }
                })
                if (!ok) say("注册蓝牙鼠标失败")
            }

            override fun onServiceDisconnected(profile: Int) { hid = null; say("蓝牙鼠标服务断了") }
        }, BluetoothProfile.HID_DEVICE)
    }

    private var gatt: BluetoothGattServer? = null
    private val advertised = object : AdvertiseCallback() {
        override fun onStartFailure(errorCode: Int) { say("开关的蓝牙广播没开起来（$errorCode）") }
    }

    // one writable, readable characteristic: write a command line, read back the latest state line
    @SuppressLint("MissingPermission")
    private fun openSwitch() {
        val bm = getSystemService(BluetoothManager::class.java) ?: return
        val g = bm.openGattServer(this, object : BluetoothGattServerCallback() {
            override fun onCharacteristicWriteRequest(device: BluetoothDevice, requestId: Int, ch: BluetoothGattCharacteristic,
                                                      prepared: Boolean, responseNeeded: Boolean, offset: Int, value: ByteArray?) {
                if (responseNeeded) gatt?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, 0, null)
                val c = value?.toString(Charsets.UTF_8)?.trim().orEmpty()
                lastUse = SystemClock.elapsedRealtime()
                if (c.isNotEmpty()) worker.execute { run(c) }
            }

            override fun onCharacteristicReadRequest(device: BluetoothDevice, requestId: Int, offset: Int, ch: BluetoothGattCharacteristic) {
                val v = state.toByteArray(Charsets.UTF_8)
                val from = offset.coerceIn(0, v.size)
                gatt?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, offset, v.copyOfRange(from, v.size))
            }
        }) ?: return say("开关的蓝牙服务开不起来")
        val svc = BluetoothGattService(SWITCH_SERVICE, BluetoothGattService.SERVICE_TYPE_PRIMARY)
        svc.addCharacteristic(BluetoothGattCharacteristic(SWITCH_COMMAND,
            BluetoothGattCharacteristic.PROPERTY_WRITE or BluetoothGattCharacteristic.PROPERTY_READ,
            BluetoothGattCharacteristic.PERMISSION_WRITE or BluetoothGattCharacteristic.PERMISSION_READ))
        g.addService(svc)
        gatt = g
        bm.adapter?.bluetoothLeAdvertiser?.startAdvertising(
            AdvertiseSettings.Builder().setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY).setConnectable(true)
                .setTimeout(0).setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_MEDIUM).build(),
            AdvertiseData.Builder().addServiceUuid(ParcelUuid(SWITCH_SERVICE)).setIncludeDeviceName(false).build(),
            advertised) ?: say("这台手机发不了蓝牙广播，开关用不了")
    }

    private val recall = object : Runnable {
        @SuppressLint("MissingPermission")
        override fun run() {
            if (quitting || host != null) return
            lastHost()?.let { hid?.connect(it) }
            main.postDelayed(this, 5000)
        }
    }

    private val idleCheck = object : Runnable {
        override fun run() {
            if (clicking == null && SystemClock.elapsedRealtime() - lastUse > IDLE_QUIT) {
                say("30 分钟没在连点，自己关了")
                stopSelf()
                return
            }
            main.postDelayed(this, 60_000)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        lastUse = SystemClock.elapsedRealtime()
        val c = intent?.getStringExtra("cmd")?.trim()
        when {
            c == null -> {}
            c == "stop" -> stopClicking()
            c == "quit" -> stopSelf()
            else -> worker.execute { run(c) }
        }
        return START_NOT_STICKY
    }

    private fun run(c: String) {
        val a = c.split(Regex("\\s+"))
        val d = { i: Int -> a.getOrNull(i)?.toDoubleOrNull() ?: 0.0 }
        // toggle fx0 fy0 fx1 fy1 hz w h: the iPhone's switch; stops when clicking, else clicks in that box on that screen
        if (a[0] == "toggle") {
            if (clicking != null) { stopClicking(); return }
            if (a.size >= 8 && (d(6) != screenW || d(7) != screenH)) setScreen(d(6), d(7))
            Log.i(TAG, "开关到了（iPhone 说屏 ${a.getOrNull(6)}x${a.getOrNull(7)}，读数 ${a.getOrNull(8)}）：${if (anchored) "光标位置还记得，不用找起点" else "要先找起点"}")
            return startClicking(d(1), d(2), d(3), d(4), d(5).roundToInt().coerceIn(1, 20))
        }
        if (a[0] == "stop") return stopClicking()
        if (clicking != null && a[0] != "status") return say("在连点，先 stop")
        when (a[0]) {
            "status" -> say("状态：${if (host != null) "连着" else "没连"}，${if (clicking != null) "在点（已点 $clicks 下）" else "没在点"}，" +
                "屏 ${screenW}x$screenH，比例 $gainX / $gainY / $lead，角 $cornerX,$cornerY，" +
                if (anchored) "光标约在 ${posX.roundToInt()},${posY.roundToInt()}" else "还没找起点")
            "screen" -> { setScreen(d(1), d(2)); say("屏 ${screenW}x$screenH，比例 $gainX / $gainY") }
            "gain" -> {
                gainX = d(1); gainY = d(2); lead = d(3)
                val k = "${screenW.roundToInt()}x${screenH.roundToInt()}"
                prefs.edit().putFloat("gx.$k", gainX.toFloat()).putFloat("gy.$k", gainY.toFloat())
                    .putFloat("lead.$k", lead.toFloat()).putFloat("gx.last", gainX.toFloat())
                    .putFloat("gy.last", gainY.toFloat()).putFloat("lead.last", lead.toFloat()).apply()
                say("比例 $gainX / $gainY，起步多走 $lead（$k）")
            }
            "corner" -> {
                cornerX = if (d(1) < 0) -1 else 1; cornerY = if (d(2) < 0) -1 else 1
                prefs.edit().putInt("cornerX", cornerX).putInt("cornerY", cornerY).apply()
                anchored = false
                say("起点角 $cornerX,$cornerY")
            }
            "anchor" -> say(if (anchor()) "找到起点" else "找起点时发送失败")
            "walk" -> { walk(d(1).roundToInt(), d(2).roundToInt()); say("走完 ${a.getOrNull(1)} ${a.getOrNull(2)}") }
            "goto" -> say(if (goTo(d(1), d(2))) "到了约 ${posX.roundToInt()},${posY.roundToInt()}" else "还没找起点或发送失败")
            "click" -> { click(); say("点完") }
            "run" -> startClicking(d(1), d(2), d(3), d(4), d(5).roundToInt().coerceIn(1, 20))
            else -> say("不认识的指令：$c")
        }
    }

    // left (or right) edge first, then along it into the corner, so the top or bottom edge is touched only at the end
    private fun anchor(): Boolean {
        var ok = true
        repeat(ANCHOR_REPORTS) { ok = send(0, cornerX * ANCHOR_STEP, 0) && ok; Thread.sleep(TICK) }
        repeat(ANCHOR_REPORTS) { ok = send(0, 0, cornerY * ANCHOR_STEP) && ok; Thread.sleep(TICK) }
        posX = if (cornerX < 0) 0.0 else screenW
        posY = if (cornerY < 0) 0.0 else screenH
        anchored = ok
        return ok
    }

    // counts at the one fixed speed, x then y
    private fun walk(cx: Int, cy: Int): Boolean {
        var ok = true
        // both axes in the same reports (10-29: one after the other made the first tap and every hop slower)
        var x = cx; var y = cy
        while (x != 0 || y != 0) {
            val sx = x.coerceIn(-STEP, STEP); val sy = y.coerceIn(-STEP, STEP)
            ok = send(0, sx, sy) && ok; x -= sx; y -= sy; Thread.sleep(TICK)
        }
        return ok
    }

    private fun goTo(x: Double, y: Double): Boolean {
        if (!anchored) return false
        // the start jump goes the way the move goes
        val dx = x - posX; val dy = y - posY
        val d = hypot(dx, dy)
        if (d < 1) return true
        val k = if (d > lead) (d - lead) / d else 0.0
        val cx = (dx * k / gainX).roundToInt(); val cy = (dy * k / gainY).roundToInt()
        val ok = walk(cx, cy)
        if (cx != 0 || cy != 0) { posX += dx / d * lead + cx * gainX; posY += dy / d * lead + cy * gainY }
        if (!ok) anchored = false
        return ok
    }

    private fun click() { send(1, 0, 0); Thread.sleep(25); send(0, 0, 0) }

    // the moment the iPhone connects, the pointer goes to the corner once and then waits in the middle of the last
    // box, so a press of the switch taps at once (10-29: he saw the corner trip on every start and won't have it)
    private fun ready() {
        val b = prefs.getString("box", null)?.split(" ")?.mapNotNull { it.toDoubleOrNull() } ?: return
        if (b.size < 4 || clicking != null || host == null) return
        if (!anchor()) return
        goTo((b[0] + b[2]) / 2 * screenW, (b[1] + b[3]) / 2 * screenH)
        Log.i(TAG, "光标已在框中间等着")
    }

    private fun startClicking(fx0: Double, fy0: Double, fx1: Double, fy1: Double, hz: Int) {
        prefs.edit().putString("box", "$fx0 $fy0 $fx1 $fy1").apply()
        val x0 = minOf(fx0, fx1).coerceIn(0.0, 1.0) * screenW; val x1 = maxOf(fx0, fx1).coerceIn(0.0, 1.0) * screenW
        val y0 = minOf(fy0, fy1).coerceIn(0.0, 1.0) * screenH; val y1 = maxOf(fy0, fy1).coerceIn(0.0, 1.0) * screenH
        val period = 1000L / hz
        clicks = 0
        val started = SystemClock.uptimeMillis()
        wake.acquire(4 * 3600_000L)
        val t = Thread {
            say("开始连点，每秒 $hz 下")
            try {
                while (clicking === Thread.currentThread()) {
                    if (host == null) { Thread.sleep(500); continue }
                    if (!anchored && !anchor()) { Thread.sleep(500); continue }
                    val t0 = SystemClock.uptimeMillis()
                    // he wants ten-odd taps a second anywhere in the box, not exact spots (10-29): after the first trip
                    // into the box each tap hops at most JUMP points from the last, so a move is a report or two
                    // anywhere in the part of the box within JUMP of the last tap, evenly (10-29: clamping a hop to the
                    // box piled taps on its edges and he saw a pattern)
                    val inBox = posX in x0..x1 && posY in y0..y1
                    fun pick(p: Double, lo: Double, hi: Double) =
                        if (!inBox) lo + Math.random() * (hi - lo)
                        else maxOf(lo, p - JUMP).let { a -> a + Math.random() * (minOf(hi, p + JUMP) - a) }
                    val tx = pick(posX, x0, x1); val ty = pick(posY, y0, y1)
                    if (goTo(tx, ty)) {
                        click(); clicks++
                        if (clicks == 1) Log.i(TAG, "第一下：开始后 ${SystemClock.uptimeMillis() - started} 毫秒")
                    }
                    val left = period - (SystemClock.uptimeMillis() - t0)
                    if (left > 0) Thread.sleep(left)
                }
            } catch (_: InterruptedException) {
            } finally {
                if (wake.isHeld) wake.release()
                lastUse = SystemClock.elapsedRealtime()
                say("停了")
            }
        }
        clicking = t
        t.start()
    }

    private fun stopClicking() { clicking?.let { clicking = null; it.interrupt() } }

    // the stack refuses a report when its queue is full: send again a tick later, give up after three
    @SuppressLint("MissingPermission")
    private fun send(buttons: Int, dx: Int, dy: Int): Boolean {
        val h = hid ?: return false
        val d = host ?: return false
        val r = byteArrayOf(buttons.toByte(), (dx and 0xFF).toByte(), (dx shr 8 and 0xFF).toByte(),
            (dy and 0xFF).toByte(), (dy shr 8 and 0xFF).toByte(), 0)
        repeat(3) {
            if (h.sendReport(d, 1, r)) return true
            Thread.sleep(TICK)
        }
        say("发送失败（连发三次没发出去），下一下先重新找起点")
        return false
    }

    private fun say(s: String) { state = s; Log.i(TAG, s); main.post { BtMouseActivity.refresh?.invoke() } }

    @SuppressLint("MissingPermission")
    override fun onDestroy() {
        quitting = true
        alive = false
        stopClicking()
        main.removeCallbacksAndMessages(null)
        if (wake.isHeld) wake.release()
        getSystemService(BluetoothManager::class.java)?.adapter?.bluetoothLeAdvertiser?.stopAdvertising(advertised)
        gatt?.close()
        hid?.let {
            it.unregisterApp()
            getSystemService(BluetoothManager::class.java)?.adapter?.closeProfileProxy(BluetoothProfile.HID_DEVICE, it)
        }
        worker.shutdown()
        state = "关了"
        BtMouseActivity.refresh?.invoke()
        super.onDestroy()
    }
}

/// The 蓝牙连点 screen (手机 › 蓝牙连点, or arkremote://btmouse): opening it asks for the Bluetooth permissions and
/// turns the mouse on; 关 turns it off. 「让 iPhone 能搜到」 is only for pairing a new iPhone (the system asks him to
/// allow 120 s of being visible).
class BtMouseActivity : Activity() {
    companion object { var refresh: (() -> Unit)? = null }

    private lateinit var status: TextView

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val box = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(48, 160, 48, 48) }
        status = TextView(this).apply { textSize = 20f }
        val on = Button(this).apply { text = "开"; setOnClickListener { start() } }
        val off = Button(this).apply {
            text = "关"
            setOnClickListener { stopService(Intent(this@BtMouseActivity, BtMouseService::class.java)) }
        }
        val find = Button(this).apply { text = "让 iPhone 能搜到（120 秒，配新手机才用）"; setOnClickListener { discoverable() } }
        box.addView(status); box.addView(on); box.addView(off); box.addView(find)
        setContentView(box)
        refresh = { status.text = "蓝牙连点：${BtMouseService.state}" }
        val need = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= 31) need += listOf(Manifest.permission.BLUETOOTH_CONNECT, Manifest.permission.BLUETOOTH_ADVERTISE)
        if (Build.VERSION.SDK_INT >= 33) need += Manifest.permission.POST_NOTIFICATIONS
        val missing = need.filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isEmpty()) start() else requestPermissions(missing.toTypedArray(), 1)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (Build.VERSION.SDK_INT < 31 || checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED) start()
        else status.text = "没给蓝牙权限，连点用不了"
    }

    private fun start() {
        startForegroundService(Intent(this, BtMouseService::class.java))
        refresh?.invoke()
    }

    @SuppressLint("MissingPermission")
    private fun discoverable() {
        startActivity(Intent(BluetoothAdapter.ACTION_REQUEST_DISCOVERABLE).putExtra(BluetoothAdapter.EXTRA_DISCOVERABLE_DURATION, 120))
    }

    override fun onDestroy() { refresh = null; super.onDestroy() }
}
