package com.auratv.app.auratv

import android.annotation.SuppressLint
import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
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
import androidx.media3.common.util.Util
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.HttpDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.DefaultLivePlaybackSpeedControl
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.LoadControl
import androidx.media3.exoplayer.analytics.PlayerId
import androidx.media3.exoplayer.hls.HlsMediaSource
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.exoplayer.source.TrackGroupArray
import androidx.media3.exoplayer.trackselection.ExoTrackSelection
import androidx.media3.exoplayer.upstream.Allocator
import androidx.media3.exoplayer.upstream.DefaultAllocator
import androidx.media3.extractor.DefaultExtractorsFactory
import androidx.media3.extractor.ts.DefaultTsPayloadReaderFactory
import androidx.media3.extractor.ts.TsExtractor
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import okhttp3.ConnectionPool
import okhttp3.Dns
import okhttp3.OkHttpClient
import java.io.File
import java.net.Inet4Address
import java.net.InetAddress
import java.security.SecureRandom
import java.security.cert.X509Certificate
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager
import kotlin.math.max

/**
 * Canlı TV akışlarında oynatıcıyı kapatıp açmadan tampon kademesini çalışma anında
 * büyütebilen ve küçültebilen Media3 [LoadControl] uygulaması.
 *
 * - Kademe 0 (TiviMate hızlı kip): min=2000ms, max=6000ms, play=500ms, rebuffer=1200ms
 * - Kademe 1 (Koruma Aktif 1):     min=6000ms, max=16000ms, play=1400ms, rebuffer=2600ms
 * - Kademe 2 (Koruma Aktif 2 / Büyük Tampon): min=12000ms, max=30000ms, play=2000ms, rebuffer=4000ms
 */
@OptIn(UnstableApi::class)
private class AdaptiveLiveLoadControl(initialTier: Int = 0) : LoadControl {
    private companion object {
        // İlk açılış / kanal değişimi için hızlı ilk kare eşiği: 900 ms (tüm kademelerde sabit,
        // her kademenin rebuffer eşiğinden (1200+ ms) ve minBuffer'dan (2000+ ms) küçük).
        const val FAST_START_MS = 900L
        const val FAST_START_US = FAST_START_MS * 1_000L
    }

    private val allocator = DefaultAllocator(true, C.DEFAULT_BUFFER_SEGMENT_SIZE)

    @Volatile private var minBufferUs: Long = 2_000_000L
    @Volatile private var maxBufferUs: Long = 6_000_000L
    @Volatile private var bufferForPlaybackUs: Long = FAST_START_US
    @Volatile private var bufferForPlaybackAfterRebufferUs: Long = 1_200_000L
    @Volatile private var targetBytes: Int = C.DEFAULT_BUFFER_SEGMENT_SIZE * 256
    @Volatile private var isLoading: Boolean = false

    init {
        applyTier(initialTier)
    }

    fun applyTier(tier: Int) {
        when (tier.coerceIn(0, 2)) {
            0 -> {
                minBufferUs = 2_000_000L
                maxBufferUs = 6_000_000L
                bufferForPlaybackUs = FAST_START_US
                bufferForPlaybackAfterRebufferUs = 1_200_000L
            }
            1 -> {
                minBufferUs = 6_000_000L
                maxBufferUs = 16_000_000L
                bufferForPlaybackUs = FAST_START_US
                bufferForPlaybackAfterRebufferUs = 2_600_000L
            }
            else -> {
                minBufferUs = 12_000_000L
                maxBufferUs = 30_000_000L
                bufferForPlaybackUs = FAST_START_US
                bufferForPlaybackAfterRebufferUs = 4_000_000L
            }
        }
    }

    override fun onPrepared(playerId: PlayerId) {
        isLoading = false
    }

    override fun onTracksSelected(
        parameters: LoadControl.Parameters,
        trackGroups: TrackGroupArray,
        trackSelections: Array<out ExoTrackSelection?>,
    ) {
        var bytes = 0
        for (sel in trackSelections) {
            if (sel == null) continue
            bytes += when (sel.trackGroup.type) {
                C.TRACK_TYPE_VIDEO -> 32 * 1024 * 1024
                C.TRACK_TYPE_AUDIO -> 4 * 1024 * 1024
                else -> 512 * 1024
            }
        }
        targetBytes = max(bytes, C.DEFAULT_BUFFER_SEGMENT_SIZE * 128)
        allocator.setTargetBufferSize(targetBytes)
    }

    override fun onStopped(playerId: PlayerId) {
        isLoading = false
        allocator.reset()
    }

    override fun onReleased(playerId: PlayerId) {
        isLoading = false
        allocator.reset()
    }

