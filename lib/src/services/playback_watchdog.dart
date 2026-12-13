import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../models/media_models.dart';
import '../storage/secure_vault.dart';

/// Android ve Google TV oynatıcı motoru tercihi (`SecureVault` üzerinden kalıcı; varsayılan `ExoPlayer`).
enum AndroidPlayerEngine {
  exoPlayer(
    label: 'ExoPlayer (Media3)',
    badgeLabel: 'EXO',
    description:
        'Varsayılan resmi AndroidX Media3 motoru; canlı TV ve Google TV için en yüksek uyum',
  ),
  libmpv(
    label: 'libmpv (Yedek)',
    badgeLabel: 'MPV',
    description:
        'Yedek çoklu-codec libmpv motoru; özel kapsayıcılar ve yazılımsal çözücü için',
  );

  final String label;
  final String badgeLabel;
  final String description;

  const AndroidPlayerEngine({
    required this.label,
    required this.badgeLabel,
    required this.description,
  });
}

/// Canlı TV akış formatı tercihi (`SecureVault` üzerinden kalıcı; varsayılan `.ts`).
enum LiveStreamFormat {
  ts(
    label: 'MPEG-TS (.ts)',
    shortLabel: '.ts',
    description:
        'Varsayılan kesintisiz canlı yayın formatı; hata verirse otomatik .m3u8 (HLS) yedeği denenir',
  ),
  m3u8(
    label: 'HLS (.m3u8)',
    shortLabel: '.m3u8',
    description:
        'Parçalı HLS akış formatı; hata verirse otomatik .ts (MPEG-TS) yedeği denenir',
  );

  final String label;
  final String shortLabel;
  final String description;

  const LiveStreamFormat({
    required this.label,
    required this.shortLabel,
    required this.description,
  });
}

/// Canlı yayın bellek tamponu profilleri (`SecureVault` üzerinden kalıcı; varsayılan `Otomatik (Adaptif)`).
enum LiveBufferProfile {
  adaptive(
    label: 'Otomatik (Adaptif)',
    description:
        'Hızlı açılış (3 sn); takılma algılanırsa tamponu kapatmadan otomatik büyütür',
    cacheSecs: '3',
    readaheadSecs: '1.5',
    demuxerMaxBytes: '12MiB',
    demuxerMaxBackBytes: '2MiB',
  ),
  lowLatency(
    label: 'Düşük Gecikme',
    description: 'Hızlı kanal geçişi (2 sn • 8 MiB)',
    cacheSecs: '2',
    readaheadSecs: '1.5',
    demuxerMaxBytes: '8MiB',
    demuxerMaxBackBytes: '1MiB',
  ),
  stable(
    label: 'Büyük Tampon',
    description: 'Donmaya karşı geniş tampon (12 sn • 32 MiB)',
    cacheSecs: '12',
    readaheadSecs: '8.0',
    demuxerMaxBytes: '32MiB',
    demuxerMaxBackBytes: '4MiB',
  );

  final String label;
  final String description;
  final String cacheSecs;
  final String readaheadSecs;
  final String demuxerMaxBytes;
  final String demuxerMaxBackBytes;

  const LiveBufferProfile({
    required this.label,
    required this.description,
    required this.cacheSecs,
    required this.readaheadSecs,
    required this.demuxerMaxBytes,
    required this.demuxerMaxBackBytes,
  });
}

/// Oynatıcı ekran oranı / ölçekleme döngüsü.
enum VideoAspectMode {
  fit(label: 'Sığdır', boxFit: BoxFit.contain),
  fill(label: 'Doldur', boxFit: BoxFit.fill),
  ratio16x9(label: '16:9', boxFit: BoxFit.fill),
  zoom(label: 'Yakınlaştır', boxFit: BoxFit.cover);

  final String label;
  final BoxFit boxFit;

  const VideoAspectMode({
    required this.label,
    required this.boxFit,
  });

  VideoAspectMode next() {
    final idx = (index + 1) % VideoAspectMode.values.length;
    return VideoAspectMode.values[idx];
  }
}

/// Video çözücü tercihi (Android donanım / yazılım geçişi için).
enum VideoDecoderMode {
  auto(
    label: 'Otomatik',
    mpvHwdec: 'auto-safe',
    description:
        'Güvenli donanım çözücü; siyah ekran veya hata durumunda yazılıma düşer',
  ),
  software(
    label: 'Yazılım (SW)',
    mpvHwdec: 'no',
    description:
        'Uyumsuz canlı yayınlarda donanım hatasını önleyen yazılımsal çözücü',
  );

  final String label;
  final String mpvHwdec;
  final String description;

  const VideoDecoderMode({
    required this.label,
    required this.mpvHwdec,
    required this.description,
  });
}

/// Oynatıcı tampon, canlı akış formatı, kanal bazlı format hafızası,
/// altyazı görünümü, gece modu, çözücü ve ekran oranı tercihleri.
class PlayerComfortPrefs {
  static const _kPrefsFile = 'player_prefs_v1.json';
  static const int _maxRememberedChannels = 500;

  /// Hızlı ilk kare için dengeli canlı yayın yoklama sınırları ve VOD yoklama sınırları.
  static const String liveProbeSizeBytes = '5000000';
  static const String liveAnalyzeDurationSecs = '2.5';
  static const String vodProbeSizeBytes = '20000000';
  static const String vodAnalyzeDurationSecs = '8.0';

  final AndroidPlayerEngine androidPlayerEngine;
  final LiveStreamFormat liveStreamFormat;
  final Map<String, LiveStreamFormat> channelFormatMemory;
  final LiveBufferProfile liveBufferProfile;
  final double subtitleFontSize;
  final int subtitlePos;
  final bool subtitleBackgroundBox;
  final bool nightModeAudio;
  final VideoAspectMode aspectMode;
  final VideoDecoderMode decoderMode;

  const PlayerComfortPrefs({
    this.androidPlayerEngine = AndroidPlayerEngine.exoPlayer,
    this.liveStreamFormat = LiveStreamFormat.ts,
    this.channelFormatMemory = const <String, LiveStreamFormat>{},
    this.liveBufferProfile = LiveBufferProfile.adaptive,
    this.subtitleFontSize = 38.0,
    this.subtitlePos = 95,
    this.subtitleBackgroundBox = true,
    this.nightModeAudio = false,
    this.aspectMode = VideoAspectMode.fit,
    this.decoderMode = VideoDecoderMode.auto,
  });

  PlayerComfortPrefs copyWith({
    AndroidPlayerEngine? androidPlayerEngine,
    LiveStreamFormat? liveStreamFormat,
    Map<String, LiveStreamFormat>? channelFormatMemory,
    LiveBufferProfile? liveBufferProfile,
    double? subtitleFontSize,
    int? subtitlePos,
    bool? subtitleBackgroundBox,
    bool? nightModeAudio,
    VideoAspectMode? aspectMode,
    VideoDecoderMode? decoderMode,
  }) {
    return PlayerComfortPrefs(
      androidPlayerEngine: androidPlayerEngine ?? this.androidPlayerEngine,
      liveStreamFormat: liveStreamFormat ?? this.liveStreamFormat,
      channelFormatMemory: channelFormatMemory ?? this.channelFormatMemory,
      liveBufferProfile: liveBufferProfile ?? this.liveBufferProfile,
      subtitleFontSize:
          (subtitleFontSize ?? this.subtitleFontSize).clamp(24.0, 64.0),
      subtitlePos: (subtitlePos ?? this.subtitlePos).clamp(70, 100),
      subtitleBackgroundBox:
          subtitleBackgroundBox ?? this.subtitleBackgroundBox,
      nightModeAudio: nightModeAudio ?? this.nightModeAudio,
      aspectMode: aspectMode ?? this.aspectMode,
      decoderMode: decoderMode ?? this.decoderMode,
    );
  }

  /// Kanalın kimliğine (`streamId`) veya URL anahtarına göre daha önce görüntü karesi üreten
  /// kayıtlı formatı döndürür; kayıt yoksa genel `liveStreamFormat` tercihine düşer.
  LiveStreamFormat resolveFormatForLiveChannel({
    required String itemId,
    String? rawUrl,
  }) {
    final key = PlaybackWatchdog.buildLiveChannelFormatKey(
      itemId: itemId,
      rawUrl: rawUrl,
    );
    if (key.isNotEmpty) {
      final remembered = channelFormatMemory[key];
      if (remembered != null) return remembered;
    }
    return liveStreamFormat;
  }

  /// Belirli bir canlı kanal için çalışan akış formatını (`.ts` / `.m3u8`) hafızaya yazar.
  PlayerComfortPrefs rememberWorkingChannelFormat({
    required String itemId,
    String? rawUrl,
    required LiveStreamFormat format,
  }) {
    final key = PlaybackWatchdog.buildLiveChannelFormatKey(
      itemId: itemId,
      rawUrl: rawUrl,
    );
    if (key.isEmpty) return this;
    if (channelFormatMemory[key] == format) return this;
    final nextMap = <String, LiveStreamFormat>{...channelFormatMemory};
    nextMap.remove(key);
    nextMap[key] = format;
    while (nextMap.length > _maxRememberedChannels) {
      nextMap.remove(nextMap.keys.first);
    }
    return copyWith(channelFormatMemory: Map.unmodifiable(nextMap));
  }

  Map<String, dynamic> toJson() => {
        'androidPlayerEngine': androidPlayerEngine.name,
        'liveStreamFormat': liveStreamFormat.name,
        if (channelFormatMemory.isNotEmpty)
          'channelFormatMemory': {
            for (final entry in channelFormatMemory.entries)
              entry.key: entry.value.name,
          },
        'liveBufferProfile': liveBufferProfile.name,
        'subtitleFontSize': subtitleFontSize,
        'subtitlePos': subtitlePos,
        'subtitleBackgroundBox': subtitleBackgroundBox,
        'nightModeAudio': nightModeAudio,
        'aspectMode': aspectMode.name,
        'decoderMode': decoderMode.name,
      };

  factory PlayerComfortPrefs.fromJson(Map<String, dynamic> json) {
    final engName = json['androidPlayerEngine']?.toString() ?? '';
    final eng = AndroidPlayerEngine.values.firstWhere(
      (e) => e.name == engName,
      orElse: () => AndroidPlayerEngine.exoPlayer,
    );
    final fmtName = json['liveStreamFormat']?.toString() ?? '';
    final fmt = LiveStreamFormat.values.firstWhere(
      (f) => f.name == fmtName,
      orElse: () => LiveStreamFormat.ts,
    );
    final parsedMemory = <String, LiveStreamFormat>{};
    final rawMem = json['channelFormatMemory'];
    if (rawMem is Map) {
      for (final entry in rawMem.entries) {
        final k = entry.key.toString().trim();
        final v = entry.value?.toString().trim() ?? '';
        if (k.isEmpty) continue;
        for (final candidate in LiveStreamFormat.values) {
          if (candidate.name == v) {
            parsedMemory[k] = candidate;
            break;
          }
        }
      }
    }
    final bufName = json['liveBufferProfile']?.toString() ?? '';
    final buf = bufName == 'largeBuffer'
        ? LiveBufferProfile.stable
        : LiveBufferProfile.values.firstWhere(
            (p) => p.name == bufName,
            orElse: () => LiveBufferProfile.adaptive,
          );
    final aspectName = json['aspectMode']?.toString() ?? '';
    final aspect = VideoAspectMode.values.firstWhere(
      (a) => a.name == aspectName,
      orElse: () => VideoAspectMode.fit,
    );
    final decName = json['decoderMode']?.toString() ?? '';
    final dec = VideoDecoderMode.values.firstWhere(
      (d) => d.name == decName,
      orElse: () => VideoDecoderMode.auto,
    );
    final rawSize = json['subtitleFontSize'];
    final fontSize = rawSize is num
        ? rawSize.toDouble().clamp(24.0, 64.0)
        : (double.tryParse('${rawSize ?? ''}')?.clamp(24.0, 64.0) ?? 38.0);
    final rawPos = json['subtitlePos'];
    final pos = rawPos is num
        ? rawPos.toInt().clamp(70, 100)
        : (int.tryParse('${rawPos ?? ''}')?.clamp(70, 100) ?? 95);
    return PlayerComfortPrefs(
      androidPlayerEngine: eng,
      liveStreamFormat: fmt,
      channelFormatMemory: Map.unmodifiable(parsedMemory),
      liveBufferProfile: buf,
      subtitleFontSize: fontSize,
      subtitlePos: pos,
      subtitleBackgroundBox: json['subtitleBackgroundBox'] != false,
      nightModeAudio: json['nightModeAudio'] == true,
      aspectMode: aspect,
      decoderMode: dec,
    );
  }

