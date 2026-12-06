import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Yerel Android Media3 (ExoPlayer) ses, altyazı veya video kalite izi özeti.
class ExoTrackInfo {
  final String id;
  final String title;
  final String language;
  final int? width;
  final int? height;
  final int? bitrate;
  final double? fps;
  final String? codec;

  const ExoTrackInfo({
    required this.id,
    this.title = '',
    this.language = '',
    this.width,
    this.height,
    this.bitrate,
    this.fps,
    this.codec,
  });

  factory ExoTrackInfo.fromMap(Map<dynamic, dynamic> map) {
    return ExoTrackInfo(
      id: '${map['id'] ?? ''}',
      title: '${map['title'] ?? ''}'.trim(),
      language: '${map['language'] ?? ''}'.trim(),
      width: (map['width'] as num?)?.toInt(),
      height: (map['height'] as num?)?.toInt(),
      bitrate: (map['bitrate'] as num?)?.toInt(),
      fps: (map['fps'] as num?)?.toDouble(),
      codec: map['codec']?.toString().trim(),
    );
  }

  String get formattedVideoLabel {
    final parts = <String>[];
    if (height != null && height! > 0) {
      parts.add(height! >= 2100 ? '2160p (4K)' : '${height!}p');
    } else if (title.isNotEmpty) {
      parts.add(title);
    } else {
      parts.add('Akış #$id');
    }
    if (bitrate != null && bitrate! > 0) {
      final mbps = bitrate! / 1000000.0;
      parts.add(
        mbps >= 1.0
            ? '${mbps.toStringAsFixed(1)} Mbps'
            : '${(bitrate! / 1000).round()} kbps',
      );
    }
    if (fps != null && fps! >= 45) {
      parts.add('${fps!.round()} fps');
    }
    if (codec != null && codec!.isNotEmpty) {
      parts.add(codec!.toUpperCase());
    }
    return parts.join(' • ');
  }
}

/// ExoPlayer aktif ses, altyazı ve uyarlanabilir video izleri durumu.
class ExoTracksSnapshot {
  final List<ExoTrackInfo> audio;
  final List<ExoTrackInfo> subtitle;
  final List<ExoTrackInfo> video;
  final String? selectedAudioId;
  final String selectedSubtitleId;
  final String selectedVideoId;

  const ExoTracksSnapshot({
    this.audio = const [],
    this.subtitle = const [],
    this.video = const [],
    this.selectedAudioId,
    this.selectedSubtitleId = 'no',
    this.selectedVideoId = 'auto',
  });

  factory ExoTracksSnapshot.fromMap(Map<dynamic, dynamic> map) {
    List<ExoTrackInfo> parseList(Object? raw) {
      if (raw is! List) return const [];
      return raw
          .whereType<Map>()
          .map(ExoTrackInfo.fromMap)
          .where((t) => t.id.isNotEmpty)
          .toList();
    }

    final videos = parseList(map['video'])
      ..sort((a, b) {
        final hCmp = (b.height ?? 0).compareTo(a.height ?? 0);
        if (hCmp != 0) return hCmp;
        return (b.bitrate ?? 0).compareTo(a.bitrate ?? 0);
      });

    return ExoTracksSnapshot(
      audio: parseList(map['audio']),
      subtitle: parseList(map['subtitle']),
      video: videos,
      selectedAudioId: map['selectedAudioId']?.toString(),
      selectedSubtitleId: map['selectedSubtitleId']?.toString() ?? 'no',
      selectedVideoId: map['selectedVideoId']?.toString() ?? 'auto',
    );
  }
}

/// `MainActivity` içindeki `AuraExoPlayerBridge` (`auratv/exoplayer` + `auratv/exoplayer_events`)
/// ile konuşan sızıntısız Dart sarmalayıcısı.
class AndroidExoPlayerController extends ChangeNotifier {
  static const String methodChannelName = 'auratv/exoplayer';
  static const String eventChannelName = 'auratv/exoplayer_events';

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;
  StreamSubscription<dynamic>? _eventSub;

