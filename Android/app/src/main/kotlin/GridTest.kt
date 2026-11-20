package ark.remote

import android.annotation.SuppressLint
import android.app.Activity
import android.graphics.Color as AndroidColor
import android.os.Bundle
import android.view.WindowManager
import android.webkit.JavascriptInterface
import android.webkit.WebView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import java.io.File

/// 格子测速 (10-28): arkremote://grid opens grid.html full screen, edge to edge with the status and navigation bars
/// hidden, so every cell of the page sits where the same cell of the home screen does. The Mac puts the page in the
/// app's external files dir with adb (Android/data/<package>/files/grid.html), so it changes without a new APK;
/// the page posts its results to ntfy itself and calls gridNative.close() when done.
class GridTestActivity : Activity() {
    @SuppressLint("SetJavaScriptEnabled")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.attributes = window.attributes.apply {
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }
        WindowCompat.setDecorFitsSystemWindows(window, false)
        val web = WebView(this)
        web.setBackgroundColor(AndroidColor.BLACK)
        setContentView(web)
        WindowCompat.getInsetsController(window, web).apply {
            hide(WindowInsetsCompat.Type.systemBars())
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
        web.settings.javaScriptEnabled = true
        web.settings.domStorageEnabled = true
        web.settings.textZoom = 100
        web.addJavascriptInterface(Bridge(), "gridNative")
        val page = File(getExternalFilesDir(null), "grid.html")
        if (page.isFile) {
            web.loadDataWithBaseURL("https://grid.local/", page.readText(), "text/html", "utf-8", null)
        } else {
            web.loadDataWithBaseURL(null, "<body style='background:#000;color:#fff;font:20px sans-serif;padding:60px 24px'>测速页还没放进来</body>", "text/html", "utf-8", null)
        }
    }

    inner class Bridge {
        @JavascriptInterface
        fun close() {
            runOnUiThread { finish() }
        }
    }
}
