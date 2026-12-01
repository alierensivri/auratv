import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../models/media_models.dart';
import '../storage/secure_vault.dart';

/// Canlı yayın bellek tamponu profilleri (`SecureVault` üzerinden kalıcı).
enum LiveBufferProfile {
  lowLatency(
    label: 'Düşük Gecikme',
    description: 'Hızlı kanal geçişi (2 sn • 8 MiB)',
    cacheSecs: '2',
    demuxerMaxBytes: '8MiB',
    demuxerMaxBackBytes: '1MiB',
  ),
  stable(
    label: 'Kararlı Mod',
    description: 'Donmaya karşı geniş tampon (12 sn • 32 MiB)',
    cacheSecs: '12',
    demuxerMaxBytes: '32MiB',
    demuxerMaxBackBytes: '4MiB',
  );

  final String label;
  final String description;
  final String cacheSecs;
  final String demuxerMaxBytes;
  final String demuxerMaxBackBytes;

  const LiveBufferProfile({
    required this.label,
    required this.description,
    required this.cacheSecs,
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

/// Oynatıcı tampon, altyazı görünümü, gece modu ve ekran oranı tercihleri.
class PlayerComfortPrefs {
  static const _kPrefsFile = 'player_prefs_v1.json';

  final LiveBufferProfile liveBufferProfile;
  final double subtitleFontSize;
  final int subtitlePos;
  final bool subtitleBackgroundBox;
  final bool nightModeAudio;
  final VideoAspectMode aspectMode;

  const PlayerComfortPrefs({
    this.liveBufferProfile = LiveBufferProfile.lowLatency,
    this.subtitleFontSize = 38.0,
    this.subtitlePos = 95,
    this.subtitleBackgroundBox = true,
    this.nightModeAudio = false,
    this.aspectMode = VideoAspectMode.fit,
  });

  PlayerComfortPrefs copyWith({
    LiveBufferProfile? liveBufferProfile,
    double? subtitleFontSize,
    int? subtitlePos,
    bool? subtitleBackgroundBox,
    bool? nightModeAudio,
    VideoAspectMode? aspectMode,
  }) {
    return PlayerComfortPrefs(
      liveBufferProfile: liveBufferProfile ?? this.liveBufferProfile,
      subtitleFontSize:
          (subtitleFontSize ?? this.subtitleFontSize).clamp(24.0, 64.0),
      subtitlePos: (subtitlePos ?? this.subtitlePos).clamp(70, 100),
      subtitleBackgroundBox:
          subtitleBackgroundBox ?? this.subtitleBackgroundBox,
      nightModeAudio: nightModeAudio ?? this.nightModeAudio,
      aspectMode: aspectMode ?? this.aspectMode,
    );
  }

  Map<String, dynamic> toJson() => {
        'liveBufferProfile': liveBufferProfile.name,
        'subtitleFontSize': subtitleFontSize,
        'subtitlePos': subtitlePos,
        'subtitleBackgroundBox': subtitleBackgroundBox,
        'nightModeAudio': nightModeAudio,
        'aspectMode': aspectMode.name,
      };

  factory PlayerComfortPrefs.fromJson(Map<String, dynamic> json) {
    final bufName = json['liveBufferProfile']?.toString() ?? '';
    final buf = LiveBufferProfile.values.firstWhere(
      (p) => p.name == bufName,
      orElse: () => LiveBufferProfile.lowLatency,
    );
    final aspectName = json['aspectMode']?.toString() ?? '';
    final aspect = VideoAspectMode.values.firstWhere(
      (a) => a.name == aspectName,
      orElse: () => VideoAspectMode.fit,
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
      liveBufferProfile: buf,
      subtitleFontSize: fontSize,
      subtitlePos: pos,
      subtitleBackgroundBox: json['subtitleBackgroundBox'] != false,
      nightModeAudio: json['nightModeAudio'] == true,
      aspectMode: aspect,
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
    await _safeSetMpvProp(player, 'hwdec', 'auto-safe');
    await _safeSetMpvProp(player, 'vd-lavc-fast', 'yes');
    await applyLiveBufferProfile(player, isLive: isLive);
    await applySubtitleAppearance(player);
    await applyNightModeAudio(player);
  }

  Future<void> applyLiveBufferProfile(
    Player player, {
    required bool isLive,
  }) async {
    if (!isLive) return;
    await _safeSetMpvProp(player, 'demuxer-lavf-probesize', '400000');
    await _safeSetMpvProp(player, 'demuxer-lavf-analyzeduration', '0.6');
    await _safeSetMpvProp(player, 'cache-secs', liveBufferProfile.cacheSecs);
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
        return true;
      }
    } catch (_) {}
    return false;
  }
}

/// Canlı yayın ve ağ akışları için donma bekçisi, kademeli yeniden bağlanma (`2s`, `4s`, `8s`)
/// ve yedek M3U (`sec_N`) otomatik kanal geçişi yöneticisi.
class PlaybackWatchdog extends ChangeNotifier {
  static const String defaultUserAgent = 'AuraTV/1.0 (LibMPV)';

  final Duration stallThreshold;
  final Duration pollInterval;
  final List<Duration> retryDelays;
  final DateTime Function() _now;

  final Future<void> Function(String url) onReconnectUrl;
  final String? Function()? onBuildTsFallbackUrl;
  final MediaItem? Function()? onFindBackupChannel;
  final Future<void> Function(MediaItem backupChannel)? onSwitchToBackupChannel;
  final void Function(String message)? onNotifyUser;

  Timer? _pollTimer;
  Timer? _retryTimer;

  int _sessionToken = 0;
  String _activeUrl = '';
  bool _isLive = false;
  bool _isLocal = false;
  bool _isPlaying = false;
  bool _isReconnecting = false;
  bool _triedTsFallback = false;
  bool _usedBackupChannel = false;
  bool _handlingFailure = false;
  bool _disposed = false;

  int _attempt = 0;
  Duration _lastPosition = Duration.zero;
  DateTime _lastProgressAt = DateTime.now();
  String? _statusMessage;

  PlaybackWatchdog({
    required this.onReconnectUrl,
    this.onBuildTsFallbackUrl,
    this.onFindBackupChannel,
    this.onSwitchToBackupChannel,
    this.onNotifyUser,
    this.stallThreshold = const Duration(seconds: 6),
    this.pollInterval = const Duration(seconds: 1),
    this.retryDelays = const [
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 8),
    ],
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  bool get isReconnecting => _isReconnecting;
  int get attemptNumber => _attempt;
  int get maxAttempts => retryDelays.length;
  String? get statusMessage => _statusMessage;
  bool get triedTsFallback => _triedTsFallback;
  bool get usedBackupChannel => _usedBackupChannel;
  String get activeUrl => _activeUrl;

  void startMonitoring({
    required String activeUrl,
    required bool isLive,
    bool isLocal = false,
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
    _isReconnecting = false;
    _triedTsFallback = false;
    _usedBackupChannel = false;
    _handlingFailure = false;
    _attempt = 0;
    _lastPosition = Duration.zero;
    _lastProgressAt = _now();
    _statusMessage = null;

    if (!isLocal && activeUrl.isNotEmpty) {
      _pollTimer = Timer.periodic(pollInterval, _checkStall);
    }
    notifyListeners();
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

  void onPositionChanged(Duration pos) {
    if (_disposed) return;
    if (pos != _lastPosition) {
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
    _handleFailure();
  }

  void _checkStall(Timer _) {
    if (_disposed || _isLocal || !_isPlaying || _activeUrl.isEmpty) return;
    if (_retryTimer != null || _handlingFailure) return;
    final elapsed = _now().difference(_lastProgressAt);
    if (elapsed >= stallThreshold) {
      _handleFailure();
    }
  }

  void _handleFailure() {
    if (_disposed || _handlingFailure) return;
    _handlingFailure = true;
    final token = _sessionToken;

    // 1) Canlı TV Xtream .ts -> .m3u8 tek seferlik hızlı yedeği koru
    if (_isLive && !_triedTsFallback) {
      final hlsUrl = onBuildTsFallbackUrl?.call();
      if (hlsUrl != null && hlsUrl.isNotEmpty && hlsUrl != _activeUrl) {
        _triedTsFallback = true;
        _activeUrl = hlsUrl;
        _isReconnecting = true;
        _statusMessage = 'Yeniden bağlanıyor... (HLS yedek)';
        _lastProgressAt = _now();
        notifyListeners();
        unawaited(() async {
          try {
            await onReconnectUrl(hlsUrl);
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
    }

    // 2) Kademeli bekleme (2s, 4s, 8s — en fazla 3 deneme)
    if (_attempt < retryDelays.length) {
      final delay = retryDelays[_attempt];
      _attempt += 1;
      _isReconnecting = true;
      _statusMessage = 'Yeniden bağlanıyor... ($_attempt/${retryDelays.length})';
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
      return;
    }

    // 3) Ana hat tüm denemelerde başarısızsa yedek M3U (sec_N) kanalına otomatik düş
    if (_isLive && !_usedBackupChannel) {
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

    // 4) Tüm kurtarma yolları tükendi
    _isReconnecting = false;
    _statusMessage = null;
    _pollTimer?.cancel();
    _pollTimer = null;
    _handlingFailure = false;
    notifyListeners();
    onNotifyUser?.call('Yayın bağlantısı yeniden kurulamadı.');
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
}
