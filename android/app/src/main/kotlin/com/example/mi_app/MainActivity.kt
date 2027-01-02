package com.example.mi_app

import android.app.PictureInPictureParams
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.provider.Settings
import android.util.Rational
import android.app.UiModeManager
import android.content.Context
import android.content.res.Configuration
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channel = "hourtv/device"
    private var multicastLock: android.net.wifi.WifiManager.MulticastLock? = null
    private var deviceChannel: MethodChannel? = null
    private var providerResolver: ProviderStreamResolver? = null
    private var ytDlpResolver: YtDlpResolver? = null
    private var moonGetterResolver: MoonGetterResolver? = null
    // Mientras se transmite a un TV, los botones de volumen lo controlan.
    private var remoteVolumeKeys = false

    override fun dispatchKeyEvent(event: android.view.KeyEvent): Boolean {
        val code = event.keyCode
        if (remoteVolumeKeys &&
            (code == android.view.KeyEvent.KEYCODE_VOLUME_UP ||
                code == android.view.KeyEvent.KEYCODE_VOLUME_DOWN)
        ) {
            if (event.action == android.view.KeyEvent.ACTION_DOWN) {
                val step = if (code == android.view.KeyEvent.KEYCODE_VOLUME_UP) 1 else -1
                deviceChannel?.invokeMethod("volumeKey", step)
            }
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        val nativeStart = System.currentTimeMillis()
        android.util.Log.i("PERF_TTI", "[PERF_TTI] NATIVE_START: time=$nativeStart")
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        providerResolver = ProviderStreamResolver(this)
        ytDlpResolver = YtDlpResolver(this)
        moonGetterResolver = MoonGetterResolver()
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "hourtv/moongetter")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "resolve" -> moonGetterResolver?.resolve(
                        call.argument<String>("url").orEmpty(),
                        call.argument<Number>("requestId")?.toLong() ?: 0L,
                        result,
                    ) ?: result.success(mapOf("status" to "failed"))
                    "cancel" -> {
                        moonGetterResolver?.cancel(
                            call.argument<Number>("requestId")?.toLong() ?: 0L,
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "hourtv/yt_dlp")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "resolve" -> ytDlpResolver?.resolve(
                        call.argument<String>("url").orEmpty(),
                        call.argument<Number>("requestId")?.toLong() ?: 0L,
                        result,
                    )
                        ?: result.success(null)
                    "cancel" -> {
                        ytDlpResolver?.cancel(
                            call.argument<Number>("requestId")?.toLong() ?: 0L,
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "hourtv/provider_stream")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "resolve" -> providerResolver?.resolve(
                        call.argument<String>("url").orEmpty(),
                        call.argument<Number>("requestId")?.toLong() ?: 0L,
                        result,
                    ) ?: result.success(null)
                    "cancel" -> {
                        providerResolver?.cancel(
                            call.argument<Number>("requestId")?.toLong() ?: 0L,
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        val methods = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channel)
        deviceChannel = methods
        methods.setMethodCallHandler { call, result ->
            when (call.method) {
                "remoteVolumeKeys" -> {
                    remoteVolumeKeys = call.argument<Boolean>("enabled") == true
                    result.success(null)
                }
                "isTv" -> result.success(isTelevision())
                // País de la red móvil (o de la SIM): el idioma suele ser
                // "es-US" en Latinoamérica y no sirve para saber el país.
                "countryIso" -> {
                    val tm = getSystemService(Context.TELEPHONY_SERVICE)
                        as? android.telephony.TelephonyManager
                    val iso = tm?.networkCountryIso?.takeIf { it.isNotBlank() }
                        ?: tm?.simCountryIso?.takeIf { it.isNotBlank() }
                    result.success(iso?.lowercase())
                }
                "enterPictureInPicture" -> {
                    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N ||
                        !packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)
                    ) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    try {
                        val width = (call.argument<Number>("width")?.toInt() ?: 16).coerceAtLeast(1)
                        val height = (call.argument<Number>("height")?.toInt() ?: 9).coerceAtLeast(1)
                        val entered = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            val params = PictureInPictureParams.Builder()
                                .setAspectRatio(Rational(width, height))
                                .build()
                            enterPictureInPictureMode(params)
                        } else {
                            @Suppress("DEPRECATION")
                            enterPictureInPictureMode()
                        }
                        result.success(entered)
                    } catch (error: Exception) {
                        result.error("pip_failed", error.message, null)
                    }
                }
                "openCastSettings" -> {
                    try {
                        startActivity(Intent(Settings.ACTION_CAST_SETTINGS))
                        result.success("cast")
                    } catch (castError: Exception) {
                        try {
                            startActivity(Intent(Settings.ACTION_WIRELESS_SETTINGS))
                            result.success("wireless")
                        } catch (wirelessError: Exception) {
                            try {
                                startActivity(Intent(Settings.ACTION_DISPLAY_SETTINGS))
                                result.success("display")
                            } catch (displayError: Exception) {
                                result.error(
                                    "cast_settings_unavailable",
                                    "Este dispositivo no ofrece ninguna actividad compatible para transmitir o duplicar pantalla.",
                                    null,
                                )
                            }
                        }
                    }
                }
                // Algunos Wi-Fi descartan las respuestas SSDP (búsqueda de TVs
                // DLNA) si la app no tiene este bloqueo mientras busca.
                "multicastLock" -> {
                    val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE)
                        as? android.net.wifi.WifiManager
                    if (call.argument<Boolean>("acquire") == true) {
                        if (multicastLock == null) {
                            multicastLock = wifi?.createMulticastLock("hourtv-dlna")?.apply {
                                setReferenceCounted(false)
                            }
                        }
                        multicastLock?.acquire()
                    } else {
                        multicastLock?.release()
                    }
                    result.success(null)
                }
                "playNative" -> {
                    val url = call.argument<String>("url")?.trim().orEmpty()
                    if (url.isEmpty()) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    try {
                        val intent = Intent(Intent.ACTION_VIEW).apply {
                            setDataAndType(android.net.Uri.parse(url), "video/*")
                            val title = call.argument<String>("title")
                            if (!title.isNullOrBlank()) putExtra(Intent.EXTRA_TITLE, title)
                            val hdrs = call.argument<List<String>>("headers")
                            if (hdrs != null && hdrs.isNotEmpty()) putExtra("headers", hdrs.toTypedArray())
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (_: Exception) {
                        result.success(false)
                    }
                }
                "shareText" -> {
                    val text = call.argument<String>("text")?.trim().orEmpty()
                    if (text.isEmpty()) {
                        result.error("empty_share", "No hay contenido para compartir", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val shareIntent = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_SUBJECT, call.argument<String>("subject").orEmpty())
                            putExtra(Intent.EXTRA_TEXT, text)
                        }
                        startActivity(Intent.createChooser(shareIntent, "Compartir con"))
                        result.success(true)
                    } catch (error: Exception) {
                        result.error("share_unavailable", error.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun isTelevision(): Boolean {
        val uiModeManager = getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
        return uiModeManager?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION
    }

    override fun onDestroy() {
        ytDlpResolver?.dispose()
        ytDlpResolver = null
        moonGetterResolver?.dispose()
        moonGetterResolver = null
        providerResolver?.dispose()
        providerResolver = null
        super.onDestroy()
    }
}
