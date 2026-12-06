package com.auratv.app.auratv

import android.app.Activity
import android.app.UiModeManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.speech.RecognizerIntent
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val voiceChannelName = "com.auratv.app/voice_search"
    private val wakelockChannelName = "auratv/wakelock"
    private val voiceRequestCode = 49231
    private var pendingVoiceResult: MethodChannel.Result? = null
    private var exoPlayerBridge: AuraExoPlayerBridge? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        exoPlayerBridge?.disposeAll()
        exoPlayerBridge = AuraExoPlayerBridge(
            appContext = applicationContext,
            textureRegistry = flutterEngine.renderer,
            messenger = flutterEngine.dartExecutor.binaryMessenger
        )
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            wakelockChannelName
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "setKeepScreenOn" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    applyKeepScreenOn(enabled)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            voiceChannelName
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "startVoiceSearch" -> {
                    val prompt = call.argument<String>("prompt")
                        ?: "Film, dizi veya kanal arayın..."
                    val language = call.argument<String>("language") ?: "tr-TR"
                    startSpeechRecognizer(prompt, language, result)
                }
                "isAndroidTv" -> {
                    result.success(checkIsAndroidTv())
                }
                "setKeepScreenOn" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    applyKeepScreenOn(enabled)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun applyKeepScreenOn(enabled: Boolean) {
        runOnUiThread {
            if (enabled) {
                window?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            } else {
                window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            }
        }
    }

    private fun checkIsAndroidTv(): Boolean {
        val uiModeManager =
            getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
        val isTvUiMode =
            uiModeManager?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION
        val hasLeanback =
            packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
        return isTvUiMode || hasLeanback
    }

    private fun startSpeechRecognizer(
        prompt: String,
        language: String,
        result: MethodChannel.Result
    ) {
        pendingVoiceResult?.success(null)
        pendingVoiceResult = result

        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(
                RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                RecognizerIntent.LANGUAGE_MODEL_FREE_FORM
            )
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, language)
            putExtra(RecognizerIntent.EXTRA_PROMPT, prompt)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
        }

        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, voiceRequestCode)
        } catch (e: ActivityNotFoundException) {
            pendingVoiceResult = null
            result.error(
                "SPEECH_UNAVAILABLE",
                "Bu cihazda yerleşik ses tanıma servisi bulunamadı.",
                e.message
            )
        } catch (e: Exception) {
            pendingVoiceResult = null
            result.error(
                "SPEECH_ERROR",
                "Sesli arama başlatılamadı.",
                e.message
            )
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == voiceRequestCode) {
            val callback = pendingVoiceResult
            pendingVoiceResult = null
            if (callback != null) {
                if (resultCode == Activity.RESULT_OK && data != null) {
                    val matches =
                        data.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
                    val first = matches?.firstOrNull()?.trim()
                    callback.success(if (first.isNullOrEmpty()) null else first)
                } else {
                    callback.success(null)
                }
            }
            return
        }
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
        window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        exoPlayerBridge?.disposeAll()
        exoPlayerBridge = null
        super.onDestroy()
    }
}