  final StreamController<bool> _playingCtrl =
      StreamController<bool>.broadcast();
  final StreamController<bool> _bufferingCtrl =
      StreamController<bool>.broadcast();
  final StreamController<Duration> _positionCtrl =
      StreamController<Duration>.broadcast();
  final StreamController<double> _volumeCtrl =
      StreamController<double>.broadcast();
  final StreamController<int?> _widthCtrl =
      StreamController<int?>.broadcast();
  final StreamController<int?> _heightCtrl =
      StreamController<int?>.broadcast();
  final StreamController<bool> _bufferProtectionCtrl =
      StreamController<bool>.broadcast();
  final StreamController<Duration> _liveOffsetCtrl =
      StreamController<Duration>.broadcast();
  final StreamController<String> _errorCtrl =
      StreamController<String>.broadcast();

  int? _textureId;
  bool _playing = false;
  bool _buffering = false;
  bool _completed = false;
  bool _bufferProtectionActive = false;
  int _bufferProtectionTier = 0;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration _liveOffset = Duration.zero;
  int? _width;
  int? _height;
  double _volumePercent = 100.0;
  double _rate = 1.0;
  String _activeCueText = '';
  ExoTracksSnapshot _tracks = const ExoTracksSnapshot();
  bool _disposed = false;

  AndroidExoPlayerController({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  })  : _methodChannel = methodChannel ?? const MethodChannel(methodChannelName),
        _eventChannel = eventChannel ?? const EventChannel(eventChannelName);

  int? get textureId => _textureId;
  bool get playing => _playing;
  bool get buffering => _buffering;
  bool get completed => _completed;
  bool get bufferProtectionActive => _bufferProtectionActive;
  int get bufferProtectionTier => _bufferProtectionTier;
  Duration get position => _position;
  Duration get duration => _duration;
  Duration get liveOffset => _liveOffset;
  int? get width => _width;
  int? get height => _height;
  double get volume => _volumePercent;
  double get rate => _rate;
  String get activeCueText => _activeCueText;
  ExoTracksSnapshot get tracks => _tracks;
  bool get isDisposed => _disposed;

  Stream<bool> get playingStream => _playingCtrl.stream;
  Stream<bool> get bufferingStream => _bufferingCtrl.stream;
  Stream<bool> get bufferProtectionStream => _bufferProtectionCtrl.stream;
  Stream<Duration> get liveOffsetStream => _liveOffsetCtrl.stream;
  Stream<Duration> get positionStream => _positionCtrl.stream;
  Stream<double> get volumeStream => _volumeCtrl.stream;
  Stream<int?> get widthStream => _widthCtrl.stream;
  Stream<int?> get heightStream => _heightCtrl.stream;
  Stream<String> get errorStream => _errorCtrl.stream;

  Future<int?> initialize({
    required bool isLive,
    bool stableBuffer = false,
    String? bufferProfile,
  }) async {
    if (_disposed) return null;
    await _eventSub?.cancel();
    _eventSub = _eventChannel
        .receiveBroadcastStream()
        .listen(_handleNativeEvent, onError: (Object err) {
      if (!_disposed && !_errorCtrl.isClosed) {
        _errorCtrl.add(err.toString());
      }
    });

    final res = await _methodChannel.invokeMapMethod<String, dynamic>(
      'create',
      <String, dynamic>{
        'isLive': isLive,
        'stableBuffer': stableBuffer,
        'bufferProfile':
            bufferProfile ?? (stableBuffer ? 'stable' : 'adaptive'),
      },
    );
    final rawId = res?['textureId'];
    _textureId = rawId is num ? rawId.toInt() : int.tryParse('${rawId ?? ''}');
    if (!_disposed) notifyListeners();
    return _textureId;
  }