  static Future<PlayerComfortPrefs> load(SecureVault vault) async {
    final map = await vault.readJsonMap(_kPrefsFile);
    if (map.isEmpty) return const PlayerComfortPrefs();
    return PlayerComfortPrefs.fromJson(map);
  }

  Future<void> save(SecureVault vault) async {
    await vault.writeJsonMap(_kPrefsFile, toJson());
  }

  EdgeInsets subtitleViewPadding() {
    final lift = ((100 - subtitlePos).clamp(0, 30) * 5.0) + 22.0;
    return EdgeInsets.fromLTRB(20, 0, 20, lift);
  }

  SubtitleViewConfiguration toSubtitleViewConfiguration() {
    return SubtitleViewConfiguration(
      visible: true,
      textAlign: TextAlign.center,
      padding: subtitleViewPadding(),
      style: TextStyle(
        height: 1.38,
        fontSize: subtitleFontSize,
        color: Colors.white,
        fontWeight: FontWeight.w500,
        backgroundColor: subtitleBackgroundBox
            ? const Color(0xAA000000)
            : Colors.transparent,
        shadows: subtitleBackgroundBox
            ? null
            : const [
                Shadow(
                  color: Colors.black,
                  blurRadius: 5,
                  offset: Offset(1.2, 1.2),
                ),
              ],
      ),
    );
  }

  Future<void> applyToPlayer(Player player, {required bool isLive}) async {
    await applyDecoderMode(player);
    if (!kIsWeb && Platform.isAndroid) {
      await _safeSetMpvProp(player, 'vd-lavc-fast', 'yes');
    }
    await applyLiveBufferProfile(player, isLive: isLive);
    await applySubtitleAppearance(player);
    await applyNightModeAudio(player);
  }

  Future<void> applyDecoderMode(
    Player player, {
    VideoDecoderMode? overrideMode,
  }) async {
    final mode = overrideMode ?? decoderMode;
    await _safeSetMpvProp(player, 'hwdec', mode.mpvHwdec);
  }

  Future<void> applyLiveBufferProfile(
    Player player, {
    required bool isLive,
    int adaptiveTier = 0,
  }) async {
    if (!isLive) {
      await _safeSetMpvProp(
        player,
        'demuxer-lavf-probesize',
        vodProbeSizeBytes,
      );
      await _safeSetMpvProp(
        player,
        'demuxer-lavf-analyzeduration',
        vodAnalyzeDurationSecs,
      );
      await _safeSetMpvProp(player, 'cache-secs', '30');
      await _safeSetMpvProp(player, 'demuxer-readahead-secs', '10.0');
      await _safeSetMpvProp(player, 'demuxer-max-bytes', '32MiB');
      await _safeSetMpvProp(player, 'demuxer-max-back-bytes', '8MiB');
      return;
    }
    await _safeSetMpvProp(
      player,
      'demuxer-lavf-probesize',
      liveProbeSizeBytes,
    );
    await _safeSetMpvProp(
      player,
      'demuxer-lavf-analyzeduration',
      liveAnalyzeDurationSecs,
    );
    if (liveBufferProfile == LiveBufferProfile.adaptive) {
      await applyMpvAdaptiveLiveTier(player, adaptiveTier);
      return;
    }
    await _safeSetMpvProp(player, 'cache-secs', liveBufferProfile.cacheSecs);
    await _safeSetMpvProp(
      player,
      'demuxer-readahead-secs',
      liveBufferProfile.readaheadSecs,
    );
    await _safeSetMpvProp(
      player,
      'demuxer-max-bytes',
      liveBufferProfile.demuxerMaxBytes,
    );
    await _safeSetMpvProp(
      player,
      'demuxer-max-back-bytes',
      liveBufferProfile.demuxerMaxBackBytes,
    );
  }

  /// Çalışma anında oynatıcıyı kapatmadan `libmpv` canlı yayın tampon kademesini günceller.
  static Future<void> applyMpvAdaptiveLiveTier(Player player, int tier) async {
    final clamped = tier.clamp(0, 2);
    final (cacheSecs, readaheadSecs, maxBytes, maxBackBytes) = switch (clamped) {
      0 => ('3', '1.5', '12MiB', '2MiB'),
      1 => ('8', '5.0', '24MiB', '4MiB'),
      _ => ('16', '10.0', '40MiB', '6MiB'),
    };
    await _safeSetMpvProp(player, 'cache-secs', cacheSecs);
    await _safeSetMpvProp(player, 'demuxer-readahead-secs', readaheadSecs);
    await _safeSetMpvProp(player, 'demuxer-max-bytes', maxBytes);
    await _safeSetMpvProp(player, 'demuxer-max-back-bytes', maxBackBytes);
  }

  Future<void> applySubtitleAppearance(Player player) async {
    await _safeSetMpvProp(
      player,
      'sub-font-size',
      subtitleFontSize.round().toString(),
    );
    await _safeSetMpvProp(player, 'sub-pos', subtitlePos.toString());
    await _safeSetMpvProp(
      player,
      'sub-back-color',
      subtitleBackgroundBox ? '#AA000000' : '#00000000',
    );
  }

  Future<void> applyNightModeAudio(Player player) async {
    await _safeSetMpvProp(
      player,
      'af',
      nightModeAudio ? 'dynaudnorm' : '',
    );
  }

  static Future<bool> _safeSetMpvProp(
    Player player,
    String key,
    String value,
  ) async {
    try {
      final platform = player.platform;
      if (platform is NativePlayer) {
        await platform.setProperty(key, value);
        debugPrint('[AuraPlayer/mpv] applied $key=$value');
        return true;
      }
    } catch (e) {
      debugPrint('[AuraPlayer/mpv] rejected $key=$value ($e)');
    }
    return false;
  }
}

/// Canlı yayın ve ağ akışları için donma bekçisi, hızlı sessiz yeniden bağlanma
/// (`500 ms -> 1200 ms -> 2500 ms`) ve yedek M3U (`sec_N`) otomatik kanal geçişi yöneticisi.
class PlaybackWatchdog extends ChangeNotifier {
  static const String defaultUserAgent = 'VLC/3.0.20';
  static const String fallbackIptvUserAgent = 'IPTVSmartersPro';
  static const List<Duration> defaultFastLiveRetryDelays = <Duration>[
    Duration(milliseconds: 500),
    Duration(milliseconds: 1200),
    Duration(milliseconds: 2500),
  ];

  /// `media_kit` varsayılan `protocol_whitelist` ve `allowed_extensions=ALL` listesini korur;
  /// silinirse yerel/uzak `.m3u8` ve yönlendirmeli segmentler `libmpv` tarafından engellenir.
  static const String baseMpvLavfOptions =
      'seg_max_retry=5,strict=experimental,allowed_extensions=ALL,'
      'protocol_whitelist=[udp,rtp,tcp,tls,data,file,http,https,crypto]';
  static const String defaultLiveDemuxerLavfOptions =
      '$baseMpvLavfOptions,reconnect=1,reconnect_streamed=1,reconnect_delay_max=5';
  static const String defaultVodDemuxerLavfOptions =
      '$baseMpvLavfOptions,reconnect=1,reconnect_at_eof=0,reconnect_delay_max=5';
  static const String defaultDemuxerLavfOptions = defaultLiveDemuxerLavfOptions;

  final Duration stallThreshold;
  final Duration pollInterval;
  final List<Duration> retryDelays;
  final DateTime Function() _now;

  final Future<void> Function(String url) onReconnectUrl;
  final String? Function()? onBuildTsFallbackUrl;
  final bool Function()? shouldTryUserAgentFallback;
  final Future<void> Function(String url, String fallbackUserAgent)?
      onReconnectWithUserAgent;
  final MediaItem? Function()? onFindBackupChannel;
  final Future<void> Function(MediaItem backupChannel)? onSwitchToBackupChannel;
  final void Function(String message)? onNotifyUser;
  final VoidCallback? onReconnectAttempted;
  final void Function()? onExhausted;

  Timer? _pollTimer;
  Timer? _retryTimer;

  int _sessionToken = 0;
  String _activeUrl = '';
  bool _isLive = false;
  bool _isLocal = false;
  bool _isPlaying = false;
  bool _isBuffering = false;
  bool _hasProgressedOnce = false;
  bool _isReconnecting = false;
  bool _triedTsFallback = false;
  bool _triedUaFallback = false;
  bool _usedBackupChannel = false;

  /// Yedek / alternatif kanala otomatik geçiş anahtarı (iptal edildi; her zaman kapalı).
  static bool alternativeSwitchEnabled = false;
  bool _handlingFailure = false;
  bool _disposed = false;

  int _attempt = 0;
  int _consecutiveReconnects = 0;
  Duration _lastPosition = Duration.zero;
  DateTime _lastProgressAt = DateTime.now();
  String? _statusMessage;

