import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../models/media_models.dart';
import '../../services/lan_remote_control_service.dart';
import '../../services/lan_stream_relay_service.dart';
import '../../services/playback_watchdog.dart';
import '../../state/app_controller.dart';
import '../screens/lan_remote_sheet.dart';
import '../theme/aura_theme.dart';
import 'next_episode_overlay.dart';
import 'player_comfort_sheet.dart';
import 'player_quality_sheet.dart';

class AuraPlayerScreen extends StatefulWidget {
  final AppController controller;
  final MediaItem item;
  final String streamUrl;
  final EpisodeItem? episode;
  final List<EpisodeItem>? seasonEpisodes;
  final List<MediaItem>? livePlaylist;
  final ActiveLanBroadcast? joinedLanRelay;
  final int startPositionSeconds;
  final String? initialTempSubtitlePath;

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
  });

  @override
  State<AuraPlayerScreen> createState() => _AuraPlayerScreenState();
}

class _AuraPlayerScreenState extends State<AuraPlayerScreen> {
  late final Player _player;
  late final VideoController _videoController;
  late final PlaybackWatchdog _watchdog;
  final GlobalKey<VideoState> _videoKey = GlobalKey<VideoState>();

  StreamSubscription<Duration>? _posSub;
  StreamSubscription<bool>? _playingSub;
  StreamSubscription<bool>? _bufferingSub;
  StreamSubscription<String>? _errSub;
  StreamSubscription<PlayerLog>? _logSub;
  StreamSubscription<int?>? _videoWidthSub;
  StreamSubscription<int?>? _videoHeightSub;
  Timer? _hideControlsTimer;
  Timer? _progressSaveTimer;
  Timer? _relayFollowTimer;
  Timer? _blackScreenTimer;
  Timer? _liveFormatSwapTimer;

  final FocusNode _channelSearchFocus = FocusNode();
  final TextEditingController _channelSearchCtrl = TextEditingController();

