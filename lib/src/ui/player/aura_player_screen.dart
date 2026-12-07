import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../models/media_models.dart';
import '../../services/android_exo_player.dart';
import '../../services/lan_remote_control_service.dart';
import '../../services/lan_stream_relay_service.dart';
import '../../services/playback_watchdog.dart';
import '../../state/app_controller.dart';
import '../screens/lan_remote_sheet.dart';
import '../theme/aura_theme.dart';
import 'live_quick_zap_drawer.dart';
import 'next_episode_overlay.dart';
import 'player_comfort_sheet.dart';
import 'player_quality_sheet.dart';

class AuraPlayerScreen extends StatefulWidget {
  static const MethodChannel wakelockChannel = MethodChannel('auratv/wakelock');
  static final ValueNotifier<DateTime?> lastPlayerPopNotifier =
      ValueNotifier<DateTime?>(null);

  static void markPlayerPoppedNow() {
    lastPlayerPopNotifier.value = DateTime.now();
  }

  final AppController controller;
  final MediaItem item;
  final String streamUrl;
  final EpisodeItem? episode;
  final List<EpisodeItem>? seasonEpisodes;
  final List<MediaItem>? livePlaylist;
  final ActiveLanBroadcast? joinedLanRelay;
  final int startPositionSeconds;
  final String? initialTempSubtitlePath;
  final bool? isAndroidOverride;

  const AuraPlayerScreen({
    super.key,
    required this.controller,
    required this.item,
    required this.streamUrl,
    this.episode,
    this.seasonEpisodes,
    this.livePlaylist,
    this.joinedLanRelay,
    this.startPositionSeconds = 0,
    this.initialTempSubtitlePath,
    this.isAndroidOverride,
  });

  @override
  State<AuraPlayerScreen> createState() => _AuraPlayerScreenState();
}

class _AuraPlayerScreenState extends State<AuraPlayerScreen> {
  Player? _mpvPlayer;
  VideoController? _videoController;
  AndroidExoPlayerController? _exoController;
  late final PlaybackWatchdog _watchdog;
  late final AdaptiveLiveBufferTracker _mpvAdaptiveBuffer;
  late final LiveAutoFailoverController _autoFailover;
  final GlobalKey<VideoState> _videoKey = GlobalKey<VideoState>();

  StreamSubscription<Duration>? _posSub;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<bool>? _bufferingSub;
  StreamSubscription<String>? _errSub;
  StreamSubscription<PlayerLog>? _logSub;
  StreamSubscription<int?>? _videoWidthSub;
  StreamSubscription<int?>? _videoHeightSub;
  StreamSubscription<Duration>? _exoPosSub;
  StreamSubscription<bool>? _exoPlayingSub;
  StreamSubscription<bool>? _exoBufferingSub;
  StreamSubscription<bool>? _exoBufferProtSub;
  StreamSubscription<Duration>? _exoLiveOffsetSub;
  StreamSubscription<String>? _exoErrSub;
  StreamSubscription<int?>? _exoWidthSub;
  StreamSubscription<int?>? _exoHeightSub;
  Timer? _hideControlsTimer;
  Timer? _lockIconHideTimer;
  Timer? _progressSaveTimer;
  Timer? _relayFollowTimer;
  Timer? _blackScreenTimer;
  Timer? _liveFormatSwapTimer;
  Timer? _liveLagPollTimer;

  final FocusNode _playerSurfaceFocus = FocusNode(debugLabel: 'PlayerSurface');
  late final FocusNode _timelineSliderFocus;
  final FocusNode _channelSearchFocus = FocusNode();
  final TextEditingController _channelSearchCtrl = TextEditingController();
  late final VodHoldScrubController _scrubController;

  bool _controlsVisible = true;
  bool _isScreenLocked = false;
  bool _lockUnlockIconVisible = false;
  bool _isFullscreen = false;
  bool _channelDrawerOpen = false;
  bool _isPopping = false;
  bool _isModalSheetOpen = false;
  bool _activeIsBuffering = false;
  bool _awaitingInitialPlaybackState = false;
  bool _userExplicitlyPaused = false;
  bool _keepScreenOnSent = false;
  bool _isScrubbingBar = false;
  Duration? _barScrubPosition;
  Duration? _optimisticSeekPosition;
  bool _nextEpisodePromptVisible = false;
  bool _nextEpisodePromptDismissed = false;
  bool _didApplyInitialTempSub = false;
  int _pendingSeekSeconds = 0;
  double _playbackSpeed = 1.0;
  double _subtitleDelaySeconds = 0.0;
  List<SubtitleSearchResult> _autoSubAlternatives = const [];
  int _autoSubActiveIndex = 0;
  String? _autoSubOriginalPath;
  int _subSyncOffsetMs = 0;
  bool _subSyncBusy = false;
  bool _subSyncDirty = false;
  final Set<String> _autoSubTempFiles = <String>{};
  String? _secondarySubTrackId;
  String _activeStreamUrl = '';
  String? _activeSourceLabel;
  String _drawerCategoryId = '__CURRENT__';
  String _channelSearchQuery = '';
  List<EpgEntry> _liveEpg = const [];
  PlayerComfortPrefs _comfortPrefs = const PlayerComfortPrefs();

  late MediaItem _currentItem;
  EpisodeItem? _currentEpisode;
  ActiveLanBroadcast? _joinedRelay;
  late final LanRemoteActivePlayerBridge _lanRemoteBridge;
  bool _traktStarted = false;
  bool _traktStopped = false;
  bool _lastPlayingForTrakt = false;
  bool _hasRenderedVideoFrame = false;
  bool _hasOpenedAnyMedia = false;
  bool _didAutoSwFallback = false;
  bool _runtimeSwFallback = false;
  bool _didAutoMpvFallback = false;
  bool _runtimeMpvFallback = false;
  bool _didSilentLiveFormatSwap = false;
  bool _isSwappingLiveFormat = false;
  String _lastUpstreamLiveUrl = '';
  int? _videoWidth;
  int? _videoHeight;
  String? _activeHwdecName;
  String? _userAgentOverride;
  String? _lastErrorDetail;
  String? _lastLogError;
  String? _playbackExhaustedError;
  String _cachedAltChannelId = '';
  int _cachedAltPoolSize = -1;
  List<LiveChannelAlternative> _cachedAlternatives = const [];
  Duration _exoLiveOffset = Duration.zero;
  Duration _accumulatedWallLiveLag = Duration.zero;
  DateTime? _liveLagFreezeStartedAt;
  bool _wasLiveBufferingForFailover = false;

  bool get _isAndroidPlatform =>
      widget.isAndroidOverride ?? (!kIsWeb && Platform.isAndroid);

  void _setAndroidKeepScreenOn(bool enabled, {bool force = false}) {
    if (!_isAndroidPlatform) return;
    if (!force && _keepScreenOnSent == enabled) return;
    _keepScreenOnSent = enabled;
    unawaited(
      AuraPlayerScreen.wakelockChannel
          .invokeMethod<void>('setKeepScreenOn', <String, dynamic>{
            'enabled': enabled,
          })
          .catchError((_) {}),
    );
  }

  void _syncKeepScreenOn() {
    if (!_isAndroidPlatform) return;
    final shouldKeepOn = !_isPopping &&
        !_userExplicitlyPaused &&
        _playbackExhaustedError == null &&
        (_activeIsPlaying ||
            _activeIsBuffering ||
            _awaitingInitialPlaybackState);
    _setAndroidKeepScreenOn(shouldKeepOn);
  }

  void _handleBufferingChanged(bool buffering) {
    final prevBuffering = _wasLiveBufferingForFailover;
    _wasLiveBufferingForFailover = buffering;
    _activeIsBuffering = buffering;
    if (buffering) {
      _awaitingInitialPlaybackState = false;
    }
    _syncLiveLagFreezeState();
    if (_currentItem.kind == MediaKind.live &&
        _joinedRelay == null &&
        buffering &&
        !prevBuffering &&
        _hasRenderedVideoFrame) {
      _autoFailover.recordStallOrError(
        currentItem: _currentItem,
        activeStreamUrl: _lastUpstreamLiveUrl.isNotEmpty
            ? _lastUpstreamLiveUrl
            : _activeStreamUrl,
        alternatives: _liveChannelAlternatives,
      );
    }
    _watchdog.onBufferingChanged(buffering);
    _syncKeepScreenOn();
    if (!buffering && _activeIsPlaying && _controlsVisible) {
      _scheduleControlsAutoHide();
    }
  }

  void _resetLiveLagMetrics() {
    _liveLagFreezeStartedAt = null;
    _accumulatedWallLiveLag = Duration.zero;
    _exoLiveOffset = Duration.zero;
    _wasLiveBufferingForFailover = false;
  }

  void _syncLiveLagFreezeState() {
    if (_currentItem.kind != MediaKind.live || !_hasRenderedVideoFrame) {
      _liveLagFreezeStartedAt = null;
      return;
    }
    final isFrozen = !_activeIsPlaying || _activeIsBuffering;
    if (isFrozen) {
      _liveLagFreezeStartedAt ??= DateTime.now();
    } else if (_liveLagFreezeStartedAt != null) {
      final delta = DateTime.now().difference(_liveLagFreezeStartedAt!);
      if (!delta.isNegative) {
        _accumulatedWallLiveLag += delta;
      }
      _liveLagFreezeStartedAt = null;
    }
  }

  Duration get _currentAccumulatedLiveLag {
    final pending = _liveLagFreezeStartedAt != null
        ? DateTime.now().difference(_liveLagFreezeStartedAt!)
        : Duration.zero;
    return _accumulatedWallLiveLag +
        (pending.isNegative ? Duration.zero : pending);
  }

  Duration get _mpvLiveBufferAhead {
    if (_isExoActive || _mpvPlayer == null) return Duration.zero;
    if (_comfortPrefs.liveBufferProfile == LiveBufferProfile.stable) {
      return Duration.zero;
    }
    final ahead = _mpvPlayer!.state.buffer - _mpvPlayer!.state.position;
    return ahead > Duration.zero ? ahead : Duration.zero;
  }

  bool get _shouldShowJumpToLiveEdge =>
      PlaybackWatchdog.shouldShowJumpToLiveEdge(
        isLive: _currentItem.kind == MediaKind.live && _joinedRelay == null,
        liveOffset: _isExoActive ? _exoLiveOffset : _mpvLiveBufferAhead,
        accumulatedStallLag: _currentAccumulatedLiveLag,
        consecutiveReconnects: _watchdog.consecutiveReconnects,
      );

  Future<void> _jumpToLiveEdge() async {
    if (_currentItem.kind != MediaKind.live) return;
    _resetLiveLagMetrics();
    _userExplicitlyPaused = false;
    _watchdog.resetConsecutiveReconnects();
    if (mounted) setState(() {});

    if (_isExoActive && _exoController != null) {
      await _exoController!.jumpToLiveEdge();
    } else if (_mpvPlayer != null && _activeStreamUrl.isNotEmpty) {
      final isLocal = !_activeStreamUrl.startsWith('http://') &&
          !_activeStreamUrl.startsWith('https://');
      final dur = _activeDuration;
      if (_activeStreamUrl.toLowerCase().contains('.m3u8') &&
          dur > const Duration(seconds: 8)) {
        await _mpvPlayer!.seek(dur - const Duration(seconds: 1));
        await _mpvPlayer!.play();
      } else {
        await _openSource(
          _activeStreamUrl,
          isLocal: isLocal,
          resetWatchdog: false,
        );
      }
    }
    _syncKeepScreenOn();
    _showControlsTemporarily();
  }

  bool get _isBufferProtectionActive =>
      _currentItem.kind == MediaKind.live &&
      (_isExoActive
          ? (_exoController?.bufferProtectionActive ?? false)
          : _mpvAdaptiveBuffer.isProtectionActive);

  List<LiveChannelAlternative> get _liveChannelAlternatives {
    if (_currentItem.kind != MediaKind.live) return const [];
    final primaryPool = widget.controller.liveStreams;
    final secondaryPool = widget.controller.secondaryLiveStreams;
    final playlistPool = widget.livePlaylist ?? const <MediaItem>[];
    final totalSize =
        primaryPool.length + secondaryPool.length + playlistPool.length;
    if (_cachedAltChannelId == _currentItem.id &&
        _cachedAltPoolSize == totalSize) {
      return _cachedAlternatives;
    }
    final combined = <MediaItem>[
      ...primaryPool,
      ...secondaryPool,
      if (primaryPool.isEmpty) ...playlistPool,
    ];
    _cachedAltChannelId = _currentItem.id;
    _cachedAltPoolSize = totalSize;
    _cachedAlternatives = PlaybackWatchdog.findChannelQualityAlternatives(
      _currentItem,
      combined,
    );
    return _cachedAlternatives;
  }

  bool get _shouldUseExoEngine =>
      _isAndroidPlatform &&
      !_runtimeMpvFallback &&
      _comfortPrefs.androidPlayerEngine == AndroidPlayerEngine.exoPlayer;

  bool get _isExoActive => _exoController != null && _shouldUseExoEngine;

  bool get _activeIsPlaying => _isExoActive
      ? _exoController!.playing
      : (_mpvPlayer?.state.playing ?? false);

  Duration get _activePosition => _isExoActive
      ? _exoController!.position
      : (_mpvPlayer?.state.position ?? Duration.zero);

  Duration get _activeDuration => _isExoActive
      ? _exoController!.duration
      : (_mpvPlayer?.state.duration ?? Duration.zero);

  double get _activeVolume => _isExoActive
      ? _exoController!.volume
      : (_mpvPlayer?.state.volume ?? 100.0);

  Stream<bool> get _activePlayingStream => _isExoActive
      ? _exoController!.playingStream
      : (_mpvPlayer?.stream.playing ?? const Stream<bool>.empty());

  Stream<Duration> get _activePositionStream => _isExoActive
      ? _exoController!.positionStream
      : (_mpvPlayer?.stream.position ?? const Stream<Duration>.empty());

  Stream<double> get _activeVolumeStream => _isExoActive
      ? _exoController!.volumeStream
      : (_mpvPlayer?.stream.volume ?? const Stream<double>.empty());

  Future<void> _activePlayOrPause() async {
    if (_activeIsPlaying) {
      _userExplicitlyPaused = true;
      _awaitingInitialPlaybackState = false;
    } else {
      _userExplicitlyPaused = false;
    }
    if (_isExoActive) {
      await _exoController!.playOrPause();
    } else {
      await _mpvPlayer?.playOrPause();
    }
    _syncKeepScreenOn();
  }

  Future<void> _activeStop() async {
    _awaitingInitialPlaybackState = false;
    _activeIsBuffering = false;
    if (_isExoActive) {
      await _exoController!.stop();
    } else {
      await _mpvPlayer?.stop();
    }
    _syncKeepScreenOn();
  }

  Future<void> _activeSeek(Duration target) async {
    final safeTarget = target.isNegative ? Duration.zero : target;
    if (_isExoActive) {
      await _exoController!.seek(safeTarget);
    } else {
      await _mpvPlayer?.seek(safeTarget);
    }
  }

  Future<void> _activeSetVolume(double vol) async {
    final clamped = vol.clamp(0.0, 100.0);
    if (_isExoActive) {
      await _exoController!.setVolume(clamped);
    } else {
      await _mpvPlayer?.setVolume(clamped);
    }
  }

  Future<void> _activeSetRate(double speed) async {
    if (_isExoActive) {
      await _exoController!.setRate(speed);
    } else {
      await _mpvPlayer?.setRate(speed);
    }
  }

  VideoDecoderMode get _effectiveDecoderMode =>
      (_runtimeSwFallback || _comfortPrefs.decoderMode == VideoDecoderMode.software)
          ? VideoDecoderMode.software
          : VideoDecoderMode.auto;

  LiveStreamFormat get _currentOpenedLiveFormat {
    final refUrl = _lastUpstreamLiveUrl.isNotEmpty
        ? _lastUpstreamLiveUrl
        : _activeStreamUrl;
    return PlaybackWatchdog.inferLiveStreamFormat(refUrl) ??
        _comfortPrefs.resolveFormatForLiveChannel(
          itemId: _currentItem.id,
          rawUrl: _currentItem.directStreamUrl ?? widget.streamUrl,
        );
  }

  String _buildStreamTechBadgeText() {
    final w = _videoWidth ??
        (_isExoActive ? _exoController?.width : _mpvPlayer?.state.width);
    final h = _videoHeight ??
        (_isExoActive ? _exoController?.height : _mpvPlayer?.state.height);
    final bool isHw;
    if (_effectiveDecoderMode == VideoDecoderMode.software) {
      isHw = false;
    } else if (_activeHwdecName != null) {
      final hw = _activeHwdecName!.trim().toLowerCase();
      isHw = hw.isNotEmpty && hw != 'no';
    } else {
      isHw = true;
    }

    String? fmtShort;
    if (_currentItem.kind == MediaKind.live) {
      fmtShort = _currentOpenedLiveFormat.shortLabel;
    } else if (_activeStreamUrl.isNotEmpty) {
      final cleanPath = _activeStreamUrl.toLowerCase().split('?').first;
      if (cleanPath.endsWith('.mkv')) {
        fmtShort = '.mkv';
      } else if (cleanPath.endsWith('.mp4')) {
        fmtShort = '.mp4';
      } else if (cleanPath.endsWith('.m3u8')) {
        fmtShort = '.m3u8';
      } else if (cleanPath.endsWith('.ts')) {
        fmtShort = '.ts';
      }
    }

    return PlaybackWatchdog.formatStreamTechBadge(
      width: w,
      height: h,
      isHardwareDecoded: isHw,
      formatShortLabel: fmtShort,
      customEngineLabel: _isExoActive ? 'EXO' : null,
    );
  }