  PlaybackWatchdog({
    required this.onReconnectUrl,
    this.onBuildTsFallbackUrl,
    this.shouldTryUserAgentFallback,
    this.onReconnectWithUserAgent,
    this.onFindBackupChannel,
    this.onSwitchToBackupChannel,
    this.onNotifyUser,
    this.onReconnectAttempted,
    this.onExhausted,
    this.stallThreshold = const Duration(seconds: 6),
    this.pollInterval = const Duration(seconds: 1),
    this.retryDelays = defaultFastLiveRetryDelays,
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  bool get isReconnecting => _isReconnecting;
  int get attemptNumber => _attempt;
  int get maxAttempts => retryDelays.length;
  int get consecutiveReconnects => _consecutiveReconnects;
  String? get statusMessage => _statusMessage;
  bool get triedTsFallback => _triedTsFallback;
  bool get triedUaFallback => _triedUaFallback;
  bool get usedBackupChannel => _usedBackupChannel;
  String get activeUrl => _activeUrl;

  void startMonitoring({
    required String activeUrl,
    required bool isLive,
    bool isLocal = false,
    bool initialTriedTsFallback = false,
    bool preserveReconnectCounter = false,
  }) {
    if (_disposed) return;
    _sessionToken++;
    _pollTimer?.cancel();
    _retryTimer?.cancel();
    _pollTimer = null;
    _retryTimer = null;

    _activeUrl = activeUrl;
    _isLive = isLive;
    _isLocal = isLocal;
    _isPlaying = true;
    _isBuffering = false;
    _hasProgressedOnce = false;
    _isReconnecting = false;
    _triedTsFallback = initialTriedTsFallback;
    _triedUaFallback = false;
    _usedBackupChannel = false;
    _handlingFailure = false;
    _attempt = 0;
    if (!preserveReconnectCounter) {
      _consecutiveReconnects = 0;
    }
    _lastPosition = Duration.zero;
    _lastProgressAt = _now();
    _statusMessage = null;

    // Yalnızca Canlı TV akışlarında donma bekçisi çalıştırılır; VOD (.mkv/.mp4) filmlerde
    // libmpv'nin HTTP Range / Cues indeks okuması ve tamponlaması yarıda kesilmez.
    if (isLive && !isLocal && activeUrl.isNotEmpty) {
      _pollTimer = Timer.periodic(pollInterval, _checkStall);
    }
    notifyListeners();
  }

  void resetConsecutiveReconnects() {
    if (_consecutiveReconnects == 0) return;
    _consecutiveReconnects = 0;
    if (!_disposed) notifyListeners();
  }

  void stopMonitoring() {
    _sessionToken++;
    _pollTimer?.cancel();
    _retryTimer?.cancel();
    _pollTimer = null;
    _retryTimer = null;
    if (_isReconnecting || _statusMessage != null) {
      _isReconnecting = false;
      _statusMessage = null;
      if (!_disposed) notifyListeners();
    }
  }

  void onPlayingChanged(bool playing) {
    if (_disposed) return;
    _isPlaying = playing;
    if (playing) {
      _lastProgressAt = _now();
    }
  }

  void onBufferingChanged(bool buffering) {
    if (_disposed) return;
    _isBuffering = buffering;
    if (_hasProgressedOnce) {
      _lastProgressAt = _now();
    }
  }

  void onPositionChanged(Duration pos) {
    if (_disposed) return;
    if (pos != _lastPosition) {
      if (pos > Duration.zero) {
        _hasProgressedOnce = true;
      }
      _lastPosition = pos;
      _lastProgressAt = _now();
      // Akış tekrar ilerlemeye başladıysa yeniden bağlanma durumunu temizle
      if (_isReconnecting && _retryTimer == null) {
        _isReconnecting = false;
        _attempt = 0;
        _statusMessage = null;
        notifyListeners();
      }
    }
  }

  void onStreamError(String error) {
    if (_disposed || _isLocal || _activeUrl.isEmpty) return;
    if (_retryTimer != null || _handlingFailure) return;
    // VOD filmlerde oynatma başladıktan sonra ufak geçici paket uyarılarında dosyayı baştan açma
    if (!_isLive && _hasProgressedOnce) return;
    _handleFailure();
  }

  void _checkStall(Timer _) {
    if (_disposed || !_isLive || _isLocal || !_isPlaying || _activeUrl.isEmpty) {
      return;
    }
    if (_retryTimer != null || _handlingFailure) return;
    final effectiveThreshold = (stallThreshold >= const Duration(seconds: 5) &&
            (!_hasProgressedOnce || _isBuffering))
        ? Duration(seconds: math.max(stallThreshold.inSeconds * 2, 20))
        : stallThreshold;
    final elapsed = _now().difference(_lastProgressAt);
    if (elapsed >= effectiveThreshold) {
      _handleFailure();
    }
  }

  bool _tryScheduleFastSilentRetry(int token) {
    if (_attempt >= retryDelays.length) return false;
    final delay = retryDelays[_attempt];
    _attempt += 1;
    _consecutiveReconnects += 1;
    _isReconnecting = true;
    _statusMessage = 'Yeniden bağlanıyor... ($_attempt/${retryDelays.length})';
    onReconnectAttempted?.call();
    notifyListeners();

    _retryTimer = Timer(delay, () {
      if (_disposed || token != _sessionToken) return;
      _retryTimer = null;
      _lastProgressAt = _now();
      unawaited(() async {
        try {
          await onReconnectUrl(_activeUrl);
        } catch (_) {
          if (!_disposed && token == _sessionToken) {
            _handlingFailure = false;
            _handleFailure();
            return;
          }
        }
        if (!_disposed && token == _sessionToken) {
          _handlingFailure = false;
        }
      }());
    });
    return true;
  }

  bool _tryAlternateLiveFormatOnce(int token) {
    if (!_isLive || _triedTsFallback) return false;
    final altUrl =
        onBuildTsFallbackUrl?.call() ?? buildAlternateLiveFormatUrl(_activeUrl);
    if (altUrl == null || altUrl.isEmpty || altUrl == _activeUrl) {
      return false;
    }
    _triedTsFallback = true;
    _activeUrl = altUrl;
    _consecutiveReconnects += 1;
    _isReconnecting = true;
    _statusMessage = altUrl.toLowerCase().contains('.m3u8')
        ? 'Yeniden bağlanıyor... (HLS yedek)'
        : 'Yeniden bağlanıyor... (MPEG-TS yedek)';
    _lastProgressAt = _now();
    onReconnectAttempted?.call();
    notifyListeners();
    unawaited(() async {
      try {
        await onReconnectUrl(altUrl);
      } catch (_) {
        if (!_disposed && token == _sessionToken) {
          _handlingFailure = false;
          _handleFailure();
          return;
        }
      }
      if (!_disposed && token == _sessionToken) {
        _handlingFailure = false;
      }
    }());
    return true;
  }

  void _handleFailure() {
    if (_disposed || _handlingFailure) return;
    _handlingFailure = true;
    final token = _sessionToken;

    // Canlı akış zaten görüntü/ilerleme üretmişse kopma anında format değiştirmeden önce
    // mevcut çalışan akışı kısa artan aralıklarla (500 ms -> 1200 ms -> 2500 ms) sessizce tazele.
    if (_isLive && _hasProgressedOnce) {
      if (_tryScheduleFastSilentRetry(token)) return;
      if (_tryAlternateLiveFormatOnce(token)) return;
    } else {
      // İlk açılışta kare alınamadıysa önce karşı canlı formatı (.ts <-> .m3u8),
      // ardından hızlı sessiz tazeleme denemelerini (500 ms -> 1200 ms -> 2500 ms) çalıştır.
      if (_tryAlternateLiveFormatOnce(token)) return;

      // Kullanıcı özel bir UA sabitlemediyse ve sunucu HTTP 403/458/401 veya boş yanıt
      // döndürdüyse tek seferlik alternatif oynatıcı kimliğiyle (IPTVSmartersPro) tekrar dene.
      if (!_triedUaFallback &&
          onReconnectWithUserAgent != null &&
          (shouldTryUserAgentFallback?.call() ?? false)) {
        _triedUaFallback = true;
        _consecutiveReconnects += 1;
        _isReconnecting = true;
        _statusMessage = 'Yeniden bağlanıyor... (Alternatif oynatıcı kimliği)';
        _lastProgressAt = _now();
        onReconnectAttempted?.call();
        notifyListeners();
        unawaited(() async {
          try {
            await onReconnectWithUserAgent!(_activeUrl, fallbackIptvUserAgent);
          } catch (_) {
            if (!_disposed && token == _sessionToken) {
              _handlingFailure = false;
              _handleFailure();
              return;
            }
          }
          if (!_disposed && token == _sessionToken) {
            _handlingFailure = false;
          }
        }());
        return;
      }

      if (_tryScheduleFastSilentRetry(token)) return;
    }

    // 3) Yedek / alternatif kanala geçiş iptal edildi (varsayılan kapalı); yalnızca mevcut kanal yeniden denenir.
    if (alternativeSwitchEnabled && _isLive && !_usedBackupChannel) {
      final backup = onFindBackupChannel?.call();
      if (backup != null &&
          backup.directStreamUrl != null &&
          backup.directStreamUrl!.isNotEmpty) {
        _usedBackupChannel = true;
        _isReconnecting = false;
        _statusMessage = null;
        _attempt = 0;
        _pollTimer?.cancel();
        _pollTimer = null;
        _handlingFailure = false;
        notifyListeners();
        onNotifyUser?.call(
          'Ana yayın yanıt vermedi. Yedek açık kanala geçildi: ${backup.title}',
        );
        unawaited(onSwitchToBackupChannel?.call(backup));
        return;
      }
    }

    // 4) Tüm sessiz kurtarma yolları tükendi -> yalnızca bu noktada hata ekranını göster
    _isReconnecting = false;
    _statusMessage = null;
    _pollTimer?.cancel();
    _pollTimer = null;
    _handlingFailure = false;
    notifyListeners();
    onExhausted?.call();
  }

  @override
  void dispose() {
    _disposed = true;
    _pollTimer?.cancel();
    _retryTimer?.cancel();
    super.dispose();
  }

  // --- Test Edilebilir Saf Yardımcılar ---

  /// Varsayılan `User-Agent: AuraTV/1.0 (LibMPV)` başlığını kaynak, öğe ve bölüm başlıklarıyla
  /// büyük/küçük harf duyarsız olarak birleştirir (daha özel başlık varsayılanı ezer).
  static Map<String, String> mergeHttpHeaders({
    Map<String, String>? sourceHeaders,
    Map<String, String>? itemHeaders,
    Map<String, String>? episodeHeaders,
  }) {
    final result = <String, String>{'User-Agent': defaultUserAgent};
    final keyByLower = <String, String>{'user-agent': 'User-Agent'};

    void applyMap(Map<String, String>? map) {
      if (map == null || map.isEmpty) return;
      for (final entry in map.entries) {
        final k = entry.key.trim();
        final v = entry.value.trim();
        if (k.isEmpty || v.isEmpty) continue;
        final lower = k.toLowerCase();
        final prevKey = keyByLower[lower];
        if (prevKey != null && prevKey != k) {
          result.remove(prevKey);
        }
        keyByLower[lower] = k;
        result[k] = v;
      }
    }

    applyMap(sourceHeaders);
    applyMap(itemHeaders);
    applyMap(episodeHeaders);
    return result;
  }

  /// Uzak akış URL'lerindeki gizli `\r`, `\n`, `\t`, görünmez karakterleri, baş/son boşlukları,
  /// eksik şema (`panel.com:8080/...` -> `http://...`) ve yol içindeki çift eğik çizgileri temizler.
  /// Yerel dosya yollarına (`C:\...`, `/storage/...`, `file://...`) dokunmaz.
  static String sanitizeStreamUrl(String rawUrl) {
    var s = rawUrl
        .replaceAll(RegExp(r'[\r\n\t\u200B-\u200D\uFEFF]'), '')
        .trim();
    if (s.isEmpty) return '';

    // Yerel dosya yollarını (Windows sürücü harfi, POSIX mutlak yol veya file://) olduğu gibi bırak
    if (s.startsWith('/') ||
        s.toLowerCase().startsWith('file://') ||
        RegExp(r'^[A-Za-z]:[\\/]').hasMatch(s)) {
      return s;
    }

    final lower = s.toLowerCase();
    if (!lower.startsWith('http://') &&
        !lower.startsWith('https://') &&
        !lower.startsWith('rtsp://') &&
        !lower.startsWith('rtmp://')) {
      if (RegExp(r'^[A-Za-z0-9.\-]+(:\d+)?/.+').hasMatch(s)) {
        s = 'http://$s';
      } else {
        return s;
      }
    }

    final schemeIdx = s.indexOf('://');
    if (schemeIdx <= 0) return s;
    final schemePrefix = s.substring(0, schemeIdx + 3);
    final rest = s.substring(schemeIdx + 3);
    final qIdx = rest.indexOf('?');
    final authorityAndPath = qIdx >= 0 ? rest.substring(0, qIdx) : rest;
    final queryPart = qIdx >= 0 ? rest.substring(qIdx) : '';

    final slashIdx = authorityAndPath.indexOf('/');
    if (slashIdx < 0) {
      return '$schemePrefix$authorityAndPath$queryPart';
    }
    final authority = authorityAndPath.substring(0, slashIdx);
    final rawPath = authorityAndPath.substring(slashIdx);
    final normalizedPath = rawPath.replaceAll(RegExp(r'/{2,}'), '/');
    return '$schemePrefix$authority$normalizedPath$queryPart';
  }

  /// Hata ekranında kullanıcıya gösterilen URL içindeki kullanıcı adı, şifre ve token
  /// bilgilerini güvenli biçimde `***` ile maskeler.
  static String maskUrlCredentials(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return '';
    final uri = Uri.tryParse(trimmed);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return trimmed;
    }
    final segs = List<String>.from(uri.pathSegments);
    if (segs.length >= 4 &&
        (segs[0].toLowerCase() == 'live' ||
            segs[0].toLowerCase() == 'movie' ||
            segs[0].toLowerCase() == 'series')) {
      segs[1] = '***';
      segs[2] = '***';
    } else if (segs.length == 3) {
      segs[0] = '***';
      segs[1] = '***';
    }

    Map<String, String>? maskedQuery;
    if (uri.queryParameters.isNotEmpty) {
      maskedQuery = <String, String>{};
      for (final e in uri.queryParameters.entries) {
        final k = e.key.toLowerCase();
        if (k.contains('pass') ||
            k.contains('user') ||
            k.contains('token') ||
            k.contains('auth') ||
            k.contains('key')) {
          maskedQuery[e.key] = '***';
        } else {
          maskedQuery[e.key] = e.value;
        }
      }
    }

    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      pathSegments: segs,
      queryParameters: (maskedQuery != null && maskedQuery.isNotEmpty)
          ? maskedQuery
          : null,
    ).toString();
  }