  Future<void> open({
    required String url,
    Map<String, String>? headers,
    required bool isLive,
    String? bufferProfile,
    int startPositionMs = 0,
    String? externalSubtitleUri,
    String? externalSubtitleLang,
  }) async {
    if (_disposed) return;
    _width = null;
    _height = null;
    _activeCueText = '';
    _completed = false;
    _bufferProtectionActive = false;
    _bufferProtectionTier = 0;
    _liveOffset = Duration.zero;
    await _methodChannel.invokeMethod<void>('open', <String, dynamic>{
      'url': url,
      'headers': headers,
      'isLive': isLive,
      'bufferProfile': ?bufferProfile,
      'startPositionMs': startPositionMs,
      'externalSubtitleUri': ?externalSubtitleUri,
      'externalSubtitleLang': ?externalSubtitleLang,
    });
    if (!_disposed) notifyListeners();
  }

  Future<void> setBufferProfile(String bufferProfile) async {
    if (_disposed) return;
    await _methodChannel
        .invokeMethod<void>('setBufferProfile', <String, dynamic>{
      'bufferProfile': bufferProfile,
    });
  }

  Future<void> play() async {
    if (_disposed) return;
    await _methodChannel.invokeMethod<void>('play');
  }

  Future<void> pause() async {
    if (_disposed) return;
    await _methodChannel.invokeMethod<void>('pause');
  }

  Future<void> playOrPause() async {
    if (_playing) {
      await pause();
    } else {
      await play();
    }
  }

  Future<void> stop() async {
    if (_disposed) return;
    try {
      await _methodChannel.invokeMethod<void>('stop');
    } catch (_) {}
  }

  Future<void> seek(Duration target) async {
    if (_disposed) return;
    final ms = target.inMilliseconds < 0 ? 0 : target.inMilliseconds;
    _position = Duration(milliseconds: ms);
    await _methodChannel.invokeMethod<void>('seekTo', <String, dynamic>{
      'ms': ms,
    });
  }

  Future<void> jumpToLiveEdge() async {
    if (_disposed) return;
    _liveOffset = Duration.zero;
    if (!_liveOffsetCtrl.isClosed) {
      _liveOffsetCtrl.add(Duration.zero);
    }
    await _methodChannel.invokeMethod<void>('jumpToLiveEdge');
    if (!_disposed) notifyListeners();
  }

  Future<void> setVolume(double volumePercent) async {
    if (_disposed) return;
    final clamped = volumePercent.clamp(0.0, 100.0);
    _volumePercent = clamped;
    if (!_volumeCtrl.isClosed) {
      _volumeCtrl.add(clamped);
    }
    await _methodChannel.invokeMethod<void>('setVolume', <String, dynamic>{
      'volume': (clamped / 100.0).clamp(0.0, 1.0),
    });
    if (!_disposed) notifyListeners();
  }

  Future<void> setRate(double speed) async {
    if (_disposed) return;
    final clamped = speed.clamp(0.25, 3.0);
    _rate = clamped;
    await _methodChannel
        .invokeMethod<void>('setPlaybackSpeed', <String, dynamic>{
      'speed': clamped,
    });
    if (!_disposed) notifyListeners();
  }

  Future<void> selectAudioTrack(String trackId) async {
    if (_disposed) return;
    await _methodChannel.invokeMethod<void>('setAudioTrack', <String, dynamic>{
      'trackId': trackId,
    });
  }

  Future<void> selectSubtitleTrack(
    String trackId, {
    String? externalUri,
    String? language,
  }) async {
    if (_disposed) return;
    await _methodChannel
        .invokeMethod<void>('setSubtitleTrack', <String, dynamic>{
      'trackId': trackId,
      'uri': ?externalUri,
      'language': ?language,
    });
  }

  Future<void> selectVideoTrack(String trackId) async {
    if (_disposed) return;
    await _methodChannel.invokeMethod<void>('setVideoTrack', <String, dynamic>{
      'trackId': trackId,
    });
  }

  @visibleForTesting
  void handleEventForTest(Map<String, dynamic> event) {
    _handleNativeEvent(event);
  }