  bool _controlsVisible = true;
  bool _isFullscreen = false;
  bool _channelDrawerOpen = false;
  bool _nextEpisodePromptVisible = false;
  bool _nextEpisodePromptDismissed = false;
  bool _didApplyInitialTempSub = false;
  int _pendingSeekSeconds = 0;
  double _playbackSpeed = 1.0;
  double _subtitleDelaySeconds = 0.0;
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
    final w = _videoWidth ?? _player.state.width;
    final h = _videoHeight ?? _player.state.height;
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
    );
  }

  @override
  void initState() {
    super.initState();
    _currentItem = widget.item;
    _currentEpisode = widget.episode;
    _joinedRelay = widget.joinedLanRelay;
    _pendingSeekSeconds = widget.startPositionSeconds;

    final isLiveInitial = _currentItem.kind == MediaKind.live;
    final isDesktopWindows = !kIsWeb && Platform.isWindows;
    _player = Player(
      configuration: PlayerConfiguration(
        title: 'AuraTV Player',
        logLevel: MPVLogLevel.warn,
        // FHD/UHD (HEVC 50fps) canlı yayınlar ve yüksek bit hızlı VOD için geniş bellek tamponu
        bufferSize: (isDesktopWindows || !isLiveInitial)
            ? 32 * 1024 * 1024
            : 16 * 1024 * 1024,
      ),
    );
    _videoController = VideoController(
      _player,
      configuration: const VideoControllerConfiguration(
        enableHardwareAcceleration: true,
      ),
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
      onSwitchToBackupChannel: _switchLiveChannel,
      onNotifyUser: _showBannerMessage,
      onExhausted: _handleWatchdogExhausted,
    );

    _playingSub = _player.stream.playing.listen(_handlePlayingChanged);
    _bufferingSub = _player.stream.buffering.listen(_watchdog.onBufferingChanged);
    _posSub = _player.stream.position.listen(_handlePositionUpdate);
    _errSub = _player.stream.error.listen(_handlePlayerError);
    _logSub = _player.stream.log.listen(_handlePlayerLog);
    _videoWidthSub = _player.stream.width.listen(_handleVideoWidthChanged);
    _videoHeightSub = _player.stream.height.listen(_handleVideoHeightChanged);

    _lanRemoteBridge = LanRemoteActivePlayerBridge(
      getStatus: _buildRemoteStatus,
      onReplacePlayback: _handleIncomingRemotePlay,
      onCommand: _handleIncomingRemoteCommand,
    );
    widget.controller.lanRemote.registerActivePlayer(_lanRemoteBridge);

    unawaited(_initializePrefsAndStart(widget.streamUrl, isLive: isLiveInitial));
    _loadLiveEpgIfNeeded();
    _setupRelayFollowIfNeeded();

    _progressSaveTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _persistCurrentProgress();
    });
    _scheduleControlsAutoHide();
  }

  Future<void> _initializePrefsAndStart(
    String initialUrl, {
    required bool isLive,
  }) async {
    await _loadAndApplyComfortPrefs(isLive: isLive);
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
    }
  }

  void _handleVideoWidthChanged(int? width) {
    if (width != null && width > 0) {
      _hasRenderedVideoFrame = true;
      _liveFormatSwapTimer?.cancel();
      _blackScreenTimer?.cancel();
      if (mounted) {
        setState(() {
          _videoWidth = width;
          _videoHeight = _player.state.height ?? _videoHeight;
          _playbackExhaustedError = null;
        });
      }
      unawaited(_refreshActiveHwdecProperty());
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
      final platform = _player.platform;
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
    // Canlı TV'de ilk format hata verirse hata kartına düşmeden sessizce diğer formata (.ts <-> .m3u8) geç
    if (_currentItem.kind == MediaKind.live &&
        _joinedRelay == null &&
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
        _effectiveDecoderMode != VideoDecoderMode.auto ||
        _didAutoSwFallback ||
        _activeStreamUrl.isEmpty) {
      return;
    }
    // 8 saniye içinde video karesi gelmezse veya yalnızca ses gelip görüntü yoksa
    // otomatik olarak yazılımsal çözücüye (hwdec=no) geçip akışı 1 kez yeniden aç.
    _blackScreenTimer = Timer(const Duration(seconds: 8), () {
      if (!mounted ||
          _hasRenderedVideoFrame ||
          _didAutoSwFallback ||
          _activeStreamUrl.isEmpty ||
          _watchdog.isReconnecting ||
          _playbackExhaustedError != null) {
        return;
      }
      final hasAudioOnly = _player.state.playing &&
          (_player.state.position > Duration.zero ||
              _player.state.tracks.audio.length > 1);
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
    }());
  }

  Future<void> _loadAndApplyComfortPrefs({required bool isLive}) async {
    final loaded = await PlayerComfortPrefs.load(widget.controller.vault);
    if (!mounted) return;
    setState(() => _comfortPrefs = loaded);
    _videoKey.currentState?.setSubtitleViewPadding(loaded.subtitleViewPadding());
    await loaded.applyToPlayer(_player, isLive: isLive);
  }

  Future<void> _applyAndSaveComfortPrefs(PlayerComfortPrefs next) async {
    final decoderChanged = next.decoderMode != _comfortPrefs.decoderMode;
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
        if (decoderChanged) {
          _runtimeSwFallback =
              updated.decoderMode == VideoDecoderMode.software;
        }
      });
    }
    _videoKey.currentState?.setSubtitleViewPadding(
      updated.subtitleViewPadding(),
    );
    await updated.applyDecoderMode(_player, overrideMode: _effectiveDecoderMode);
    await updated.applyLiveBufferProfile(
      _player,
      isLive: _currentItem.kind == MediaKind.live,
    );
    await updated.applySubtitleAppearance(_player);
    await updated.applyNightModeAudio(_player);
    await updated.save(widget.controller.vault);
    if (liveFormatChanged &&
        _currentItem.kind == MediaKind.live &&
        _joinedRelay == null) {
      final baseTarget = _currentItem.directStreamUrl ?? widget.streamUrl;
      await _startPlayback(baseTarget, forcedFormat: updated.liveStreamFormat);
      return;
    }
    if (decoderChanged && _activeStreamUrl.isNotEmpty) {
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
    final dur = _player.state.duration.inSeconds;
    if (dur <= 0) return 0.0;
    return ((_player.state.position.inSeconds / dur) * 100.0).clamp(0.0, 100.0);
  }

  void _handlePlayingChanged(bool playing) {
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
      playing: _player.state.playing,
      itemId: _currentItem.id,
      title: _currentItem.title,
      subtitle: _currentEpisode != null
          ? 'S${_currentEpisode!.seasonNumber}B${_currentEpisode!.episodeNumber} - ${_currentEpisode!.title}'
          : _currentItem.categoryName,
      kind: _currentItem.kind.name,
      positionSeconds: _player.state.position.inSeconds,
      durationSeconds: _player.state.duration.inSeconds,
      volume: _player.state.volume,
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
    });
    await _startPlayback(req.streamUrl);
    _loadLiveEpgIfNeeded();
    _showControlsTemporarily();
  }

  Future<void> _handleIncomingRemoteCommand(LanRemoteCommand cmd) async {
    if (!mounted) return;
    _showControlsTemporarily();
    switch (cmd.command) {
      case 'togglePlay':
        await _player.playOrPause();
        break;
      case 'seekDelta':
        final delta = cmd.deltaSeconds ?? 0;
        final dur = _player.state.duration;
        var next = _player.state.position + Duration(seconds: delta);
        if (next < Duration.zero) next = Duration.zero;
        if (dur > Duration.zero && next > dur) next = dur;
        await _player.seek(next);
        break;
      case 'seekTo':
        final sec = (cmd.positionSeconds ?? 0).clamp(0, 86400);
        await _player.seek(Duration(seconds: sec));
        break;
      case 'setVolume':
        final vol = (cmd.volume ?? 100.0).clamp(0.0, 100.0);
        await _player.setVolume(vol);
        break;
      case 'nextChannel':
        await _stepLiveChannel(1);
        break;
      case 'prevChannel':
        await _stepLiveChannel(-1);
        break;
      case 'stop':
        await _player.stop();
        if (mounted) Navigator.of(context).maybePop();
        break;
    }
  }

  void _handlePositionUpdate(Duration pos) {
    _watchdog.onPositionChanged(pos);

    if (_pendingSeekSeconds > 3 &&
        _player.state.duration.inSeconds > _pendingSeekSeconds) {
      final target = _pendingSeekSeconds;
      _pendingSeekSeconds = 0;
      _player.seek(Duration(seconds: target));
    }

    if (_currentItem.kind != MediaKind.live && !_traktStopped) {
      final durSec = _player.state.duration.inSeconds;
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
      final durSec = _player.state.duration.inSeconds;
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

  Future<void> _switchLiveChannel(MediaItem nextChannel) async {
    final streamUrl = nextChannel.directStreamUrl;
    if (streamUrl == null || streamUrl.isEmpty) return;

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
    });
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
        await _player.stop();
        if (!isLocal) {
          await Future<void>.delayed(const Duration(milliseconds: 220));
        }
      } catch (_) {}
      if (!mounted) return;
    }

    _activeStreamUrl = cleanTarget;
    _hasRenderedVideoFrame = false;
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

    await PlaybackWatchdog.applyNativeMpvNetworkProperties(
      _player,
      mergedHeaders: mergedHeaders,
      decoderMode: _effectiveDecoderMode,
      isLive: isLive,
      userAgentOverride: _userAgentOverride,
    );
    await _comfortPrefs.applyLiveBufferProfile(_player, isLive: isLive);

    final extraHeaders = _player.platform is NativePlayer
        ? PlaybackWatchdog.stripUserAgentHeader(mergedHeaders)
        : mergedHeaders;
    final media = isLocal
        ? Media(Uri.file(cleanTarget).toString())
        : Media(cleanTarget, httpHeaders: extraHeaders);

    _hasOpenedAnyMedia = true;
    await _player.open(media);
    if (!mounted) return;

    if (resetWatchdog || startWatchdogAfterSwap) {
      _watchdog.startMonitoring(
        activeUrl: cleanTarget,
        isLive: isLive,
        isLocal: isLocal,
        initialTriedTsFallback: startWatchdogAfterSwap || _didSilentLiveFormatSwap,
      );
    }
    if (!isLocal) {
      if (isLive && _joinedRelay == null) {
        _armLiveSilentFormatSwapTimer();
      }
      _armAndroidBlackScreenTimer();
    }

    if (isLocal) {
      final dlTask = widget.controller.downloads.taskFor(_downloadKey);
      final sidecar = PlaybackWatchdog.findLocalSidecarSubtitle(
        videoFilePath: urlOrPath,
        recordedSubtitlePath: dlTask?.localSubtitlePath,
      );
      if (sidecar != null) {
        await _player.setSubtitleTrack(
          SubtitleTrack.uri(
            Uri.file(sidecar).toString(),
            title: 'Yerel Yan Altyazı',
          ),
        );
      }
    }

    if (!_didApplyInitialTempSub &&
        widget.initialTempSubtitlePath != null &&
        widget.initialTempSubtitlePath!.isNotEmpty) {
      _didApplyInitialTempSub = true;
      await _player.setSubtitleTrack(
        SubtitleTrack.uri(
          Uri.file(widget.initialTempSubtitlePath!).toString(),
          title: 'Bulut Altyazı',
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
    _hideControlsTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _player.state.playing && !_channelDrawerOpen) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _showControlsTemporarily() {
    if (!_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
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
    final pos = _player.state.position.inSeconds;
    final dur = _player.state.duration.inSeconds;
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
    await _startPlayback(next.directUrl!);
    _showControlsTemporarily();
  }

  void _skipIntro() {
    if (_currentItem.kind == MediaKind.live) return;
    final dur = _player.state.duration;
    var target = _player.state.position + const Duration(seconds: 85);
    if (dur > const Duration(seconds: 2) && target >= dur) {
      target = dur - const Duration(seconds: 1);
    }
    _player.seek(target);
    _showControlsTemporarily();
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
    _hideControlsTimer?.cancel();
    await showPlayerQualitySheet(
      context: context,
      player: _player,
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
    _scheduleControlsAutoHide();
  }

  Future<void> _openComfortSheet() async {
    _hideControlsTimer?.cancel();
    await showPlayerComfortSheet(
      context: context,
      controller: widget.controller,
      player: _player,
      currentItem: _currentItem,
      currentEpisode: _currentEpisode,
      isLive: _currentItem.kind == MediaKind.live,
      prefs: _comfortPrefs,
      playbackSpeed: _playbackSpeed,
      subtitleDelaySeconds: _subtitleDelaySeconds,
      secondarySubtitleTrackId: _secondarySubTrackId,
      onPrefsChanged: _applyAndSaveComfortPrefs,
      onSpeedChanged: (spd) async {
        await _player.setRate(spd);
        if (mounted) setState(() => _playbackSpeed = spd);
      },
      onSubtitleDelayChanged: (delay) async {
        if (mounted) setState(() => _subtitleDelaySeconds = delay);
        await PlaybackWatchdog.applySubtitleDelay(_player, delay);
      },
      onSecondarySubtitleChanged: (trackId) async {
        if (mounted) setState(() => _secondarySubTrackId = trackId);
        await PlaybackWatchdog.applySecondarySubtitleTrack(_player, trackId);
      },
    );
    _scheduleControlsAutoHide();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;

    final focusCtx = FocusManager.instance.primaryFocus?.context;
    final primaryWidget = focusCtx?.widget;
    final insideEditable = primaryWidget is EditableText ||
        focusCtx?.findAncestorWidgetOfExactType<EditableText>() != null;
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    if (insideEditable || _channelSearchFocus.hasFocus || keyboardOpen) {
      if (!keyboardOpen &&
          _channelSearchFocus.hasFocus &&
          key == LogicalKeyboardKey.escape) {
        _channelSearchFocus.unfocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (_playbackExhaustedError != null &&
        key != LogicalKeyboardKey.escape &&
        key != LogicalKeyboardKey.goBack) {
      return KeyEventResult.ignored;
    }

    _showControlsTemporarily();

    if (key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.mediaPlayPause ||
        (!_channelDrawerOpen &&
            !_nextEpisodePromptVisible &&
            node.hasPrimaryFocus &&
            key == LogicalKeyboardKey.select)) {
      _player.playOrPause();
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
    } else {
      if (key == LogicalKeyboardKey.arrowRight) {
        final target =
            _player.state.position + const Duration(seconds: 10);
        _player.seek(target);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowLeft) {
        final target =
            _player.state.position - const Duration(seconds: 10);
        _player.seek(target.isNegative ? Duration.zero : target);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.keyF || key == LogicalKeyboardKey.f11) {
      _toggleFullscreen();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack) {
      if (_nextEpisodePromptVisible) {
        setState(() {
          _nextEpisodePromptVisible = false;
          _nextEpisodePromptDismissed = true;
        });
        return KeyEventResult.handled;
      }
      if (_channelDrawerOpen) {
        setState(() => _channelDrawerOpen = false);
        return KeyEventResult.handled;
      }
      if (_isFullscreen) {
        _toggleFullscreen();
        return KeyEventResult.handled;
      }
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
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
    _progressSaveTimer?.cancel();
    _relayFollowTimer?.cancel();
    _blackScreenTimer?.cancel();
    _liveFormatSwapTimer?.cancel();
    _posSub?.cancel();
    _playingSub?.cancel();
    _bufferingSub?.cancel();
    _errSub?.cancel();
    _logSub?.cancel();
    _videoWidthSub?.cancel();
    _videoHeightSub?.cancel();
    _watchdog.dispose();
    _channelSearchFocus.dispose();
    _channelSearchCtrl.dispose();
    final tempSub = widget.initialTempSubtitlePath;
    final ctrl = widget.controller;
    final playerToDispose = _player;
    super.dispose();
    // Windows dosya kilidi (PathAccessException) önlemi: libmpv tamamen kapandıktan sonra temizle
    unawaited(() async {
      try {
        await playerToDispose.dispose();
      } catch (_) {}
      if (tempSub != null && tempSub.isNotEmpty) {
        try {
          final f = File(tempSub);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
      await ctrl.cleanupPendingWatchedDownloads();
    }());
  }

  @override
  Widget build(BuildContext context) {
    final titleText = _currentEpisode != null
        ? '${_currentItem.title} • S${_currentEpisode!.seasonNumber}B${_currentEpisode!.episodeNumber} - ${_currentEpisode!.title}'
        : _currentItem.title;

    final videoWidget = Video(
      key: _videoKey,
      controller: _videoController,
      controls: NoVideoControls,
      fit: _comfortPrefs.aspectMode.boxFit,
      subtitleViewConfiguration: _comfortPrefs.toSubtitleViewConfiguration(),
    );

    return Scaffold(
      backgroundColor: Colors.black,
      body: Focus(
        autofocus: true,
        onKeyEvent: _handleKeyEvent,
        child: MouseRegion(
          onHover: (_) => _showControlsTemporarily(),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onDoubleTap: _toggleFullscreen,
            onTap: () {
              setState(() => _controlsVisible = !_controlsVisible);
              if (_controlsVisible) _scheduleControlsAutoHide();
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                Center(
                  child: _comfortPrefs.aspectMode == VideoAspectMode.ratio16x9
                      ? AspectRatio(aspectRatio: 16 / 9, child: videoWidget)
                      : videoWidget,
                ),
                ListenableBuilder(
                  listenable: _watchdog,
                  builder: (context, _) {
                    if (!_watchdog.isReconnecting) {
                      return const SizedBox.shrink();
                    }
                    return ReconnectingStatusBadge(
                      message:
                          _watchdog.statusMessage ?? 'Yeniden bağlanıyor...',
                    );
                  },
                ),
                if (_controlsVisible) _buildOverlayHud(titleText),
                if (_playbackExhaustedError != null)
                  _buildPlaybackErrorOverlay(_playbackExhaustedError!),
                if (_nextEpisodePromptVisible &&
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
                if (_channelDrawerOpen && _currentItem.kind == MediaKind.live)
                  _buildLiveChannelDrawer(),
              ],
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
                    if (_effectiveDecoderMode != VideoDecoderMode.software)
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
                      onPressed: () => Navigator.of(context).maybePop(),
                      icon: const Icon(Icons.arrow_back_rounded, size: 18),
                      label: const Text('Geri Dön'),
                    ),
                  ],
                ),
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
                    onPressed: () => Navigator.of(context).maybePop(),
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
                    onPressed: () {
                      final outboundUrl =
                          _activeStreamUrl.isNotEmpty &&
                                  !_activeStreamUrl.startsWith('http://127.0.0.1')
                              ? _activeStreamUrl
                              : (_currentItem.directStreamUrl ??
                                  widget.streamUrl);
                      showCastToDeviceDialog(
                        context: context,
                        controller: widget.controller,
                        item: _currentItem,
                        streamUrl: outboundUrl,
                        episode: _currentEpisode,
                        startPositionSeconds:
                            _player.state.position.inSeconds,
                        onStopLocalPlayback: () async {
                          await _player.stop();
                          if (mounted) Navigator.of(context).maybePop();
                        },
                      );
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
                  if (!isNarrow)
                    IconButton(
                      tooltip:
                          'Ekran Oranı: ${_comfortPrefs.aspectMode.label} (A)',
                      onPressed: _cycleAspectMode,
                      icon: const Icon(Icons.aspect_ratio_rounded, size: 24),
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
                  IconButton(
                    visualDensity:
                        isNarrow ? VisualDensity.compact : VisualDensity.standard,
                    tooltip: _isFullscreen
                        ? 'Tam Ekrandan Çık (Esc / F)'
                        : 'Tam Ekran (F / Çift Tık)',
                    onPressed: _toggleFullscreen,
                    icon: Icon(
                      _isFullscreen
                          ? Icons.fullscreen_exit_rounded
                          : Icons.fullscreen_rounded,
                      size: isNarrow ? 24 : 28,
                    ),
                  ),
                ],
              ),
            ),
            const Spacer(),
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
            // Alt Oynatıcı Kontrolleri
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!isLive)
                    StreamBuilder<Duration>(
                      stream: _player.stream.position,
                      builder: (context, snapshot) {
                        final pos = snapshot.data ?? _player.state.position;
                        final dur = _player.state.duration;
                        final maxSec =
                            dur.inSeconds > 0 ? dur.inSeconds.toDouble() : 1.0;
                        final curSec =
                            pos.inSeconds.toDouble().clamp(0.0, maxSec);
                        return Row(
                          children: [
                            Text(
                              _fmtDuration(pos),
                              style: const TextStyle(fontSize: 12.5),
                            ),
                            Expanded(
                              child: Slider(
                                value: curSec,
                                max: maxSec,
                                activeColor: AuraColors.accent,
                                inactiveColor:
                                    Colors.white.withValues(alpha: 0.24),
                                onChanged: (v) {
                                  _player.seek(Duration(seconds: v.round()));
                                  _showControlsTemporarily();
                                },
                              ),
                            ),
                            Text(
                              _fmtDuration(dur),
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ],
                        );
                      },
                    ),
                  Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (isLive)
                        FilledButton.tonalIcon(
                          onPressed: () => _stepLiveChannel(-1),
                          icon: const Icon(Icons.skip_previous_rounded),
                          label: const Text('Önceki Kanal'),
                        )
                      else
                        IconButton(
                          iconSize: 32,
                          tooltip: '10 sn geri',
                          onPressed: () {
                            final t = _player.state.position -
                                const Duration(seconds: 10);
                            _player.seek(t.isNegative ? Duration.zero : t);
                          },
                          icon: const Icon(Icons.replay_10_rounded),
                        ),
                      const SizedBox(width: 8),
                      StreamBuilder<bool>(
                        stream: _player.stream.playing,
                        builder: (context, snap) {
                          final playing = snap.data ?? _player.state.playing;
                          return FilledButton(
                            style: FilledButton.styleFrom(
                              shape: const CircleBorder(),
                              padding: const EdgeInsets.all(14),
                              backgroundColor: AuraColors.accent,
                            ),
                            onPressed: _player.playOrPause,
                            child: Icon(
                              playing
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              size: 34,
                              color: Colors.white,
                            ),
                          );
                        },
                      ),
                      const SizedBox(width: 8),
                      if (isLive) ...[
                        FilledButton.tonalIcon(
                          onPressed: () => _stepLiveChannel(1),
                          icon: const Icon(Icons.skip_next_rounded),
                          label: const Text('Sonraki Kanal'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () {
                            setState(
                              () => _channelDrawerOpen = !_channelDrawerOpen,
                            );
                          },
                          icon: const Icon(
                            Icons.format_list_bulleted_rounded,
                            size: 18,
                          ),
                          label: const Text('Kanal Listesi'),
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
                              size: 18,
                            ),
                            label: Text(
                              'Format: ${_currentOpenedLiveFormat.shortLabel}',
                            ),
                          ),
                      ] else ...[
                        IconButton(
                          iconSize: 32,
                          tooltip: '10 sn ileri',
                          onPressed: () {
                            _player.seek(
                              _player.state.position +
                                  const Duration(seconds: 10),
                            );
                          },
                          icon: const Icon(Icons.forward_10_rounded),
                        ),
                        FilledButton.tonalIcon(
                          onPressed: _skipIntro,
                          icon: const Icon(
                            Icons.fast_forward_rounded,
                            size: 18,
                          ),
                          label: Text(
                            isNarrow ? '+85 sn' : 'İntro Atla (+85 sn)',
                          ),
                        ),
                      ],
                      const SizedBox(width: 24),
                      StreamBuilder<double>(
                        stream: _player.stream.volume,
                        builder: (context, snap) {
                          final vol = snap.data ?? _player.state.volume;
                          return Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: Icon(
                                  vol <= 0.5
                                      ? Icons.volume_off_rounded
                                      : Icons.volume_up_rounded,
                                ),
                                onPressed: () {
                                  _player.setVolume(vol > 0 ? 0.0 : 100.0);
                                },
                              ),
                                  SizedBox(
                                    width: 100,
                                    child: Slider(
                                      value: vol.clamp(0.0, 100.0),
                                      max: 100.0,
                                      onChanged: _player.setVolume,
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            onPressed: _cycleAspectMode,
                            icon: const Icon(
                              Icons.aspect_ratio_rounded,
                              size: 18,
                            ),
                            label: Text(_comfortPrefs.aspectMode.label),
                          ),
                          const SizedBox(width: 4),
                          FilledButton.tonalIcon(
                            onPressed: _toggleFullscreen,
                            icon: Icon(
                              _isFullscreen
                                  ? Icons.fullscreen_exit_rounded
                                  : Icons.fullscreen_rounded,
                            ),
                            label: Text(
                              _isFullscreen ? 'Pencereye Dön' : 'Tam Ekran',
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

    final validCatValues = <String>{
      '__CURRENT__',
      '__ALL__',
      for (final f in folders) f.id,
    };
    final dropdownVal = validCatValues.contains(_drawerCategoryId)
        ? _drawerCategoryId
        : '__CURRENT__';

    final screenWidth = MediaQuery.sizeOf(context).width;
    final panelWidth = screenWidth < 460 ? screenWidth * 0.88 : 380.0;

    return Align(
      alignment: Alignment.centerRight,
      child: GestureDetector(
        onTap: () {}, // Arka plan tıklamasının paneli yanlışlıkla kapatmasını önler
        child: Container(
          width: panelWidth,
          height: double.infinity,
          decoration: BoxDecoration(
            color: AuraColors.bgSurface.withValues(alpha: 0.95),
            border: const Border(
              left: BorderSide(color: Colors.white12, width: 1),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.65),
                blurRadius: 24,
              ),
            ],
          ),
          child: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 10, 8),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.live_tv_rounded,
                        color: AuraColors.accentCyan,
                        size: 22,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Hızlı Kanal Değiştir (${filtered.length})',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Listeyi Kapat (Esc)',
                        onPressed: () =>
                            setState(() => _channelDrawerOpen = false),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                if (folders.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: AuraColors.bgElevated,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: dropdownVal,
                          isExpanded: true,
                          dropdownColor: AuraColors.bgElevated,
                          items: [
                            const DropdownMenuItem(
                              value: '__CURRENT__',
                              child: Text(
                                'Klasör: Aktif Klasör',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const DropdownMenuItem(
                              value: '__ALL__',
                              child: Text(
                                'Klasör: Tüm Kanallar',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            ...folders.map(
                              (f) => DropdownMenuItem(
                                value: f.id,
                                child: Text(
                                  f.cleanFolderName,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 13.5),
                                ),
                              ),
                            ),
                          ],
                          onChanged: (val) {
                            if (val == null) return;
                            setState(() => _drawerCategoryId = val);
                          },
                        ),
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                  child: SizedBox(
                    height: 40,
                    child: TextField(
                      controller: _channelSearchCtrl,
                      focusNode: _channelSearchFocus,
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search_rounded, size: 18),
                        hintText: 'Kanal ara...',
                        contentPadding:
                            const EdgeInsets.symmetric(horizontal: 10),
                        suffixIcon: _channelSearchQuery.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear_rounded, size: 16),
                                onPressed: () {
                                  _channelSearchCtrl.clear();
                                  setState(() => _channelSearchQuery = '');
                                },
                              )
                            : null,
                      ),
                      onChanged: (v) => setState(() => _channelSearchQuery = v),
                    ),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 2),
                  child: Text(
                    'İpucu: Yukarı/Aşağı ok veya Kanal +/- tuşlarıyla da anında kanal değiştirebilirsiniz.',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: AuraColors.textSecondary,
                    ),
                  ),
                ),
                const Divider(height: 12, color: Colors.white10),
                Expanded(
                  child: filtered.isEmpty
                      ? const Center(
                          child: Text(
                            'Eşleşen kanal bulunamadı.',
                            style: TextStyle(color: AuraColors.textSecondary),
                          ),
                        )
                      : ListView.builder(
                          itemCount: filtered.length,
                          itemBuilder: (context, idx) {
                            final ch = filtered[idx];
                            final isCurrent = ch.id == _currentItem.id;
                            return InkWell(
                              onTap: () => _switchLiveChannel(ch),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: isCurrent
                                      ? AuraColors.accent
                                          .withValues(alpha: 0.22)
                                      : Colors.transparent,
                                  border: Border(
                                    left: BorderSide(
                                      color: isCurrent
                                          ? AuraColors.accentCyan
                                          : Colors.transparent,
                                      width: 3.5,
                                    ),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    SizedBox(
                                      width: 30,
                                      child: Text(
                                        '${idx + 1}',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: isCurrent
                                              ? AuraColors.accentCyan
                                              : AuraColors.textSecondary,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            ch.title,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 13.5,
                                              fontWeight: isCurrent
                                                  ? FontWeight.w800
                                                  : FontWeight.w500,
                                              color: isCurrent
                                                  ? Colors.white
                                                  : AuraColors.textPrimary,
                                            ),
                                          ),
                                          if (ch.categoryName.isNotEmpty)
                                            Text(
                                              ch.categoryName,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontSize: 11,
                                                color: AuraColors.textSecondary,
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                    if (isCurrent)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 3,
                                        ),
                                        decoration: BoxDecoration(
                                          color: AuraColors.danger,
                                          borderRadius:
                                              BorderRadius.circular(6),
                                        ),
                                        child: const Text(
                                          'AÇIK',
                                          style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w800,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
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