  /// Kaynak, öğe veya bölüm başlıklarında açıkça özel bir `User-Agent` tanımlanıp
  /// tanımlanmadığını kontrol eder.
  static bool hasCustomUserAgent({
    Map<String, String>? sourceHeaders,
    Map<String, String>? itemHeaders,
    Map<String, String>? episodeHeaders,
  }) {
    for (final map in [sourceHeaders, itemHeaders, episodeHeaders]) {
      if (map == null || map.isEmpty) continue;
      for (final entry in map.entries) {
        if (entry.key.trim().toLowerCase() == 'user-agent' &&
            entry.value.trim().isNotEmpty) {
          return true;
        }
      }
    }
    return false;
  }

  /// Birleştirilmiş HTTP başlıklarından `Referer` değerini (büyük/küçük harf duyarsız) okur.
  static String? resolveReferer(Map<String, String> headers) {
    for (final entry in headers.entries) {
      final lower = entry.key.trim().toLowerCase();
      if (lower == 'referer' || lower == 'referrer') {
        final v = entry.value.trim();
        if (v.isNotEmpty) return v;
      }
    }
    return null;
  }

  /// Birleştirilmiş HTTP başlıklarından `User-Agent` değerini (büyük/küçük harf duyarsız)
  /// okur; yoksa `VLC/3.0.20` döndürür.
  static String resolveUserAgent(Map<String, String> headers) {
    for (final entry in headers.entries) {
      if (entry.key.trim().toLowerCase() == 'user-agent') {
        final v = entry.value.trim();
        if (v.isNotEmpty) return v;
      }
    }
    return defaultUserAgent;
  }

  /// `NativePlayer` üzerinde `user-agent` özelliği ayrıca ayarlandığı için `Media.httpHeaders`
  /// içinde mükerrer `User-Agent` başlığı gönderilmesini engeller; ek başlık yoksa `null` döner.
  static Map<String, String>? stripUserAgentHeader(
    Map<String, String> headers,
  ) {
    final out = <String, String>{};
    for (final entry in headers.entries) {
      if (entry.key.trim().toLowerCase() == 'user-agent') continue;
      final k = entry.key.trim();
      final v = entry.value.trim();
      if (k.isNotEmpty && v.isNotEmpty) {
        out[k] = v;
      }
    }
    return out.isEmpty ? null : out;
  }

  /// Android, Google TV ve Windows `NativePlayer` (`libmpv`) için medya açılmadan önce uygulanacak
  /// ağ, TLS (`tls-verify=no`), `hls-bitrate=max`, yönlendirme `User-Agent` / `Referer`,
  /// çözücü ve Windows yüksek kaliteli ölçekleme/deinterlace özelliklerini üretir.
  static Map<String, String> buildNativeMpvNetworkProperties({
    Map<String, String> mergedHeaders = const {},
    VideoDecoderMode decoderMode = VideoDecoderMode.auto,
    bool isLive = true,
    String? userAgentOverride,
    bool? isAndroidOverride,
    bool? isWindowsOverride,
  }) {
    final isAndroid = isAndroidOverride ?? (!kIsWeb && Platform.isAndroid);
    final isWindows = isWindowsOverride ??
        (!kIsWeb && !isAndroid && Platform.isWindows);
    final userAgent = (userAgentOverride != null &&
            userAgentOverride.trim().isNotEmpty)
        ? userAgentOverride.trim()
        : resolveUserAgent(mergedHeaders);
    final referer = resolveReferer(mergedHeaders);
    return <String, String>{
      'tls-verify': 'no',
      'cache': 'yes',
      'cache-on-disk': 'no',
      'network-timeout': '15',
      'hls-bitrate': 'max',
      if (isLive) ...<String, String>{
        'cache-secs': '3',
        'demuxer-readahead-secs': '1.5',
      },
      'demuxer-lavf-probesize': isLive
          ? PlayerComfortPrefs.liveProbeSizeBytes
          : PlayerComfortPrefs.vodProbeSizeBytes,
      'demuxer-lavf-analyzeduration': isLive
          ? PlayerComfortPrefs.liveAnalyzeDurationSecs
          : PlayerComfortPrefs.vodAnalyzeDurationSecs,
      'demuxer-lavf-o':
          isLive ? defaultLiveDemuxerLavfOptions : defaultVodDemuxerLavfOptions,
      'user-agent': userAgent,
      'referrer': ?referer,
      'hwdec': decoderMode.mpvHwdec,
      if (isAndroid) 'vd-lavc-fast': 'yes',
      if (isWindows) ...<String, String>{
        'deinterlace': 'auto',
        'scale': 'spline36',
        'cscale': 'spline36',
        'dscale': 'mitchell',
        'correct-downscaling': 'yes',
        'dither-depth': 'auto',
      },
    };
  }

  /// `player.platform` bir `NativePlayer` ise `libmpv` ağ/TLS/çözücü özelliklerini
  /// medya açılmadan önce güvenli `try/catch` ile uygular ve uygulanan/reddedilenleri loglar.
  static Future<({List<String> applied, List<String> rejected})>
      applyNativeMpvNetworkProperties(
    Player player, {
    Map<String, String> mergedHeaders = const {},
    VideoDecoderMode decoderMode = VideoDecoderMode.auto,
    bool isLive = true,
    String? userAgentOverride,
    bool? isAndroidOverride,
    bool? isWindowsOverride,
  }) async {
    final platform = player.platform;
    if (platform is! NativePlayer) {
      return (applied: const <String>[], rejected: const <String>[]);
    }
    final props = buildNativeMpvNetworkProperties(
      mergedHeaders: mergedHeaders,
      decoderMode: decoderMode,
      isLive: isLive,
      userAgentOverride: userAgentOverride,
      isAndroidOverride: isAndroidOverride,
      isWindowsOverride: isWindowsOverride,
    );
    final applied = <String>[];
    final rejected = <String>[];
    for (final entry in props.entries) {
      try {
        await platform.setProperty(entry.key, entry.value);
        applied.add(entry.key);
        debugPrint('[AuraPlayer/mpv] applied ${entry.key}=${entry.value}');
      } catch (e) {
        rejected.add(entry.key);
        debugPrint(
          '[AuraPlayer/mpv] rejected ${entry.key}=${entry.value} ($e)',
        );
      }
    }
    return (applied: applied, rejected: rejected);
  }

  /// Canlı kanal için şifre/token barındırmayan kararlı format hafızası anahtarı üretir.
  static String buildLiveChannelFormatKey({
    required String itemId,
    String? rawUrl,
  }) {
    final trimmedId = itemId.trim();
    String hostPrefix = '';
    if (rawUrl != null && rawUrl.trim().isNotEmpty) {
      final uri = Uri.tryParse(sanitizeStreamUrl(rawUrl));
      if (uri != null &&
          uri.host.isNotEmpty &&
          uri.host != '127.0.0.1' &&
          uri.host != 'localhost') {
        hostPrefix = uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
      }
    }
    if (trimmedId.isNotEmpty) {
      return hostPrefix.isNotEmpty ? '$hostPrefix|$trimmedId' : 'id|$trimmedId';
    }
    if (rawUrl == null || rawUrl.trim().isEmpty) return '';
    final masked = maskUrlCredentials(sanitizeStreamUrl(rawUrl));
    final noExt = masked
        .replaceFirst(RegExp(r'\.(ts|m3u8)(?=\?|$)', caseSensitive: false), '')
        .replaceAll(
          RegExp(r'([?&](?:output|extension)=)(?:ts|mpegts|m3u8|hls)',
              caseSensitive: false),
          r'$1*',
        );
    return noExt.isEmpty ? '' : 'url|$noExt';
  }

  /// Oynatıcı üst/alt bilgi çubuğu için anlık çözünürlük, çözücü/motor ve format etiketi üretir
  /// (ör. `1920x1080 • EXO • .ts`, `1920x1080 • HW • .ts` veya `3840x2160 • HW • .m3u8`).
  static String formatStreamTechBadge({
    int? width,
    int? height,
    required bool isHardwareDecoded,
    String? formatShortLabel,
    String? customEngineLabel,
  }) {
    final enginePart =
        (customEngineLabel != null && customEngineLabel.trim().isNotEmpty)
            ? customEngineLabel.trim()
            : (isHardwareDecoded ? 'HW' : 'SW');
    final parts = <String>[
      if (width != null && width > 0 && height != null && height > 0)
        '${width}x$height',
      enginePart,
      if (formatShortLabel != null && formatShortLabel.trim().isNotEmpty)
        formatShortLabel.trim(),
    ];
    return parts.join(' • ');
  }

  /// Verilen canlı yayın URL'sinden mevcut akış formatını (`.ts` / `.m3u8`) algılar.
  static LiveStreamFormat? inferLiveStreamFormat(String rawUrl) {
    final trimmed = sanitizeStreamUrl(rawUrl);
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return null;
    for (final e in uri.queryParameters.entries) {
      final k = e.key.toLowerCase();
      final v = e.value.toLowerCase();
      if (k == 'output' || k == 'extension' || k == 'type') {
        if (v == 'm3u8' || v == 'hls') return LiveStreamFormat.m3u8;
        if (v == 'ts' || v == 'mpegts') return LiveStreamFormat.ts;
      }
    }
    final lowerPath = uri.path.toLowerCase();
    if (lowerPath.endsWith('.m3u8')) return LiveStreamFormat.m3u8;
    if (lowerPath.endsWith('.ts')) return LiveStreamFormat.ts;
    return null;
  }

