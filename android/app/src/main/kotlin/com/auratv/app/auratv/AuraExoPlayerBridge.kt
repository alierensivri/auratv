package com.auratv.app.auratv

import android.annotation.SuppressLint
import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.Surface
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.common.text.CueGroup
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.HttpDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.hls.HlsMediaSource
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.extractor.DefaultExtractorsFactory
import androidx.media3.extractor.ts.DefaultTsPayloadReaderFactory
import androidx.media3.extractor.ts.TsExtractor
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import okhttp3.OkHttpClient
import java.io.File
import java.security.SecureRandom
import java.security.cert.X509Certificate
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager

@OptIn(UnstableApi::class)
class AuraExoPlayerBridge(
    private val appContext: Context,
    private val textureRegistry: TextureRegistry,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        const val METHOD_CHANNEL = "auratv/exoplayer"
        const val EVENT_CHANNEL = "auratv/exoplayer_events"
        private const val DEFAULT_USER_AGENT = "VLC/3.0.20"
    }

    private val methodChannel = MethodChannel(messenger, METHOD_CHANNEL)
    private val eventChannel = EventChannel(messenger, EVENT_CHANNEL)
    private val mainHandler = Handler(Looper.getMainLooper())

    private var eventSink: EventChannel.EventSink? = null
    private var exoPlayer: ExoPlayer? = null
    private var surfaceProducer: TextureRegistry.SurfaceProducer? = null
    private var boundSurface: Surface? = null

    private var currentUrl: String = ""
    private var currentHeaders: Map<String, String> = emptyMap()
    private var currentIsLive: Boolean = true
    private var currentUsedHlsSource: Boolean = false
    private var retriedAlternateContainer: Boolean = false
    private var externalSubUri: String? = null
    private var externalSubLang: String? = null

    private val okHttpClient: OkHttpClient by lazy { buildIptvOkHttpClient() }

    private val positionPollRunnable = object : Runnable {
        override fun run() {
            val player = exoPlayer ?: return
            emitPositionUpdate(player)
            mainHandler.postDelayed(this, 500L)
        }
    }

    private val playerListener = object : Player.Listener {
        override fun onPlaybackStateChanged(playbackState: Int) {
            val player = exoPlayer ?: return
            emitStateEvent(player)
        }

        override fun onIsPlayingChanged(isPlaying: Boolean) {
            val player = exoPlayer ?: return
            emitStateEvent(player)
        }

        override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
            val player = exoPlayer ?: return
            emitStateEvent(player)
        }

        override fun onVideoSizeChanged(videoSize: VideoSize) {
            val w = videoSize.width
            val h = videoSize.height
            if (w > 0 && h > 0) {
                try {
                    surfaceProducer?.setSize(w, h)
                } catch (_: Throwable) {
                }
            }
            sendEvent(
                mapOf(
                    "type" to "videoSize",
                    "width" to w,
                    "height" to h,
                )
            )
        }

        override fun onTracksChanged(tracks: Tracks) {
            val player = exoPlayer ?: return
            sendEvent(
                mapOf(
                    "type" to "tracks",
                    "tracks" to serializeTracks(tracks, player),
                )
            )
        }

        override fun onCues(cueGroup: CueGroup) {
            val combined = cueGroup.cues
                .mapNotNull { it.text?.toString()?.trim() }
                .filter { it.isNotEmpty() }
                .joinToString("\n")
            sendEvent(
                mapOf(
                    "type" to "cues",
                    "cueText" to combined,
                )
            )
        }

        override fun onPlayerError(error: PlaybackException) {
            val player = exoPlayer
            // 302 yönlendirmesiyle uzantısı yanıltıcı olan IPTV akışlarında (.ts URL'sinden HLS manifesti
            // veya .m3u8 URL'sinden ham MPEG-TS gelmesi) hata üretmeden 1 kez karşı MediaSource'u dene.
            if (player != null &&
                !retriedAlternateContainer &&
                currentUrl.isNotEmpty() &&
                (error.errorCode == PlaybackException.ERROR_CODE_PARSING_CONTAINER_UNSUPPORTED ||
                    error.errorCode == PlaybackException.ERROR_CODE_PARSING_CONTAINER_MALFORMED ||
                    error.errorCode == PlaybackException.ERROR_CODE_PARSING_MANIFEST_MALFORMED ||
                    error.errorCode == PlaybackException.ERROR_CODE_PARSING_MANIFEST_UNSUPPORTED)
            ) {
                retriedAlternateContainer = true
                currentUsedHlsSource = !currentUsedHlsSource
                val resumeMs = if (currentIsLive) C.TIME_UNSET else player.currentPosition.coerceAtLeast(0L)
                val altSource = buildMediaSource(
                    url = currentUrl,
                    headers = currentHeaders,
                    useHls = currentUsedHlsSource,
                )
                player.stop()
                player.setMediaSource(altSource, resumeMs)
                player.prepare()
                player.playWhenReady = true
                return
            }

            val detail = formatPlaybackException(error)
            sendEvent(
                mapOf(
                    "type" to "error",
                    "code" to error.errorCode,
                    "codeName" to error.errorCodeName,
                    "message" to detail,
                )
            )
        }
    }

    init {
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "create" -> {
                    val isLive = call.argument<Boolean>("isLive") ?: true
                    val stableBuffer = call.argument<Boolean>("stableBuffer") ?: false
                    val textureId = createPlayerInstance(isLive = isLive, stableBuffer = stableBuffer)
                    result.success(mapOf("textureId" to textureId))
                }
                "open" -> {
                    val url = call.argument<String>("url")?.trim() ?: ""
                    if (url.isEmpty()) {
                        result.error("INVALID_URL", "Stream URL bos olamaz.", null)
                        return
                    }
                    val rawHeaders = call.argument<Map<*, *>>("headers")
                    val headers = mutableMapOf<String, String>()
                    rawHeaders?.forEach { (k, v) ->
                        val key = k?.toString()?.trim().orEmpty()
                        val value = v?.toString()?.trim().orEmpty()
                        if (key.isNotEmpty() && value.isNotEmpty()) {
                            headers[key] = value
                        }
                    }
                    val isLive = call.argument<Boolean>("isLive") ?: true
                    val startPosNumber = call.argument<Number>("startPositionMs")
                    val startPosMs = startPosNumber?.toLong() ?: 0L
                    val subUri = call.argument<String>("externalSubtitleUri")?.trim()
                    val subLang = call.argument<String>("externalSubtitleLang")?.trim()
                    openMedia(
                        url = url,
                        headers = headers,
                        isLive = isLive,
                        startPositionMs = startPosMs,
                        subtitleUri = subUri,
                        subtitleLang = subLang,
                    )
                    result.success(null)
                }
                "play" -> {
                    exoPlayer?.let {
                        it.playWhenReady = true
                        it.play()
                    }
                    result.success(null)
                }
                "pause" -> {
                    exoPlayer?.pause()
                    result.success(null)
                }
                "stop" -> {
                    stopPlaybackOnly()
                    result.success(null)
                }
                "seekTo" -> {
                    val ms = call.argument<Number>("ms")?.toLong() ?: 0L
                    exoPlayer?.seekTo(ms.coerceAtLeast(0L))
                    result.success(null)
                }
                "setVolume" -> {
                    val vol = call.argument<Number>("volume")?.toFloat() ?: 1.0f
                    exoPlayer?.volume = vol.coerceIn(0.0f, 1.0f)
                    result.success(null)
                }
                "setPlaybackSpeed" -> {
                    val spd = call.argument<Number>("speed")?.toFloat() ?: 1.0f
                    exoPlayer?.setPlaybackSpeed(spd.coerceIn(0.25f, 3.0f))
                    result.success(null)
                }
                "setAudioTrack" -> {
                    val trackId = call.argument<String>("trackId") ?: ""
                    selectTrackById(C.TRACK_TYPE_AUDIO, trackId)
                    result.success(null)
                }
                "setSubtitleTrack" -> {
                    val trackId = call.argument<String>("trackId") ?: "no"
                    val uri = call.argument<String>("uri")?.trim()
                    val lang = call.argument<String>("language")?.trim()
                    if (!uri.isNullOrEmpty()) {
                        attachExternalSubtitle(uri, lang)
                    } else {
                        selectSubtitleTrackById(trackId)
                    }
                    result.success(null)
                }
                "setVideoTrack" -> {
                    val trackId = call.argument<String>("trackId") ?: "auto"
                    selectVideoTrackById(trackId)
                    result.success(null)
                }
                "dispose" -> {
                    releasePlayerAndSurface()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (t: Throwable) {
            result.error("EXO_BRIDGE_ERROR", t.message ?: "ExoPlayer hatasi", null)
        }
    }

    private fun createPlayerInstance(isLive: Boolean, stableBuffer: Boolean): Long {
        releasePlayerAndSurface()

        val producer = textureRegistry.createSurfaceProducer()
        surfaceProducer = producer
        producer.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
            override fun onSurfaceAvailable() {
                mainHandler.post {
                    val p = exoPlayer ?: return@post
                    val sp = surfaceProducer ?: return@post
                    try {
                        boundSurface?.release()
                    } catch (_: Throwable) {
                    }
                    val freshSurface = sp.surface
                    boundSurface = freshSurface
                    p.setVideoSurface(freshSurface)
                }
            }

            override fun onSurfaceCleanup() {
                mainHandler.post {
                    try {
                        exoPlayer?.clearVideoSurface()
                    } catch (_: Throwable) {
                    }
                    try {
                        boundSurface?.release()
                    } catch (_: Throwable) {
                    }
                    boundSurface = null
                }
            }
        })

        val loadControl = buildLoadControl(isLive = isLive, stableBuffer = stableBuffer)
        val renderersFactory = DefaultRenderersFactory(appContext)
            .setExtensionRendererMode(DefaultRenderersFactory.EXTENSION_RENDERER_MODE_PREFER)
            .setEnableDecoderFallback(true)

        val audioAttrs = AudioAttributes.Builder()
            .setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
            .build()

        val player = ExoPlayer.Builder(appContext, renderersFactory)
            .setLoadControl(loadControl)
            .setAudioAttributes(audioAttrs, true)
            .setHandleAudioBecomingNoisy(true)
            .build()

        val initialSurface = producer.surface
        boundSurface = initialSurface
        player.setVideoSurface(initialSurface)
        player.addListener(playerListener)
        exoPlayer = player

        mainHandler.removeCallbacks(positionPollRunnable)
        mainHandler.postDelayed(positionPollRunnable, 500L)

        return producer.id()
    }

    private fun buildLoadControl(isLive: Boolean, stableBuffer: Boolean): DefaultLoadControl {
        val minBufferMs: Int
        val maxBufferMs: Int
        val bufferForPlaybackMs: Int
        val bufferAfterRebufferMs: Int

        if (isLive) {
            minBufferMs = if (stableBuffer) 18_000 else 10_000
            maxBufferMs = if (stableBuffer) 45_000 else 30_000
            bufferForPlaybackMs = 1_500
            bufferAfterRebufferMs = 2_500
        } else {
            minBufferMs = 15_000
            maxBufferMs = 50_000
            bufferForPlaybackMs = 2_000
            bufferAfterRebufferMs = 4_000
        }

        return DefaultLoadControl.Builder()
            .setBufferDurationsMs(
                minBufferMs,
                maxBufferMs,
                bufferForPlaybackMs,
                bufferAfterRebufferMs,
            )
            .setPrioritizeTimeOverSizeThresholds(true)
            .build()
    }

    private fun openMedia(
        url: String,
        headers: Map<String, String>,
        isLive: Boolean,
        startPositionMs: Long,
        subtitleUri: String?,
        subtitleLang: String?,
    ) {
        val player = exoPlayer ?: run {
            createPlayerInstance(isLive = isLive, stableBuffer = false)
            exoPlayer!!
        }

        currentUrl = url
        currentHeaders = headers
        currentIsLive = isLive
        externalSubUri = subtitleUri
        externalSubLang = subtitleLang
        retriedAlternateContainer = false

        player.stop()
        player.clearMediaItems()
        sendEvent(mapOf("type" to "cues", "cueText" to ""))

        currentUsedHlsSource = shouldUseHlsMediaSource(url)
        val source = buildMediaSource(
            url = url,
            headers = headers,
            useHls = currentUsedHlsSource,
        )

        val seekPos = if (!isLive && startPositionMs > 0L) startPositionMs else C.TIME_UNSET
        player.setMediaSource(source, seekPos)
        player.prepare()
        player.playWhenReady = true

        mainHandler.removeCallbacks(positionPollRunnable)
        mainHandler.postDelayed(positionPollRunnable, 500L)
    }

    private fun shouldUseHlsMediaSource(rawUrl: String): Boolean {
        val lower = rawUrl.lowercase()
        val parsed = runCatching { Uri.parse(rawUrl) }.getOrNull()
        val pathLower = parsed?.path?.lowercase() ?: lower.substringBefore('?')
        if (pathLower.endsWith(".m3u8")) return true
        if (parsed != null && !parsed.isOpaque) {
            for (name in parsed.queryParameterNames) {
                val key = name.lowercase()
                if (key == "output" || key == "extension" || key == "type") {
                    val v = parsed.getQueryParameter(name)?.lowercase().orEmpty()
                    if (v == "m3u8" || v == "hls") return true
                    if (v == "ts" || v == "mpegts") return false
                }
            }
        }
        return false
    }

    private fun buildMediaSource(
        url: String,
        headers: Map<String, String>,
        useHls: Boolean,
    ): MediaSource {
        val dataSourceFactory = buildDataSourceFactory(headers)
        val parsedUri = resolvePlayableUri(url)

        val mediaItemBuilder = MediaItem.Builder().setUri(parsedUri)
        val subUrl = externalSubUri
        if (!subUrl.isNullOrBlank()) {
            val subParsed = resolvePlayableUri(subUrl)
            val subMime = guessSubtitleMimeType(subUrl)
            val subConfig = MediaItem.SubtitleConfiguration.Builder(subParsed)
                .setMimeType(subMime)
                .setLanguage(externalSubLang?.ifBlank { "tr" } ?: "tr")
                .setSelectionFlags(C.SELECTION_FLAG_DEFAULT)
                .build()
            mediaItemBuilder.setSubtitleConfigurations(listOf(subConfig))
        }
        val mediaItem = mediaItemBuilder.build()

        return if (useHls) {
            HlsMediaSource.Factory(dataSourceFactory)
                .setAllowChunklessPreparation(true)
                .createMediaSource(mediaItem)
        } else {
            val extractorsFactory = DefaultExtractorsFactory()
                .setConstantBitrateSeekingEnabled(true)
                .setTsExtractorMode(TsExtractor.MODE_MULTI_PMT)
                .setTsExtractorFlags(
                    DefaultTsPayloadReaderFactory.FLAG_ALLOW_NON_IDR_KEYFRAMES or
                        DefaultTsPayloadReaderFactory.FLAG_DETECT_ACCESS_UNITS
                )
                .setTsExtractorTimestampSearchBytes(1500 * TsExtractor.TS_PACKET_SIZE)
            ProgressiveMediaSource.Factory(dataSourceFactory, extractorsFactory)
                .createMediaSource(mediaItem)
        }
    }

    private fun resolvePlayableUri(rawUrlOrPath: String): Uri {
        val trimmed = rawUrlOrPath.trim()
        if (trimmed.startsWith("/")) {
            return Uri.fromFile(File(trimmed))
        }
        return Uri.parse(trimmed)
    }

    private fun guessSubtitleMimeType(uriOrPath: String): String {
        val clean = uriOrPath.lowercase().substringBefore('?')
        return when {
            clean.endsWith(".vtt") -> MimeTypes.TEXT_VTT
            clean.endsWith(".ass") || clean.endsWith(".ssa") -> MimeTypes.TEXT_SSA
            else -> MimeTypes.APPLICATION_SUBRIP
        }
    }

    private fun buildDataSourceFactory(headers: Map<String, String>): DataSource.Factory {
        var resolvedUa = DEFAULT_USER_AGENT
        val filteredHeaders = mutableMapOf<String, String>()
        for ((k, v) in headers) {
            if (k.equals("user-agent", ignoreCase = true)) {
                if (v.isNotBlank()) resolvedUa = v
            } else {
                filteredHeaders[k] = v
            }
        }
        val okHttpFactory = OkHttpDataSource.Factory(okHttpClient)
            .setUserAgent(resolvedUa)
            .setDefaultRequestProperties(filteredHeaders)
        return DefaultDataSource.Factory(appContext, okHttpFactory)
    }

    @SuppressLint("CustomX509TrustManager", "TrustAllX509TrustManager")
    private fun buildIptvOkHttpClient(): OkHttpClient {
        val builder = OkHttpClient.Builder()
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(20, TimeUnit.SECONDS)
            .followRedirects(true)
            .followSslRedirects(true)
            .retryOnConnectionFailure(true)

        try {
            val trustAllCerts = arrayOf<TrustManager>(
                object : X509TrustManager {
                    override fun checkClientTrusted(
                        chain: Array<out X509Certificate>?,
                        authType: String?,
                    ) = Unit

                    override fun checkServerTrusted(
                        chain: Array<out X509Certificate>?,
                        authType: String?,
                    ) = Unit

                    override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
                }
            )
            val sslContext = SSLContext.getInstance("TLS")
            sslContext.init(null, trustAllCerts, SecureRandom())
            val trustManager = trustAllCerts[0] as X509TrustManager
            builder.sslSocketFactory(sslContext.socketFactory, trustManager)
            builder.hostnameVerifier { _, _ -> true }
        } catch (_: Throwable) {
        }

        return builder.build()
    }

    private fun attachExternalSubtitle(uri: String, language: String?) {
        val player = exoPlayer ?: return
        if (currentUrl.isEmpty()) return
        externalSubUri = uri
        externalSubLang = language ?: "tr"

        val resumePos = if (currentIsLive) C.TIME_UNSET else player.currentPosition.coerceAtLeast(0L)
        val nextParams = player.trackSelectionParameters
            .buildUpon()
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
            .clearOverridesOfType(C.TRACK_TYPE_TEXT)
            .build()
        player.trackSelectionParameters = nextParams

        val source = buildMediaSource(
            url = currentUrl,
            headers = currentHeaders,
            useHls = currentUsedHlsSource,
        )
        player.setMediaSource(source, resumePos)
        player.prepare()
        player.playWhenReady = true
    }

    private fun selectTrackById(trackType: Int, trackId: String) {
        val player = exoPlayer ?: return
        val parts = trackId.split(":")
        if (parts.size != 2) return
        val groupIndex = parts[0].toIntOrNull() ?: return
        val trackIndex = parts[1].toIntOrNull() ?: return
        val groups = player.currentTracks.groups
        if (groupIndex !in 0 until groups.size) return
        val group = groups[groupIndex]
        if (group.type != trackType || trackIndex !in 0 until group.length) return

        val params = player.trackSelectionParameters
            .buildUpon()
            .setTrackTypeDisabled(trackType, false)
            .clearOverridesOfType(trackType)
            .addOverride(TrackSelectionOverride(group.mediaTrackGroup, listOf(trackIndex)))
            .build()
        player.trackSelectionParameters = params
    }

    private fun selectSubtitleTrackById(trackId: String) {
        val player = exoPlayer ?: return
        if (trackId == "no" || trackId == "off" || trackId.isBlank()) {
            val params = player.trackSelectionParameters
                .buildUpon()
                .clearOverridesOfType(C.TRACK_TYPE_TEXT)
                .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
                .build()
            player.trackSelectionParameters = params
            sendEvent(mapOf("type" to "cues", "cueText" to ""))
            return
        }
        selectTrackById(C.TRACK_TYPE_TEXT, trackId)
    }

    private fun selectVideoTrackById(trackId: String) {
        val player = exoPlayer ?: return
        if (trackId == "auto" || trackId.isBlank()) {
            val params = player.trackSelectionParameters
                .buildUpon()
                .clearOverridesOfType(C.TRACK_TYPE_VIDEO)
                .setTrackTypeDisabled(C.TRACK_TYPE_VIDEO, false)
                .build()
            player.trackSelectionParameters = params
            return
        }
        selectTrackById(C.TRACK_TYPE_VIDEO, trackId)
    }

    private fun serializeTracks(tracks: Tracks, player: ExoPlayer): Map<String, Any?> {
        val audioList = mutableListOf<Map<String, Any?>>()
        val subList = mutableListOf<Map<String, Any?>>()
        val videoList = mutableListOf<Map<String, Any?>>()
        var selectedAudioId: String? = null
        var selectedSubId: String? = if (
            player.trackSelectionParameters.disabledTrackTypes.contains(C.TRACK_TYPE_TEXT)
        ) {
            "no"
        } else {
            null
        }
        var selectedVideoId: String? = if (
            player.trackSelectionParameters.overrides.values.none { it.type == C.TRACK_TYPE_VIDEO }
        ) {
            "auto"
        } else {
            null
        }

        val groups = tracks.groups
        for (gIdx in 0 until groups.size) {
            val group = groups[gIdx]
            val type = group.type
            for (tIdx in 0 until group.length) {
                if (!group.isTrackSupported(tIdx)) continue
                val fmt = group.getTrackFormat(tIdx)
                val id = "$gIdx:$tIdx"
                val isSelected = group.isTrackSelected(tIdx)
                when (type) {
                    C.TRACK_TYPE_AUDIO -> {
                        if (isSelected && selectedAudioId == null) selectedAudioId = id
                        audioList.add(
                            mapOf(
                                "id" to id,
                                "title" to (fmt.label ?: ""),
                                "language" to (fmt.language ?: ""),
                                "bitrate" to if (fmt.bitrate > 0) fmt.bitrate else null,
                            )
                        )
                    }
                    C.TRACK_TYPE_TEXT -> {
                        if (isSelected && selectedSubId == null) selectedSubId = id
                        subList.add(
                            mapOf(
                                "id" to id,
                                "title" to (fmt.label ?: ""),
                                "language" to (fmt.language ?: ""),
                            )
                        )
                    }
                    C.TRACK_TYPE_VIDEO -> {
                        if (isSelected && selectedVideoId == null) selectedVideoId = id
                        if (fmt.width > 0 && fmt.height > 0) {
                            videoList.add(
                                mapOf(
                                    "id" to id,
                                    "title" to (fmt.label ?: ""),
                                    "width" to fmt.width,
                                    "height" to fmt.height,
                                    "bitrate" to if (fmt.bitrate > 0) fmt.bitrate else null,
                                    "fps" to if (fmt.frameRate > 0f) fmt.frameRate.toDouble() else null,
                                    "codec" to (fmt.codecs ?: fmt.sampleMimeType ?: ""),
                                )
                            )
                        }
                    }
                }
            }
        }

        return mapOf(
            "audio" to audioList,
            "subtitle" to subList,
            "video" to videoList,
            "selectedAudioId" to selectedAudioId,
            "selectedSubtitleId" to (selectedSubId ?: "no"),
            "selectedVideoId" to (selectedVideoId ?: "auto"),
        )
    }

    private fun formatPlaybackException(error: PlaybackException): String {
        var cause: Throwable? = error.cause
        while (cause != null) {
            if (cause is HttpDataSource.InvalidResponseCodeException) {
                return "HTTP error ${cause.responseCode} (${error.errorCodeName})"
            }
            if (cause is HttpDataSource.CleartextNotPermittedException) {
                return "HTTP cleartext engellendi (${error.errorCodeName})"
            }
            cause = cause.cause
        }
        val msg = error.message?.trim().orEmpty()
        return if (msg.isNotEmpty()) {
            "${error.errorCodeName}: $msg"
        } else {
            error.errorCodeName
        }
    }

    private fun emitStateEvent(player: ExoPlayer) {
        val state = player.playbackState
        val buffering = state == Player.STATE_BUFFERING
        val ended = state == Player.STATE_ENDED
        val playing = player.isPlaying || (player.playWhenReady && state == Player.STATE_READY)
        val dur = player.duration.let { if (it == C.TIME_UNSET || it < 0L) 0L else it }
        val pos = player.currentPosition.coerceAtLeast(0L)
        sendEvent(
            mapOf(
                "type" to "state",
                "playing" to playing,
                "buffering" to buffering,
                "completed" to ended,
                "positionMs" to pos,
                "durationMs" to dur,
            )
        )
    }

    private fun emitPositionUpdate(player: ExoPlayer) {
        val dur = player.duration.let { if (it == C.TIME_UNSET || it < 0L) 0L else it }
        val pos = player.currentPosition.coerceAtLeast(0L)
        sendEvent(
            mapOf(
                "type" to "position",
                "positionMs" to pos,
                "durationMs" to dur,
                "playing" to player.isPlaying,
                "buffering" to (player.playbackState == Player.STATE_BUFFERING),
            )
        )
    }

    private fun sendEvent(payload: Map<String, Any?>) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            eventSink?.success(payload)
        } else {
            mainHandler.post { eventSink?.success(payload) }
        }
    }

    private fun stopPlaybackOnly() {
        mainHandler.removeCallbacks(positionPollRunnable)
        try {
            exoPlayer?.stop()
            exoPlayer?.clearMediaItems()
        } catch (_: Throwable) {
        }
    }

    private fun releasePlayerAndSurface() {
        mainHandler.removeCallbacks(positionPollRunnable)
        currentUrl = ""
        val p = exoPlayer
        exoPlayer = null
        if (p != null) {
            try {
                p.removeListener(playerListener)
                p.stop()
                p.clearVideoSurface()
                p.release()
            } catch (_: Throwable) {
            }
        }
        val surf = boundSurface
        boundSurface = null
        if (surf != null) {
            try {
                surf.release()
            } catch (_: Throwable) {
            }
        }
        val sp = surfaceProducer
        surfaceProducer = null
        if (sp != null) {
            try {
                sp.setCallback(null)
            } catch (_: Throwable) {
            }
            try {
                sp.release()
            } catch (_: Throwable) {
            }
        }
    }

    fun disposeAll() {
        releasePlayerAndSurface()
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        eventSink = null
    }
}