  @override
  void initState() {
    super.initState();
    _currentItem = widget.item;
    _currentEpisode = widget.episode;
    _joinedRelay = widget.joinedLanRelay;
    _pendingSeekSeconds = widget.startPositionSeconds;

    _timelineSliderFocus = FocusNode(
      debugLabel: 'PlayerTimeline',
      onKeyEvent: _handleTimelineSliderKeyEvent,
    );

    _scrubController = VodHoldScrubController(
      getCurrentPosition: () => _optimisticSeekPosition ?? _activePosition,
      getDuration: () => _activeDuration,
      onCommitSeek: (target) {
        _optimisticSeekPosition = target;
        _activeSeek(target);
        if (mounted) {
          setState(() {});
          _scheduleControlsAutoHide();
        }
      },
      onStateChanged: () {
        if (!mounted) return;
        if (_scrubController.isScrubbing) {
          _hideControlsTimer?.cancel();
          setState(() => _controlsVisible = true);
        } else {
          setState(() {});
        }
      },
    );

    final isLiveInitial = _currentItem.kind == MediaKind.live;

    _mpvAdaptiveBuffer = AdaptiveLiveBufferTracker(
      onApplyTier: (tier) async {
        final mpv = _mpvPlayer;
        if (mpv != null &&
            !_isExoActive &&
            _currentItem.kind == MediaKind.live) {
          await PlayerComfortPrefs.applyMpvAdaptiveLiveTier(mpv, tier);
        }
        if (mounted) setState(() {});
      },
    );

    _autoFailover = LiveAutoFailoverController(
      onCommitFailover: (targetAlt) async {
        if (!mounted || _isPopping) return;
        await _switchLiveChannel(targetAlt.item, fromAutoFailover: true);
      },
    );

    _watchdog = PlaybackWatchdog(
      stallThreshold: const Duration(seconds: 12),
      onReconnectUrl: (url) =>
          _openSource(url, isLocal: false, resetWatchdog: false),
      onBuildTsFallbackUrl: _buildLiveTsFallbackIfEligible,
      shouldTryUserAgentFallback: _shouldTryUserAgentFallback,
      onReconnectWithUserAgent: (url, fallbackUa) async {
        _userAgentOverride = fallbackUa;
        await _openSource(url, isLocal: false, resetWatchdog: false);
      },
      onFindBackupChannel: () => PlaybackWatchdog.findBestBackupChannel(
        _currentItem,
        widget.controller.secondaryLiveStreams,
      ),
      onSwitchToBackupChannel: (backup) =>
          _switchLiveChannel(backup, fromAutoFailover: true),
      onNotifyUser: _showBannerMessage,
      onReconnectAttempted: () {
        if (!mounted) return;
        if (_currentItem.kind == MediaKind.live &&
            _joinedRelay == null &&
            _hasRenderedVideoFrame) {
          _autoFailover.recordStallOrError(
            currentItem: _currentItem,
            activeStreamUrl: _lastUpstreamLiveUrl.isNotEmpty
                ? _lastUpstreamLiveUrl
                : _activeStreamUrl,
            alternatives: _liveChannelAlternatives,
          );
        }
        setState(() {});
      },
      onExhausted: _handleWatchdogExhausted,
    );

    // Windows masaüstünde mevcut media_kit (libmpv) motorunu doğrudan başlat;
    // Android ve Google TV'de tercih yüklendikten sonra ExoPlayer (veya libmpv) başlatılır.
    if (!_isAndroidPlatform) {
      _ensureMpvEngineCreated(isLiveInitial: isLiveInitial);
    }

    _lanRemoteBridge = LanRemoteActivePlayerBridge(
      getStatus: _buildRemoteStatus,
      onReplacePlayback: _handleIncomingRemotePlay,
      onCommand: _handleIncomingRemoteCommand,
    );
    widget.controller.lanRemote.registerActivePlayer(_lanRemoteBridge);

    unawaited(
      _initializePrefsAndStart(widget.streamUrl, isLive: isLiveInitial)
          .then((_) => _maybeAutoTurkishSubtitle())
          .catchError((_) {}),
    );
    _loadLiveEpgIfNeeded();
    _setupRelayFollowIfNeeded();

    _progressSaveTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _persistCurrentProgress();
    });
    _liveLagPollTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _currentItem.kind != MediaKind.live) return;
      final beforeShow = _shouldShowJumpToLiveEdge;
      if (_isExoActive &&
          _activeIsPlaying &&
          !_activeIsBuffering &&
          _liveLagFreezeStartedAt == null &&
          _accumulatedWallLiveLag > Duration.zero) {
        final nextMs = (_accumulatedWallLiveLag.inMilliseconds - 50).clamp(
          0,
          86400000,
        );
        _accumulatedWallLiveLag = Duration(milliseconds: nextMs);
      }
      if (_shouldShowJumpToLiveEdge != beforeShow) {
        setState(() {});
      }
    });
    _scheduleControlsAutoHide();
  }

  void _ensureMpvEngineCreated({required bool isLiveInitial}) {
    if (_mpvPlayer != null) return;
    final isDesktopWindows = !kIsWeb && Platform.isWindows;
    final player = Player(
      configuration: PlayerConfiguration(
        title: 'AuraTV Player',
        logLevel: MPVLogLevel.warn,
        bufferSize: (isDesktopWindows || !isLiveInitial)
            ? 32 * 1024 * 1024
            : 16 * 1024 * 1024,
      ),
    );
    final vc = VideoController(
      player,
      configuration: const VideoControllerConfiguration(
        enableHardwareAcceleration: true,
      ),
    );
    _mpvPlayer = player;
    _videoController = vc;

    _playingSub = player.stream.playing.listen(_handlePlayingChanged);
    _bufferingSub = player.stream.buffering.listen((buffering) {
      _handleBufferingChanged(buffering);
      _mpvAdaptiveBuffer.onBufferingChanged(buffering);
    });
    _posSub = player.stream.position.listen(_handlePositionUpdate);
    _errSub = player.stream.error.listen(_handlePlayerError);
    _logSub = player.stream.log.listen(_handlePlayerLog);
    _videoWidthSub = player.stream.width.listen(_handleVideoWidthChanged);
    _videoHeightSub = player.stream.height.listen(_handleVideoHeightChanged);
    if (mounted) setState(() {});
  }

  Future<void> _ensureExoEngineCreated({required bool isLive}) async {
    if (_exoController != null && !_exoController!.isDisposed) {
      if (_exoController!.textureId != null) return;
    }
    await _disposeExoEngineOnly();
    final exo = AndroidExoPlayerController();
    _exoController = exo;
    _exoPlayingSub = exo.playingStream.listen(_handlePlayingChanged);
    _exoBufferingSub = exo.bufferingStream.listen(_handleBufferingChanged);
    _exoBufferProtSub = exo.bufferProtectionStream.listen((_) {
      if (mounted) setState(() {});
    });
    _exoLiveOffsetSub = exo.liveOffsetStream.listen((offset) {
      final prevShow = _shouldShowJumpToLiveEdge;
      _exoLiveOffset = offset;
      if (mounted && _shouldShowJumpToLiveEdge != prevShow) {
        setState(() {});
      }
    });
    _exoPosSub = exo.positionStream.listen(_handlePositionUpdate);
    _exoErrSub = exo.errorStream.listen(_handlePlayerError);
    _exoWidthSub = exo.widthStream.listen(_handleVideoWidthChanged);
    _exoHeightSub = exo.heightStream.listen(_handleVideoHeightChanged);
    await exo.initialize(
      isLive: isLive,
      stableBuffer: _comfortPrefs.liveBufferProfile == LiveBufferProfile.stable,
      bufferProfile: _comfortPrefs.liveBufferProfile.name,
    );
    if (mounted) setState(() {});
  }

  Future<void> _disposeExoEngineOnly() async {
    await _exoPosSub?.cancel();
    await _exoPlayingSub?.cancel();
    await _exoBufferingSub?.cancel();
    await _exoBufferProtSub?.cancel();
    await _exoLiveOffsetSub?.cancel();
    await _exoErrSub?.cancel();
    await _exoWidthSub?.cancel();
    await _exoHeightSub?.cancel();
    _exoPosSub = null;
    _exoPlayingSub = null;
    _exoBufferingSub = null;
    _exoBufferProtSub = null;
    _exoLiveOffsetSub = null;
    _exoErrSub = null;
    _exoWidthSub = null;
    _exoHeightSub = null;
    final prev = _exoController;
    _exoController = null;
    if (prev != null) {
      await prev.disposeController();
    }
  }

  Future<void> _initializePrefsAndStart(
    String initialUrl, {
    required bool isLive,
  }) async {
    await _loadAndApplyComfortPrefs(isLive: isLive);
    if (!mounted) return;
    if (_shouldUseExoEngine) {
      try {
        await _ensureExoEngineCreated(isLive: isLive);
      } catch (_) {
        _runtimeMpvFallback = true;
        _ensureMpvEngineCreated(isLiveInitial: isLive);
      }
    } else {
      _ensureMpvEngineCreated(isLiveInitial: isLive);
      if (_mpvPlayer != null) {
        await _comfortPrefs.applyToPlayer(_mpvPlayer!, isLive: isLive);
      }
    }
    if (!mounted) return;
    await _startPlayback(initialUrl);
  }

  bool _shouldTryUserAgentFallback() {
    final hasCustomUa = PlaybackWatchdog.hasCustomUserAgent(
      sourceHeaders: widget.controller.externalHeadersForItem(_currentItem),
      itemHeaders: _currentItem.httpHeaders,
      episodeHeaders: _currentEpisode?.httpHeaders,
    );
    if (hasCustomUa || _userAgentOverride != null) return false;
    final combined = '${_lastErrorDetail ?? ''} ${_lastLogError ?? ''}'
        .toLowerCase()
        .trim();
    if (combined.isEmpty) return true;
    return combined.contains('403') ||
        combined.contains('458') ||
        combined.contains('401') ||
        combined.contains('forbidden') ||
        combined.contains('unauthorized') ||
        combined.contains('server returned 4') ||
        combined.contains('eof') ||
        combined.contains('failed to open');
  }

  String get _downloadKey => _currentEpisode != null
      ? 'ep_${_currentItem.id}_${_currentEpisode!.id}'
      : '${_currentItem.kind.name}_${_currentItem.id}';

  String? _buildLiveTsFallbackIfEligible() {
    if (_currentItem.kind != MediaKind.live || _joinedRelay != null) {
      return null;
    }
    final refUrl = _lastUpstreamLiveUrl.isNotEmpty
        ? _lastUpstreamLiveUrl
        : _activeStreamUrl;
    final swapped = PlaybackWatchdog.buildAlternateLiveFormatUrl(refUrl);
    if (swapped != null && swapped != refUrl) {
      return swapped;
    }
    final creds = widget.controller.credentials;
    if (_currentItem.id.startsWith('sec_') ||
        creds == null ||
        creds.isM3uOnly) {
      return null;
    }
    final currentFmt =
        PlaybackWatchdog.inferLiveStreamFormat(refUrl) ??
            _currentOpenedLiveFormat;
    final fallbackFmt = currentFmt == LiveStreamFormat.ts
        ? LiveStreamFormat.m3u8
        : LiveStreamFormat.ts;
    return widget.controller.xtreamClient.buildLiveTsFallbackUrl(
      creds,
      _currentItem.id,
      allowedOutputFormats:
          widget.controller.accountStatus?.allowedOutputFormats ?? const [],
      targetFormat: fallbackFmt,
    );
  }

  void _handlePlayerLog(PlayerLog log) {
    final level = log.level.toLowerCase();
    final text = log.text.trim();
    if (text.isEmpty) return;
    final lowerText = text.toLowerCase();
    if (level == 'error' ||
        level == 'fatal' ||
        (level == 'warn' &&
            (text.contains('403') ||
                text.contains('401') ||
                text.contains('404') ||
                text.contains('405') ||
                text.contains('458') ||
                text.contains('502') ||
                text.contains('503') ||
                lowerText.contains('http error') ||
                lowerText.contains('tls') ||
                lowerText.contains('ssl') ||
                lowerText.contains('timeout') ||
                lowerText.contains('mediacodec') ||
                lowerText.contains('hwdec')))) {
      _lastLogError = '${log.prefix}: $text';
      if (_currentItem.kind == MediaKind.live &&
          _joinedRelay == null &&
          PlaybackWatchdog.isImmediateFailoverHttpError(text)) {
        _autoFailover.recordStallOrError(
          currentItem: _currentItem,
          activeStreamUrl: _lastUpstreamLiveUrl.isNotEmpty
              ? _lastUpstreamLiveUrl
              : _activeStreamUrl,
          alternatives: _liveChannelAlternatives,
          immediateHttpError: true,
        );
      }
    }
  }

  void _handleVideoWidthChanged(int? width) {
    if (width != null && width > 0) {
      _hasRenderedVideoFrame = true;
      _mpvAdaptiveBuffer.onFirstFrameRendered();
      _liveFormatSwapTimer?.cancel();
      _blackScreenTimer?.cancel();
      if (mounted) {
        setState(() {
          _videoWidth = width;
          _videoHeight = (_isExoActive
                  ? _exoController?.height
                  : _mpvPlayer?.state.height) ??
              _videoHeight;
          _playbackExhaustedError = null;
        });
      }
      if (!_isExoActive) {
        unawaited(_refreshActiveHwdecProperty());
      }
      if (_currentItem.kind == MediaKind.live && _joinedRelay == null) {
        final refUrl = _lastUpstreamLiveUrl.isNotEmpty
            ? _lastUpstreamLiveUrl
            : _activeStreamUrl;
        final workingFmt = PlaybackWatchdog.inferLiveStreamFormat(refUrl);
        if (workingFmt != null) {
          unawaited(_rememberWorkingChannelFormat(workingFmt));
        }
      }
    }
  }

  void _handleVideoHeightChanged(int? height) {
    if (height != null && height > 0 && height != _videoHeight && mounted) {
      setState(() => _videoHeight = height);
    }
  }

  Future<void> _refreshActiveHwdecProperty() async {
    try {
      final platform = _mpvPlayer?.platform;
      if (platform is NativePlayer) {
        final val = await platform.getProperty('hwdec-current');
        if (mounted && val != _activeHwdecName) {
          setState(() => _activeHwdecName = val);
        }
      }
    } catch (_) {}
  }

  Future<void> _rememberWorkingChannelFormat(LiveStreamFormat format) async {
    final next = _comfortPrefs.rememberWorkingChannelFormat(
      itemId: _currentItem.id,
      rawUrl: _currentItem.directStreamUrl ?? widget.streamUrl,
      format: format,
    );
    if (identical(next, _comfortPrefs)) return;
    if (mounted) {
      setState(() => _comfortPrefs = next);
    } else {
      _comfortPrefs = next;
    }
    await next.save(widget.controller.vault);
  }

  void _handlePlayerError(String error) {
    final trimmed = error.trim();
    if (trimmed.isNotEmpty) {
      _lastErrorDetail = trimmed;
    }
    if (_currentItem.kind == MediaKind.live && _joinedRelay == null) {
      final isHttpFailover =
          PlaybackWatchdog.isImmediateFailoverHttpError(trimmed) ||
              PlaybackWatchdog.isImmediateFailoverHttpError(_lastLogError);
      if (isHttpFailover || _hasRenderedVideoFrame) {
        _autoFailover.recordStallOrError(
          currentItem: _currentItem,
          activeStreamUrl: _lastUpstreamLiveUrl.isNotEmpty
              ? _lastUpstreamLiveUrl
              : _activeStreamUrl,
          alternatives: _liveChannelAlternatives,
          immediateHttpError: isHttpFailover,
        );
      }
    }
    // Canlı TV'de yalnızca ilk açılışta (henüz görüntü karesi gelmeden) ilk format hata verirse
    // hata kartına düşmeden sessizce diğer formata (.ts <-> .m3u8) geç;
    // yayın başladıktan sonraki kopmalarda ise bekçinin hızlı sessiz tazelemesini (500->1200->2500ms) çalıştır.
    if (_currentItem.kind == MediaKind.live &&
        _joinedRelay == null &&
        !_hasRenderedVideoFrame &&
        !_didSilentLiveFormatSwap &&
        !_isSwappingLiveFormat) {
      final altUrl = _buildLiveTsFallbackIfEligible();
      final refUrl = _lastUpstreamLiveUrl.isNotEmpty
          ? _lastUpstreamLiveUrl
          : _activeStreamUrl;
      if (altUrl != null && altUrl.isNotEmpty && altUrl != refUrl) {
        unawaited(_performSilentLiveFormatSwap());
        return;
      }
    }
    if (!kIsWeb &&
        !_isExoActive &&
        _effectiveDecoderMode == VideoDecoderMode.auto &&
        !_didAutoSwFallback &&
        _activeStreamUrl.isNotEmpty) {
      final lower = '${_lastErrorDetail ?? ''} ${_lastLogError ?? ''}'
          .toLowerCase();
      if (lower.contains('mediacodec') ||
          lower.contains('hwdec') ||
          lower.contains('codec') ||
          lower.contains('decoder')) {
        unawaited(_triggerAndroidSoftwareDecoderFallback());
        return;
      }
    }
    _watchdog.onStreamError(error);
  }

  void _armLiveSilentFormatSwapTimer() {
    _liveFormatSwapTimer?.cancel();
    if (_currentItem.kind != MediaKind.live ||
        _joinedRelay != null ||
        _activeStreamUrl.isEmpty) {
      return;
    }
    if (!_didSilentLiveFormatSwap) {
      // İlk formatla açılışta 5 saniye içinde görüntü karesi (width > 0) gelmezse
      // hata kartı göstermeden sessizce diğer formata (.ts <-> .m3u8) geç.
      _liveFormatSwapTimer = Timer(const Duration(seconds: 5), () {
        if (!mounted ||
            _hasRenderedVideoFrame ||
            _didSilentLiveFormatSwap ||
            _isSwappingLiveFormat ||
            _playbackExhaustedError != null) {
          return;
        }
        unawaited(_performSilentLiveFormatSwap());
      });
    } else {
      // İkinci format da sessizce siyah ekranda asılı kalırsa (sunucu hata göndermeden 0 kare dönerse)
      // kurtarma zincirinin tamamlanıp hata kartını gösterebilmesi için bekçiyi tetikle.
      _liveFormatSwapTimer = Timer(const Duration(seconds: 10), () {
        if (!mounted ||
            _hasRenderedVideoFrame ||
            _isSwappingLiveFormat ||
            _watchdog.isReconnecting ||
            _playbackExhaustedError != null) {
          return;
        }
        _watchdog.onStreamError('Her iki canlı yayın formatından görüntü karesi alınamadı');
      });
    }
  }

  Future<void> _performSilentLiveFormatSwap() async {
    if (_didSilentLiveFormatSwap || _isSwappingLiveFormat || !mounted) {
      return;
    }
    final altUrl = _buildLiveTsFallbackIfEligible();
    final refUrl = _lastUpstreamLiveUrl.isNotEmpty
        ? _lastUpstreamLiveUrl
        : _activeStreamUrl;
    if (altUrl == null || altUrl.isEmpty || altUrl == refUrl) {
      return;
    }

    _didSilentLiveFormatSwap = true;
    _isSwappingLiveFormat = true;
    _liveFormatSwapTimer?.cancel();
    _blackScreenTimer?.cancel();
    _watchdog.stopMonitoring();

    try {
      _lastUpstreamLiveUrl = altUrl;
      if (!_canHostLanRelayFor(altUrl) &&
          widget.controller.lanRelay.isHostingRelay) {
        widget.controller.lanRelay.stopHostingRelay();
      }
      var urlToOpen = altUrl;
      String? nextLabel;
      final nextFmt = PlaybackWatchdog.inferLiveStreamFormat(altUrl);
      if (_canHostLanRelayFor(altUrl)) {
        try {
          urlToOpen = await widget.controller.lanRelay.startOrSwitchHosting(
            item: _currentItem,
            upstreamUrl: altUrl,
            onRemoteSwitchRequested: _handleRemoteSwitchRequest,
          );
          final shareEp = widget.controller.lanRelay.hostShareEndpoint;
          final shortFmt = nextFmt?.shortLabel ?? '.ts';
          nextLabel = shareEp != null
              ? 'Canlı Akış ($shortFmt) • Ev İçi Ortak Yayın Açık ($shareEp)'
              : 'Canlı Akış ($shortFmt) • Ev İçi Ortak Yayın Açık';
        } catch (_) {
          urlToOpen = altUrl;
        }
      }
      nextLabel ??=
          nextFmt != null ? 'Canlı Akış • ${nextFmt.label}' : 'Canlı Akış';
      if (mounted) {
        setState(() {
          _activeSourceLabel = nextLabel;
          _playbackExhaustedError = null;
        });
      }
      await _openSource(
        urlToOpen,
        isLocal: false,
        resetWatchdog: false,
        startWatchdogAfterSwap: true,
      );
    } finally {
      _isSwappingLiveFormat = false;
    }
  }

  void _armAndroidBlackScreenTimer() {
    _blackScreenTimer?.cancel();
    if (kIsWeb ||
        _isExoActive ||
        _effectiveDecoderMode != VideoDecoderMode.auto ||
        _didAutoSwFallback ||
        _activeStreamUrl.isEmpty) {
      return;
    }
    // 8 saniye içinde video karesi gelmezse veya yalnızca ses gelip görüntü yoksa
    // otomatik olarak yazılımsal çözücüye (hwdec=no) geçip akışı 1 kez yeniden aç.
    _blackScreenTimer = Timer(const Duration(seconds: 8), () {
      final mpv = _mpvPlayer;
      if (!mounted ||
          mpv == null ||
          _isExoActive ||
          _hasRenderedVideoFrame ||
          _didAutoSwFallback ||
          _activeStreamUrl.isEmpty ||
          _watchdog.isReconnecting ||
          _playbackExhaustedError != null) {
        return;
      }
      final hasAudioOnly = mpv.state.playing &&
          (mpv.state.position > Duration.zero ||
              mpv.state.tracks.audio.length > 1);
      if (Platform.isAndroid || hasAudioOnly) {
        unawaited(_triggerAndroidSoftwareDecoderFallback());
      }
    });
  }

  Future<void> _triggerAndroidSoftwareDecoderFallback() async {
    if (_didAutoSwFallback || !mounted || _activeStreamUrl.isEmpty) return;
    _didAutoSwFallback = true;
    _runtimeSwFallback = true;
    _blackScreenTimer?.cancel();
    _showBannerMessage(
      'Donanım çözücü yanıt vermedi, yazılımsal çözücü (SW) ile yeniden açılıyor...',
    );
    await _openSource(
      _activeStreamUrl,
      isLocal: !_activeStreamUrl.startsWith('http://') &&
          !_activeStreamUrl.startsWith('https://'),
      resetWatchdog: false,
    );
  }

  void _handleWatchdogExhausted() {
    if (!mounted) return;
    // Android / Google TV'de ExoPlayer her iki formatı da deneyip açamadıysa
    // hata ekranına düşmeden 1 kez otomatik yedek libmpv motoruna geç.
    if (_isAndroidPlatform && _isExoActive && !_didAutoMpvFallback) {
      unawaited(_triggerAndroidLibmpvFallback());
      return;
    }
    _awaitingInitialPlaybackState = false;
    _activeIsBuffering = false;
    unawaited(() async {
      final tunnels = await PlaybackWatchdog.detectActiveVpnTunnelNames();
      if (!mounted) return;
      final detail = PlaybackWatchdog.formatPlaybackDiagnostic(
        lastError: _lastErrorDetail,
        lastLog: _lastLogError,
        activeUrl: _activeStreamUrl,
        activeTunnelNames: tunnels,
      );
      setState(() {
        _playbackExhaustedError = detail;
        _controlsVisible = true;
      });
      _syncKeepScreenOn();
    }());
  }

  Future<void> _triggerAndroidLibmpvFallback() async {
    if (_didAutoMpvFallback || !mounted) return;
    _didAutoMpvFallback = true;
    _runtimeMpvFallback = true;
    _liveFormatSwapTimer?.cancel();
    _blackScreenTimer?.cancel();
    _watchdog.stopMonitoring();
    _pendingSeekSeconds = _activePosition.inSeconds;

    await _disposeExoEngineOnly();
    await Future<void>.delayed(const Duration(milliseconds: 220));
    if (!mounted) return;

    final isLive = _currentItem.kind == MediaKind.live;
    _ensureMpvEngineCreated(isLiveInitial: isLive);
    if (_mpvPlayer != null) {
      await _comfortPrefs.applyToPlayer(_mpvPlayer!, isLive: isLive);
    }
    _showBannerMessage(
      'ExoPlayer yayını açamadı, yedek libmpv motoru ile deneniyor...',
    );
    final baseTarget = _currentEpisode?.directUrl ??
        _currentItem.directStreamUrl ??
        widget.streamUrl;
    await _startPlayback(baseTarget);
  }

  Future<void> _loadAndApplyComfortPrefs({required bool isLive}) async {
    final loaded = await PlayerComfortPrefs.load(widget.controller.vault);
    if (!mounted) return;
    setState(() {
      _comfortPrefs = loaded;
      _runtimeMpvFallback =
          loaded.androidPlayerEngine == AndroidPlayerEngine.libmpv;
    });
    _videoKey.currentState?.setSubtitleViewPadding(loaded.subtitleViewPadding());
    if (_mpvPlayer != null) {
      await loaded.applyToPlayer(_mpvPlayer!, isLive: isLive);
    }
  }

  Future<void> _applyAndSaveComfortPrefs(PlayerComfortPrefs next) async {
    final engineChanged =
        _isAndroidPlatform &&
            next.androidPlayerEngine != _comfortPrefs.androidPlayerEngine;
    final decoderChanged = next.decoderMode != _comfortPrefs.decoderMode;
    final bufferProfileChanged =
        next.liveBufferProfile != _comfortPrefs.liveBufferProfile;
    final liveFormatChanged =
        next.liveStreamFormat != _comfortPrefs.liveStreamFormat;
    final updated = (liveFormatChanged && _currentItem.kind == MediaKind.live)
        ? next.rememberWorkingChannelFormat(
            itemId: _currentItem.id,
            rawUrl: _currentItem.directStreamUrl ?? widget.streamUrl,
            format: next.liveStreamFormat,
          )
        : next;
    if (mounted) {
      setState(() {
        _comfortPrefs = updated;
        if (engineChanged) {
          _runtimeMpvFallback =
              updated.androidPlayerEngine == AndroidPlayerEngine.libmpv;
          _didAutoMpvFallback = false;
        }
        if (decoderChanged) {
          _runtimeSwFallback =
              updated.decoderMode == VideoDecoderMode.software;
        }
      });
    }
    _videoKey.currentState?.setSubtitleViewPadding(
      updated.subtitleViewPadding(),
    );
    await updated.save(widget.controller.vault);

    if (engineChanged) {
      final isLive = _currentItem.kind == MediaKind.live;
      if (!isLive) {
        _pendingSeekSeconds = _activePosition.inSeconds;
      }
      if (updated.androidPlayerEngine == AndroidPlayerEngine.exoPlayer) {
        try {
          await _mpvPlayer?.stop();
        } catch (_) {}
        await Future<void>.delayed(const Duration(milliseconds: 220));
        await _ensureExoEngineCreated(isLive: isLive);
      } else {
        await _disposeExoEngineOnly();
        await Future<void>.delayed(const Duration(milliseconds: 220));
        _ensureMpvEngineCreated(isLiveInitial: isLive);
        if (_mpvPlayer != null) {
          await updated.applyToPlayer(_mpvPlayer!, isLive: isLive);
        }
      }
      if (!mounted) return;
      final baseTarget = _currentEpisode?.directUrl ??
          _currentItem.directStreamUrl ??
          widget.streamUrl;
      await _startPlayback(baseTarget);
      return;
    }

    if (_isExoActive && bufferProfileChanged) {
      await _exoController?.setBufferProfile(updated.liveBufferProfile.name);
    }

    if (_mpvPlayer != null) {
      final isLive = _currentItem.kind == MediaKind.live;
      if (bufferProfileChanged) {
        _mpvAdaptiveBuffer.reset(
          enabled: isLive &&
              !_isExoActive &&
              updated.liveBufferProfile == LiveBufferProfile.adaptive,
        );
      }
      await updated.applyDecoderMode(
        _mpvPlayer!,
        overrideMode: _effectiveDecoderMode,
      );
      await updated.applyLiveBufferProfile(
        _mpvPlayer!,
        isLive: isLive,
        adaptiveTier: _mpvAdaptiveBuffer.currentTier,
      );
      await updated.applySubtitleAppearance(_mpvPlayer!);
      await updated.applyNightModeAudio(_mpvPlayer!);
    }

    if (liveFormatChanged &&
        _currentItem.kind == MediaKind.live &&
        _joinedRelay == null) {
      final baseTarget = _currentItem.directStreamUrl ?? widget.streamUrl;
      await _startPlayback(baseTarget, forcedFormat: updated.liveStreamFormat);
      return;
    }
    if (decoderChanged && !_isExoActive && _activeStreamUrl.isNotEmpty) {
      final isLocal = !_activeStreamUrl.startsWith('http://') &&
          !_activeStreamUrl.startsWith('https://');
      await _openSource(_activeStreamUrl, isLocal: isLocal, resetWatchdog: true);
    }
  }

  Future<void> _selectManualLiveFormat(
    LiveStreamFormat nextFormat, {
    String? explicitUrl,
  }) async {
    final updated = _comfortPrefs
        .copyWith(liveStreamFormat: nextFormat)
        .rememberWorkingChannelFormat(
          itemId: _currentItem.id,
          rawUrl: _currentItem.directStreamUrl ?? widget.streamUrl,
          format: nextFormat,
        );
    if (mounted) {
      setState(() => _comfortPrefs = updated);
    }
    await updated.save(widget.controller.vault);
    if (!mounted) return;
    _showBannerMessage(
      'Canlı yayın akış formatı kaydedildi: ${nextFormat.label}',
    );
    final baseTarget =
        explicitUrl ?? _currentItem.directStreamUrl ?? widget.streamUrl;
    await _startPlayback(baseTarget, forcedFormat: nextFormat);
  }

  double _currentProgressPercent() {
    final dur = _activeDuration.inSeconds;
    if (dur <= 0) return 0.0;
    return ((_activePosition.inSeconds / dur) * 100.0).clamp(0.0, 100.0);
  }

  void _handlePlayingChanged(bool playing) {
    if (playing) {
      _userExplicitlyPaused = false;
      _awaitingInitialPlaybackState = false;
    } else if (!_activeIsBuffering) {
      _awaitingInitialPlaybackState = false;
    }
    _syncLiveLagFreezeState();
    _syncKeepScreenOn();
    if (playing && !_activeIsBuffering && _controlsVisible) {
      _scheduleControlsAutoHide();
    }
    _watchdog.onPlayingChanged(playing);
    if (_currentItem.kind == MediaKind.live || _traktStopped) return;
    if (playing && !_traktStarted) {
      _traktStarted = true;
      _lastPlayingForTrakt = true;
      unawaited(
        widget.controller.trakt.scrobble(
          action: 'start',
          item: _currentItem,
          episode: _currentEpisode,
          progressPercent: _currentProgressPercent(),
        ),
      );
    } else if (_traktStarted && playing != _lastPlayingForTrakt) {
      _lastPlayingForTrakt = playing;
      unawaited(
        widget.controller.trakt.scrobble(
          action: playing ? 'start' : 'pause',
          item: _currentItem,
          episode: _currentEpisode,
          progressPercent: _currentProgressPercent(),
        ),
      );
    }
  }

  LanRemotePlaybackStatus _buildRemoteStatus() {
    return LanRemotePlaybackStatus(
      hasActivePlayer: true,
      playing: _activeIsPlaying,
      itemId: _currentItem.id,
      title: _currentItem.title,
      subtitle: _currentEpisode != null
          ? 'S${_currentEpisode!.seasonNumber}B${_currentEpisode!.episodeNumber} - ${_currentEpisode!.title}'
          : _currentItem.categoryName,
      kind: _currentItem.kind.name,
      positionSeconds: _activePosition.inSeconds,
      durationSeconds: _activeDuration.inSeconds,
      volume: _activeVolume,
    );
  }

  Future<void> _handleIncomingRemotePlay(LanRemotePlayRequest req) async {
    if (!mounted) return;
    final mergedItem = req.item.copyWith(
      httpHeaders: req.httpHeaders ?? req.item.httpHeaders,
      qualityVariants: req.qualityVariants ?? req.item.qualityVariants,
      remoteSubtitles: req.remoteSubtitles ?? req.item.remoteSubtitles,
    );
    setState(() {
      _currentItem = mergedItem;
      _currentEpisode = req.episode;
      _joinedRelay = null;
      _pendingSeekSeconds = req.startPositionSeconds;
      _traktStarted = false;
      _traktStopped = false;
      _lastPlayingForTrakt = false;
      _nextEpisodePromptVisible = false;
      _nextEpisodePromptDismissed = false;
      _liveEpg = const [];
      _didAutoMpvFallback = false;
      _runtimeMpvFallback =
          _comfortPrefs.androidPlayerEngine == AndroidPlayerEngine.libmpv;
    });
    _resetLiveLagMetrics();
    _autoFailover.onManualChannelChanged();
    if (_shouldUseExoEngine) {
      await _ensureExoEngineCreated(
        isLive: mergedItem.kind == MediaKind.live,
      );
    }
    await _startPlayback(req.streamUrl);
    _loadLiveEpgIfNeeded();
    _showControlsTemporarily();
  }

  Future<void> _handleIncomingRemoteCommand(LanRemoteCommand cmd) async {
    if (!mounted) return;
    _showControlsTemporarily();
    switch (cmd.command) {
      case 'togglePlay':
        await _activePlayOrPause();
        break;
      case 'seekDelta':
        final delta = cmd.deltaSeconds ?? 0;
        final dur = _activeDuration;
        var next = _activePosition + Duration(seconds: delta);
        if (next < Duration.zero) next = Duration.zero;
        if (dur > Duration.zero && next > dur) next = dur;
        await _activeSeek(next);
        break;
      case 'seekTo':
        final sec = (cmd.positionSeconds ?? 0).clamp(0, 86400);
        await _activeSeek(Duration(seconds: sec));
        break;
      case 'setVolume':
        final vol = (cmd.volume ?? 100.0).clamp(0.0, 100.0);
        await _activeSetVolume(vol);
        break;
      case 'nextChannel':
        await _stepLiveChannel(1);
        break;
      case 'prevChannel':
        await _stepLiveChannel(-1);
        break;
      case 'stop':
        await _activeStop();
        if (mounted) _handleBackRequest();
        break;
    }
  }

  void _handlePositionUpdate(Duration pos) {
    if (_optimisticSeekPosition != null &&
        (pos - _optimisticSeekPosition!).abs() <= const Duration(seconds: 2)) {
      _optimisticSeekPosition = null;
    }
    _watchdog.onPositionChanged(pos);

    if (_pendingSeekSeconds > 3 &&
        _activeDuration.inSeconds > _pendingSeekSeconds) {
      final target = _pendingSeekSeconds;
      _pendingSeekSeconds = 0;
      _activeSeek(Duration(seconds: target));
    }

    if (_currentItem.kind != MediaKind.live && !_traktStopped) {
      final durSec = _activeDuration.inSeconds;
      if (durSec > 60) {
        final pct = (pos.inSeconds / durSec) * 100.0;
        if (pct >= 85.0) {
          _traktStopped = true;
          unawaited(
            widget.controller.trakt.scrobble(
              action: 'stop',
              item: _currentItem,
              episode: _currentEpisode,
              progressPercent: pct,
            ),
          );
        }
      }
    }

    if (_currentItem.kind != MediaKind.live &&
        _nextEpisode != null &&
        !_nextEpisodePromptDismissed &&
        !_nextEpisodePromptVisible) {
      final durSec = _activeDuration.inSeconds;
      final remaining = durSec - pos.inSeconds;
      if (durSec > 60 && remaining > 0 && remaining <= 45) {
        if (mounted) {
          setState(() => _nextEpisodePromptVisible = true);
        }
      }
    }
  }

  void _showBannerMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 3),
      ),
    );
  }

  Future<void> _toggleLiveRelaySharing() async {
    final nextVal = !widget.controller.lanRelay.relayEnabledPref;
    await widget.controller.setLanRelayEnabled(nextVal);
    final url = _currentItem.directStreamUrl ?? widget.streamUrl;
    await _startPlayback(url);
  }

  void _setupRelayFollowIfNeeded() {
    _relayFollowTimer?.cancel();
    if (_joinedRelay == null) return;
    _relayFollowTimer = Timer.periodic(const Duration(seconds: 4), (_) async {
      final curRelay = _joinedRelay;
      if (curRelay == null || !mounted) return;
      final updated = await widget.controller.lanRelay
          .probeHostByIp('${curRelay.hostIp}:${curRelay.port}');
      if (!mounted || updated == null) return;
      if (updated.generation != curRelay.generation) {
        setState(() {
          _joinedRelay = updated;
          _currentItem = updated.toMediaItem();
          _activeSourceLabel =
              'Ortak Yayın (${updated.deviceName} • Ek Hat Harcamaz)';
        });
        await _openSource(updated.streamUrl, isLocal: false);
        _loadLiveEpgIfNeeded();
      }
    });
  }

  bool _canHostLanRelayFor(String streamUrl) {
    if (_currentItem.kind != MediaKind.live) return false;
    if (_joinedRelay != null) return false;
    if (!widget.controller.lanRelay.relayEnabledPref) return false;
    if (_currentItem.id.startsWith('sec_')) return false;
    final lower = streamUrl.toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      return false;
    }
    // HLS (.m3u8) parçalı listeler yerine kesintisiz MPEG-TS akışlarını röleler
    return !lower.contains('.m3u8');
  }

  Future<void> _startPlayback(
    String fallbackStreamUrl, {
    LiveStreamFormat? forcedFormat,
  }) async {
    _didSilentLiveFormatSwap = false;
    _isSwappingLiveFormat = false;
    _lastUpstreamLiveUrl = '';

    final offlinePath =
        widget.controller.downloads.completedLocalPathFor(_downloadKey) ??
            (_currentItem.id.startsWith('webdav_')
                ? widget.controller.downloads
                    .completedLocalPathFor(_currentItem.id)
                : null);
    if (offlinePath != null) {
      if (mounted) {
        setState(() => _activeSourceLabel = 'Çevrimdışı Yerel Dosya');
      }
      await _openSource(offlinePath, isLocal: true);
      return;
    }

    if (_joinedRelay != null) {
      if (mounted) {
        setState(() {
          _activeSourceLabel =
              'Ortak Yayın (${_joinedRelay!.deviceName} üzerinden • Ek Hat Harcamaz)';
        });
      }
      await _openSource(_joinedRelay!.streamUrl, isLocal: false);
      return;
    }

    final isLive = _currentItem.kind == MediaKind.live;
    final channelFormat = forcedFormat ??
        _comfortPrefs.resolveFormatForLiveChannel(
          itemId: _currentItem.id,
          rawUrl: fallbackStreamUrl,
        );
    final targetStreamUrl = (isLive && _joinedRelay == null)
        ? PlaybackWatchdog.applyPreferredLiveFormatUrl(
            fallbackStreamUrl,
            channelFormat,
          )
        : fallbackStreamUrl;
    if (isLive) {
      _lastUpstreamLiveUrl = targetStreamUrl;
    }

    if (isLive &&
        !_canHostLanRelayFor(targetStreamUrl) &&
        widget.controller.lanRelay.isHostingRelay) {
      widget.controller.lanRelay.stopHostingRelay();
    }

    if (_canHostLanRelayFor(targetStreamUrl)) {
      try {
        final localRelayUrl =
            await widget.controller.lanRelay.startOrSwitchHosting(
          item: _currentItem,
          upstreamUrl: targetStreamUrl,
          onRemoteSwitchRequested: _handleRemoteSwitchRequest,
        );
        final shareEp = widget.controller.lanRelay.hostShareEndpoint;
        final resolvedFmt =
            PlaybackWatchdog.inferLiveStreamFormat(targetStreamUrl) ??
                channelFormat;
        if (mounted) {
          setState(() {
            _activeSourceLabel = shareEp != null
                ? 'Canlı Akış (${resolvedFmt.shortLabel}) • Ev İçi Ortak Yayın Açık ($shareEp)'
                : 'Canlı Akış (${resolvedFmt.shortLabel}) • Ev İçi Ortak Yayın Açık';
          });
        }
        await _openSource(localRelayUrl, isLocal: false);
        return;
      } catch (_) {
        // Röle başlatılamazsa doğrudan akışa kesintisiz düşer
      }
    }

    if (mounted) {
      final resolvedFmt = isLive
          ? (PlaybackWatchdog.inferLiveStreamFormat(targetStreamUrl) ??
              channelFormat)
          : null;
      setState(() {
        _activeSourceLabel = isLive
            ? 'Canlı Akış • ${resolvedFmt!.label}'
            : 'Ağ Akışı';
      });
    }
    await _openSource(targetStreamUrl, isLocal: false);
  }

  void _handleRemoteSwitchRequest(String targetChannelId) {
    if (!mounted) return;
    final allLive = widget.controller.liveStreams;
    final target = allLive.where((c) => c.id == targetChannelId).firstOrNull;
    if (target != null && target.directStreamUrl != null) {
      _switchLiveChannel(target);
    }
  }

  List<MediaItem> get _activeZappingList {
    final allLang = widget.controller.languageFilteredLiveStreams;
    if (_drawerCategoryId == '__ALL__') {
      return allLang.isNotEmpty ? allLang : widget.controller.liveStreams;
    }
    if (_drawerCategoryId != '__CURRENT__') {
      final byCat =
          allLang.where((s) => s.categoryId == _drawerCategoryId).toList();
      if (byCat.isNotEmpty) return byCat;
    }
    final passed = widget.livePlaylist;
    if (passed != null && passed.isNotEmpty) return passed;
    if (_currentItem.categoryId.isNotEmpty) {
      final sameFolder = allLang
          .where((s) => s.categoryId == _currentItem.categoryId)
          .toList();
      if (sameFolder.isNotEmpty) return sameFolder;
    }
    return allLang.isNotEmpty ? allLang : widget.controller.liveStreams;
  }

  Future<void> _stepLiveChannel(int delta) async {
    if (_currentItem.kind != MediaKind.live) return;
    final list = _activeZappingList;
    if (list.length < 2) return;
    final curIdx = list.indexWhere((c) => c.id == _currentItem.id);
    final baseIdx = curIdx >= 0 ? curIdx : 0;
    final nextIdx = (baseIdx + delta) % list.length;
    final wrappedIdx = nextIdx < 0 ? nextIdx + list.length : nextIdx;
    await _switchLiveChannel(list[wrappedIdx]);
  }

  Future<void> _switchLiveChannel(
    MediaItem nextChannel, {
    bool fromAutoFailover = false,
  }) async {
    final streamUrl = nextChannel.directStreamUrl;
    if (streamUrl == null || streamUrl.isEmpty) return;

    _closeDrawerAndRefocusPlayer();
    _resetLiveLagMetrics();
    _watchdog.resetConsecutiveReconnects();
    if (!fromAutoFailover) {
      _autoFailover.onManualChannelChanged();
    }

    // İstemci olarak başka cihazın ortak yayınını izliyorsak:
    // Yedek/açık kanal seçildiyse yerelde bağımsız aç, ana hat kanalı seçildiyse ana cihazdan ortak geçiş iste!
    if (_joinedRelay != null) {
      if (nextChannel.id.startsWith('sec_')) {
        _relayFollowTimer?.cancel();
        setState(() {
          _joinedRelay = null;
          _currentItem = nextChannel;
          _liveEpg = const [];
        });
        await _startPlayback(streamUrl);
        _showControlsTemporarily();
        return;
      }
      final switched = await widget.controller.lanRelay
          .requestRemoteChannelSwitch(_joinedRelay!, nextChannel.id);
      if (switched) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Ortak yayında "${nextChannel.title}" kanalına geçiliyor...',
              ),
              duration: const Duration(seconds: 2),
            ),
          );
        }
        return;
      }
      // Ana cihaz kapatıldıysa doğrudan bu cihazda aç
      _relayFollowTimer?.cancel();
      _joinedRelay = null;
    }

    if (nextChannel.id.startsWith('sec_')) {
      widget.controller.lanRelay.stopHostingRelay();
    }

    setState(() {
      _currentItem = nextChannel;
      _liveEpg = const [];
      _didAutoMpvFallback = false;
      _runtimeMpvFallback =
          _comfortPrefs.androidPlayerEngine == AndroidPlayerEngine.libmpv;
    });
    _resetLiveLagMetrics();
    _autoFailover.onManualChannelChanged();
    if (_shouldUseExoEngine) {
      await _ensureExoEngineCreated(isLive: true);
    }
    await _startPlayback(streamUrl);
    _loadLiveEpgIfNeeded();
    _showControlsTemporarily();
  }

  Future<void> _openSource(
    String urlOrPath, {
    required bool isLocal,
    bool resetWatchdog = true,
    bool startWatchdogAfterSwap = false,
  }) async {
    final cleanTarget =
        isLocal ? urlOrPath.trim() : PlaybackWatchdog.sanitizeStreamUrl(urlOrPath);
    if (cleanTarget.isEmpty) return;

    _liveFormatSwapTimer?.cancel();
    _blackScreenTimer?.cancel();
    if (resetWatchdog) {
      _watchdog.stopMonitoring();
      _resetLiveLagMetrics();
      _didAutoSwFallback = false;
      _userAgentOverride = null;
      _runtimeSwFallback = _comfortPrefs.decoderMode == VideoDecoderMode.software;
      _lastErrorDetail = null;
      _lastLogError = null;
      if (_playbackExhaustedError != null && mounted) {
        setState(() => _playbackExhaustedError = null);
      }
    }

    // Tek bağlantılı (max_connections: 1) IPTV sunucularında eski akış bağlantısını
    // kesin olarak kapatıp yeni isteği açmadan önce soketin serbest kalmasını sağla.
    if (_hasOpenedAnyMedia) {
      try {
        await _activeStop();
        // ExoPlayer köprüsü stop()+clearMediaItems() ile soketi anında keser;
        // canlı Exo geçişinde ek bekleme yapma.
        final fastExoLive = _currentItem.kind == MediaKind.live &&
            _shouldUseExoEngine &&
            _exoController != null;
        if (!isLocal && !fastExoLive) {
          await Future<void>.delayed(const Duration(milliseconds: 220));
        }
      } catch (_) {}
      if (!mounted) return;
    }

    _activeStreamUrl = cleanTarget;
    _hasRenderedVideoFrame = false;
    _isScrubbingBar = false;
    _barScrubPosition = null;
    _optimisticSeekPosition = null;
    _scrubController.cancelWithoutCommit();
    _userExplicitlyPaused = false;
    _awaitingInitialPlaybackState = true;
    _syncKeepScreenOn();
    if (mounted) {
      setState(() {
        _videoWidth = null;
        _videoHeight = null;
        _activeHwdecName = null;
      });
    } else {
      _videoWidth = null;
      _videoHeight = null;
      _activeHwdecName = null;
    }

    final isLive = _currentItem.kind == MediaKind.live;
    final mergedHeaders = PlaybackWatchdog.mergeHttpHeaders(
      sourceHeaders: widget.controller.externalHeadersForItem(_currentItem),
      itemHeaders: _currentItem.httpHeaders,
      episodeHeaders: _currentEpisode?.httpHeaders,
    );
    if (_userAgentOverride != null && _userAgentOverride!.isNotEmpty) {
      mergedHeaders['User-Agent'] = _userAgentOverride!;
    }

    String? initialSidecarUri;
    if (isLocal) {
      final dlTask = widget.controller.downloads.taskFor(_downloadKey);
      final sidecar = PlaybackWatchdog.findLocalSidecarSubtitle(
        videoFilePath: urlOrPath,
        recordedSubtitlePath: dlTask?.localSubtitlePath,
      );
      if (sidecar != null) {
        initialSidecarUri = Uri.file(sidecar).toString();
      }
    } else if (!_didApplyInitialTempSub &&
        widget.initialTempSubtitlePath != null &&
        widget.initialTempSubtitlePath!.isNotEmpty) {
      _didApplyInitialTempSub = true;
      initialSidecarUri = Uri.file(widget.initialTempSubtitlePath!).toString();
    }

    if (_shouldUseExoEngine) {
      await _ensureExoEngineCreated(isLive: isLive);
      final exo = _exoController;
      if (exo != null) {
        final seekMs = (!isLive && _pendingSeekSeconds > 3)
            ? _pendingSeekSeconds * 1000
            : 0;
        if (seekMs > 0) {
          _pendingSeekSeconds = 0;
        }
        _hasOpenedAnyMedia = true;
        _mpvAdaptiveBuffer.reset(enabled: false);
        await exo.open(
          url: cleanTarget,
          headers: mergedHeaders,
          isLive: isLive,
          bufferProfile: _comfortPrefs.liveBufferProfile.name,
          startPositionMs: seekMs,
          externalSubtitleUri: initialSidecarUri,
          externalSubtitleLang: 'tr',
        );
        if (!mounted) return;
        if (resetWatchdog || startWatchdogAfterSwap) {
          _watchdog.startMonitoring(
            activeUrl: cleanTarget,
            isLive: isLive,
            isLocal: isLocal,
            initialTriedTsFallback:
                startWatchdogAfterSwap || _didSilentLiveFormatSwap,
            preserveReconnectCounter: !resetWatchdog,
          );
        }
        if (!isLocal && isLive && _joinedRelay == null) {
          _armLiveSilentFormatSwapTimer();
        }
        return;
      }
    }

    _ensureMpvEngineCreated(isLiveInitial: isLive);
    final mpv = _mpvPlayer!;
    _mpvAdaptiveBuffer.reset(
      enabled: isLive &&
          !isLocal &&
          _comfortPrefs.liveBufferProfile == LiveBufferProfile.adaptive,
    );
    await PlaybackWatchdog.applyNativeMpvNetworkProperties(
      mpv,
      mergedHeaders: mergedHeaders,
      decoderMode: _effectiveDecoderMode,
      isLive: isLive,
      userAgentOverride: _userAgentOverride,
    );
    await _comfortPrefs.applyLiveBufferProfile(
      mpv,
      isLive: isLive,
      adaptiveTier: _mpvAdaptiveBuffer.currentTier,
    );

    final extraHeaders = mpv.platform is NativePlayer
        ? PlaybackWatchdog.stripUserAgentHeader(mergedHeaders)
        : mergedHeaders;
    final media = isLocal
        ? Media(Uri.file(cleanTarget).toString())
        : Media(cleanTarget, httpHeaders: extraHeaders);

    _hasOpenedAnyMedia = true;
    await mpv.open(media);
    if (!mounted) return;

    if (resetWatchdog || startWatchdogAfterSwap) {
      _watchdog.startMonitoring(
        activeUrl: cleanTarget,
        isLive: isLive,
        isLocal: isLocal,
        initialTriedTsFallback: startWatchdogAfterSwap || _didSilentLiveFormatSwap,
        preserveReconnectCounter: !resetWatchdog,
      );
    }
    if (!isLocal) {
      if (isLive && _joinedRelay == null) {
        _armLiveSilentFormatSwapTimer();
      }
      _armAndroidBlackScreenTimer();
    }

    if (initialSidecarUri != null) {
      await mpv.setSubtitleTrack(
        SubtitleTrack.uri(
          initialSidecarUri,
          title: isLocal ? 'Yerel Yan Altyazı' : 'Bulut Altyazı',
        ),
      );
    }
  }

  Future<void> _loadLiveEpgIfNeeded() async {
    if (_currentItem.kind != MediaKind.live) return;
    final creds = widget.controller.credentials;
    if (creds == null) return;
    final epg =
        await widget.controller.xtreamClient.fetchShortEpg(creds, _currentItem.id);
    if (mounted) {
      setState(() => _liveEpg = epg);
    }
  }

  void _scheduleControlsAutoHide() {
    _hideControlsTimer?.cancel();
    if (_isScreenLocked || _scrubController.isScrubbing || _isScrubbingBar) {
      return;
    }
    _hideControlsTimer = Timer(const Duration(seconds: 3), () {
      if (mounted &&
          !_isScreenLocked &&
          !_scrubController.isScrubbing &&
          !_isScrubbingBar &&
          _activeIsPlaying &&
          !_activeIsBuffering &&
          !_isModalSheetOpen &&
          !_channelDrawerOpen) {
        setState(() => _controlsVisible = false);
        // TV modunda bir HUD butonunda kalan odak gizlemeyi kilitlemesin.
        if (!_playerSurfaceFocus.hasPrimaryFocus) {
          _playerSurfaceFocus.requestFocus();
        }
      }
    });
  }

  void _closeDrawerAndRefocusPlayer() {
    if (_channelSearchFocus.hasFocus) _channelSearchFocus.unfocus();
    if (mounted && _channelDrawerOpen) {
      setState(() => _channelDrawerOpen = false);
    } else {
      _channelDrawerOpen = false;
    }
    _playerSurfaceFocus.requestFocus();
    _hideControlsTimer?.cancel();
    _scheduleControlsAutoHide();
  }

  void _showControlsTemporarily() {
    if (_isScreenLocked) {
      _revealLockedIconTemporarily();
      return;
    }
    if (!_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
    _scheduleControlsAutoHide();
  }

  void _engageScreenLock() {
    _isScrubbingBar = false;
    _barScrubPosition = null;
    _scrubController.cancelWithoutCommit();
    _hideControlsTimer?.cancel();
    _lockIconHideTimer?.cancel();
    setState(() {
      _isScreenLocked = true;
      _controlsVisible = false;
      _channelDrawerOpen = false;
      _lockUnlockIconVisible = true;
    });
    _scheduleLockIconAutoHide();
  }

  void _revealLockedIconTemporarily() {
    if (!_isScreenLocked) return;
    _lockIconHideTimer?.cancel();
    if (!_lockUnlockIconVisible) {
      setState(() => _lockUnlockIconVisible = true);
    }
    _scheduleLockIconAutoHide();
  }

  void _scheduleLockIconAutoHide() {
    _lockIconHideTimer?.cancel();
    _lockIconHideTimer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted && _isScreenLocked && _lockUnlockIconVisible) {
        setState(() => _lockUnlockIconVisible = false);
      }
    });
  }

  void _unlockScreen() {
    _lockIconHideTimer?.cancel();
    setState(() {
      _isScreenLocked = false;
      _lockUnlockIconVisible = false;
      _controlsVisible = true;
    });
    _scheduleControlsAutoHide();
  }

  Future<void> _toggleFullscreen() async {
    final nextState = !_isFullscreen;
    setState(() => _isFullscreen = nextState);
    try {
      if (nextState) {
        await defaultEnterNativeFullscreen();
      } else {
        await defaultExitNativeFullscreen();
      }
    } catch (_) {}
    _showControlsTemporarily();
  }

  Future<void> _persistCurrentProgress() async {
    if (_currentItem.kind == MediaKind.live) return;
    final pos = _activePosition.inSeconds;
    final dur = _activeDuration.inSeconds;
    if (pos < 3 || dur <= 0) return;
    await widget.controller.recordWatchProgress(
      item: _currentItem,
      positionSeconds: pos,
      durationSeconds: dur,
      episode: _currentEpisode,
    );
  }

  EpisodeItem? get _nextEpisode {
    final list = widget.seasonEpisodes;
    final cur = _currentEpisode;
    if (list == null || cur == null) return null;
    final idx = list.indexWhere((e) => e.id == cur.id);
    if (idx >= 0 && idx + 1 < list.length) {
      return list[idx + 1];
    }
    return null;
  }

  Future<void> _playNextEpisode() async {
    final next = _nextEpisode;
    if (next == null || next.directUrl == null) return;
    await _persistCurrentProgress();
    setState(() {
      _currentEpisode = next;
      _pendingSeekSeconds = 0;
      _nextEpisodePromptVisible = false;
      _nextEpisodePromptDismissed = false;
    });
    _autoSubOriginalPath = null;
    _autoSubAlternatives = const [];
    _autoSubActiveIndex = 0;
    _subSyncOffsetMs = 0;
    await _startPlayback(next.directUrl!);
    _showControlsTemporarily();
    unawaited(_maybeAutoTurkishSubtitle());
  }

  static bool _isTurkishLangCode(String? raw) {
    final l = (raw ?? '').trim().toLowerCase();
    return l == 'tr' ||
        l == 'tur' ||
        l.startsWith('tr-') ||
        l.startsWith('tr_') ||
        l.contains('turk') ||
        l.contains('türk');
  }

  bool _hasEmbeddedTurkishSubtitle() {
    try {
      if (_isExoActive) {
        return _exoController!.tracks.subtitle
            .any((t) => _isTurkishLangCode(t.language));
      }
      final subs = _mpvPlayer?.state.tracks.subtitle ?? const <SubtitleTrack>[];
      return subs.any((t) => _isTurkishLangCode(t.language));
    } catch (_) {
      return false;
    }
  }

  Future<void> _applyExternalSubtitleFile(String path, String title) async {
    final uri = Uri.file(path).toString();
    if (_isExoActive) {
      await _exoController!.selectSubtitleTrack(
        'external',
        externalUri: uri,
        language: 'tr',
      );
    } else if (_mpvPlayer != null) {
      await _mpvPlayer!.setSubtitleTrack(
        SubtitleTrack.uri(uri, title: title, language: 'tur'),
      );
    }
  }

  /// VOD başladığında gömülü Türkçe altyazı yoksa arka planda Stremio eklentilerinden
  /// (OpenSubtitles v3 öncelikli) Türkçe altyazı bulup otomatik bağlar. Hatalar sessizdir.
  Future<void> _maybeAutoTurkishSubtitle() async {
    if (!mounted || _currentItem.kind == MediaKind.live) return;
    if (_joinedRelay != null || _didApplyInitialTempSub) return;
    if (widget.initialTempSubtitlePath != null) return;
    if (_currentItem.kind == MediaKind.series && _currentEpisode == null) {
      return;
    }
    final contentKey = _downloadKey;
    final sw = Stopwatch()..start();
    try {
      final results = await widget.controller.addonHub
          .fetchTurkishSubtitlesForVod(
        item: _currentItem,
        episode: _currentEpisode,
        configuredAddons: widget.controller.stremioAddons,
        timeout: const Duration(seconds: 6),
      );
      if (results.isEmpty || !mounted || contentKey != _downloadKey) return;
      // Gömülü altyazı izlerinin yüklenmesi için en az ~2.5 sn bekle.
      final remaining = const Duration(milliseconds: 2500) - sw.elapsed;
      if (remaining > Duration.zero) await Future<void>.delayed(remaining);
      if (!mounted || contentKey != _downloadKey) return;
      if (_hasEmbeddedTurkishSubtitle()) return;
      _autoSubAlternatives = results.take(8).toList();
      await _bindAutoSubtitleAlternative(0, contentKey: contentKey);
    } catch (_) {}
  }

  Future<void> _bindAutoSubtitleAlternative(
    int index, {
    String? contentKey,
  }) async {
    if (index < 0 || index >= _autoSubAlternatives.length) return;
    final sub = _autoSubAlternatives[index];
    final url = sub.resolvedUri;
    if (url == null) return;
    final path = await widget.controller.metadataService.downloadSubtitleToTemp(
      url,
      tag: sub.id,
    );
    if (!mounted || (contentKey != null && contentKey != _downloadKey)) {
      try {
        await File(path).delete();
      } catch (_) {}
      return;
    }
    _autoSubTempFiles.add(path);
    _autoSubOriginalPath = path;
    _autoSubActiveIndex = index;
    _subSyncOffsetMs = 0;
    await _applyExternalSubtitleFile(path, sub.releaseName);
    if (mounted) setState(() {});
  }

  Future<void> _changeSubtitleSync(int? deltaMs) async {
    final original = _autoSubOriginalPath;
    if (original == null) return;
    _showControlsTemporarily();
    _subSyncOffsetMs = deltaMs == null
        ? 0
        : (_subSyncOffsetMs + deltaMs).clamp(-120000, 120000);
    if (mounted) setState(() {});
    if (_subSyncBusy) {
      _subSyncDirty = true;
      return;
    }
    _subSyncBusy = true;
    try {
      do {
        _subSyncDirty = false;
        final offset = _subSyncOffsetMs;
        final path = await widget.controller.metadataService
            .writeShiftedSubtitleCopy(original, offset);
        if (!mounted) return;
        if (path != original) _autoSubTempFiles.add(path);
        await _applyExternalSubtitleFile(path, 'Türkçe (${_fmtSyncOffset(offset)})');
      } while (_subSyncDirty && mounted);
    } catch (_) {
    } finally {
      _subSyncBusy = false;
    }
  }

  static String _fmtSyncOffset(int ms) {
    final s = ms / 1000.0;
    return '${s > 0 ? '+' : ''}${s.toStringAsFixed(1)}s';
  }

  Widget _buildAutoSubtitleControls() {
    if (_autoSubOriginalPath == null) return const SizedBox.shrink();
    final offsetLabel = _fmtSyncOffset(_subSyncOffsetMs);
    final resetLabel = _subSyncOffsetMs == 0
        ? '0.0s (Sıfırla)'
        : '$offsetLabel (Sıfırla)';
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        const Icon(Icons.subtitles_rounded, size: 18, color: AuraColors.accentCyan),
        OutlinedButton(
          key: const ValueKey('player_sub_sync_minus_btn'),
          onPressed: () => _changeSubtitleSync(-500),
          child: const Text('-0.5s', style: TextStyle(fontSize: 12.5)),
        ),
        OutlinedButton(
          key: const ValueKey('player_sub_sync_reset_btn'),
          onPressed: () => _changeSubtitleSync(null),
          child: Text(resetLabel, style: const TextStyle(fontSize: 12.5)),
        ),
        OutlinedButton(
          key: const ValueKey('player_sub_sync_plus_btn'),
          onPressed: () => _changeSubtitleSync(500),
          child: const Text('+0.5s', style: TextStyle(fontSize: 12.5)),
        ),
        if (_autoSubAlternatives.length > 1)
          PopupMenuButton<int>(
            key: const ValueKey('player_sub_alternatives_btn'),
            tooltip: 'Diğer Türkçe Altyazılar',
            color: AuraColors.bgSurface,
            onOpened: () => _hideControlsTimer?.cancel(),
            onCanceled: _scheduleControlsAutoHide,
            onSelected: (i) {
              _scheduleControlsAutoHide();
              unawaited(_bindAutoSubtitleAlternative(i).catchError((_) {}));
            },
            itemBuilder: (ctx) => [
              for (var i = 0; i < _autoSubAlternatives.length; i++)
                PopupMenuItem<int>(
                  value: i,
                  child: Text(
                    '${i == _autoSubActiveIndex ? '✓ ' : ''}${_autoSubAlternatives[i].releaseName}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
            ],
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: Colors.white24),
              ),
              child: Text(
                'Türkçe (${_autoSubActiveIndex + 1}/${_autoSubAlternatives.length})',
                style: const TextStyle(fontSize: 12.5, color: Colors.white),
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _cycleAspectMode() async {
    final nextMode = _comfortPrefs.aspectMode.next();
    await _applyAndSaveComfortPrefs(
      _comfortPrefs.copyWith(aspectMode: nextMode),
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Ekran Oranı: ${nextMode.label}'),
          duration: const Duration(milliseconds: 1200),
        ),
      );
    }
    _showControlsTemporarily();
  }

  List<DownloadQualityOption>? get _activeQualityVariants {
    final epVariants = _currentEpisode?.qualityVariants;
    if (epVariants != null && epVariants.isNotEmpty) return epVariants;
    return _currentItem.qualityVariants;
  }

  Future<void> _openQualitySheet() async {
    _scrubController.cancelWithoutCommit();
    _hideControlsTimer?.cancel();
    _isModalSheetOpen = true;
    try {
      await showPlayerQualitySheet(
        context: context,
        player: _isExoActive ? null : _mpvPlayer,
        exoPlayer: _isExoActive ? _exoController : null,
        activeStreamUrl: _activeStreamUrl,
        qualityVariants: _activeQualityVariants,
        onSelectVariant: (variant, resumePos) async {
          _pendingSeekSeconds = resumePos.inSeconds;
          if (mounted) {
            setState(() => _activeSourceLabel = 'Ağ Akışı • ${variant.label}');
          }
          await _openSource(variant.url, isLocal: false);
        },
      );
    } finally {
      _isModalSheetOpen = false;
    }
    _scheduleControlsAutoHide();
  }

  Future<void> _openComfortSheet() async {
    _scrubController.cancelWithoutCommit();
    _hideControlsTimer?.cancel();
    _isModalSheetOpen = true;
    try {
      await showPlayerComfortSheet(
        context: context,
        controller: widget.controller,
        player: _isExoActive ? null : _mpvPlayer,
        exoPlayer: _isExoActive ? _exoController : null,
        currentItem: _currentItem,
        currentEpisode: _currentEpisode,
        isLive: _currentItem.kind == MediaKind.live,
        prefs: _comfortPrefs,
        playbackSpeed: _playbackSpeed,
        subtitleDelaySeconds: _subtitleDelaySeconds,
        secondarySubtitleTrackId: _secondarySubTrackId,
        onPrefsChanged: _applyAndSaveComfortPrefs,
        onSpeedChanged: (spd) async {
          await _activeSetRate(spd);
          if (mounted) setState(() => _playbackSpeed = spd);
        },
        onSubtitleDelayChanged: (delay) async {
          if (mounted) setState(() => _subtitleDelaySeconds = delay);
          if (_mpvPlayer != null) {
            await PlaybackWatchdog.applySubtitleDelay(_mpvPlayer!, delay);
          }
        },
        onSecondarySubtitleChanged: (trackId) async {
          if (mounted) setState(() => _secondarySubTrackId = trackId);
          if (_mpvPlayer != null) {
            await PlaybackWatchdog.applySecondarySubtitleTrack(
              _mpvPlayer!,
              trackId,
            );
          }
        },
      );
    } finally {
      _isModalSheetOpen = false;
    }
    _scheduleControlsAutoHide();
  }

  void _handleBackRequest() {
    if (_isPopping || !mounted) return;
    _isScrubbingBar = false;
    _barScrubPosition = null;
    _scrubController.cancelWithoutCommit();
    if (_isScreenLocked) {
      _revealLockedIconTemporarily();
      return;
    }
    if (_nextEpisodePromptVisible) {
      setState(() {
        _nextEpisodePromptVisible = false;
        _nextEpisodePromptDismissed = true;
      });
      return;
    }
    if (_channelDrawerOpen) {
      if (_channelSearchFocus.hasFocus) {
        _channelSearchFocus.unfocus();
      }
      setState(() => _channelDrawerOpen = false);
      return;
    }
    if (_isFullscreen) {
      _toggleFullscreen();
      return;
    }
    final route = ModalRoute.of(context);
    if (_isModalSheetOpen || (route != null && !route.isCurrent)) {
      return;
    }
    _isPopping = true;
    AuraPlayerScreen.markPlayerPoppedNow();
    _setAndroidKeepScreenOn(false, force: true);
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop();
    }
  }

  static int? _vodSeekDirectionForKey(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.mediaFastForward) {
      return 1;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.mediaRewind) {
      return -1;
    }
    return null;
  }

  bool get _canInterceptVodSeekKeys {
    if (_currentItem.kind == MediaKind.live) return false;
    if (_isScreenLocked ||
        _channelDrawerOpen ||
        _isModalSheetOpen ||
        _playbackExhaustedError != null) {
      return false;
    }
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    return true;
  }

  KeyEventResult _handleTimelineSliderKeyEvent(FocusNode node, KeyEvent event) {
    if (!_canInterceptVodSeekKeys) return KeyEventResult.ignored;
    final dir = _vodSeekDirectionForKey(event.logicalKey);
    if (dir == null) return KeyEventResult.ignored;
    return _dispatchVodSeekKeyEvent(event, dir);
  }

  KeyEventResult _dispatchVodSeekKeyEvent(KeyEvent event, int direction) {
    if (event is KeyDownEvent) {
      _showControlsTemporarily();
      if (_activeDuration > Duration.zero) {
        _scrubController.onKeyDown(direction);
      } else {
        _activeSeek(_activePosition + Duration(seconds: 10 * direction));
      }
      return KeyEventResult.handled;
    }
    if (event is KeyRepeatEvent) {
      if (_activeDuration > Duration.zero) {
        _scrubController.onKeyRepeat(direction);
      }
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) {
      if (_scrubController.hasPendingTarget) {
        _scrubController.onKeyUp();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;

    final focusCtx = FocusManager.instance.primaryFocus?.context;
    final primaryWidget = focusCtx?.widget;
    final insideEditable = primaryWidget is EditableText ||
        focusCtx?.findAncestorWidgetOfExactType<EditableText>() != null;
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    if (insideEditable || _channelSearchFocus.hasFocus || keyboardOpen) {
      if (event is KeyDownEvent &&
          !keyboardOpen &&
          _channelSearchFocus.hasFocus &&
          (key == LogicalKeyboardKey.escape ||
              key == LogicalKeyboardKey.goBack)) {
        _channelSearchFocus.unfocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    // Tekil Geri (Back / Escape) yönetimi: yalnızca KeyDown anında 1 kez işle,
    // KeyRepeat ve KeyUp olaylarını çift pop üretmemesi için tüket.
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.browserBack) {
      if (event is KeyDownEvent) {
        _handleBackRequest();
      }
      return KeyEventResult.handled;
    }

    if (_playbackExhaustedError != null) {
      return KeyEventResult.ignored;
    }

    if (_isScreenLocked) {
      if (_lockUnlockIconVisible &&
          (key == LogicalKeyboardKey.select ||
              key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter ||
              key == LogicalKeyboardKey.gameButtonA)) {
        return KeyEventResult.ignored;
      }
      if (event is KeyDownEvent) {
        _revealLockedIconTemporarily();
      }
      return KeyEventResult.handled;
    }

    // VOD D-Pad basılı tutarak toplu sarma (Hold-to-Seek) ve kısa -10/+10 sn atlama:
    // HUD açıkken odak başka bir kontrol butonunun üstündeyse Sol/Sağ okları D-Pad
    // odak gezintisine bırak, yalnızca medya sarma tuşlarını veya yüzey/zaman çizelgesi odağını yakala.
    final vodDir = _vodSeekDirectionForKey(key);
    if (vodDir != null && _canInterceptVodSeekKeys) {
      final isDedicatedMediaKey = key == LogicalKeyboardKey.mediaFastForward ||
          key == LogicalKeyboardKey.mediaRewind;
      final onSurfaceOrTimeline = !_controlsVisible ||
          _scrubController.hasPendingTarget ||
          _playerSurfaceFocus.hasPrimaryFocus ||
          _timelineSliderFocus.hasFocus ||
          FocusManager.instance.primaryFocus == null;
      if (isDedicatedMediaKey || onSurfaceOrTimeline) {
        return _dispatchVodSeekKeyEvent(event, vodDir);
      }
    }

    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    _showControlsTemporarily();

    if (key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.mediaPlayPause ||
        (!_channelDrawerOpen &&
            !_nextEpisodePromptVisible &&
            node.hasPrimaryFocus &&
            key == LogicalKeyboardKey.select)) {
      _activePlayOrPause();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyQ) {
      _openQualitySheet();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyA) {
      _cycleAspectMode();
      return KeyEventResult.handled;
    }
    if (_currentItem.kind == MediaKind.live) {
      if (key == LogicalKeyboardKey.keyC ||
          key == LogicalKeyboardKey.keyL ||
          key == LogicalKeyboardKey.contextMenu) {
        setState(() => _channelDrawerOpen = !_channelDrawerOpen);
        return KeyEventResult.handled;
      }
      if (!_channelDrawerOpen) {
        if (key == LogicalKeyboardKey.channelUp ||
            key == LogicalKeyboardKey.pageUp ||
            key == LogicalKeyboardKey.arrowUp) {
          _stepLiveChannel(1);
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.channelDown ||
            key == LogicalKeyboardKey.pageDown ||
            key == LogicalKeyboardKey.arrowDown) {
          _stepLiveChannel(-1);
          return KeyEventResult.handled;
        }
      }
    }
    if (key == LogicalKeyboardKey.keyF || key == LogicalKeyboardKey.f11) {
      _toggleFullscreen();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    _isPopping = true;
    _setAndroidKeepScreenOn(false, force: true);
    _scrubController.dispose();
    widget.controller.lanRemote.unregisterActivePlayer(_lanRemoteBridge);
    if (_traktStarted && !_traktStopped && _currentItem.kind != MediaKind.live) {
      _traktStopped = true;
      unawaited(
        widget.controller.trakt.scrobble(
          action: 'stop',
          item: _currentItem,
          episode: _currentEpisode,
          progressPercent: _currentProgressPercent(),
        ),
      );
    }
    if (_isFullscreen) {
      defaultExitNativeFullscreen().catchError((_) {});
    }
    widget.controller.lanRelay.stopHostingRelay();
    _persistCurrentProgress();
    _hideControlsTimer?.cancel();
    _lockIconHideTimer?.cancel();
    _progressSaveTimer?.cancel();
    _relayFollowTimer?.cancel();
    _blackScreenTimer?.cancel();
    _liveFormatSwapTimer?.cancel();
    _liveLagPollTimer?.cancel();
    _posSub?.cancel();
    _playingSub?.cancel();
    _bufferingSub?.cancel();
    _errSub?.cancel();
    _logSub?.cancel();
    _videoWidthSub?.cancel();
    _videoHeightSub?.cancel();
    _exoPosSub?.cancel();
    _exoPlayingSub?.cancel();
    _exoBufferingSub?.cancel();
    _exoBufferProtSub?.cancel();
    _exoLiveOffsetSub?.cancel();
    _exoErrSub?.cancel();
    _exoWidthSub?.cancel();
    _exoHeightSub?.cancel();
    _autoFailover.dispose();
    _mpvAdaptiveBuffer.dispose();
    _watchdog.dispose();
    _playerSurfaceFocus.dispose();
    _timelineSliderFocus.dispose();
    _channelSearchFocus.dispose();
    _channelSearchCtrl.dispose();
    final tempSub = widget.initialTempSubtitlePath;
    final ctrl = widget.controller;
    final playerToDispose = _mpvPlayer;
    final exoToDispose = _exoController;
    final autoSubFiles = _autoSubTempFiles.toList();
    _mpvPlayer = null;
    _videoController = null;
    _exoController = null;
    super.dispose();
    // Windows dosya kilidi (PathAccessException) ve Android ExoPlayer Surface sızıntısı önlemi
    unawaited(() async {
      try {
        await exoToDispose?.disposeController();
      } catch (_) {}
      try {
        await playerToDispose?.dispose();
      } catch (_) {}
      for (final p in autoSubFiles) {
        try {
          final f = File(p);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
      if (tempSub != null && tempSub.isNotEmpty) {
        try {
          final f = File(tempSub);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
      await ctrl.cleanupPendingWatchedDownloads();
    }());
  }

  Widget _buildActiveVideoSurface() {
    if (_isExoActive && _exoController != null) {
      return ListenableBuilder(
        listenable: _exoController!,
        builder: (context, _) {
          final texId = _exoController!.textureId;
          if (texId == null) {
            return const ColoredBox(color: Colors.black);
          }
          final vw = (_videoWidth ?? _exoController!.width ?? 1920).toDouble();
          final vh =
              (_videoHeight ?? _exoController!.height ?? 1080).toDouble();
          final safeW = vw > 0 ? vw : 1920.0;
          final safeH = vh > 0 ? vh : 1080.0;
          final cueText = _exoController!.activeCueText;
          final subCfg = _comfortPrefs.toSubtitleViewConfiguration();

          final Widget fittedVideo =
              _comfortPrefs.aspectMode == VideoAspectMode.ratio16x9
                  ? AspectRatio(
                      aspectRatio: 16 / 9,
                      child: Texture(textureId: texId),
                    )
                  : SizedBox.expand(
                      child: FittedBox(
                        fit: _comfortPrefs.aspectMode.boxFit,
                        clipBehavior: Clip.hardEdge,
                        child: SizedBox(
                          width: safeW,
                          height: safeH,
                          child: Texture(textureId: texId),
                        ),
                      ),
                    );

          return Stack(
            fit: StackFit.expand,
            children: [
              Center(child: fittedVideo),
              if (cueText.isNotEmpty)
                IgnorePointer(
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: _comfortPrefs.subtitleViewPadding(),
                      child: Text(
                        cueText,
                        textAlign: TextAlign.center,
                        style: subCfg.style,
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      );
    }

    if (_videoController == null) {
      return const ColoredBox(color: Colors.black);
    }

    final videoWidget = Video(
      key: _videoKey,
      controller: _videoController!,
      controls: NoVideoControls,
      fit: _comfortPrefs.aspectMode.boxFit,
      subtitleViewConfiguration: _comfortPrefs.toSubtitleViewConfiguration(),
    );
    return Center(
      child: _comfortPrefs.aspectMode == VideoAspectMode.ratio16x9
          ? AspectRatio(aspectRatio: 16 / 9, child: videoWidget)
          : videoWidget,
    );
  }

  @override
  Widget build(BuildContext context) {
    final titleText = _currentEpisode != null
        ? '${_currentItem.title} • S${_currentEpisode!.seasonNumber}B${_currentEpisode!.episodeNumber} - ${_currentEpisode!.title}'
        : _currentItem.title;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _isPopping = true;
          return;
        }
        _handleBackRequest();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          focusNode: _playerSurfaceFocus,
          autofocus: true,
          onKeyEvent: _handleKeyEvent,
          child: MouseRegion(
          onHover: (_) {
            if (!_isScreenLocked) _showControlsTemporarily();
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onDoubleTap: () {
              if (_isScrubbingBar) return;
              if (_isScreenLocked) {
                _revealLockedIconTemporarily();
                return;
              }
              _toggleFullscreen();
            },
            onTap: () {
              if (_isScrubbingBar) return;
              if (_isScreenLocked) {
                _revealLockedIconTemporarily();
                return;
              }
              setState(() => _controlsVisible = !_controlsVisible);
              if (_controlsVisible) _scheduleControlsAutoHide();
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                _buildActiveVideoSurface(),
                ListenableBuilder(
                  listenable: _watchdog,
                  builder: (context, _) {
                    if (!_watchdog.isReconnecting || _isScreenLocked) {
                      return const SizedBox.shrink();
                    }
                    return ReconnectingStatusBadge(
                      message:
                          _watchdog.statusMessage ?? 'Yeniden bağlanıyor...',
                    );
                  },
                ),
                if (_controlsVisible && !_isScreenLocked)
                  _buildOverlayHud(titleText),
                ListenableBuilder(
                  listenable: _autoFailover,
                  builder: (context, _) {
                    final pending = _autoFailover.pendingAlternative;
                    if (pending == null ||
                        !_autoFailover.isCountdownActive ||
                        _isScreenLocked ||
                        _playbackExhaustedError != null ||
                        _currentItem.kind != MediaKind.live) {
                      return const SizedBox.shrink();
                    }
                    return LiveAutoFailoverBanner(
                      alternative: pending,
                      remainingSeconds: _autoFailover.countdownRemaining,
                      onCancel: _autoFailover.cancelByUser,
                    );
                  },
                ),
                if (_isScreenLocked &&
                    _lockUnlockIconVisible &&
                    _playbackExhaustedError == null)
                  ScreenUnlockCornerButton(onUnlock: _unlockScreen),
                if (_playbackExhaustedError != null)
                  _buildPlaybackErrorOverlay(_playbackExhaustedError!),
                if (!_isScreenLocked &&
                    _nextEpisodePromptVisible &&
                    _nextEpisode != null &&
                    _currentItem.kind != MediaKind.live)
                  NextEpisodeCountdownOverlay(
                    nextEpisode: _nextEpisode!,
                    onPlayNext: _playNextEpisode,
                    onCancel: () {
                      setState(() {
                        _nextEpisodePromptVisible = false;
                        _nextEpisodePromptDismissed = true;
                      });
                    },
                  ),
                if (!_isScreenLocked &&
                    _channelDrawerOpen &&
                    _currentItem.kind == MediaKind.live)
                  _buildLiveChannelDrawer(),
              ],
            ),
          ),
        ),
      ),
    ),
    );
  }

  Widget _buildPlaybackErrorOverlay(String detail) {
    final alternateFormatUrl =
        (_currentItem.kind == MediaKind.live && _joinedRelay == null)
            ? PlaybackWatchdog.buildAlternateLiveFormatUrl(_activeStreamUrl)
            : null;
    final alternateLabel = alternateFormatUrl != null
        ? (alternateFormatUrl.toLowerCase().contains('.m3u8')
            ? '.m3u8 (HLS) ile Dene'
            : '.ts (MPEG-TS) ile Dene')
        : null;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Card(
          color: AuraColors.bgSurface.withValues(alpha: 0.96),
          margin: const EdgeInsets.all(20),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      color: AuraColors.danger,
                      size: 26,
                    ),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Yayın Açılamadı',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  'Detay: $detail',
                  style: const TextStyle(
                    fontSize: 13,
                    color: AuraColors.textSecondary,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      autofocus: true,
                      onPressed: () {
                        final targetUrl = _currentItem.directStreamUrl ??
                            widget.streamUrl;
                        _startPlayback(targetUrl);
                      },
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('Tekrar Dene'),
                    ),
                    if (alternateFormatUrl != null && alternateLabel != null)
                      FilledButton.tonalIcon(
                        onPressed: () {
                          final chosenFormat =
                              PlaybackWatchdog.inferLiveStreamFormat(
                                    alternateFormatUrl,
                                  ) ??
                                  (alternateFormatUrl
                                          .toLowerCase()
                                          .contains('.m3u8')
                                      ? LiveStreamFormat.m3u8
                                      : LiveStreamFormat.ts);
                          _selectManualLiveFormat(
                            chosenFormat,
                            explicitUrl: alternateFormatUrl,
                          );
                        },
                        icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                        label: Text(alternateLabel),
                      ),
                    if (_isAndroidPlatform)
                      FilledButton.tonalIcon(
                        onPressed: () {
                          final altEngine = _isExoActive
                              ? AndroidPlayerEngine.libmpv
                              : AndroidPlayerEngine.exoPlayer;
                          _applyAndSaveComfortPrefs(
                            _comfortPrefs.copyWith(
                              androidPlayerEngine: altEngine,
                            ),
                          );
                        },
                        icon: const Icon(
                          Icons.video_settings_rounded,
                          size: 18,
                        ),
                        label: Text(
                          _isExoActive
                              ? 'libmpv (Yedek) ile Dene'
                              : 'ExoPlayer ile Dene',
                        ),
                      ),
                    if (!_isExoActive &&
                        _effectiveDecoderMode != VideoDecoderMode.software)
                      FilledButton.tonalIcon(
                        onPressed: () => _applyAndSaveComfortPrefs(
                          _comfortPrefs.copyWith(
                            decoderMode: VideoDecoderMode.software,
                          ),
                        ),
                        icon: const Icon(Icons.memory_rounded, size: 18),
                        label: const Text('Yazılım (SW) Çözücü ile Dene'),
                      ),
                    OutlinedButton.icon(
                      onPressed: _handleBackRequest,
                      icon: const Icon(Icons.arrow_back_rounded, size: 18),
                      label: const Text('Geri Dön'),
                    ),
                  ],
                ),
                if (_currentItem.kind == MediaKind.live &&
                    _liveChannelAlternatives.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  const Text(
                    'Aynı Kanalın Alternatif / Yedek Kaliteleri:',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: AuraColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: _liveChannelAlternatives.take(4).map((alt) {
                      return ActionChip(
                        avatar: const Icon(
                          Icons.layers_rounded,
                          size: 15,
                          color: AuraColors.accentCyan,
                        ),
                        label: Text('${alt.qualityBadge} • ${alt.item.title}'),
                        onPressed: () => _switchLiveChannel(alt.item),
                      );
                    }).toList(),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildOverlayHud(String titleText) {
    final isLive = _currentItem.kind == MediaKind.live;
    final isNarrow = MediaQuery.sizeOf(context).width < 620;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.black.withValues(alpha: 0.78),
            Colors.transparent,
            Colors.transparent,
            Colors.black.withValues(alpha: 0.85),
          ],
          stops: const [0.0, 0.22, 0.72, 1.0],
        ),
      ),
      child: SafeArea(
        child: Column(
          children: [
            // Üst Bar
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: isNarrow ? 8 : 16,
                vertical: isNarrow ? 6 : 10,
              ),
              child: Row(
                children: [
                  IconButton(
                    icon: Icon(
                      Icons.arrow_back_rounded,
                      size: isNarrow ? 24 : 28,
                    ),
                    onPressed: _handleBackRequest,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          titleText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: isNarrow ? 14.5 : 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (_activeSourceLabel != null)
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                _activeSourceLabel!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: AuraColors.accentCyan,
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: AuraColors.accentCyan
                                        .withValues(alpha: 0.45),
                                  ),
                                ),
                                child: Text(
                                  _buildStreamTechBadgeText(),
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                              if (_isBufferProtectionActive)
                                const BufferProtectionBadge(),
                            ],
                          ),
                      ],
                    ),
                  ),
                  if (isLive) ...[
                    ListenableBuilder(
                      listenable: widget.controller.lanRelay,
                      builder: (context, _) {
                        final hosting =
                            widget.controller.lanRelay.isHostingRelay;
                        final viewers =
                            widget.controller.lanRelay.connectedRemoteViewers;
                        if (_joinedRelay != null) {
                          return const SizedBox.shrink();
                        }
                        if (isNarrow) {
                          return IconButton(
                            tooltip: hosting
                                ? 'Ortak Yayın Açık (+$viewers)'
                                : 'Ortak Yayın Paylaş',
                            onPressed: _toggleLiveRelaySharing,
                            icon: Icon(
                              hosting
                                  ? Icons.cast_connected_rounded
                                  : Icons.cast_rounded,
                              color: hosting ? AuraColors.success : null,
                            ),
                          );
                        }
                        return Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: OutlinedButton.icon(
                            onPressed: _toggleLiveRelaySharing,
                            icon: Icon(
                              hosting
                                  ? Icons.cast_connected_rounded
                                  : Icons.cast_rounded,
                              size: 18,
                              color: hosting ? AuraColors.success : null,
                            ),
                            label: Text(
                              hosting
                                  ? (viewers > 0
                                      ? 'Ortak Yayın (+$viewers Ekran)'
                                      : 'Ortak Yayın Açık')
                                  : 'Ortak Yayın Paylaş',
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ),
                        );
                      },
                    ),
                    if (isNarrow)
                      IconButton(
                        tooltip: 'Kanallar',
                        onPressed: () {
                          setState(
                            () => _channelDrawerOpen = !_channelDrawerOpen,
                          );
                        },
                        icon: const Icon(Icons.format_list_bulleted_rounded),
                      )
                    else
                      FilledButton.tonalIcon(
                        onPressed: () {
                          setState(
                            () => _channelDrawerOpen = !_channelDrawerOpen,
                          );
                        },
                        icon: const Icon(Icons.format_list_bulleted_rounded),
                        label: const Text('Kanallar'),
                      ),
                  ],
                  if (_nextEpisode != null)
                    isNarrow
                        ? IconButton(
                            tooltip: 'Sonraki Bölüm',
                            onPressed: _playNextEpisode,
                            icon: const Icon(Icons.skip_next_rounded),
                          )
                        : FilledButton.tonalIcon(
                            onPressed: _playNextEpisode,
                            icon: const Icon(Icons.skip_next_rounded),
                            label: const Text('Sonraki Bölüm'),
                          ),
                  const SizedBox(width: 2),
                  IconButton(
                    visualDensity:
                        isNarrow ? VisualDensity.compact : VisualDensity.standard,
                    tooltip: 'TV / PC\'ye Gönder',
                    onPressed: () async {
                      _scrubController.cancelWithoutCommit();
                      final outboundUrl =
                          _activeStreamUrl.isNotEmpty &&
                                  !_activeStreamUrl.startsWith('http://127.0.0.1')
                              ? _activeStreamUrl
                              : (_currentItem.directStreamUrl ??
                                  widget.streamUrl);
                      _isModalSheetOpen = true;
                      try {
                        await showCastToDeviceDialog(
                          context: context,
                          controller: widget.controller,
                          item: _currentItem,
                          streamUrl: outboundUrl,
                          episode: _currentEpisode,
                          startPositionSeconds: _activePosition.inSeconds,
                          onStopLocalPlayback: () async {
                            await _activeStop();
                            if (mounted) _handleBackRequest();
                          },
                        );
                      } finally {
                        _isModalSheetOpen = false;
                      }
                    },
                    icon: Icon(
                      Icons.cast_rounded,
                      size: isNarrow ? 21 : 24,
                    ),
                  ),
                  IconButton(
                    visualDensity:
                        isNarrow ? VisualDensity.compact : VisualDensity.standard,
                    tooltip: 'Kalite Seç (Q)',
                    onPressed: _openQualitySheet,
                    icon: Icon(
                      Icons.high_quality_rounded,
                      size: isNarrow ? 22 : 25,
                    ),
                  ),
                  IconButton(
                    visualDensity:
                        isNarrow ? VisualDensity.compact : VisualDensity.standard,
                    tooltip: 'Ses, Altyazı ve Konfor Ayarları',
                    onPressed: _openComfortSheet,
                    icon: Icon(
                      Icons.tune_rounded,
                      size: isNarrow ? 23 : 26,
                    ),
                  ),
                ],
              ),
            ),
            // Merkez Oynatıcı Kontrol Grubu (Büyük yarı saydam dairesel butonlar)
            Expanded(
              child: Center(
                child: _playbackExhaustedError == null
                    ? PlayerCenterControlCluster(
                        isLive: isLive,
                        playingStream: _activePlayingStream,
                        initialPlaying: _activeIsPlaying,
                        onPlayPause: () {
                          _activePlayOrPause();
                          _showControlsTemporarily();
                        },
                        onSecondaryLeft: () {
                          if (isLive) {
                            _stepLiveChannel(-1);
                          } else {
                            _activeSeek(
                              _activePosition - const Duration(seconds: 10),
                            );
                            _showControlsTemporarily();
                          }
                        },
                        onSecondaryRight: () {
                          if (isLive) {
                            _stepLiveChannel(1);
                          } else {
                            _activeSeek(
                              _activePosition + const Duration(seconds: 10),
                            );
                            _showControlsTemporarily();
                          }
                        },
                      )
                    : const SizedBox.shrink(),
              ),
            ),
            // Canlı TV EPG Kartı
            if (isLive && _liveEpg.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    decoration: BoxDecoration(
                      color: AuraColors.bgSurface.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      'Şu An Yayında: ${_liveEpg.first.title}',
                      style: const TextStyle(
                        fontSize: 13,
                        color: AuraColors.textPrimary,
                      ),
                    ),
                  ),
                ),
              ),
            // Sade Alt Oynatıcı Kontrolleri
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!isLive)
                    StreamBuilder<Duration>(
                      stream: _activePositionStream,
                      builder: (context, snapshot) {
                        final rawPos = _optimisticSeekPosition ??
                            snapshot.data ??
                            _activePosition;
                        final isDpadScrubbing = _scrubController.isScrubbing &&
                            _scrubController.targetPosition != null;
                        final isBarScrubbing =
                            _isScrubbingBar && _barScrubPosition != null;
                        final isAnyScrubbing =
                            isBarScrubbing || isDpadScrubbing;
                        final effectivePos = isBarScrubbing
                            ? _barScrubPosition!
                            : (isDpadScrubbing
                                ? _scrubController.targetPosition!
                                : rawPos);
                        final dur = _activeDuration;
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (isDpadScrubbing &&
                                !isBarScrubbing &&
                                _scrubController.originPosition != null)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: Container(
                                  key: const ValueKey(
                                    'player_scrub_preview_badge',
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 7,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.84),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: AuraColors.accentCyan
                                          .withValues(alpha: 0.78),
                                      width: 1.4,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        effectivePos >=
                                                _scrubController.originPosition!
                                            ? Icons.fast_forward_rounded
                                            : Icons.fast_rewind_rounded,
                                        size: 18,
                                        color: AuraColors.accentCyan,
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        VodHoldScrubController
                                            .formatScrubPreviewBadge(
                                          effectivePos,
                                          _scrubController.originPosition!,
                                        ),
                                        style: const TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w800,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            Row(
                              children: [
                                Text(
                                  _fmtDuration(effectivePos),
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: isAnyScrubbing
                                        ? FontWeight.w800
                                        : FontWeight.w400,
                                    color: isAnyScrubbing
                                        ? AuraColors.accentCyan
                                        : Colors.white,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: AuraPrecisionSeekBar(
                                    key: const ValueKey(
                                      'aura_precision_seek_bar',
                                    ),
                                    focusNode: _timelineSliderFocus,
                                    currentPosition: rawPos,
                                    duration: dur,
                                    externalPreviewPosition: isDpadScrubbing
                                        ? _scrubController.targetPosition
                                        : null,
                                    onScrubStart: () {
                                      _hideControlsTimer?.cancel();
                                      if (!_isScrubbingBar) {
                                        setState(() {
                                          _isScrubbingBar = true;
                                          _controlsVisible = true;
                                        });
                                      }
                                    },
                                    onScrubUpdate: (previewPos) {
                                      _hideControlsTimer?.cancel();
                                      setState(() {
                                        _isScrubbingBar = true;
                                        _barScrubPosition = previewPos;
                                        _controlsVisible = true;
                                      });
                                    },
                                    onScrubCommit: (targetPos) {
                                      setState(() {
                                        _isScrubbingBar = false;
                                        _barScrubPosition = null;
                                        _optimisticSeekPosition = targetPos;
                                      });
                                      _activeSeek(targetPos);
                                      _scheduleControlsAutoHide();
                                    },
                                    onScrubCancel: () {
                                      if (_isScrubbingBar ||
                                          _barScrubPosition != null) {
                                        setState(() {
                                          _isScrubbingBar = false;
                                          _barScrubPosition = null;
                                        });
                                      }
                                      _scheduleControlsAutoHide();
                                    },
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Text(
                                  _fmtDuration(dur),
                                  style: const TextStyle(fontSize: 12.5),
                                ),
                              ],
                            ),
                          ],
                        );
                      },
                    ),
                  Row(
                    children: [
                    if (isLive)
                        Expanded(
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (_shouldShowJumpToLiveEdge)
                                FilledButton.tonalIcon(
                                  key: const ValueKey(
                                    'player_jump_to_live_btn',
                                  ),
                                  style: FilledButton.styleFrom(
                                    backgroundColor: AuraColors.danger
                                        .withValues(alpha: 0.28),
                                    side: BorderSide(
                                      color: AuraColors.danger
                                          .withValues(alpha: 0.90),
                                      width: 1.3,
                                    ),
                                  ),
                                  onPressed: _jumpToLiveEdge,
                                  icon: const Icon(
                                    Icons.bolt_rounded,
                                    size: 17,
                                    color: Colors.white,
                                  ),
                                  label: const Text(
                                    'Canlıya Atla',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w800,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              OutlinedButton.icon(
                                onPressed: () {
                                  setState(
                                    () =>
                                        _channelDrawerOpen = !_channelDrawerOpen,
                                  );
                                },
                                icon: const Icon(
                                  Icons.format_list_bulleted_rounded,
                                  size: 17,
                                ),
                                label: const Text(
                                  'Kanal Listesi',
                                  style: TextStyle(fontSize: 12.5),
                                ),
                              ),
                              if (_joinedRelay == null)
                                OutlinedButton.icon(
                                  onPressed: () {
                                    final nextFmt =
                                        _currentOpenedLiveFormat ==
                                                LiveStreamFormat.ts
                                            ? LiveStreamFormat.m3u8
                                            : LiveStreamFormat.ts;
                                    _selectManualLiveFormat(nextFmt);
                                  },
                                  icon: const Icon(
                                    Icons.swap_horiz_rounded,
                                    size: 17,
                                  ),
                                  label: Text(
                                    'Format: ${_currentOpenedLiveFormat.shortLabel}',
                                    style: const TextStyle(fontSize: 12.5),
                                  ),
                                ),
                              if (_liveChannelAlternatives.isNotEmpty)
                                ChannelAlternativesMenuButton(
                                  alternatives: _liveChannelAlternatives,
                                  onSelectAlternative: _switchLiveChannel,
                                ),
                            ],
                          ),
                        )
                      else
                        Expanded(child: _buildAutoSubtitleControls()),
                      StreamBuilder<double>(
                        stream: _activeVolumeStream,
                        builder: (context, snap) {
                          final vol = snap.data ?? _activeVolume;
                          return Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                tooltip: vol <= 0.5 ? 'Sesi Aç' : 'Sessize Al',
                                icon: Icon(
                                  vol <= 0.5
                                      ? Icons.volume_off_rounded
                                      : Icons.volume_up_rounded,
                                  size: 22,
                                ),
                                onPressed: () {
                                  _activeSetVolume(vol > 0 ? 0.0 : 100.0);
                                },
                              ),
                              if (!isNarrow)
                                SizedBox(
                                  width: 92,
                                  child: Slider(
                                    value: vol.clamp(0.0, 100.0),
                                    max: 100.0,
                                    onChanged: _activeSetVolume,
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                      IconButton(
                        key: const ValueKey('player_aspect_icon_btn'),
                        visualDensity: VisualDensity.compact,
                        tooltip:
                            'Ekran Oranı: ${_comfortPrefs.aspectMode.label} (A)',
                        onPressed: _cycleAspectMode,
                        icon: const Icon(Icons.aspect_ratio_rounded, size: 22),
                      ),
                      IconButton(
                        key: const ValueKey('player_screen_lock_btn'),
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Ekranı Kilitle',
                        onPressed: _engageScreenLock,
                        icon: const Icon(Icons.lock_outline_rounded, size: 22),
                      ),
                      IconButton(
                        key: const ValueKey('player_fullscreen_icon_btn'),
                        visualDensity: VisualDensity.compact,
                        tooltip: _isFullscreen
                            ? 'Tam Ekrandan Çık (Esc / F)'
                            : 'Tam Ekran (F / Çift Tık)',
                        onPressed: _toggleFullscreen,
                        icon: Icon(
                          _isFullscreen
                              ? Icons.fullscreen_exit_rounded
                              : Icons.fullscreen_rounded,
                          size: 24,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLiveChannelDrawer() {
    final folders = widget.controller.languageFilteredLiveCategories;
    final baseChannels = _activeZappingList;
    final q = _channelSearchQuery.trim().toLowerCase();
    final filtered = q.isEmpty
        ? baseChannels
        : baseChannels
            .where(
              (c) =>
                  c.title.toLowerCase().contains(q) ||
                  c.categoryName.toLowerCase().contains(q),
            )
            .toList();

    return LiveQuickZapDrawer(
      folders: folders,
      filteredChannels: filtered,
      currentChannelId: _currentItem.id,
      selectedCategoryId: _drawerCategoryId,
      searchController: _channelSearchCtrl,
      searchFocusNode: _channelSearchFocus,
      searchQuery: _channelSearchQuery,
      onCategoryChanged: (val) => setState(() => _drawerCategoryId = val),
      onSearchChanged: (v) => setState(() => _channelSearchQuery = v),
      onClearSearch: () {
        _channelSearchCtrl.clear();
        setState(() => _channelSearchQuery = '');
      },
      onSelectChannel: _switchLiveChannel,
      onClose: () => setState(() => _channelDrawerOpen = false),
    );
  }

  static String _fmtDuration(Duration d) {
    final total = d.inSeconds;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    if (h > 0) {
      return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
}

/// Google TV / Android TV kumandası ve klavye ile VOD içeriklerde D-Pad basılı
/// tutarak kademeli hızlanan toplu sarma (Hold-to-Seek Scrubbing) yöneticisi.
///
/// - Kısa tek basışta (`KeyDown` -> `KeyUp`) mevcut -10 / +10 sn atlamayı uygular.
/// - Basılı tutmada (`KeyRepeatEvent`) oynatıcıya ara `seekTo` yollamaz; yalnızca
///   hedef konumu kademeli hızlandırarak (`10s` -> `30s` -> `60s`) günceller ve
///   tuş bırakıldığında (`KeyUpEvent` veya 350 ms hareketsizlikte) tek 1 kez
///   `onCommitSeek` çağırır.
class VodHoldScrubController {
  final Duration Function() getCurrentPosition;
  final Duration Function() getDuration;
  final ValueChanged<Duration> onCommitSeek;
  final VoidCallback onStateChanged;
  final DateTime Function() clock;
  final Duration releaseTimeout;

  Duration? _originPosition;
  Duration? _targetPosition;
  DateTime? _keyDownAt;
  bool _sawRepeat = false;
  Timer? _releaseTimer;

  VodHoldScrubController({
    required this.getCurrentPosition,
    required this.getDuration,
    required this.onCommitSeek,
    required this.onStateChanged,
    DateTime Function()? clock,
    this.releaseTimeout = const Duration(milliseconds: 350),
  }) : clock = clock ?? DateTime.now;

  bool get isScrubbing => _sawRepeat && _targetPosition != null;
  bool get hasPendingTarget => _targetPosition != null;
  Duration? get originPosition => _originPosition;
  Duration? get targetPosition => _targetPosition;

  static Duration stepForHoldElapsed(Duration elapsed) {
    if (elapsed >= const Duration(milliseconds: 3500)) {
      return const Duration(seconds: 60);
    }
    if (elapsed >= const Duration(milliseconds: 1500)) {
      return const Duration(seconds: 30);
    }
    return const Duration(seconds: 10);
  }

  static Duration clampPosition(Duration target, Duration duration) {
    if (target.isNegative) return Duration.zero;
    if (duration > Duration.zero && target > duration) return duration;
    return target;
  }

  static String formatScrubPreviewBadge(Duration target, Duration origin) {
    final targetSec = target.inSeconds < 0 ? 0 : target.inSeconds;
    final th = (targetSec ~/ 3600).toString().padLeft(2, '0');
    final tm = ((targetSec % 3600) ~/ 60).toString().padLeft(2, '0');
    final ts = (targetSec % 60).toString().padLeft(2, '0');

    final diffSec = targetSec - origin.inSeconds;
    final sign = diffSec >= 0 ? '+' : '-';
    final absDiff = diffSec.abs();
    final dh = absDiff ~/ 3600;
    final dm = ((absDiff % 3600) ~/ 60).toString().padLeft(2, '0');
    final ds = (absDiff % 60).toString().padLeft(2, '0');
    final deltaStr = dh > 0
        ? '$sign${dh.toString().padLeft(2, '0')}:$dm:$ds'
        : '$sign$dm:$ds';

    return '$th:$tm:$ts ($deltaStr)';
  }

  void onKeyDown(int direction) {
    final dur = getDuration();
    if (dur <= Duration.zero) return;
    if (_targetPosition != null) {
      onKeyRepeat(direction);
      return;
    }
    final origin = clampPosition(getCurrentPosition(), dur);
    _originPosition = origin;
    _keyDownAt = clock();
    _sawRepeat = false;
    _targetPosition = clampPosition(
      origin + Duration(seconds: 10 * direction),
      dur,
    );
    _armReleaseTimer();
  }

  void onKeyRepeat(int direction) {
    final dur = getDuration();
    if (dur <= Duration.zero) return;
    final now = clock();
    if (_originPosition == null) {
      _originPosition = clampPosition(getCurrentPosition(), dur);
      _keyDownAt = now;
      _targetPosition = _originPosition;
    }
    _sawRepeat = true;
    final elapsed = now.difference(_keyDownAt ?? now);
    final step = stepForHoldElapsed(elapsed);
    _targetPosition = clampPosition(
      (_targetPosition ?? _originPosition!) +
          Duration(seconds: step.inSeconds * direction),
      dur,
    );
    _armReleaseTimer();
    onStateChanged();
  }

  void onKeyUp() {
    commitNow();
  }

  void commitNow() {
    _releaseTimer?.cancel();
    _releaseTimer = null;
    final target = _targetPosition;
    final wasScrubbing = _sawRepeat;
    _originPosition = null;
    _targetPosition = null;
    _keyDownAt = null;
    _sawRepeat = false;
    if (target != null) {
      onCommitSeek(target);
    }
    if (wasScrubbing) {
      onStateChanged();
    }
  }

  void cancelWithoutCommit() {
    _releaseTimer?.cancel();
    _releaseTimer = null;
    final wasScrubbing = _sawRepeat;
    _originPosition = null;
    _targetPosition = null;
    _keyDownAt = null;
    _sawRepeat = false;
    if (wasScrubbing) {
      onStateChanged();
    }
  }

  void _armReleaseTimer() {
    _releaseTimer?.cancel();
    _releaseTimer = Timer(releaseTimeout, commitNow);
  }

  void dispose() {
    _releaseTimer?.cancel();
    _releaseTimer = null;
  }
}

/// Mobil (dokunmatik), masaüstü (fare) ve Google TV (D-Pad odak) uyumlu,
/// yalnızca kendi yerel ray genişliğini (`trackWidth` / `localPosition.dx`) baz
/// alan hassas VOD ilerleme çubuğu.
///
/// - Süre metinleri, kenar boşlukları ve yatay `SafeArea` çentik payı bu bileşenin
///   dışındadır; `ratio = (localDx / trackWidth).clamp(0.0, 1.0)` her zaman %100
///   yerel ray koordinatıyla hesaplanır.
/// - Sürükleme boyunca ara `seekTo` yollamaz; yalnızca önizleme konumunu ve
///   parmağın üstündeki hedef + fark balonunu (`00:42:15 • +01:20`) günceller.
/// - Parmağı çubuktan dikey yukarı uzaklaştırarak sürüklerken ince ayar
///   (fine-scrubbing: `0.5x` -> `0.25x` -> `0.10x`) uygular.
/// - Parmak bırakıldığında (`onHorizontalDragEnd` / `onHorizontalDragCancel` /
///   `onTapUp`) tek seferde `onScrubCommit` çağrılır.
class AuraPrecisionSeekBar extends StatefulWidget {
  final FocusNode? focusNode;
  final Duration currentPosition;
  final Duration duration;
  final Duration? externalPreviewPosition;
  final VoidCallback onScrubStart;
  final ValueChanged<Duration> onScrubUpdate;
  final ValueChanged<Duration> onScrubCommit;
  final VoidCallback onScrubCancel;

  const AuraPrecisionSeekBar({
    super.key,
    this.focusNode,
    required this.currentPosition,
    required this.duration,
    this.externalPreviewPosition,
    required this.onScrubStart,
    required this.onScrubUpdate,
    required this.onScrubCommit,
    required this.onScrubCancel,
  });

  /// Rayın kendi yerel koordinatından (`localDx` / `trackWidth`) [0.0, 1.0] oranı hesaplar.
  static double computeLocalRatio({
    required double localDx,
    required double trackWidth,
  }) {
    if (trackWidth <= 0) return 0.0;
    return (localDx / trackWidth).clamp(0.0, 1.0);
  }

  /// Parmak çubuktan dikey olarak yukarı uzaklaştıkça (`localDy < 0`) sarma hızını düşürür.
  static double fineScrubMultiplierForDy(double localDy) {
    if (localDy <= -160.0) return 0.10;
    if (localDy <= -90.0) return 0.25;
    if (localDy < -24.0) return 0.50;
    return 1.0;
  }

  /// Sürükleme önizleme balonu metnini biçimler (ör. `00:42:15 • +01:20`).
  static String formatScrubBubble(Duration target, Duration origin) {
    final targetSec = target.inSeconds < 0 ? 0 : target.inSeconds;
    final th = (targetSec ~/ 3600).toString().padLeft(2, '0');
    final tm = ((targetSec % 3600) ~/ 60).toString().padLeft(2, '0');
    final ts = (targetSec % 60).toString().padLeft(2, '0');

    final diffSec = targetSec - origin.inSeconds;
    final sign = diffSec >= 0 ? '+' : '-';
    final absDiff = diffSec.abs();
    final dh = absDiff ~/ 3600;
    final dm = ((absDiff % 3600) ~/ 60).toString().padLeft(2, '0');
    final ds = (absDiff % 60).toString().padLeft(2, '0');
    final deltaStr = dh > 0
        ? '$sign${dh.toString().padLeft(2, '0')}:$dm:$ds'
        : '$sign$dm:$ds';

    return '$th:$tm:$ts • $deltaStr';
  }

  @override
  State<AuraPrecisionSeekBar> createState() => _AuraPrecisionSeekBarState();
}

class _AuraPrecisionSeekBarState extends State<AuraPrecisionSeekBar> {
  bool _isDragging = false;
  bool _isTapDown = false;
  bool _usedFineScrubInDrag = false;
  bool _focused = false;
  double _scrubRatio = 0.0;
  double _lastLocalDx = 0.0;
  double _fineMultiplier = 1.0;
  Duration _gestureOriginPosition = Duration.zero;

  Duration _positionForRatio(double ratio) {
    final totalMs = widget.duration.inMilliseconds;
    if (totalMs <= 0) return Duration.zero;
    return Duration(milliseconds: (totalMs * ratio.clamp(0.0, 1.0)).round());
  }

  void _handleTapDown(TapDownDetails details, double trackWidth) {
    if (widget.duration <= Duration.zero || trackWidth <= 0) return;
    _isTapDown = true;
    _gestureOriginPosition = widget.currentPosition;
    _scrubRatio = AuraPrecisionSeekBar.computeLocalRatio(
      localDx: details.localPosition.dx,
      trackWidth: trackWidth,
    );
    widget.onScrubStart();
    widget.onScrubUpdate(_positionForRatio(_scrubRatio));
    setState(() {});
  }

  void _handleTapUp(TapUpDetails details, double trackWidth) {
    if (widget.duration <= Duration.zero || trackWidth <= 0) return;
    _isTapDown = false;
    _scrubRatio = AuraPrecisionSeekBar.computeLocalRatio(
      localDx: details.localPosition.dx,
      trackWidth: trackWidth,
    );
    final target = _positionForRatio(_scrubRatio);
    setState(() {});
    widget.onScrubCommit(target);
  }

  void _handleTapCancel() {
    _isTapDown = false;
    if (!_isDragging) {
      setState(() {});
      widget.onScrubCancel();
    }
  }

  void _handleDragStart(DragStartDetails details, double trackWidth) {
    if (widget.duration <= Duration.zero || trackWidth <= 0) return;
    if (!_isTapDown) {
      _gestureOriginPosition = widget.currentPosition;
    }
    _isTapDown = false;
    _isDragging = true;
    _usedFineScrubInDrag = false;
    _fineMultiplier = 1.0;
    _lastLocalDx = details.localPosition.dx;
    _scrubRatio = AuraPrecisionSeekBar.computeLocalRatio(
      localDx: details.localPosition.dx,
      trackWidth: trackWidth,
    );
    widget.onScrubStart();
    widget.onScrubUpdate(_positionForRatio(_scrubRatio));
    setState(() {});
  }

  void _handleDragUpdate(DragUpdateDetails details, double trackWidth) {
    if (!_isDragging || widget.duration <= Duration.zero || trackWidth <= 0) {
      return;
    }
    final mult = AuraPrecisionSeekBar.fineScrubMultiplierForDy(
      details.localPosition.dy,
    );
    final deltaDx = details.localPosition.dx - _lastLocalDx;
    _lastLocalDx = details.localPosition.dx;
    _fineMultiplier = mult;

    if (mult < 1.0) {
      _usedFineScrubInDrag = true;
    }

    if (!_usedFineScrubInDrag && mult == 1.0) {
      _scrubRatio = AuraPrecisionSeekBar.computeLocalRatio(
        localDx: details.localPosition.dx,
        trackWidth: trackWidth,
      );
    } else {
      _scrubRatio =
          (_scrubRatio + (deltaDx / trackWidth) * mult).clamp(0.0, 1.0);
    }

    widget.onScrubUpdate(_positionForRatio(_scrubRatio));
    setState(() {});
  }

  void _finishDrag() {
    if (!_isDragging) return;
    _isDragging = false;
    _usedFineScrubInDrag = false;
    _fineMultiplier = 1.0;
    final target = _positionForRatio(_scrubRatio);
    setState(() {});
    widget.onScrubCommit(target);
  }

  @override
  Widget build(BuildContext context) {
    final totalMs = widget.duration.inMilliseconds;
    final activeInteractive = _isDragging || _isTapDown;
    final displayedPos = activeInteractive
        ? _positionForRatio(_scrubRatio)
        : (widget.externalPreviewPosition ?? widget.currentPosition);
    final double effectiveRatio = activeInteractive
        ? _scrubRatio.clamp(0.0, 1.0)
        : (totalMs > 0
            ? (displayedPos.inMilliseconds / totalMs).clamp(0.0, 1.0)
            : 0.0);

    final highlighted =
        activeInteractive || _focused || widget.externalPreviewPosition != null;
    final trackHeight = activeInteractive ? 6.5 : (_focused ? 6.0 : 4.5);
    final thumbSize = activeInteractive ? 18.0 : (_focused ? 16.0 : 13.0);

    return Focus(
      focusNode: widget.focusNode,
      onFocusChange: (v) => setState(() => _focused = v),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final trackWidth = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : 0.0;
          final thumbCenterDx = (effectiveRatio * trackWidth).clamp(
            0.0,
            trackWidth,
          );
          const bubbleWidth = 148.0;
          final maxBubbleLeft =
              trackWidth > bubbleWidth ? trackWidth - bubbleWidth : 0.0;
          final bubbleLeft =
              (thumbCenterDx - bubbleWidth / 2).clamp(0.0, maxBubbleLeft);

          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => _handleTapDown(d, trackWidth),
            onTapUp: (d) => _handleTapUp(d, trackWidth),
            onTapCancel: _handleTapCancel,
            onHorizontalDragStart: (d) => _handleDragStart(d, trackWidth),
            onHorizontalDragUpdate: (d) => _handleDragUpdate(d, trackWidth),
            onHorizontalDragEnd: (_) => _finishDrag(),
            onHorizontalDragCancel: _finishDrag,
            child: SizedBox(
              width: double.infinity,
              height: 44,
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.centerLeft,
                children: [
                  // Arka ray (tam trackWidth genişliğinde, sıfır yatay iç boşluk)
                  Container(
                    width: trackWidth,
                    height: trackHeight,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.24),
                      borderRadius: BorderRadius.circular(999),
                      border: _focused
                          ? Border.all(
                              color: AuraColors.accentCyan,
                              width: 1.4,
                            )
                          : null,
                    ),
                  ),
                  // Dolu ilerleme rayı
                  Container(
                    width: thumbCenterDx,
                    height: trackHeight,
                    decoration: BoxDecoration(
                      color: highlighted
                          ? AuraColors.accentCyan
                          : AuraColors.accent,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                  // Başparmak (Thumb)
                  Positioned(
                    left: thumbCenterDx - (thumbSize / 2),
                    child: Container(
                      width: thumbSize,
                      height: thumbSize,
                      decoration: BoxDecoration(
                        color: highlighted ? AuraColors.accentCyan : Colors.white,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: _focused ? Colors.white : Colors.black26,
                          width: _focused ? 2.0 : 1.0,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: (highlighted
                                    ? AuraColors.accentCyan
                                    : AuraColors.accent)
                                .withValues(alpha: 0.55),
                            blurRadius: activeInteractive ? 10 : 6,
                          ),
                        ],
                      ),
                    ),
                  ),
                  // Parmağın üstünde hedef dakika + fark önizleme balonu
                  if (activeInteractive)
                    Positioned(
                      left: bubbleLeft,
                      bottom: 46,
                      child: IgnorePointer(
                        child: Container(
                          key: const ValueKey('seek_bar_scrub_bubble'),
                          width: bubbleWidth,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.88),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: AuraColors.accentCyan
                                  .withValues(alpha: 0.78),
                              width: 1.2,
                            ),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                AuraPrecisionSeekBar.formatScrubBubble(
                                  displayedPos,
                                  _gestureOriginPosition,
                                ),
                                maxLines: 1,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white,
                                ),
                              ),
                              if (_fineMultiplier < 1.0)
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Text(
                                    'İnce Sarma (${(_fineMultiplier * 100).round()}%)',
                                    style: const TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w600,
                                      color: AuraColors.accentCyan,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Canlı yayında sık takılma veya HTTP 502/503/404 durumunda gösterilen
/// 3 saniyelik geri sayımlı otomatik yedek akış bildirim şeridi.
class LiveAutoFailoverBanner extends StatelessWidget {
  final LiveChannelAlternative alternative;
  final int remainingSeconds;
  final VoidCallback onCancel;

  const LiveAutoFailoverBanner({
    super.key,
    required this.alternative,
    required this.remainingSeconds,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 58, 16, 0),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: Container(
              key: const ValueKey('live_auto_failover_banner'),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: AuraColors.bgSurface.withValues(alpha: 0.95),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: AuraColors.accentCyan.withValues(alpha: 0.85),
                  width: 1.4,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.45),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.swap_calls_rounded,
                    size: 20,
                    color: AuraColors.accentCyan,
                  ),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      'Yayın takılıyor — ${alternative.item.title} (${alternative.qualityBadge}) yedeğine geçiliyor... ($remainingSeconds sn)',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  OutlinedButton(
                    key: const ValueKey('live_auto_failover_cancel_btn'),
                    autofocus: true,
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      side: BorderSide(
                        color: Colors.white.withValues(alpha: 0.55),
                      ),
                    ),
                    onPressed: onCancel,
                    child: const Text(
                      'İptal',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