  /// Canlı TV (Xtream ve M3U) URL'sini hedef formata (`.ts` veya `.m3u8`) dönüştürür.
  /// Yerel LAN rölesi (`127.0.0.1`), yerel dosyalar, VOD uzantıları ve statik CDN çoklu-kalite
  /// HLS manifest adları (`master.m3u8`, `index.m3u8`, `playlist.m3u8`, `chunklist*.m3u8`) korunur.
  static String applyPreferredLiveFormatUrl(
    String rawUrl,
    LiveStreamFormat preferred,
  ) {
    final trimmed = sanitizeStreamUrl(rawUrl);
    if (trimmed.isEmpty) return '';
    final uri = Uri.tryParse(trimmed);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return trimmed;
    }
    if (uri.host == '127.0.0.1' || uri.host == 'localhost') {
      return trimmed;
    }

    var changedQuery = false;
    Map<String, String>? updatedQuery;
    if (uri.queryParameters.isNotEmpty) {
      updatedQuery = <String, String>{};
      for (final e in uri.queryParameters.entries) {
        final k = e.key.toLowerCase();
        final v = e.value.toLowerCase();
        if ((k == 'output' || k == 'extension') &&
            (v == 'm3u8' || v == 'hls' || v == 'ts' || v == 'mpegts')) {
          final targetVal = preferred == LiveStreamFormat.ts ? 'ts' : 'm3u8';
          updatedQuery[e.key] = targetVal;
          if (e.value != targetVal) changedQuery = true;
        } else {
          updatedQuery[e.key] = e.value;
        }
      }
    }

    final path = uri.path;
    if (path.isEmpty || path == '/') {
      return changedQuery
          ? uri.replace(queryParameters: updatedQuery).toString()
          : trimmed;
    }

    final segs = uri.pathSegments;
    final lastSeg = segs.isNotEmpty ? segs.last.toLowerCase() : '';
    final lowerPath = path.toLowerCase();

    // Statik açık CDN HLS manifestleri (/master.m3u8, /index.m3u8, /playlist.m3u8, /chunklist*.m3u8)
    // IPTV .ts uç noktası olmadığı için zorla .ts yapılmaz.
    final isStaticHlsManifest = lastSeg == 'master.m3u8' ||
        lastSeg == 'index.m3u8' ||
        lastSeg == 'playlist.m3u8' ||
        (lastSeg.startsWith('chunklist') && lastSeg.endsWith('.m3u8'));
    if (preferred == LiveStreamFormat.ts && isStaticHlsManifest) {
      return trimmed;
    }

    String newPath = path;
    if (preferred == LiveStreamFormat.ts) {
      if (lowerPath.endsWith('.m3u8')) {
        newPath = '${path.substring(0, path.length - 5)}.ts';
      } else if (!lastSeg.contains('.') &&
          segs.length >= 4 &&
          segs.first.toLowerCase() == 'live') {
        newPath = '$path.ts';
      }
    } else {
      if (lowerPath.endsWith('.ts')) {
        newPath = '${path.substring(0, path.length - 3)}.m3u8';
      } else if (lastSeg.isNotEmpty && !lastSeg.contains('.')) {
        newPath = '$path.m3u8';
      }
    }