    override fun getAllocator(playerId: PlayerId): Allocator = allocator

    override fun getBackBufferDurationUs(playerId: PlayerId): Long = 0L

    override fun retainBackBufferFromKeyframe(playerId: PlayerId): Boolean = false

    override fun shouldContinueLoading(parameters: LoadControl.Parameters): Boolean {
        val targetSizeReached = allocator.totalBytesAllocated >= targetBytes
        var currentMinUs = minBufferUs
        val speed = parameters.playbackSpeed
        if (speed > 1f) {
            currentMinUs = minOf(
                Util.getMediaDurationForPlayoutDuration(currentMinUs, speed),
                maxBufferUs,
            )
        }
        currentMinUs = max(currentMinUs, 500_000L)
        val bufferedUs = parameters.bufferedDurationUs
        if (bufferedUs < currentMinUs) {
            isLoading = !targetSizeReached
        } else if (bufferedUs >= maxBufferUs || targetSizeReached) {
            isLoading = false
        }
        return isLoading
    }

    override fun shouldStartPlayback(parameters: LoadControl.Parameters): Boolean {
        val playoutBufferedUs = Util.getPlayoutDurationForMediaDuration(
            parameters.bufferedDurationUs,
            parameters.playbackSpeed,
        )
        var thresholdUs = if (parameters.rebuffering) {
            bufferForPlaybackAfterRebufferUs
        } else {
            bufferForPlaybackUs
        }
        if (parameters.targetLiveOffsetUs != C.TIME_UNSET) {
            thresholdUs = minOf(thresholdUs, parameters.targetLiveOffsetUs / 2)
        }
        return thresholdUs <= 0L ||
            playoutBufferedUs >= thresholdUs ||
            allocator.totalBytesAllocated >= targetBytes
    }
}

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
        private const val REBUFFER_WINDOW_MS = 60_000L
        private const val STEP_DOWN_SMOOTH_MS = 180_000L
    }

    private val methodChannel = MethodChannel(messenger, METHOD_CHANNEL)
    private val eventChannel = EventChannel(messenger, EVENT_CHANNEL)
    private val mainHandler = Handler(Looper.getMainLooper())

    private var eventSink: EventChannel.EventSink? = null
    private var exoPlayer: ExoPlayer? = null
    private var liveLoadControl: AdaptiveLiveLoadControl? = null
    private var surfaceProducer: TextureRegistry.SurfaceProducer? = null
    private var boundSurface: Surface? = null

    private var currentUrl: String = ""
    private var currentHeaders: Map<String, String> = emptyMap()
    private var currentIsLive: Boolean = true
    private var currentBufferProfile: String = "adaptive"
    private var adaptiveTier: Int = 0
    private var hasRenderedFirstFrame: Boolean = false
    private var wasBuffering: Boolean = false
    private val recentRebufferTimestampsMs = ArrayDeque<Long>()

    private var currentUsedHlsSource: Boolean = false
    private var retriedAlternateContainer: Boolean = false
    private var externalSubUri: String? = null
    private var externalSubLang: String? = null

    private val ipv4FirstDns = object : Dns {
        override fun lookup(hostname: String): List<InetAddress> {
            val addresses = Dns.SYSTEM.lookup(hostname)
            if (addresses.size <= 1) return addresses
            val ipv4 = ArrayList<InetAddress>(addresses.size)
            val ipv6 = ArrayList<InetAddress>(addresses.size)
            for (addr in addresses) {
                if (addr is Inet4Address) {
                    ipv4.add(addr)
                } else {
                    ipv6.add(addr)
                }
            }
            if (ipv4.isEmpty() || ipv6.isEmpty()) return addresses
            return ipv4 + ipv6
        }
    }

    private val okHttpClient: OkHttpClient by lazy { buildIptvOkHttpClient() }

    private val positionPollRunnable = object : Runnable {
        override fun run() {
            val player = exoPlayer ?: return
            emitPositionUpdate(player)
            mainHandler.postDelayed(this, 500L)
        }
    }

    private val stepDownTierRunnable = object : Runnable {
        override fun run() {
            if (!currentIsLive || currentBufferProfile != "adaptive" || adaptiveTier <= 0) {
                return
            }
            val player = exoPlayer ?: return
            if (player.playbackState == Player.STATE_BUFFERING) {
                mainHandler.postDelayed(this, STEP_DOWN_SMOOTH_MS)
                return
            }
            adaptiveTier = (adaptiveTier - 1).coerceAtLeast(0)
            liveLoadControl?.applyTier(adaptiveTier)
            emitBufferProtectionEvent()
            if (adaptiveTier > 0) {
                mainHandler.postDelayed(this, STEP_DOWN_SMOOTH_MS)
            }
        }
    }

    private val playerListener = object : Player.Listener {
        override fun onPlaybackStateChanged(playbackState: Int) {
            val player = exoPlayer ?: return
            if (currentIsLive) {
                val nowBuffering = playbackState == Player.STATE_BUFFERING
                if (nowBuffering && !wasBuffering && hasRenderedFirstFrame) {
                    recordLiveRebufferStall()
                }
                wasBuffering = nowBuffering
            }
            emitStateEvent(player)
        }

        override fun onIsPlayingChanged(isPlaying: Boolean) {
            val player = exoPlayer ?: return
            if (isPlaying && player.playbackState == Player.STATE_READY) {
                hasRenderedFirstFrame = true
            }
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
                hasRenderedFirstFrame = true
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
                    isLive = currentIsLive,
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
                    val rawProfile = call.argument<String>("bufferProfile")
                    val resolvedProfile = rawProfile?.takeIf { it.isNotBlank() }
                        ?: if (stableBuffer) "stable" else "adaptive"
                    val textureId = createPlayerInstance(
                        isLive = isLive,
                        bufferProfile = resolvedProfile,
                    )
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
                    val rawProfile = call.argument<String>("bufferProfile")
                    if (!rawProfile.isNullOrBlank()) {
                        applyBufferProfileInternal(rawProfile)
                    }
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
                "setBufferProfile" -> {
                    val profile = call.argument<String>("bufferProfile") ?: "adaptive"
                    applyBufferProfileInternal(profile)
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
                "jumpToLiveEdge" -> {
                    exoPlayer?.let { player ->
                        player.seekToDefaultPosition()
                        player.playWhenReady = true
                        player.play()
                        emitStateEvent(player)
                    }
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

    private fun initialTierForProfile(profile: String): Int {
        return when (profile) {
            "stable", "largeBuffer" -> 2
            else -> 0
        }
    }

    private fun applyBufferProfileInternal(profile: String) {
        currentBufferProfile = profile
        mainHandler.removeCallbacks(stepDownTierRunnable)
        recentRebufferTimestampsMs.clear()
        adaptiveTier = initialTierForProfile(profile)
        liveLoadControl?.applyTier(adaptiveTier)
        emitBufferProtectionEvent()
    }

    private fun recordLiveRebufferStall() {
        if (currentBufferProfile != "adaptive") return
        val now = SystemClock.elapsedRealtime()
        while (recentRebufferTimestampsMs.isNotEmpty() &&
            now - recentRebufferTimestampsMs.first() > REBUFFER_WINDOW_MS
        ) {
            recentRebufferTimestampsMs.removeFirst()
        }
        recentRebufferTimestampsMs.addLast(now)

        if (recentRebufferTimestampsMs.size >= 2 && adaptiveTier < 2) {
            adaptiveTier = (adaptiveTier + 1).coerceAtMost(2)
            recentRebufferTimestampsMs.clear()
            liveLoadControl?.applyTier(adaptiveTier)
            emitBufferProtectionEvent()
        }

        if (adaptiveTier > 0) {
            mainHandler.removeCallbacks(stepDownTierRunnable)
            mainHandler.postDelayed(stepDownTierRunnable, STEP_DOWN_SMOOTH_MS)
        }
    }

    private fun emitBufferProtectionEvent() {
        val isProtectionActive = currentIsLive &&
            currentBufferProfile == "adaptive" &&
            adaptiveTier > 0
        sendEvent(
            mapOf(
                "type" to "bufferProtection",
                "active" to isProtectionActive,
                "tier" to adaptiveTier,
            )
        )
    }

    private fun createPlayerInstance(isLive: Boolean, bufferProfile: String): Long {
        releasePlayerAndSurface()

        currentIsLive = isLive
        currentBufferProfile = bufferProfile
        adaptiveTier = initialTierForProfile(bufferProfile)
        hasRenderedFirstFrame = false
        wasBuffering = false
        recentRebufferTimestampsMs.clear()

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

        val loadControl: LoadControl = if (isLive) {
            AdaptiveLiveLoadControl(initialTier = adaptiveTier).also {
                liveLoadControl = it
            }
        } else {
            liveLoadControl = null
            buildVodLoadControl()
        }

        val renderersFactory = DefaultRenderersFactory(appContext)
            .setExtensionRendererMode(DefaultRenderersFactory.EXTENSION_RENDERER_MODE_PREFER)
            .setEnableDecoderFallback(true)

        val audioAttrs = AudioAttributes.Builder()
            .setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
            .build()

        val liveSpeedControl = DefaultLivePlaybackSpeedControl.Builder()
            .setFallbackMinPlaybackSpeed(0.97f)
            .setFallbackMaxPlaybackSpeed(1.05f)
            .setMinUpdateIntervalMs(1_000L)
            .setProportionalControlFactor(0.1f)
            .setMaxLiveOffsetErrorMsForUnitSpeed(500L)
            .setTargetLiveOffsetIncrementOnRebufferMs(500L)
            .build()

        val player = ExoPlayer.Builder(appContext, renderersFactory)
            .setLoadControl(loadControl)
            .setLivePlaybackSpeedControl(liveSpeedControl)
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
        emitBufferProtectionEvent()

        return producer.id()
    }

    private fun buildVodLoadControl(): DefaultLoadControl {
        return DefaultLoadControl.Builder()
            .setBufferDurationsMs(
                15_000,
                50_000,
                2_000,
                4_000,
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
            createPlayerInstance(isLive = isLive, bufferProfile = currentBufferProfile)
            exoPlayer!!
        }

        currentUrl = url
        currentHeaders = headers
        currentIsLive = isLive
        externalSubUri = subtitleUri
        externalSubLang = subtitleLang
        retriedAlternateContainer = false
        hasRenderedFirstFrame = false
        wasBuffering = false
        recentRebufferTimestampsMs.clear()
        mainHandler.removeCallbacks(stepDownTierRunnable)
        adaptiveTier = initialTierForProfile(currentBufferProfile)
        liveLoadControl?.applyTier(adaptiveTier)
        emitBufferProtectionEvent()

        player.stop()
        player.clearMediaItems()
        sendEvent(mapOf("type" to "cues", "cueText" to ""))

        currentUsedHlsSource = shouldUseHlsMediaSource(url)
        val source = buildMediaSource(
            url = url,
            headers = headers,
            useHls = currentUsedHlsSource,
            isLive = isLive,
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
        isLive: Boolean,
    ): MediaSource {
        val dataSourceFactory = buildDataSourceFactory(headers)
        val parsedUri = resolvePlayableUri(url)

        val mediaItemBuilder = MediaItem.Builder().setUri(parsedUri)
        if (isLive) {
            val liveConfig = MediaItem.LiveConfiguration.Builder()
                .setTargetOffsetMs(2_000L)
                .setMinOffsetMs(1_000L)
                .setMaxOffsetMs(4_500L)
                .setMinPlaybackSpeed(0.97f)
                .setMaxPlaybackSpeed(1.05f)
                .build()
            mediaItemBuilder.setLiveConfiguration(liveConfig)
        }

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
            .dns(ipv4FirstDns)
            .connectionPool(ConnectionPool(6, 90, TimeUnit.SECONDS))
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
            isLive = currentIsLive,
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

    private fun resolveLiveOffsetMs(player: ExoPlayer): Long {
        if (!currentIsLive) return 0L
        val offset = player.currentLiveOffset
        return if (offset != C.TIME_UNSET && offset > 0L) offset else 0L
    }

    private fun emitStateEvent(player: ExoPlayer) {
        val state = player.playbackState
        val buffering = state == Player.STATE_BUFFERING
        val ended = state == Player.STATE_ENDED
        val playing = player.isPlaying || (player.playWhenReady && state == Player.STATE_READY)
        val dur = player.duration.let { if (it == C.TIME_UNSET || it < 0L) 0L else it }
        val pos = player.currentPosition.coerceAtLeast(0L)
        val liveOffsetMs = resolveLiveOffsetMs(player)
        sendEvent(
            mapOf(
                "type" to "state",
                "playing" to playing,
                "buffering" to buffering,
                "completed" to ended,
                "positionMs" to pos,
                "durationMs" to dur,
                "liveOffsetMs" to liveOffsetMs,
            )
        )
    }

    private fun emitPositionUpdate(player: ExoPlayer) {
        val dur = player.duration.let { if (it == C.TIME_UNSET || it < 0L) 0L else it }
        val pos = player.currentPosition.coerceAtLeast(0L)
        val liveOffsetMs = resolveLiveOffsetMs(player)
        sendEvent(
            mapOf(
                "type" to "position",
                "positionMs" to pos,
                "durationMs" to dur,
                "liveOffsetMs" to liveOffsetMs,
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
        mainHandler.removeCallbacks(stepDownTierRunnable)
        try {
            exoPlayer?.stop()
            exoPlayer?.clearMediaItems()
        } catch (_: Throwable) {
        }
    }

    private fun releasePlayerAndSurface() {
        mainHandler.removeCallbacks(positionPollRunnable)
        mainHandler.removeCallbacks(stepDownTierRunnable)
        recentRebufferTimestampsMs.clear()
        liveLoadControl = null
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
