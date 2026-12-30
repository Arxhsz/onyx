package app.onyx.client

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.DownloadManager
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.view.WindowInsets
import android.view.inputmethod.EditorInfo
import android.webkit.CookieManager
import android.webkit.GeolocationPermissions
import android.webkit.JavascriptInterface
import android.webkit.PermissionRequest
import android.webkit.URLUtil
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import kotlin.concurrent.thread

/** The page of your own PC as an app: the address, the microphone, files, alerts, vibration and work that goes on in the background. */
class MainActivity : Activity() {
    private lateinit var frame: FrameLayout
    private lateinit var web: WebView
    private var form: View? = null
    private var files: ValueCallback<Array<Uri>>? = null
    private var ear: SpeechRecognizer? = null
    private var language = "en-US"
    private var hearing = false
    private var shown = false
    private var busy = false
    private val afterAsking = mutableMapOf<Int, (Boolean) -> Unit>()
    private val kept by lazy { getSharedPreferences("onyx", MODE_PRIVATE) }
    private var server: String
        get() = kept.getString("server", "")!!
        set(value) = kept.edit().putString("server", value).apply()

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        frame = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }
        frame.setOnApplyWindowInsetsListener { view, insets ->
            if (Build.VERSION.SDK_INT >= 30) {
                val edge = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout() or WindowInsets.Type.ime())
                view.setPadding(edge.left, edge.top, edge.right, edge.bottom)
                WindowInsets.CONSUMED
            } else {
                @Suppress("DEPRECATION")
                view.setPadding(insets.systemWindowInsetLeft, insets.systemWindowInsetTop, insets.systemWindowInsetRight, insets.systemWindowInsetBottom)
                @Suppress("DEPRECATION")
                insets.consumeSystemWindowInsets()
            }
        }
        web = WebView(this)
        frame.addView(web, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT))
        setContentView(frame)
        prepare()
        if (Build.VERSION.SDK_INT >= 33) onBackInvokedDispatcher.registerOnBackInvokedCallback(0) { back() }
        intent.getStringExtra("server")?.let { if (applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0) server = clean(it) }  // for tests
        if (server.isEmpty()) askAddress("") else go(intent.getStringExtra("chat").orEmpty())
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        val chat = intent.getStringExtra("chat").orEmpty()
        if (chat.isNotEmpty() && server.isNotEmpty()) go(chat)
    }

    private fun go(chat: String = "") {
        form?.let { frame.removeView(it) }
        form = null
        web.visibility = View.VISIBLE
        web.loadUrl(if (chat.isEmpty()) "$server/" else server + "/?chat=" + Uri.encode(chat))
    }

    private fun ours(url: String?): Boolean {
        val (a, b) = Uri.parse(url ?: return false) to Uri.parse(server)
        return server.isNotEmpty() && a.scheme == b.scheme && a.host == b.host && a.port == b.port
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun prepare() {
        web.setBackgroundColor(Color.BLACK)
        web.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            mediaPlaybackRequiresUserGesture = false
            allowFileAccess = false
            allowContentAccess = false
        }
        web.addJavascriptInterface(Bridge(), "OnyxShell")
        web.webViewClient = object : WebViewClient() {
            // only the page of your PC opens in here, so nothing else ever meets the bridge
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                if (ours(request.url.toString())) return false
                if (request.isForMainFrame && request.url.scheme in listOf("http", "https", "mailto")) runCatching { startActivity(Intent(Intent.ACTION_VIEW, request.url)) }
                return true
            }

            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                if (request.isForMainFrame) askAddress("Your PC does not answer. Is it on, and is Tailscale connected here?")
            }

            override fun onPageFinished(view: WebView, url: String) = CookieManager.getInstance().flush()

            override fun onRenderProcessGone(view: WebView, detail: android.webkit.RenderProcessGoneDetail): Boolean {
                recreate()
                return true
            }
        }
        web.webChromeClient = object : WebChromeClient() {
            override fun onPermissionRequest(request: PermissionRequest) {
                val needs = request.resources.mapNotNull {
                    when (it) {
                        PermissionRequest.RESOURCE_AUDIO_CAPTURE -> Manifest.permission.RECORD_AUDIO
                        PermissionRequest.RESOURCE_VIDEO_CAPTURE -> Manifest.permission.CAMERA
                        else -> null
                    }
                }
                if (!ours(request.origin.toString()) || needs.size != request.resources.size) return request.deny()
                ask(needs) { yes -> if (yes) request.grant(request.resources) else request.deny() }
            }

            override fun onGeolocationPermissionsShowPrompt(origin: String, answer: GeolocationPermissions.Callback) {
                if (!ours(origin)) return answer.invoke(origin, false, false)
                ask(listOf(Manifest.permission.ACCESS_COARSE_LOCATION, Manifest.permission.ACCESS_FINE_LOCATION)) {
                    answer.invoke(origin, allowed(Manifest.permission.ACCESS_COARSE_LOCATION), false)
                }
            }

            override fun onShowFileChooser(view: WebView, chosen: ValueCallback<Array<Uri>>, how: FileChooserParams): Boolean {
                files?.onReceiveValue(null)
                files = chosen
                val pick = how.createIntent().putExtra(Intent.EXTRA_ALLOW_MULTIPLE, how.mode == FileChooserParams.MODE_OPEN_MULTIPLE)
                return runCatching { @Suppress("DEPRECATION") startActivityForResult(pick, 7) }.onFailure { files = null }.isSuccess
            }
        }
        web.setDownloadListener { url, agent, about, type, _ ->
            if (!ours(url)) return@setDownloadListener
            val name = URLUtil.guessFileName(url, about, type)
            val wish = DownloadManager.Request(Uri.parse(url)).setMimeType(type).setTitle(name)
                .addRequestHeader("Cookie", CookieManager.getInstance().getCookie(url).orEmpty()).addRequestHeader("User-Agent", agent)
                .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
                .setDestinationInExternalPublicDir(Environment.DIRECTORY_DOWNLOADS, name)
            getSystemService(DownloadManager::class.java).enqueue(wish)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(asked: Int, result: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(asked, result, data)
        if (asked != 7) return
        val several = data?.clipData?.let { clip -> Array(clip.itemCount) { clip.getItemAt(it).uri } }
        files?.onReceiveValue(if (result == RESULT_OK) several ?: WebChromeClient.FileChooserParams.parseResult(result, data) else null)
        files = null
    }

    // Permissions

    private fun allowed(what: String) = checkSelfPermission(what) == PackageManager.PERMISSION_GRANTED
    private fun ask(what: List<String>, then: (Boolean) -> Unit) {
        if (what.all(::allowed)) return then(true)
        val number = 100 + afterAsking.size
        afterAsking[number] = then
        requestPermissions(what.toTypedArray(), number)
    }

    override fun onRequestPermissionsResult(asked: Int, what: Array<String>, results: IntArray) {
        super.onRequestPermissionsResult(asked, what, results)
        afterAsking.remove(asked)?.invoke(results.isNotEmpty() && results.all { it == PackageManager.PERMISSION_GRANTED })
    }

    // On and off the screen

    override fun onStart() {
        super.onStart()
        shown = true
        stopService(Intent(this, Working::class.java))
    }

    override fun onPause() {
        if (busy) runCatching { startForegroundService(Intent(this, Working::class.java)) }  // still allowed here; later it would not be
        super.onPause()
    }

    override fun onResume() {
        super.onResume()
        stopService(Intent(this, Working::class.java))
    }

    override fun onStop() {
        shown = false
        super.onStop()
    }

    override fun onDestroy() {
        ear?.destroy()
        stopService(Intent(this, Working::class.java))
        web.destroy()
        super.onDestroy()
    }

    @SuppressLint("GestureBackNavigation")  // only for Android 12 and older; the newer way is set in onCreate
    @Deprecated("Deprecated in Java")
    override fun onBackPressed() = back()
    private fun back() {
        if (form != null && web.url != null && ours(web.url)) go() else if (form == null && web.canGoBack()) web.goBack() else moveTaskToBack(true)
    }

    // What the page may ask of the app

    inner class Bridge {
        @JavascriptInterface fun alert(title: String, words: String, chat: String) = runOnUiThread { if (!shown) Alerts.show(this@MainActivity, title, words, chat) }
        @JavascriptInterface fun busy(on: Boolean) = runOnUiThread {
            if (on && !busy && Build.VERSION.SDK_INT >= 33 && !allowed(Manifest.permission.POST_NOTIFICATIONS) && !kept.getBoolean("askedAlerts", false)) {
                kept.edit().putBoolean("askedAlerts", true).apply()  // once, when the first reply is on its way
                ask(listOf(Manifest.permission.POST_NOTIFICATIONS)) { }
            }
            busy = on
            if (!on) stopService(Intent(this@MainActivity, Working::class.java))
        }
        @JavascriptInterface fun listen(lang: String) = runOnUiThread { ask(listOf(Manifest.permission.RECORD_AUDIO)) { if (it) hear(lang) else told("error", "not-allowed") } }
        @JavascriptInterface fun quiet() = runOnUiThread { hearing = false; ear?.stopListening() }
        @JavascriptInterface fun address() = runOnUiThread { askAddress("") }
    }

    private fun told(kind: String, words: String) = web.evaluateJavascript("window.onyxHeard(${JSONObject.quote(kind)}, ${JSONObject.quote(words)})", null)

    /** Speech is turned into words on this device. It listens on after a pause, until the page has enough. */
    private fun hear(lang: String) {
        language = lang
        val here = Build.VERSION.SDK_INT >= 31 && SpeechRecognizer.isOnDeviceRecognitionAvailable(this)
        if (!here && !SpeechRecognizer.isRecognitionAvailable(this)) return told("error", "this device has no speech recognition")
        if (ear == null) ear = (if (here) SpeechRecognizer.createOnDeviceSpeechRecognizer(this) else SpeechRecognizer.createSpeechRecognizer(this)).apply {
            setRecognitionListener(object : RecognitionListener {
                fun words(from: Bundle?) = from?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty()
                fun next() { if (hearing) begin() else told("end", "") }
                override fun onPartialResults(part: Bundle?) { words(part).let { if (it.isNotEmpty()) told("part", it) } }
                override fun onResults(all: Bundle?) { told("final", words(all)); next() }
                override fun onError(why: Int) {
                    if (why == SpeechRecognizer.ERROR_NO_MATCH || why == SpeechRecognizer.ERROR_SPEECH_TIMEOUT) return next()
                    if (!hearing) return told("end", "")
                    hearing = false
                    told("error", if (why == SpeechRecognizer.ERROR_NETWORK || why == SpeechRecognizer.ERROR_SERVER) "the speech service did not answer" else "speech error $why")
                }
                override fun onReadyForSpeech(p: Bundle?) {}
                override fun onBeginningOfSpeech() {}
                override fun onRmsChanged(v: Float) {}
                override fun onBufferReceived(b: ByteArray?) {}
                override fun onEndOfSpeech() {}
                override fun onEvent(t: Int, p: Bundle?) {}
            })
        }
        hearing = true
        begin()
    }

    private fun begin() = ear?.startListening(
        Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE, language).putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true).putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true))

    // The address of your PC

    private fun clean(typed: String): String {
        val words = typed.trim().trimEnd('/')
        val url = Uri.parse(if ("://" in words) words else "https://$words")
        val near = url.scheme == "http" && url.host in listOf("localhost", "127.0.0.1", "10.0.2.2")
        if (url.host.isNullOrEmpty() || url.scheme != "https" && !near) return ""
        return "${url.scheme}://${url.host}" + if (url.port > 0) ":${url.port}" else ""
    }

    private fun askAddress(why: String) {
        form?.let { frame.removeView(it) }
        web.visibility = View.GONE
        fun dp(n: Int) = (n * resources.displayMetrics.density).toInt()
        fun round(color: Int, radius: Int) = GradientDrawable().apply { setColor(color); cornerRadius = dp(radius).toFloat() }
        val box = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER_VERTICAL; setPadding(dp(28), dp(28), dp(28), dp(28)) }
        fun add(view: View, gap: Int, height: Int = WRAP_CONTENT) = box.addView(view, LinearLayout.LayoutParams(MATCH_PARENT, height).apply { topMargin = dp(gap) })
        add(TextView(this).apply { text = "Where is your Onyx?"; textSize = 28f; setTextColor(Color.WHITE); typeface = Typeface.DEFAULT_BOLD }, 0)
        add(TextView(this).apply { text = "Enter the address that the setup page shows on the computer with Onyx."; textSize = 16f; setTextColor(0xFFA1A1AA.toInt()) }, 10)
        val address = EditText(this).apply {
            setText(server); hint = "https://name.something.ts.net"; contentDescription = "Address"; textSize = 16f; isSingleLine = true
            setTextColor(Color.WHITE); setHintTextColor(0xFF7A7A82.toInt()); background = round(0xFF1C1C1E.toInt(), 14); setPadding(dp(16), 0, dp(16), 0)
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI; imeOptions = EditorInfo.IME_ACTION_GO
        }
        add(address, 22, dp(52))
        val trouble = TextView(this).apply { text = why; textSize = 14f; setTextColor(0xFFFF7A70.toInt()) }
        val go = Button(this).apply { text = "Connect"; isAllCaps = false; textSize = 16f; typeface = Typeface.DEFAULT_BOLD; setTextColor(Color.BLACK); background = round(0xFFF4F4F5.toInt(), 26); stateListAnimator = null }
        add(go, 12, dp(52))
        add(trouble, 14)
        fun connect() {
            val to = clean(address.text.toString())
            if (to.isEmpty()) { trouble.text = "That is not an address. It looks like https://name.something.ts.net"; return }
            go.isEnabled = false; go.text = "Connecting\u2026"; trouble.text = ""
            thread {
                val fine = runCatching {
                    val ask = URL("$to/status").openConnection() as HttpURLConnection
                    ask.connectTimeout = 12000; ask.readTimeout = 12000
                    ask.inputStream.use { JSONObject(it.readBytes().decodeToString()).getBoolean("loggedIn") }
                }.isSuccess
                runOnUiThread {
                    go.isEnabled = true; go.text = "Connect"
                    if (fine) { server = to; go() } else trouble.text = "Onyx does not answer there. Is that computer on, and is Tailscale connected here?"
                }
            }
        }
        go.setOnClickListener { connect() }
        address.setOnEditorActionListener { _, _, _ -> connect(); true }
        form = box
        frame.addView(box, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT))
    }
}