  void _handleNativeEvent(dynamic raw) {
    if (_disposed || raw is! Map) return;
    final type = '${raw['type'] ?? ''}';

    if (raw.containsKey('playing')) {
      final nextPlaying = raw['playing'] == true;
      if (nextPlaying != _playing) {
        _playing = nextPlaying;
        if (!_playingCtrl.isClosed) _playingCtrl.add(nextPlaying);
      }
    }
    if (raw.containsKey('buffering')) {
      final nextBuf = raw['buffering'] == true;
      if (nextBuf != _buffering) {
        _buffering = nextBuf;
        if (!_bufferingCtrl.isClosed) _bufferingCtrl.add(nextBuf);
      }
    }
    if (raw.containsKey('completed')) {
      _completed = raw['completed'] == true;
    }
    if (raw.containsKey('positionMs')) {
      final posMs = (raw['positionMs'] as num?)?.toInt() ?? 0;
      _position = Duration(milliseconds: posMs < 0 ? 0 : posMs);
      if (!_positionCtrl.isClosed) _positionCtrl.add(_position);
    }
    if (raw.containsKey('durationMs')) {
      final durMs = (raw['durationMs'] as num?)?.toInt() ?? 0;
      _duration = Duration(milliseconds: durMs < 0 ? 0 : durMs);
    }
    if (raw.containsKey('liveOffsetMs')) {
      final offsetMs = (raw['liveOffsetMs'] as num?)?.toInt() ?? 0;
      final nextOffset = Duration(milliseconds: offsetMs < 0 ? 0 : offsetMs);
      if (nextOffset != _liveOffset) {
        _liveOffset = nextOffset;
        if (!_liveOffsetCtrl.isClosed) _liveOffsetCtrl.add(nextOffset);
      }
    }

    switch (type) {
      case 'videoSize':
        final w = (raw['width'] as num?)?.toInt();
        final h = (raw['height'] as num?)?.toInt();
        if (w != _width) {
          _width = w;
          if (!_widthCtrl.isClosed) _widthCtrl.add(w);
        }
        if (h != _height) {
          _height = h;
          if (!_heightCtrl.isClosed) _heightCtrl.add(h);
        }
        notifyListeners();
        break;
      case 'tracks':
        final rawTracks = raw['tracks'];
        if (rawTracks is Map) {
          _tracks = ExoTracksSnapshot.fromMap(rawTracks);
          notifyListeners();
        }
        break;
      case 'cues':
        final nextCue = '${raw['cueText'] ?? ''}'.trim();
        if (nextCue != _activeCueText) {
          _activeCueText = nextCue;
          notifyListeners();
        }
        break;
      case 'bufferProtection':
        final nextActive = raw['active'] == true;
        final nextTier = (raw['tier'] as num?)?.toInt() ?? 0;
        final changed = nextActive != _bufferProtectionActive ||
            nextTier != _bufferProtectionTier;
        _bufferProtectionActive = nextActive;
        _bufferProtectionTier = nextTier;
        if (changed) {
          if (!_bufferProtectionCtrl.isClosed) {
            _bufferProtectionCtrl.add(nextActive);
          }
          notifyListeners();
        }
        break;
      case 'error':
        final msg = '${raw['message'] ?? raw['codeName'] ?? 'ExoPlayer hatası'}';
        if (!_errorCtrl.isClosed) _errorCtrl.add(msg);
        notifyListeners();
        break;
      default:
        notifyListeners();
        break;
    }
  }

  Future<void> disposeController() async {
    if (_disposed) return;
    _disposed = true;
    await _eventSub?.cancel();
    _eventSub = null;
    try {
      await _methodChannel.invokeMethod<void>('dispose');
    } catch (_) {}
    await _playingCtrl.close();
    await _bufferingCtrl.close();
    await _positionCtrl.close();
    await _volumeCtrl.close();
    await _widthCtrl.close();
    await _heightCtrl.close();
    await _bufferProtectionCtrl.close();
    await _liveOffsetCtrl.close();
    await _errorCtrl.close();
    super.dispose();
  }
}