    if (newPath == path && !changedQuery) {
      return trimmed;
    }
    return changedQuery
        ? uri.replace(path: newPath, queryParameters: updatedQuery).toString()
        : uri.replace(path: newPath).toString();
  }

  /// Canlı TV URL'si için tek seferlik `.ts` ↔ `.m3u8` (veya uzantısız -> `.m3u8`)
  /// alternatif akış adresi üretir; query parametrelerini korur.
  static String? buildAlternateLiveFormatUrl(String rawUrl) {
    final trimmed = sanitizeStreamUrl(rawUrl);
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }
    if (uri.host == '127.0.0.1' || uri.host == 'localhost') {
      return null;
    }
    final path = uri.path;
    if (path.isEmpty || path == '/') return null;

    final segs = uri.pathSegments;
    final lowerPath = path.toLowerCase();

    if (lowerPath.endsWith('.m3u8')) {
      final swapped = '${path.substring(0, path.length - 5)}.ts';
      return uri.replace(path: swapped).toString();
    }
    if (lowerPath.endsWith('.ts')) {
      final swapped = '${path.substring(0, path.length - 3)}.m3u8';
      return uri.replace(path: swapped).toString();
    }

    // Son segmentte başka bir dosya uzantısı (.mp4, .mkv vb.) varsa dokunma
    final lastSeg =
        segs.isNotEmpty ? segs.last.toLowerCase() : '';
    if (lastSeg.isEmpty || lastSeg.contains('.')) return null;

    return uri.replace(path: '$path.m3u8').toString();
  }

  /// Verilen ağ arayüz adları içinden aktif VPN / Cloudflare WARP tünellerini ayıklar.
  static List<String> extractVpnTunnelInterfaceNames(
    Iterable<String> interfaceNames,
  ) {
    final found = <String>[];
    final seen = <String>{};
    for (final raw in interfaceNames) {
      final name = raw.trim();
      if (name.isEmpty) continue;
      final n = name.toLowerCase();
      final isVpn = n.contains('warp') ||
          n.contains('cloudflare') ||
          n == 'tun0' ||
          n == 'tun1' ||
          n.startsWith('tun') ||
          n.startsWith('utun') ||
          n.startsWith('ppp') ||
          n.startsWith('wg') ||
          n.contains('wireguard') ||
          n.contains('nordlynx') ||
          n.contains('proton') ||
          n.contains('openvpn') ||
          n.contains('wintun');
      if (isVpn && seen.add(n)) {
        found.add(name);
      }
    }
    return found;
  }

  /// Sistemdeki aktif VPN / Cloudflare WARP tünel arayüzlerini güvenli şekilde algılar.
  static Future<List<String>> detectActiveVpnTunnelNames() async {
    if (kIsWeb) return const [];
    try {
      final list = await NetworkInterface.list(includeLoopback: false);
      return extractVpnTunnelInterfaceNames(list.map((i) => i.name));
    } catch (_) {
      return const [];
    }
  }

  /// `player.stream.error` ve son `player.stream.log` kaydından kısa, okunabilir
  /// teknik teşhis satırı üretir.
  static String formatPlaybackDiagnostic({
    String? lastError,
    String? lastLog,
    String? activeUrl,
    List<String> activeTunnelNames = const [],
  }) {
    final tunnelHint = activeTunnelNames.isNotEmpty
        ? ' • Aktif VPN/WARP tüneli algılandı (${activeTunnelNames.join(', ')}): Çoğu IPTV sunucusu Cloudflare WARP / VPN açıkken yayın akışlarını engeller; kapatıp Tekrar Dene\'ye basın.'
        : '';
    String formatSuffix = '';
    if (activeUrl != null && activeUrl.trim().isNotEmpty) {
      final clean = sanitizeStreamUrl(activeUrl);
      final lowerUrl = clean.toLowerCase().split('?').first;
      final fmt = lowerUrl.endsWith('.m3u8')
          ? 'HLS (.m3u8)'
          : (lowerUrl.endsWith('.ts')
              ? 'MPEG-TS (.ts)'
              : (lowerUrl.endsWith('.mkv')
                  ? 'MKV'
                  : (lowerUrl.endsWith('.mp4') ? 'MP4' : 'HTTP Akış')));
      final masked = maskUrlCredentials(clean);
      formatSuffix = ' • Denenen: $fmt ($masked)';
    }
    final combined = '${lastError ?? ''} ${lastLog ?? ''}'.trim();
    final lower = combined.toLowerCase();
    if (lower.isEmpty) {
      return 'Sunucu akış verisi göndermedi (Bağlantı / Zaman Aşımı)$formatSuffix$tunnelHint';
    }
    if (lower.contains('458')) {
      return 'HTTP 458 (IPTV abonelik / eşzamanlı bağlantı sınırı aşıldı)$formatSuffix$tunnelHint';
    }
    if (lower.contains('403') || lower.contains('forbidden')) {
      return 'HTTP 403 (Sunucu erişimi veya User-Agent reddedildi)$formatSuffix$tunnelHint';
    }
    if (lower.contains('401') || lower.contains('unauthorized')) {
      return 'HTTP 401 (IPTV sunucusu bağlantıyı reddetti / tek hat kilidi veya VPN engeli)$formatSuffix$tunnelHint';
    }
    if (lower.contains('502') || lower.contains('503') || lower.contains('bad gateway')) {
      return 'HTTP 502/503 (Kaynak yayın sunucusu şu an yanıt vermiyor)$formatSuffix$tunnelHint';
    }
    if (lower.contains('405') || lower.contains('not allowed')) {
      return 'HTTP 405 (Sunucu bu akış formatına izin vermiyor)$formatSuffix';
    }
    if (lower.contains('404') || lower.contains('not found')) {
      return 'HTTP 404 (Kanal veya içerik akışı sunucuda bulunamadı)$formatSuffix';
    }
    if (lower.contains('tls') ||
        lower.contains('ssl') ||
        lower.contains('certificate') ||
        lower.contains('handshake')) {
      return 'TLS / Sertifika Hatası$formatSuffix';
    }
    if (lower.contains('timeout') ||
        lower.contains('timed out') ||
        lower.contains('connection refused') ||
        lower.contains('failed to resolve') ||
        lower.contains('unreachable') ||
        lower.contains('i/o error')) {
      return 'Ağ Zaman Aşımı / Sunucuya Ulaşılamadı$formatSuffix$tunnelHint';
    }
    if (lower.contains('mediacodec') ||
        lower.contains('hwdec') ||
        lower.contains('codec') ||
        lower.contains('decoder') ||
        lower.contains('unsupported format')) {
      return 'Codec / Donanım Çözücü Hatası (SW çözücüyü deneyin)$formatSuffix';
    }
    final preferred = (lastError != null && lastError.trim().isNotEmpty)
        ? lastError.trim()
        : lastLog!.trim();
    final truncated = preferred.length > 110
        ? '${preferred.substring(0, 107)}...'
        : preferred;
    return '$truncated$formatSuffix$tunnelHint';
  }

  /// Yedek M3U (`sec_N`) kanalları içinde hedef kanal adına en yakın eşleşmeyi bulur.
  static MediaItem? findBestBackupChannel(
    MediaItem target,
    List<MediaItem> secondaryChannels,
  ) {
    if (secondaryChannels.isEmpty) return null;
    final targetNorm = _normalizeChannelName(target.title);
    if (targetNorm.isEmpty) return null;
    final targetTokens = targetNorm.split(' ').where((t) => t.isNotEmpty).toSet();

    MediaItem? best;
    var bestScore = 0.0;

    for (final cand in secondaryChannels) {
      if (cand.id == target.id) continue;
      if (!cand.id.startsWith('sec_')) continue;
      final url = cand.directStreamUrl;
      if (url == null || url.trim().isEmpty) continue;

      final candNorm = _normalizeChannelName(cand.title);
      if (candNorm.isEmpty) continue;

      if (candNorm == targetNorm) return cand;

      var score = 0.0;
      final candTokens =
          candNorm.split(' ').where((t) => t.isNotEmpty).toSet();
      if (targetTokens.isNotEmpty && candTokens.isNotEmpty) {
        final inter = targetTokens.intersection(candTokens).length;
        final union = targetTokens.union(candTokens).length;
        if (union > 0) {
          score = math.max(score, inter / union);
        }
      }

      if (candNorm.contains(targetNorm) || targetNorm.contains(candNorm)) {
        final shorter = math.min(candNorm.length, targetNorm.length);
        final longer = math.max(candNorm.length, targetNorm.length);
        if (shorter >= 3 && longer > 0) {
          score = math.max(score, 0.55 + 0.35 * (shorter / longer));
        }
      }

      final lev = _levenshteinSimilarity(targetNorm, candNorm);
      score = math.max(score, lev * 0.9);

      if (score > bestScore) {
        bestScore = score;
        best = cand;
      }
    }

    return bestScore >= 0.52 ? best : null;
  }

  static String _normalizeChannelName(String raw) {
    const trFold = {
      'İ': 'i',
      'I': 'i',
      'ı': 'i',
      'Ğ': 'g',
      'ğ': 'g',
      'Ü': 'u',
      'ü': 'u',
      'Ş': 's',
      'ş': 's',
      'Ö': 'o',
      'ö': 'o',
      'Ç': 'c',
      'ç': 'c',
    };
    var s = raw;
    trFold.forEach((k, v) => s = s.replaceAll(k, v));
    s = s.toLowerCase().replaceAll('\u0307', '');
    // Ülke ön ekini temizle ("tr:", "tr |", "[tr]")
    s = s.replaceFirst(RegExp(r'^[\[\(]?\s*(tr|en|de|uk|us|fr)\s*[\]\)|:\-]+\s*'), '');
    s = s.replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
    const noise = {
      'hd',
      'fhd',
      'uhd',
      '4k',
      'sd',
      'hevc',
      'h265',
      'h264',
      'raw',
      'vip',
      'backup',
      'yedek',
      'tr',
      'turkey',
      'turkiye',
      'canli',
      'live',
      'acik',
      'yayin',
      '50fps',
      '60fps',
    };
    final kept = s
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty && !noise.contains(w))
        .toList();
    return kept.isNotEmpty ? kept.join(' ') : s;
  }

  static double _levenshteinSimilarity(String a, String b) {
    if (a == b) return 1.0;
    final maxLen = math.max(a.length, b.length);
    if (maxLen == 0) return 0.0;
    final prev = List<int>.generate(b.length + 1, (j) => j);
    final curr = List<int>.filled(b.length + 1, 0);
    for (var i = 1; i <= a.length; i++) {
      curr[0] = i;
      final ca = a.codeUnitAt(i - 1);
      for (var j = 1; j <= b.length; j++) {
        final cost = ca == b.codeUnitAt(j - 1) ? 0 : 1;
        curr[j] = math.min(
          math.min(curr[j - 1] + 1, prev[j] + 1),
          prev[j - 1] + cost,
        );
      }
      for (var j = 0; j <= b.length; j++) {
        prev[j] = curr[j];
      }
    }
    return 1.0 - (prev[b.length] / maxLen);
  }

  /// Yerel video dosyası için indirme kaydındaki veya aynı klasördeki eşleşen
  /// `.srt` / `.vtt` / `.ass` / `.ssa` yan altyazı dosyasını bulur.
  static String? findLocalSidecarSubtitle({
    required String videoFilePath,
    String? recordedSubtitlePath,
  }) {
    final recorded = recordedSubtitlePath?.trim();
    if (recorded != null && recorded.isNotEmpty && File(recorded).existsSync()) {
      return recorded;
    }

    final videoFile = File(videoFilePath);
    final dir = videoFile.parent;
    if (!dir.existsSync()) return null;

    final fileName = videoFile.uri.pathSegments.isNotEmpty
        ? videoFile.uri.pathSegments.last
        : videoFilePath.split(RegExp(r'[/\\]')).last;
    final dotIdx = fileName.lastIndexOf('.');
    final baseName = dotIdx > 0 ? fileName.substring(0, dotIdx) : fileName;
    if (baseName.isEmpty) return null;

    const exts = ['srt', 'vtt', 'ass', 'ssa'];

    // 1) Birebir aynı dosya adı (ör. film.mp4 -> film.srt)
    for (final ext in exts) {
      final candidate = '${dir.path}${Platform.pathSeparator}$baseName.$ext';
      if (File(candidate).existsSync()) return candidate;
    }

    // 2) Dil etiketli yan altyazılar (ör. film.tr.srt, film.tur.vtt, film.en.ass)
    final lowerBase = baseName.toLowerCase();
    String? preferredTr;
    String? fallbackAny;
    try {
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! File) continue;
        final name = entity.path.split(RegExp(r'[/\\]')).last;
        final lower = name.toLowerCase();
        if (!lower.startsWith('$lowerBase.')) continue;
        final extMatch = exts.any((e) => lower.endsWith('.$e'));
        if (!extMatch) continue;
        if (lower.contains('.tr.') || lower.contains('.tur.')) {
          preferredTr ??= entity.path;
        } else {
          fallbackAny ??= entity.path;
        }
      }
    } catch (_) {}

    return preferredTr ?? fallbackAny;
  }

  /// HLS/DASH akışlarında seçilebilir video kalite izlerini yüksekten düşüğe sıralar.
  static List<VideoTrack> selectableVideoTracks(List<VideoTrack> rawTracks) {
    final list = rawTracks
        .where(
          (t) =>
              t.id != 'no' &&
              t.id != 'auto' &&
              t.image != true &&
              t.albumart != true,
        )
        .toList();
    list.sort((a, b) {
      final hCmp = (b.h ?? 0).compareTo(a.h ?? 0);
      if (hCmp != 0) return hCmp;
      return (b.bitrate ?? 0).compareTo(a.bitrate ?? 0);
    });
    return list;
  }

  static String formatVideoTrackLabel(VideoTrack track) {
    final parts = <String>[];
    if (track.h != null && track.h! > 0) {
      final h = track.h!;
      parts.add(h >= 2100 ? '2160p (4K)' : '${h}p');
    } else if (track.title != null && track.title!.trim().isNotEmpty) {
      parts.add(track.title!.trim());
    } else {
      parts.add('Akış #${track.id}');
    }
    if (track.bitrate != null && track.bitrate! > 0) {
      final mbps = track.bitrate! / 1000000.0;
      parts.add(
        mbps >= 1.0
            ? '${mbps.toStringAsFixed(1)} Mbps'
            : '${(track.bitrate! / 1000).round()} kbps',
      );
    }
    if (track.fps != null && track.fps! >= 45) {
      parts.add('${track.fps!.round()} fps');
    }
    if (track.codec != null && track.codec!.trim().isNotEmpty) {
      parts.add(track.codec!.trim().toUpperCase());
    }
    return parts.join(' • ');
  }

  /// Altyazı gecikmesini `-2.0s` .. `+2.0s` aralığında güvenli fallback ile uygular.
  static Future<bool> applySubtitleDelay(Player player, double seconds) async {
    final clamped = seconds.clamp(-2.0, 2.0);
    return PlayerComfortPrefs._safeSetMpvProp(
      player,
      'sub-delay',
      clamped.toStringAsFixed(2),
    );
  }

  /// Çift altyazı (`secondary-sid`) desteğini güvenli fallback ile uygular.
  static Future<bool> applySecondarySubtitleTrack(
    Player player,
    String? trackId,
  ) async {
    final val = (trackId == null || trackId.isEmpty || trackId == 'no')
        ? 'no'
        : trackId;
    return PlayerComfortPrefs._safeSetMpvProp(player, 'secondary-sid', val);
  }

  /// Aynı canlı kanalın aktif katalogdaki alternatif/yedek kalite akışlarını
  /// (`UHD`, `4K`, `FHD`, `HEVC`, `HD`, `SD`, `Yedek` ve `BEIN`/`BIEN` gibi ufak yazım farkları dahil)
  /// kanal numarası ve alt kuşağını (`1` vs `2`, `MAX`, `HABER`) karıştırmadan bulur.
  static List<LiveChannelAlternative> findChannelQualityAlternatives(
    MediaItem current,
    List<MediaItem> pool, {
    int maxResults = 8,
  }) {
    if (pool.isEmpty) return const [];
    final targetSig = _parseLiveChannelSignature(current.title);
    if (targetSig.rootCompact.isEmpty) return const [];

    final seenIds = <String>{current.id};
    final seenUrls = <String>{
      if (current.directStreamUrl != null &&
          current.directStreamUrl!.trim().isNotEmpty)
        sanitizeStreamUrl(current.directStreamUrl!),
    };

    final matches = <LiveChannelAlternative>[];
    for (final cand in pool) {
      if (cand.kind != MediaKind.live) continue;
      if (!seenIds.add(cand.id)) continue;
      final url = cand.directStreamUrl?.trim() ?? '';
      if (url.isEmpty) continue;
      final cleanUrl = sanitizeStreamUrl(url);
      if (!seenUrls.add(cleanUrl)) continue;

      final candSig = _parseLiveChannelSignature(cand.title);
      if (candSig.rootCompact.isEmpty) continue;

      // Kanal numarası (1 vs 2) ve alt kuşak (MAX, HABER, YILDIZ vb.) birebir eşleşmeli!
      if (candSig.numbersKey != targetSig.numbersKey) continue;
      if (candSig.qualifiersKey != targetSig.qualifiersKey) continue;

      var matchedRoot = candSig.rootCompact == targetSig.rootCompact;
      if (!matchedRoot &&
          candSig.rootCompact.length >= 5 &&
          targetSig.rootCompact.length >= 5 &&
          (candSig.rootCompact.length - targetSig.rootCompact.length).abs() <=
              1) {
        matchedRoot =
            _editDistanceAtMostOne(candSig.rootCompact, targetSig.rootCompact);
      }
      if (!matchedRoot) continue;

      final qualityInfo = extractLiveQualityTag(
        cand.title,
        isSecondaryOpen: cand.id.startsWith('sec_'),
      );
      matches.add(
        LiveChannelAlternative(
          item: cand,
          qualityBadge: qualityInfo.badge,
          rankOrder: qualityInfo.rankOrder,
        ),
      );
    }

    matches.sort((a, b) {
      final rCmp = a.rankOrder.compareTo(b.rankOrder);
      if (rCmp != 0) return rCmp;
      return a.item.title.compareTo(b.item.title);
    });

    return matches.length > maxResults
        ? matches.sublist(0, maxResults)
        : matches;
  }

  /// Canlı yayında HUD içinde "Canlıya Atla" butonunun gösterilip gösterilmeyeceğini belirler:
  /// Canlı uçtan > 12 sn geri kalındığında VEYA art arda >= 2 yeniden bağlanma sonrasında `true` döner.
  static bool shouldShowJumpToLiveEdge({
    required bool isLive,
    required Duration liveOffset,
    required Duration accumulatedStallLag,
    required int consecutiveReconnects,
    Duration threshold = const Duration(seconds: 12),
  }) {
    if (!isLive) return false;
    if (consecutiveReconnects >= 2) return true;
    return liveOffset > threshold || accumulatedStallLag > threshold;
  }

  /// Hata veya log metninde doğrudan yedek akış önerisini tetikleyen HTTP `502` / `503` / `404`
  /// yanıtı olup olmadığını URL içindeki akış numaralarından (`1404.ts` vb.) etkilenmeden algılar.
  static bool isImmediateFailoverHttpError(String? rawErrorOrLog) {
    if (rawErrorOrLog == null || rawErrorOrLog.trim().isEmpty) return false;
    final stripped = rawErrorOrLog
        .replaceAll(RegExp(r'https?://\S+', caseSensitive: false), ' ')
        .toLowerCase();
    if (RegExp(
      r'\b(bad\s+gateway|service\s+unavailable|404\s+not\s+found|502\s+bad\s+gateway|503\s+service\s+unavailable)\b',
    ).hasMatch(stripped)) {
      return true;
    }
    return RegExp(
      r'(?:http(?:\s+error|\s+status|/[0-9.]+)?|status(?:\s+code)?|response(?:\s+code)?|server\s+returned)\s*[:=]?\s*(?:404|502|503)\b',
    ).hasMatch(stripped);
  }

  /// Donma/kopma anında otomatik yedek akış (Auto-Failover) için kararlılık önceliği:
  /// `HEVC` -> `FHD` -> `HD` -> `Yedek` -> `SD` -> (`Standart`) -> `4K/UHD` (en sonda).
  static int autoFailoverPriorityRank(LiveChannelAlternative alt) {
    final upperTitle = alt.item.title.toUpperCase();
    final upperBadge = alt.qualityBadge.toUpperCase();
    final combined = '$upperTitle $upperBadge';

    final isUhd4k = combined.contains('UHD') ||
        combined.contains('4K') ||
        combined.contains('2160');
    if (isUhd4k) {
      return 60;
    }

    final isSecondaryOpen = alt.item.id.startsWith('sec_') ||
        upperBadge.contains('AÇIK YAYIN');
    final isBackup = isSecondaryOpen ||
        upperTitle.contains('YEDEK') ||
        upperTitle.contains('BACKUP') ||
        upperBadge.contains('YEDEK') ||
        RegExp(r'\b(BCK|ALT)\b').hasMatch(upperTitle);

    final isHevc = combined.contains('HEVC') ||
        combined.contains('H265') ||
        combined.contains('H.265') ||
        combined.contains('X265');
    final isFhd = combined.contains('FHD') || combined.contains('1080');
    final isHd =
        RegExp(r'\bHD\b').hasMatch(combined) || combined.contains('720');
    final isSd = RegExp(r'\bSD\b').hasMatch(combined) ||
        combined.contains('480') ||
        combined.contains('576');

    if (isHevc && !isBackup) {
      if (isFhd) return 10;
      if (isHd) return 11;
      return 12;
    }
    if (isFhd && !isBackup) {
      final isRaw = combined.contains('RAW') ||
          combined.contains('50FPS') ||
          combined.contains('60FPS');
      return isRaw ? 21 : 20;
    }
    if (isHd && !isBackup) {
      return 30;
    }
    if (isBackup) {
      if (isHevc) return 40;
      if (isFhd) return 41;
      if (isHd) return 42;
      if (isSecondaryOpen) return 44;
      return 43;
    }
    if (isSd) {
      return 50;
    }
    return 55;
  }

  /// Alternatif kanal listesini Auto-Failover kararlılık sırasına (`HEVC -> FHD -> HD -> Yedek -> SD -> 4K/UHD`)
  /// göre sıralayarak yeni bir liste döndürür.
  static List<LiveChannelAlternative> rankAlternativesForAutoFailover(
    List<LiveChannelAlternative> alternatives,
  ) {
    final copy = List<LiveChannelAlternative>.from(alternatives);
    copy.sort((a, b) {
      final pCmp = autoFailoverPriorityRank(a)
          .compareTo(autoFailoverPriorityRank(b));
      if (pCmp != 0) return pCmp;
      final rCmp = a.rankOrder.compareTo(b.rankOrder);
      if (rCmp != 0) return rCmp;
      return a.item.title.compareTo(b.item.title);
    });
    return copy;
  }

  /// Kanal başlığından okunabilir kalite/yedek rozeti (`4K UHD`, `FHD HEVC`, `FHD`, `HD`, `SD`, `Yedek`) çıkarır.
  static ({String badge, int rankOrder}) extractLiveQualityTag(
    String rawTitle, {
    bool isSecondaryOpen = false,
  }) {
    final upper = rawTitle.toUpperCase();
    final isHevc = upper.contains('HEVC') || upper.contains('H265') || upper.contains('H.265');
    final isRaw = upper.contains('RAW') || upper.contains('50FPS') || upper.contains('60FPS');
    final isBackup = upper.contains('YEDEK') ||
        upper.contains('BACKUP') ||
        RegExp(r'\b(BCK|ALT)\b').hasMatch(upper);

    String base;
    int rank;
    if (upper.contains('UHD') || upper.contains('4K') || upper.contains('2160')) {
      base = '4K UHD';
      rank = 1;
    } else if (upper.contains('FHD') || upper.contains('1080')) {
      base = isHevc ? 'FHD HEVC' : (isRaw ? 'FHD RAW' : 'FHD');
      rank = isHevc ? 2 : 3;
    } else if (RegExp(r'\bHD\b').hasMatch(upper) || upper.contains('720')) {
      base = isHevc ? 'HD HEVC' : 'HD';
      rank = 4;
    } else if (RegExp(r'\bSD\b').hasMatch(upper) || upper.contains('480')) {
      base = 'SD';
      rank = 6;
    } else {
      base = isHevc ? 'HEVC' : 'Standart';
      rank = 5;
    }

    if (isSecondaryOpen) {
      return (badge: '$base • Açık Yayın', rankOrder: rank + 10);
    }
    if (isBackup) {
      return (
        badge: base == 'Standart' ? 'Yedek' : '$base • Yedek',
        rankOrder: rank + 5,
      );
    }
    return (badge: base, rankOrder: rank);
  }

  static ({
    String rootCompact,
    String numbersKey,
    String qualifiersKey,
  }) _parseLiveChannelSignature(String raw) {
    const trFold = {
      'İ': 'i',
      'I': 'i',
      'ı': 'i',
      'Ğ': 'g',
      'ğ': 'g',
      'Ü': 'u',
      'ü': 'u',
      'Ş': 's',
      'ş': 's',
      'Ö': 'o',
      'ö': 'o',
      'Ç': 'c',
      'ç': 'c',
    };
    var s = raw;
    trFold.forEach((k, v) => s = s.replaceAll(k, v));
    s = s.toLowerCase().replaceAll('\u0307', '');
    // Ülke / kategori ön ekini temizle ("tr:", "tr |", "[tr]", "vip |")
    s = s.replaceFirst(
      RegExp(r'^[\[\(]?\s*(tr|tur|uk|us|de|fr|nl|ar|az|vip|spor)\s*[\]\)|:\-]+\s*'),
      '',
    );
    // Çözünürlük tokenlarını sayı ayrıştırmasından önce kaldır ki 1080p / 4k kanal numarası sanılmasın
    s = s.replaceAll(
      RegExp(
        r'\b(2160p|1080p|1080i|720p|576p|480p|4k|uhd|fhd|hd|sd|hevc|h265|h264|x265|x264|50fps|60fps|25fps|raw)\b',
      ),
      ' ',
    );
    // Yaygın sağlayıcı yazım varyasyonlarını birleştir (BIEN / BEIN SPORT -> beinsports vb.)
    s = s
        .replaceAll(RegExp(r'\b(bien|be[i1]n)\s*sport(s)?\b'), 'beinsports')
        .replaceAll(RegExp(r'\bbe[i1]nsport(s)?\b'), 'beinsports')
        .replaceAll(RegExp(r'\bs\s+sport(s)?\b'), 'ssport')
        .replaceAll(RegExp(r'\bssports\b'), 'ssport')
        .replaceAll(RegExp(r'\ba\s+spor\b'), 'aspor')
        .replaceAll(RegExp(r'\btrt\s+spor\b'), 'trtspor')
        .replaceAll(RegExp(r'\bexxen\s+spor\b'), 'exxenspor')
        .replaceAll(RegExp(r'\btabii\s+spor\b'), 'tabiispor')
        .replaceAll(RegExp(r'\btivibu\s+spor\b'), 'tivibuspor')
        .replaceAll(RegExp(r'\bsmart\s+spor\b'), 'smartspor')
        .replaceAll(RegExp(r'\beuro\s+sport\b'), 'eurosport');

    // Bitişik numara ayrımı: "beinsports1" -> "beinsports 1"
    s = s.replaceAllMapped(
      RegExp(r'([a-z])(\d+)\b'),
      (m) => '${m.group(1)} ${m.group(2)}',
    );
    s = s.replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();

    const ignoredNoise = {
      'tr',
      'tur',
      'turkey',
      'turkiye',
      'vip',
      'yedek',
      'backup',
      'bck',
      'alt',
      'alternatif',
      'canli',
      'live',
      'acik',
      'yayin',
      'org',
      'orjinal',
      'loca',
    };
    const genericCarrierWords = {'tv', 'kanal', 'channel'};
    const subChannelQualifiers = {
      'max',
      'haber',
      'yildiz',
      'belgesel',
      'cocuk',
      'avrupa',
      'turk',
      'world',
      'extra',
      'plus',
      'iz',
      'gurme',
      'movies',
      'series',
      'premiere',
      'family',
      'action',
      'hits',
      'int',
    };

    final numbers = <String>[];
    final qualifiers = <String>{};
    final rootTokens = <String>[];

    for (final token in s.split(RegExp(r'\s+'))) {
      if (token.isEmpty || ignoredNoise.contains(token)) continue;
      if (RegExp(r'^\d+$').hasMatch(token)) {
        numbers.add(int.parse(token).toString());
      } else if (subChannelQualifiers.contains(token)) {
        qualifiers.add(token);
      } else {
        rootTokens.add(token);
      }
    }

    final nonGenericRoots =
        rootTokens.where((w) => !genericCarrierWords.contains(w)).toList();
    final effectiveRoots =
        nonGenericRoots.isNotEmpty ? nonGenericRoots : rootTokens;

    final sortedQuals = qualifiers.toList()..sort();
    return (
      rootCompact: effectiveRoots.join(),
      numbersKey: numbers.join(','),
      qualifiersKey: sortedQuals.join(','),
    );
  }

  static bool _editDistanceAtMostOne(String a, String b) {
    if (a == b) return true;
    final lenA = a.length;
    final lenB = b.length;
    if ((lenA - lenB).abs() > 1) return false;
    var i = 0;
    var j = 0;
    var edits = 0;
    while (i < lenA && j < lenB) {
      if (a.codeUnitAt(i) == b.codeUnitAt(j)) {
        i++;
        j++;
      } else {
        edits++;
        if (edits > 1) return false;
        if (lenA > lenB) {
          i++;
        } else if (lenB > lenA) {
          j++;
        } else {
          i++;
          j++;
        }
      }
    }
    if (i < lenA || j < lenB) edits++;
    return edits <= 1;
  }
}

/// Aynı canlı kanalın farklı kalite/yedek akış adayı.
class LiveChannelAlternative {
  final MediaItem item;
  final String qualityBadge;
  final int rankOrder;

  const LiveChannelAlternative({
    required this.item,
    required this.qualityBadge,
    required this.rankOrder,
  });
}

/// Canlı yayınlarda son 60 sn içinde 2+ `buffering` takılması olduğunda tampon kademesini
/// oynatıcıyı kapatmadan büyüten (`Koruma Aktif`) ve 3 dk kesintisiz akışta geri düşüren izleyici.
class AdaptiveLiveBufferTracker extends ChangeNotifier {
  final Duration stallWindow;
  final Duration smoothStepDownInterval;
  final DateTime Function() _now;
  final Future<void> Function(int tier)? onApplyTier;

  Timer? _stepDownTimer;
  final List<DateTime> _recentStalls = <DateTime>[];
  bool _enabled = false;
  bool _hasRenderedFirstFrame = false;
  bool _wasBuffering = false;
  int _tier = 0;
  bool _disposed = false;

  AdaptiveLiveBufferTracker({
    this.stallWindow = const Duration(seconds: 60),
    this.smoothStepDownInterval = const Duration(minutes: 3),
    this.onApplyTier,
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  bool get enabled => _enabled;
  int get currentTier => _tier;
  bool get isProtectionActive => _enabled && _tier > 0;

  void reset({required bool enabled}) {
    if (_disposed) return;
    _stepDownTimer?.cancel();
    _stepDownTimer = null;
    _recentStalls.clear();
    _enabled = enabled;
    _hasRenderedFirstFrame = false;
    _wasBuffering = false;
    final prevTier = _tier;
    _tier = 0;
    if (prevTier != 0) {
      notifyListeners();
    }
  }

  void onFirstFrameRendered() {
    if (_disposed) return;
    _hasRenderedFirstFrame = true;
  }

  void onBufferingChanged(bool buffering) {
    if (_disposed || !_enabled) return;
    if (buffering && !_wasBuffering && _hasRenderedFirstFrame) {
      final now = _now();
      _recentStalls.removeWhere((t) => now.difference(t) > stallWindow);
      _recentStalls.add(now);

      if (_recentStalls.length >= 2 && _tier < 2) {
        _tier = (_tier + 1).clamp(0, 2);
        _recentStalls.clear();
        final cb = onApplyTier;
        if (cb != null) {
          unawaited(cb(_tier));
        }
        notifyListeners();
      }
      if (_tier > 0) {
        _armStepDownTimer();
      }
    }
    _wasBuffering = buffering;
  }

  void _armStepDownTimer() {
    _stepDownTimer?.cancel();
    if (_disposed || !_enabled || _tier <= 0) return;
    _stepDownTimer = Timer(smoothStepDownInterval, () {
      if (_disposed || !_enabled || _tier <= 0) return;
      if (_wasBuffering) {
        _armStepDownTimer();
        return;
      }
      _tier = (_tier - 1).clamp(0, 2);
      final cb = onApplyTier;
      if (cb != null) {
        unawaited(cb(_tier));
      }
      notifyListeners();
      if (_tier > 0) {
        _armStepDownTimer();
      }
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _stepDownTimer?.cancel();
    super.dispose();
  }
}

/// Canlı yayında 45 sn içinde 3+ takılma/kopma yaşandığında veya HTTP 502/503/404 alındığında
/// `HEVC -> FHD -> HD -> Yedek -> SD` (`4K/UHD` en sonda) önceliğiyle 3 sn geri sayımlı
/// otomatik yedek akış geçişini ve 5 dakikalık başarısız URL kara listesini yöneten sınıf.
class LiveAutoFailoverController extends ChangeNotifier {
  final Duration incidentWindow;
  final int requiredIncidentCount;
  final Duration blacklistTtl;
  final int countdownSeconds;
  final Duration dedupeGap;
  final DateTime Function() _now;
  final Future<void> Function(LiveChannelAlternative target)? onCommitFailover;

  Timer? _countdownTimer;
  final List<DateTime> _incidentTimestamps = <DateTime>[];
  final Map<String, DateTime> _blacklistUntilByKey = <String, DateTime>{};

  LiveChannelAlternative? _pendingAlternative;
  MediaItem? _pendingOriginItem;
  String? _pendingOriginUrl;
  int _countdownRemaining = 0;
  bool _dismissedForCurrentSession = false;
  bool _disposed = false;

  LiveAutoFailoverController({
    this.incidentWindow = const Duration(seconds: 45),
    this.requiredIncidentCount = 3,
    this.blacklistTtl = const Duration(minutes: 5),
    this.countdownSeconds = 3,
    this.dedupeGap = const Duration(milliseconds: 650),
    this.onCommitFailover,
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  LiveChannelAlternative? get pendingAlternative => _pendingAlternative;
  int get countdownRemaining => _countdownRemaining;
  bool get isCountdownActive =>
      _pendingAlternative != null && _countdownRemaining > 0;
  bool get isDismissedForCurrentSession => _dismissedForCurrentSession;

  static Set<String> _keysForChannel({String? url, String? itemId}) {
    final keys = <String>{};
    final trimmedId = itemId?.trim() ?? '';
    if (trimmedId.isNotEmpty) {
      keys.add('id|$trimmedId');
    }
    final cleanUrl = url != null ? PlaybackWatchdog.sanitizeStreamUrl(url) : '';
    if (cleanUrl.isNotEmpty) {
      keys.add('url|$cleanUrl');
      final fmtNeutral = cleanUrl.replaceFirst(
        RegExp(r'\.(ts|m3u8)(?=\?|$)', caseSensitive: false),
        '',
      );
      if (fmtNeutral.isNotEmpty) {
        keys.add('base|$fmtNeutral');
      }
    }
    return keys;
  }

  void _pruneExpiredBlacklist(DateTime now) {
    _blacklistUntilByKey.removeWhere((_, expiresAt) => !now.isBefore(expiresAt));
  }

  /// Denenip takılan kanalı / URL'yi 5 dakika boyunca kara listeye alır.
  void blacklistChannel({String? url, String? itemId}) {
    final now = _now();
    _pruneExpiredBlacklist(now);
    final expiresAt = now.add(blacklistTtl);
    for (final k in _keysForChannel(url: url, itemId: itemId)) {
      _blacklistUntilByKey[k] = expiresAt;
    }
  }

  bool isBlacklisted({String? url, String? itemId}) {
    final now = _now();
    _pruneExpiredBlacklist(now);
    for (final k in _keysForChannel(url: url, itemId: itemId)) {
      final exp = _blacklistUntilByKey[k];
      if (exp != null && now.isBefore(exp)) return true;
    }
    return false;
  }

  /// Henüz son 5 dakikada denenip kara listeye alınmamış en stabil alternatifi seçer.
  LiveChannelAlternative? pickBestUntriedAlternative({
    required MediaItem currentItem,
    String? activeStreamUrl,
    required List<LiveChannelAlternative> alternatives,
  }) {
    if (alternatives.isEmpty) return null;
    final now = _now();
    _pruneExpiredBlacklist(now);
    final currentKeys = _keysForChannel(
      url: activeStreamUrl ?? currentItem.directStreamUrl,
      itemId: currentItem.id,
    )..addAll(_keysForChannel(url: currentItem.directStreamUrl));

    final ranked = PlaybackWatchdog.rankAlternativesForAutoFailover(alternatives);
    for (final alt in ranked) {
      final candUrl = alt.item.directStreamUrl?.trim() ?? '';
      if (candUrl.isEmpty) continue;
      final candKeys = _keysForChannel(url: candUrl, itemId: alt.item.id);
      if (candKeys.any(currentKeys.contains)) continue;
      if (candKeys.any(_blacklistUntilByKey.containsKey)) continue;
      return alt;
    }
    return null;
  }

  /// Takılma/kopma veya HTTP 502/503/404 olayını kaydeder; eşiğe ulaşıldığında 3 sn geri sayım başlatır.
  bool recordStallOrError({
    required MediaItem currentItem,
    String? activeStreamUrl,
    required List<LiveChannelAlternative> alternatives,
    bool immediateHttpError = false,
  }) {
    if (!PlaybackWatchdog.alternativeSwitchEnabled ||
        _disposed ||
        _dismissedForCurrentSession ||
        isCountdownActive) {
      return false;
    }
    final now = _now();
    _incidentTimestamps.removeWhere((t) => now.difference(t) > incidentWindow);

    if (!immediateHttpError) {
      if (_incidentTimestamps.isNotEmpty &&
          now.difference(_incidentTimestamps.last) < dedupeGap) {
        return false;
      }
      _incidentTimestamps.add(now);
      if (_incidentTimestamps.length < requiredIncidentCount) {
        return false;
      }
    }

    final target = pickBestUntriedAlternative(
      currentItem: currentItem,
      activeStreamUrl: activeStreamUrl,
      alternatives: alternatives,
    );
    if (target == null) return false;

    _incidentTimestamps.clear();
    _startCountdown(
      originItem: currentItem,
      originUrl: activeStreamUrl,
      target: target,
    );
    return true;
  }

  void _startCountdown({
    required MediaItem originItem,
    required String? originUrl,
    required LiveChannelAlternative target,
  }) {
    _countdownTimer?.cancel();
    _pendingOriginItem = originItem;
    _pendingOriginUrl = originUrl;
    _pendingAlternative = target;
    _countdownRemaining = countdownSeconds > 0 ? countdownSeconds : 1;
    notifyListeners();

    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_disposed || _pendingAlternative == null) {
        timer.cancel();
        return;
      }
      if (_countdownRemaining > 1) {
        _countdownRemaining -= 1;
        notifyListeners();
        return;
      }
      timer.cancel();
      _countdownTimer = null;
      _commitPendingNow();
    });
  }

  void _commitPendingNow() {
    final chosen = _pendingAlternative;
    if (chosen == null || _disposed) return;
    final origin = _pendingOriginItem;
    final originUrl = _pendingOriginUrl;

    // Takılan kaynak akışı (ve hedefi döngü önlemiyle) 5 dk kara listeye al
    if (origin != null) {
      blacklistChannel(url: origin.directStreamUrl, itemId: origin.id);
    }
    if (originUrl != null && originUrl.isNotEmpty) {
      blacklistChannel(url: originUrl);
    }
    blacklistChannel(
      url: chosen.item.directStreamUrl,
      itemId: chosen.item.id,
    );

    _pendingAlternative = null;
    _pendingOriginItem = null;
    _pendingOriginUrl = null;
    _countdownRemaining = 0;
    _incidentTimestamps.clear();
    notifyListeners();

    final cb = onCommitFailover;
    if (cb != null) {
      unawaited(cb(chosen));
    }
  }

  /// Kullanıcı "[İptal]" butonuna bastığında geri sayımı durdurur ve bu kanal oturumunda tekrar önermez.
  void cancelByUser() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    _pendingAlternative = null;
    _pendingOriginItem = null;
    _pendingOriginUrl = null;
    _countdownRemaining = 0;
    _incidentTimestamps.clear();
    _dismissedForCurrentSession = true;
    if (!_disposed) notifyListeners();
  }

  /// Kullanıcı manuel olarak başka bir kanala geçtiğinde oturum iptal kilidini ve sayacı sıfırlar
  /// (5 dakikalık başarısız URL kara listesini korur).
  void onManualChannelChanged() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    _pendingAlternative = null;
    _pendingOriginItem = null;
    _pendingOriginUrl = null;
    _countdownRemaining = 0;
    _incidentTimestamps.clear();
    _dismissedForCurrentSession = false;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _countdownTimer?.cancel();
    super.dispose();
  }
}
