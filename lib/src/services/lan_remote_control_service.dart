import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../models/media_models.dart';
import '../storage/secure_vault.dart';
import 'lan_stream_relay_service.dart';

class LanRemotePeer {
  final String instanceId;
  final String deviceName;
  final String platform;
  final String hostIp;
  final int port;
  final DateTime lastSeen;
  final bool isManual;

  const LanRemotePeer({
    required this.instanceId,
    required this.deviceName,
    required this.platform,
    required this.hostIp,
    required this.port,
    required this.lastSeen,
    this.isManual = false,
  });

  String get endpointKey => '$hostIp:$port';
  String get baseUrl => 'http://$hostIp:$port';

  LanRemotePeer copyWith({
    String? instanceId,
    String? deviceName,
    String? platform,
    String? hostIp,
    int? port,
    DateTime? lastSeen,
    bool? isManual,
  }) {
    return LanRemotePeer(
      instanceId: instanceId ?? this.instanceId,
      deviceName: deviceName ?? this.deviceName,
      platform: platform ?? this.platform,
      hostIp: hostIp ?? this.hostIp,
      port: port ?? this.port,
      lastSeen: lastSeen ?? this.lastSeen,
      isManual: isManual ?? this.isManual,
    );
  }

  factory LanRemotePeer.fromBeaconJson(
    Map<String, dynamic> json, {
    required String fallbackHostIp,
  }) {
    final rawHost = (json['hostIp']?.toString() ?? '').trim();
    final host =
        (rawHost.isEmpty || rawHost == '0.0.0.0' || rawHost == '127.0.0.1')
            ? fallbackHostIp
            : rawHost;
    return LanRemotePeer(
      instanceId: json['instanceId']?.toString() ?? '$host:manual',
      deviceName: json['deviceName']?.toString() ?? 'AuraTV Cihazı',
      platform: json['platform']?.toString() ?? 'unknown',
      hostIp: host,
      port: int.tryParse('${json['port'] ?? ''}') ??
          LanRemoteControlService.defaultHttpPort,
      lastSeen: DateTime.now(),
    );
  }
}

class LanRemotePlaybackStatus {
  final bool hasActivePlayer;
  final bool playing;
  final String? itemId;
  final String? title;
  final String? subtitle;
  final String? kind;
  final int positionSeconds;
  final int durationSeconds;
  final double volume;

  const LanRemotePlaybackStatus({
    this.hasActivePlayer = false,
    this.playing = false,
    this.itemId,
    this.title,
    this.subtitle,
    this.kind,
    this.positionSeconds = 0,
    this.durationSeconds = 0,
    this.volume = 100.0,
  });

  Map<String, dynamic> toJson() => {
        'hasActivePlayer': hasActivePlayer,
        'playing': playing,
        if (itemId != null) 'itemId': itemId,
        if (title != null) 'title': title,
        if (subtitle != null) 'subtitle': subtitle,
        if (kind != null) 'kind': kind,
        'positionSeconds': positionSeconds,
        'durationSeconds': durationSeconds,
        'volume': volume,
      };

  factory LanRemotePlaybackStatus.fromJson(Map<String, dynamic> json) {
    return LanRemotePlaybackStatus(
      hasActivePlayer: json['hasActivePlayer'] == true,
      playing: json['playing'] == true,
      itemId: json['itemId']?.toString(),
      title: json['title']?.toString(),
      subtitle: json['subtitle']?.toString(),
      kind: json['kind']?.toString(),
      positionSeconds: int.tryParse('${json['positionSeconds'] ?? ''}') ?? 0,
      durationSeconds: int.tryParse('${json['durationSeconds'] ?? ''}') ?? 0,
      volume: (json['volume'] as num?)?.toDouble() ?? 100.0,
    );
  }
}

class LanRemoteHealthStatus {
  final bool ok;
  final String deviceName;
  final String platform;
  final String version;
  final int port;

  const LanRemoteHealthStatus({
    required this.ok,
    required this.deviceName,
    required this.platform,
    required this.version,
    required this.port,
  });

  factory LanRemoteHealthStatus.fromJson(
    Map<String, dynamic> json, {
    required int fallbackPort,
  }) {
    return LanRemoteHealthStatus(
      ok: json['ok'] == true,
      deviceName: json['deviceName']?.toString() ?? 'AuraTV Cihazı',
      platform: json['platform']?.toString() ?? 'unknown',
      version: json['version']?.toString() ?? '1.3.3',
      port: int.tryParse('${json['port'] ?? ''}') ?? fallbackPort,
    );
  }
}

class LanRemotePeerInfo {
  final String instanceId;
  final String deviceName;
  final String platform;
  final int port;
  final LanRemotePlaybackStatus playback;
  final String? issuedToken;

  const LanRemotePeerInfo({
    required this.instanceId,
    required this.deviceName,
    required this.platform,
    required this.port,
    required this.playback,
    this.issuedToken,
  });

  factory LanRemotePeerInfo.fromJson(Map<String, dynamic> json) {
    final pbRaw = json['playback'];
    return LanRemotePeerInfo(
      instanceId: json['instanceId']?.toString() ?? '',
      deviceName: json['deviceName']?.toString() ?? 'AuraTV Cihazı',
      platform: json['platform']?.toString() ?? 'unknown',
      port: int.tryParse('${json['port'] ?? ''}') ??
          LanRemoteControlService.defaultHttpPort,
      playback: pbRaw is Map
          ? LanRemotePlaybackStatus.fromJson(Map<String, dynamic>.from(pbRaw))
          : const LanRemotePlaybackStatus(),
      issuedToken: json['token']?.toString(),
    );
  }
}

class LanRemotePlayRequest {
  final MediaItem item;
  final String streamUrl;
  final EpisodeItem? episode;
  final int startPositionSeconds;
  final List<DownloadQualityOption>? qualityVariants;
  final List<SubtitleSearchResult>? remoteSubtitles;
  final Map<String, String>? httpHeaders;

  const LanRemotePlayRequest({
    required this.item,
    required this.streamUrl,
    this.episode,
    this.startPositionSeconds = 0,
    this.qualityVariants,
    this.remoteSubtitles,
    this.httpHeaders,
  });

  Map<String, dynamic> toJson() => {
        'item': item.toJson(),
        'streamUrl': streamUrl,
        if (episode != null) 'episode': episode!.toJson(),
        'startPositionSeconds': startPositionSeconds,
        if (qualityVariants != null && qualityVariants!.isNotEmpty)
          'qualityVariants': qualityVariants!.map((q) => q.toJson()).toList(),
        if (remoteSubtitles != null && remoteSubtitles!.isNotEmpty)
          'remoteSubtitles': remoteSubtitles!.map((s) => s.toJson()).toList(),
        if (httpHeaders != null && httpHeaders!.isNotEmpty)
          'httpHeaders': httpHeaders,
      };

  factory LanRemotePlayRequest.fromJson(Map<String, dynamic> json) {
    final itemRaw = json['item'];
    if (itemRaw is! Map) {
      throw const FormatException('Eksik medya öğesi (item).');
    }
    final baseItem = MediaItem.fromJson(Map<String, dynamic>.from(itemRaw));
    final epRaw = json['episode'];
    final episode = epRaw is Map
        ? EpisodeItem.fromJson(Map<String, dynamic>.from(epRaw))
        : null;
    final rawQualities = json['qualityVariants'];
    final qualityVariants = rawQualities is List
        ? rawQualities
            .whereType<Map>()
            .map(
              (m) => DownloadQualityOption.fromJson(
                Map<String, dynamic>.from(m),
              ),
            )
            .toList()
        : baseItem.qualityVariants;
    final rawSubs = json['remoteSubtitles'];
    final remoteSubtitles = rawSubs is List
        ? rawSubs
            .whereType<Map>()
            .map(
              (m) => SubtitleSearchResult.fromJson(
                Map<String, dynamic>.from(m),
              ),
            )
            .toList()
        : baseItem.remoteSubtitles;
    final rawHeaders = json['httpHeaders'];
    final headers = rawHeaders is Map
        ? {
            for (final e in rawHeaders.entries)
              if (e.value != null) e.key.toString(): e.value.toString(),
          }
        : baseItem.httpHeaders;

    final mergedItem = baseItem.copyWith(
      qualityVariants: qualityVariants,
      remoteSubtitles: remoteSubtitles,
      httpHeaders: headers,
    );
    final url = (json['streamUrl']?.toString() ?? '').trim();
    return LanRemotePlayRequest(
      item: mergedItem,
      streamUrl: url.isNotEmpty ? url : (mergedItem.directStreamUrl ?? ''),
      episode: episode,
      startPositionSeconds:
          int.tryParse('${json['startPositionSeconds'] ?? ''}') ?? 0,
      qualityVariants: qualityVariants,
      remoteSubtitles: remoteSubtitles,
      httpHeaders: headers,
    );
  }
}

class LanRemoteCommand {
  final String command;
  final int? deltaSeconds;
  final int? positionSeconds;
  final double? volume;

  const LanRemoteCommand({
    required this.command,
    this.deltaSeconds,
    this.positionSeconds,
    this.volume,
  });

  factory LanRemoteCommand.fromJson(Map<String, dynamic> json) {
    return LanRemoteCommand(
      command: (json['command']?.toString() ?? '').trim(),
      deltaSeconds: int.tryParse('${json['deltaSeconds'] ?? ''}'),
      positionSeconds: int.tryParse('${json['positionSeconds'] ?? ''}'),
      volume: (json['volume'] as num?)?.toDouble(),
    );
  }
}

/// Açık olan `AuraPlayerScreen` örneğiyle alıcı sunucusu arasındaki köprü.
class LanRemoteActivePlayerBridge {
  final LanRemotePlaybackStatus Function() getStatus;
  final Future<void> Function(LanRemotePlayRequest request) onReplacePlayback;
  final Future<void> Function(LanRemoteCommand command) onCommand;

  const LanRemoteActivePlayerBridge({
    required this.getStatus,
    required this.onReplacePlayback,
    required this.onCommand,
  });
}

class LanRemoteException implements Exception {
  final String message;
  final int? statusCode;

  const LanRemoteException(this.message, {this.statusCode});

  bool get isUnauthorized => statusCode == 401;

  @override
  String toString() => message;
}

/// Yerel Ağ (LAN) Uzaktan Yayın Gönderme ve Mini Uzaktan Kumanda servisi.
///
/// - Alıcı (TV / PC): Yerel `HttpServer` (varsayılan port `49225`) + UDP broadcast
///   beacon (port `49226`, multicast izni gerektirmez).
/// - Güvenlik: 6 haneli eşleşme PIN'i (salted SHA-256) ve eşleşme sonrası
///   `Authorization: Bearer <token>` doğrulaması; yetkisiz tüm istekler `401` döner.
/// - Gönderici (Telefon / PC): Otomatik LAN keşfi + manuel `IP:Port`, `/remote/info`,
///   `/remote/play` ve `/remote/command` çağrıları.
class LanRemoteControlService extends ChangeNotifier {
  static const int defaultHttpPort = 49225;
  static const int discoveryUdpPort = 49226;
  static const String protocolVersion = '1.3.3';
  static const String _beaconType = 'auratv_remote_beacon';
  static const String _byeType = 'auratv_remote_bye';

  static const Set<String> supportedCommands = {
    'togglePlay',
    'seekDelta',
    'seekTo',
    'setVolume',
    'nextChannel',
    'prevChannel',
    'stop',
  };

  final SecureVault _vault;
  final Dio _dio;
  final String instanceId;
  final String deviceName;
  final String platformLabel;

  HttpServer? _httpServer;
  RawDatagramSocket? _udpSocket;
  Timer? _beaconTimer;
  Timer? _pruneTimer;

  bool _receiverEnabled = false;
  String? _localLanIp;
  List<({String interfaceName, String ip})> _candidateLanIps = const [];
  String? _receiverBindError;
  String _receiverPin = '';
  String _pinSalt = '';
  String _pinHash = '';
  final Set<String> _issuedTokens = <String>{};
  final Map<String, String> _pairedPeerTokens = <String, String>{};
  final Map<String, LanRemotePeer> _discovered = <String, LanRemotePeer>{};

  LanRemoteActivePlayerBridge? _activePlayerBridge;
  Future<void> Function(LanRemotePlayRequest request)? onIncomingPlayRequest;
  Future<void> Function(LanRemoteCommand command)? onUnhandledCommand;

  LanRemoteControlService({
    required this._vault,
    Dio? dio,
    String? instanceId,
    String? deviceName,
    String? platformLabel,
  })  : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 5),
                receiveTimeout: const Duration(seconds: 6),
                sendTimeout: const Duration(seconds: 5),
              ),
            ),
        instanceId = instanceId ?? _randomHex(8),
        deviceName = deviceName ?? _detectDeviceName(),
        platformLabel = platformLabel ?? _detectPlatformLabel();

  bool get receiverEnabled => _receiverEnabled;
  bool get isReceiverRunning => _httpServer != null;
  int? get receiverPort => _httpServer?.port;
  String? get receiverBindAddress => _httpServer?.address.address;
  String? get receiverBindError => _receiverBindError;
  String? get localLanIp => _localLanIp;
  List<({String interfaceName, String ip})> get candidateLanIps =>
      List.unmodifiable(_candidateLanIps);
  List<String> get candidateLanEndpoints {
    final port = _httpServer?.port ?? defaultHttpPort;
    if (_candidateLanIps.isEmpty) {
      final single = _localLanIp;
      if (single != null && single.isNotEmpty && single != '127.0.0.1') {
        return <String>['$single:$port'];
      }
      return const <String>[];
    }
    return [
      for (final entry in _candidateLanIps)
        '${entry.interfaceName}: ${entry.ip}:$port',
    ];
  }
  String get receiverPin => _receiverPin;
  int get pairedClientCount => _issuedTokens.length;

  String? get receiverEndpoint => (_httpServer != null)
      ? '${_localLanIp ?? '0.0.0.0'}:${_httpServer!.port}'
      : null;

  List<LanRemotePeer> get discoveredPeers => _discovered.values.toList()
    ..sort((a, b) => b.lastSeen.compareTo(a.lastSeen));

  bool hasSavedTokenForPeer(LanRemotePeer peer) {
    return _lookupSavedToken(peer) != null;
  }

  /// Sanal adaptörleri eleyerek gerçek LAN IPv4 adaylarını yeniden tarar.
  Future<void> refreshNetworkInterfaces() async {
    if (kIsWeb) return;
    final entries = await LanStreamRelayService.listLocalLanIpv4Entries();
    _candidateLanIps = entries;
    _localLanIp = entries.isNotEmpty ? entries.first.ip : null;
    notifyListeners();
  }

  /// Kasadaki PIN ve eşleştirilmiş token'ları yükler; PIN yoksa güvenli 6 haneli PIN üretir.
  Future<void> initialize({
    bool? startReceiverImmediately,
    bool startDiscoveryImmediately = true,
    int receiverPort = defaultHttpPort,
  }) async {
    await _loadSecrets();
    if (!kIsWeb) {
      await refreshNetworkInterfaces();
    }
    if (startDiscoveryImmediately && !kIsWeb) {
      await startDiscovery();
    }
    if (startReceiverImmediately == true && !kIsWeb) {
      await startReceiver(port: receiverPort);
    }
    notifyListeners();
  }

  void registerActivePlayer(LanRemoteActivePlayerBridge bridge) {
    _activePlayerBridge = bridge;
  }

  void unregisterActivePlayer(LanRemoteActivePlayerBridge bridge) {
    if (identical(_activePlayerBridge, bridge)) {
      _activePlayerBridge = null;
    }
  }

  Future<void> _loadSecrets() async {
    final map = await _vault.loadLanRemoteSecrets();
    final savedPin = map['receiverPin']?.toString() ?? '';
    final savedSalt = map['pinSalt']?.toString() ?? '';
    final savedHash = map['pinHash']?.toString() ?? '';
    final issuedRaw = map['issuedTokens'];
    final peerTokensRaw = map['pairedPeerTokens'];

    _issuedTokens.clear();
    if (issuedRaw is List) {
      for (final item in issuedRaw) {
        final s = item?.toString().trim() ?? '';
        if (s.isNotEmpty) _issuedTokens.add(s);
      }
    }

    _pairedPeerTokens.clear();
    if (peerTokensRaw is Map) {
      for (final e in peerTokensRaw.entries) {
        final k = e.key.toString().trim();
        final v = e.value?.toString().trim() ?? '';
        if (k.isNotEmpty && v.isNotEmpty) {
          _pairedPeerTokens[k] = v;
        }
      }
    }

    if (savedPin.length == 6 &&
        savedSalt.isNotEmpty &&
        savedHash.isNotEmpty &&
        SecureVault.verifyPin(
          inputPin: savedPin,
          salt: savedSalt,
          expectedHash: savedHash,
        )) {
      _receiverPin = savedPin;
      _pinSalt = savedSalt;
      _pinHash = savedHash;
    } else {
      _generateNewPinInMemory();
      await _persistSecrets();
    }
  }

  void _generateNewPinInMemory() {
    final rnd = Random.secure();
    final code = List<int>.generate(6, (_) => rnd.nextInt(10)).join();
    final hashed = SecureVault.hashPin(code);
    _receiverPin = code;
    _pinSalt = hashed.salt;
    _pinHash = hashed.hash;
  }

  Future<void> _persistSecrets() async {
    await _vault.saveLanRemoteSecrets({
      'receiverPin': _receiverPin,
      'pinSalt': _pinSalt,
      'pinHash': _pinHash,
      'issuedTokens': _issuedTokens.toList(),
      'pairedPeerTokens': _pairedPeerTokens,
    });
  }

  /// Alıcı PIN'ini yeniler ve önceden eşleştirilmiş tüm token'ları iptal eder.
  Future<String> regeneratePin() async {
    _generateNewPinInMemory();
    _issuedTokens.clear();
    await _persistSecrets();
    notifyListeners();
    return _receiverPin;
  }

  /// Hem gelen hem giden tüm eşleştirilmiş cihaz token'larını temizler.
  Future<void> clearAllPairings() async {
    _issuedTokens.clear();
    _pairedPeerTokens.clear();
    await _persistSecrets();
    notifyListeners();
  }

  // --- Alıcı HTTP Sunucusu ---

  Future<int?> startReceiver({
    int port = defaultHttpPort,
    InternetAddress? bindAddress,
  }) async {
    if (kIsWeb) return null;
    if (_receiverPin.isEmpty) {
      await _loadSecrets();
    }
    await refreshNetworkInterfaces();

    if (_httpServer == null) {
      // Varsayılan olarak kesinlikle 0.0.0.0 (InternetAddress.anyIPv4) dinlenir;
      // port doluysa hata yutulmaz, Ayarlar ekranındaki LAN kartında görünür kılınır.
      final addr = bindAddress ?? InternetAddress.anyIPv4;
      try {
        _httpServer = await HttpServer.bind(addr, port, shared: true);
        _receiverBindError = null;
      } catch (e) {
        _httpServer = null;
        _receiverEnabled = false;
        _receiverBindError =
            'Port $port (${addr.address}:$port) açılamadı: $e';
        notifyListeners();
        return null;
      }
      _httpServer!.listen(
        _handleHttpRequest,
        onError: (_) {},
      );
    }

    _receiverBindError = null;
    _receiverEnabled = true;
    _startBeaconing();
    notifyListeners();
    return _httpServer?.port;
  }

  Future<void> stopReceiver() async {
    _receiverEnabled = false;
    _receiverBindError = null;
    _beaconTimer?.cancel();
    _beaconTimer = null;
    _sendByePacket();
    final srv = _httpServer;
    _httpServer = null;
    if (srv != null) {
      try {
        await srv.close(force: true);
      } catch (_) {}
    }
    notifyListeners();
  }

  Future<void> setReceiverEnabled(bool enabled) async {
    if (enabled) {
      await startReceiver();
    } else {
      await stopReceiver();
    }
  }

  Future<void> _handleHttpRequest(HttpRequest request) async {
    request.response.headers
        .set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');
    request.response.headers.set('Cache-Control', 'no-store');

    final path = request.uri.path;
    if (path == '/health' && request.method == 'GET') {
      request.response.statusCode = HttpStatus.ok;
      request.response.write(
        jsonEncode({
          'ok': true,
          'instanceId': instanceId,
          'deviceName': deviceName,
          'platform': platformLabel,
          'version': protocolVersion,
          'port': _httpServer?.port ?? defaultHttpPort,
        }),
      );
      await request.response.close();
      return;
    }

    if (!path.startsWith('/remote/')) {
      request.response.statusCode = HttpStatus.notFound;
      request.response.write(jsonEncode({'error': 'not_found'}));
      await request.response.close();
      return;
    }

    final auth = _authenticateRequest(request);
    if (!auth.authorized) {
      request.response.statusCode = HttpStatus.unauthorized;
      request.response.write(
        jsonEncode({
          'error': 'unauthorized',
          'message': 'Geçerli 6 haneli PIN veya eşleşme anahtarı gerekli.',
        }),
      );
      await request.response.close();
      return;
    }

    try {
      if (path == '/remote/info' && request.method == 'GET') {
        String? newlyIssuedToken;
        if (auth.viaPin) {
          newlyIssuedToken = _randomHex(32);
          _issuedTokens.add(newlyIssuedToken);
          await _persistSecrets();
          notifyListeners();
        }
        final playback = _activePlayerBridge?.getStatus() ??
            const LanRemotePlaybackStatus();
        request.response.statusCode = HttpStatus.ok;
        request.response.write(
          jsonEncode({
            'ok': true,
            'instanceId': instanceId,
            'deviceName': deviceName,
            'platform': platformLabel,
            'port': _httpServer?.port ?? defaultHttpPort,
            'playback': playback.toJson(),
            'token': ?newlyIssuedToken,
          }),
        );
        await request.response.close();
        return;
      }

      if (path == '/remote/play' && request.method == 'POST') {
        final rawBody = await utf8.decoder.bind(request).join();
        final decoded = jsonDecode(rawBody);
        if (decoded is! Map) {
          request.response.statusCode = HttpStatus.badRequest;
          request.response.write(jsonEncode({'error': 'invalid_payload'}));
          await request.response.close();
          return;
        }
        final playReq = LanRemotePlayRequest.fromJson(
          Map<String, dynamic>.from(decoded),
        );
        if (playReq.streamUrl.isEmpty) {
          request.response.statusCode = HttpStatus.badRequest;
          request.response.write(jsonEncode({'error': 'missing_stream_url'}));
          await request.response.close();
          return;
        }

        if (_activePlayerBridge != null) {
          await _activePlayerBridge!.onReplacePlayback(playReq);
        } else if (onIncomingPlayRequest != null) {
          await onIncomingPlayRequest!(playReq);
        } else {
          request.response.statusCode = HttpStatus.serviceUnavailable;
          request.response.write(
            jsonEncode({'error': 'receiver_ui_not_ready'}),
          );
          await request.response.close();
          return;
        }

        String? newlyIssuedToken;
        if (auth.viaPin) {
          newlyIssuedToken = _randomHex(32);
          _issuedTokens.add(newlyIssuedToken);
          await _persistSecrets();
          notifyListeners();
        }
        request.response.statusCode = HttpStatus.ok;
        request.response.write(
          jsonEncode({
            'ok': true,
            'token': ?newlyIssuedToken,
          }),
        );
        await request.response.close();
        return;
      }

      if (path == '/remote/command' && request.method == 'POST') {
        final rawBody = await utf8.decoder.bind(request).join();
        final decoded = jsonDecode(rawBody);
        if (decoded is! Map) {
          request.response.statusCode = HttpStatus.badRequest;
          request.response.write(jsonEncode({'error': 'invalid_payload'}));
          await request.response.close();
          return;
        }
        final cmd = LanRemoteCommand.fromJson(
          Map<String, dynamic>.from(decoded),
        );
        if (!supportedCommands.contains(cmd.command)) {
          request.response.statusCode = HttpStatus.badRequest;
          request.response.write(
            jsonEncode({'error': 'unsupported_command', 'command': cmd.command}),
          );
          await request.response.close();
          return;
        }

        if (_activePlayerBridge != null) {
          await _activePlayerBridge!.onCommand(cmd);
        } else if (onUnhandledCommand != null) {
          await onUnhandledCommand!(cmd);
        } else {
          request.response.statusCode = HttpStatus.conflict;
          request.response.write(
            jsonEncode({'error': 'no_active_player'}),
          );
          await request.response.close();
          return;
        }

        final status = _activePlayerBridge?.getStatus() ??
            const LanRemotePlaybackStatus();
        request.response.statusCode = HttpStatus.ok;
        request.response.write(
          jsonEncode({
            'ok': true,
            'playback': status.toJson(),
          }),
        );
        await request.response.close();
        return;
      }

      request.response.statusCode = HttpStatus.methodNotAllowed;
      request.response.write(jsonEncode({'error': 'method_not_allowed'}));
      await request.response.close();
    } catch (e) {
      request.response.statusCode = HttpStatus.badRequest;
      request.response.write(jsonEncode({'error': 'bad_request', 'detail': '$e'}));
      await request.response.close();
    }
  }

  ({bool authorized, bool viaPin}) _authenticateRequest(HttpRequest request) {
    final authHeader =
        request.headers.value(HttpHeaders.authorizationHeader)?.trim() ?? '';
    if (authHeader.toLowerCase().startsWith('bearer ')) {
      final token = authHeader.substring(7).trim();
      if (token.isNotEmpty && _constantTimeContains(_issuedTokens, token)) {
        return (authorized: true, viaPin: false);
      }
    }

    final pinHeader = request.headers.value('x-aura-pin')?.trim() ?? '';
    if (pinHeader.isNotEmpty &&
        _pinSalt.isNotEmpty &&
        _pinHash.isNotEmpty &&
        SecureVault.verifyPin(
          inputPin: pinHeader,
          salt: _pinSalt,
          expectedHash: _pinHash,
        )) {
      return (authorized: true, viaPin: true);
    }

    return (authorized: false, viaPin: false);
  }

  static bool _constantTimeContains(Set<String> validSet, String candidate) {
    var matched = false;
    for (final valid in validSet) {
      if (valid.length != candidate.length) continue;
      var diff = 0;
      for (var i = 0; i < valid.length; i++) {
        diff |= valid.codeUnitAt(i) ^ candidate.codeUnitAt(i);
      }
      if (diff == 0) matched = true;
    }
    return matched;
  }

  // --- UDP Broadcast Keşif (Multicast İzni Gerektirmez) ---

  Future<void> startDiscovery() async {
    if (kIsWeb || _udpSocket != null) return;
    try {
      _localLanIp ??= await LanStreamRelayService.findLocalIpv4();
      final sock = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        discoveryUdpPort,
        reuseAddress: true,
      );
      sock.broadcastEnabled = true;
      _udpSocket = sock;
      sock.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = sock.receive();
        if (dg == null) return;
        try {
          final text = utf8.decode(dg.data, allowMalformed: true);
          final decoded = jsonDecode(text);
          if (decoded is! Map<String, dynamic>) return;
          final remoteId = decoded['instanceId']?.toString() ?? '';
          if (remoteId.isEmpty || remoteId == instanceId) return;
          final type = decoded['type']?.toString() ?? '';
          if (type == _byeType) {
            if (_discovered.remove(remoteId) != null) {
              notifyListeners();
            }
            return;
          }
          if (type == _beaconType) {
            _discovered[remoteId] = LanRemotePeer.fromBeaconJson(
              decoded,
              fallbackHostIp: dg.address.address,
            );
            notifyListeners();
          }
        } catch (_) {}
      });

      _pruneTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        final cutoff = DateTime.now().subtract(const Duration(seconds: 14));
        final before = _discovered.length;
        _discovered.removeWhere(
          (_, peer) => !peer.isManual && peer.lastSeen.isBefore(cutoff),
        );
        if (_discovered.length != before) {
          notifyListeners();
        }
      });

      if (_httpServer != null && _receiverEnabled) {
        _startBeaconing();
      }
    } catch (_) {
      // Kısıtlı ağ veya test ortamlarında UDP keşfi sessizce devre dışı kalır
    }
  }

  void _startBeaconing() {
    _beaconTimer?.cancel();
    if (_httpServer == null || _udpSocket == null) return;
    _sendBeaconPacket();
    _beaconTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (_httpServer == null || !_receiverEnabled) {
        _beaconTimer?.cancel();
        _beaconTimer = null;
        return;
      }
      _sendBeaconPacket();
    });
  }

  List<InternetAddress> _broadcastTargets() {
    final targets = <String>{'255.255.255.255'};
    for (final entry in _candidateLanIps) {
      final parts = entry.ip.split('.');
      if (parts.length == 4) {
        targets.add('${parts[0]}.${parts[1]}.${parts[2]}.255');
      }
    }
    return [for (final ip in targets) InternetAddress(ip)];
  }

  void _sendBeaconPacket() {
    final sock = _udpSocket;
    final srv = _httpServer;
    if (sock == null || srv == null) return;
    final payload = utf8.encode(
      jsonEncode({
        'type': _beaconType,
        'instanceId': instanceId,
        'deviceName': deviceName,
        'platform': platformLabel,
        'hostIp': _localLanIp ?? '',
        'port': srv.port,
      }),
    );
    for (final dest in _broadcastTargets()) {
      try {
        sock.send(payload, dest, discoveryUdpPort);
      } catch (_) {}
    }
  }

  void _sendByePacket() {
    final sock = _udpSocket;
    if (sock == null) return;
    final payload = utf8.encode(
      jsonEncode({
        'type': _byeType,
        'instanceId': instanceId,
      }),
    );
    for (final dest in _broadcastTargets()) {
      try {
        sock.send(payload, dest, discoveryUdpPort);
      } catch (_) {}
    }
  }

  /// Manuel `IP` veya `IP:Port` girişini temizler (`http://`, boşluk ve sondaki `/` silinir;
  /// port belirtilmediyse otomatik `:49225` eklenir).
  static ({String host, int port})? normalizeManualEndpoint(
    String rawInput, {
    int defaultPort = defaultHttpPort,
  }) {
    var cleaned = rawInput
        .replaceAll(RegExp(r'[\r\n\t\s]+'), '')
        .replaceFirst(RegExp(r'^https?://', caseSensitive: false), '');
    while (cleaned.endsWith('/')) {
      cleaned = cleaned.substring(0, cleaned.length - 1);
    }
    final slashIdx = cleaned.indexOf('/');
    if (slashIdx >= 0) {
      cleaned = cleaned.substring(0, slashIdx);
    }
    if (cleaned.isEmpty) return null;

    var host = cleaned;
    var port = defaultPort;
    final colonIdx = cleaned.lastIndexOf(':');
    if (colonIdx > 0 && !cleaned.contains(']')) {
      host = cleaned.substring(0, colonIdx).trim();
      final parsedPort = int.tryParse(cleaned.substring(colonIdx + 1).trim());
      if (parsedPort == null || parsedPort <= 0 || parsedPort > 65535) {
        return null;
      }
      port = parsedPort;
    }
    if (host.isEmpty) return null;
    return (host: host, port: port);
  }

  /// Manuel `IP` veya `IP:Port` adresinden bir hedef cihaz kaydı ekler.
  LanRemotePeer? addManualPeer(String hostOrEndpoint, {String? customName}) {
    final parsed = normalizeManualEndpoint(hostOrEndpoint);
    if (parsed == null) return null;
    final host = parsed.host;
    final port = parsed.port;

    final peer = LanRemotePeer(
      instanceId: 'manual_$host:$port',
      deviceName: (customName?.trim().isNotEmpty == true)
          ? customName!.trim()
          : '$host:$port',
      platform: 'manual',
      hostIp: host,
      port: port,
      lastSeen: DateTime.now(),
      isManual: true,
    );
    _discovered[peer.instanceId] = peer;
    notifyListeners();
    return peer;
  }

  // --- Gönderici İstemci Çağrıları ---

  static String unreachableMessage(int port) =>
      'Cihaza ulaşılamadı (Port $port): İki cihaz aynı Wi-Fi\'da değil, Windows Güvenlik Duvarı engelliyor veya alıcı açık değil.';

  static const String invalidPinMessage =
      'Cihaza erişildi ancak 6 haneli PIN hatalı.';

  /// PIN gerektirmeyen `GET /health` ucu üzerinden hedef alıcıya 4 saniye zaman aşımıyla
  /// erişilebilirlik kontrolü yapar; ulaşılamazsa net Türkçe ağ/güvenlik duvarı teşhisi fırlatır.
  Future<LanRemoteHealthStatus> checkHealth(
    LanRemotePeer peer, {
    Duration timeout = const Duration(seconds: 4),
  }) async {
    try {
      final response = await _dio.get<dynamic>(
        '${peer.baseUrl}/health',
        options: Options(
          sendTimeout: timeout,
          receiveTimeout: timeout,
          responseType: ResponseType.plain,
          validateStatus: (_) => true,
        ),
      ).timeout(timeout + const Duration(milliseconds: 500));

      final code = response.statusCode ?? 0;
      if (code != 200) {
        throw LanRemoteException(unreachableMessage(peer.port), statusCode: code);
      }
      final raw = response.data?.toString() ?? '';
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        throw LanRemoteException(unreachableMessage(peer.port));
      }
      final health = LanRemoteHealthStatus.fromJson(
        Map<String, dynamic>.from(decoded),
        fallbackPort: peer.port,
      );
      if (!health.ok) {
        throw LanRemoteException(unreachableMessage(peer.port));
      }
      if (health.deviceName.isNotEmpty) {
        _discovered[peer.instanceId] = peer.copyWith(
          deviceName: health.deviceName,
          platform: health.platform,
          lastSeen: DateTime.now(),
        );
        notifyListeners();
      }
      return health;
    } on LanRemoteException {
      rethrow;
    } catch (_) {
      throw LanRemoteException(unreachableMessage(peer.port));
    }
  }

  String? _lookupSavedToken(LanRemotePeer peer) {
    return _pairedPeerTokens[peer.endpointKey] ??
        _pairedPeerTokens[peer.instanceId];
  }

  Future<void> _savePeerToken(LanRemotePeer peer, String token) async {
    if (token.isEmpty) return;
    _pairedPeerTokens[peer.endpointKey] = token;
    if (peer.instanceId.isNotEmpty) {
      _pairedPeerTokens[peer.instanceId] = token;
    }
    await _persistSecrets();
  }

  Map<String, String> _buildAuthHeaders(LanRemotePeer peer, {String? pin}) {
    final headers = <String, String>{};
    final cleanPin = pin?.trim() ?? '';
    if (cleanPin.isNotEmpty) {
      headers['X-Aura-Pin'] = cleanPin;
    }
    final savedToken = _lookupSavedToken(peer);
    if (savedToken != null && savedToken.isNotEmpty) {
      headers[HttpHeaders.authorizationHeader] = 'Bearer $savedToken';
    }
    return headers;
  }

  Future<LanRemotePeerInfo> fetchPeerInfo(
    LanRemotePeer peer, {
    String? pin,
  }) async {
    await checkHealth(peer);
    final res = await _requestJson(
      method: 'GET',
      url: '${peer.baseUrl}/remote/info',
      headers: _buildAuthHeaders(peer, pin: pin),
      port: peer.port,
      pinProvided: pin != null && pin.trim().isNotEmpty,
    );
    final info = LanRemotePeerInfo.fromJson(res);
    if (info.issuedToken != null && info.issuedToken!.isNotEmpty) {
      await _savePeerToken(peer, info.issuedToken!);
    }
    if (info.deviceName.isNotEmpty) {
      final updated = peer.copyWith(
        deviceName: info.deviceName,
        platform: info.platform,
        lastSeen: DateTime.now(),
      );
      _discovered[peer.instanceId] = updated;
      notifyListeners();
    }
    return info;
  }

  Future<void> sendPlay(
    LanRemotePeer peer,
    LanRemotePlayRequest request, {
    String? pin,
  }) async {
    await checkHealth(peer);
    final res = await _requestJson(
      method: 'POST',
      url: '${peer.baseUrl}/remote/play',
      headers: _buildAuthHeaders(peer, pin: pin),
      body: request.toJson(),
      port: peer.port,
      pinProvided: pin != null && pin.trim().isNotEmpty,
    );
    final issued = res['token']?.toString();
    if (issued != null && issued.isNotEmpty) {
      await _savePeerToken(peer, issued);
    }
  }

  Future<LanRemotePlaybackStatus> sendCommand(
    LanRemotePeer peer,
    String command, {
    int? deltaSeconds,
    int? positionSeconds,
    double? volume,
    String? pin,
  }) async {
    final body = <String, dynamic>{
      'command': command,
      'deltaSeconds': ?deltaSeconds,
      'positionSeconds': ?positionSeconds,
      'volume': ?volume,
    };
    final res = await _requestJson(
      method: 'POST',
      url: '${peer.baseUrl}/remote/command',
      headers: _buildAuthHeaders(peer, pin: pin),
      body: body,
      port: peer.port,
      pinProvided: pin != null && pin.trim().isNotEmpty,
    );
    final pbRaw = res['playback'];
    return pbRaw is Map
        ? LanRemotePlaybackStatus.fromJson(Map<String, dynamic>.from(pbRaw))
        : const LanRemotePlaybackStatus();
  }

  Future<Map<String, dynamic>> _requestJson({
    required String method,
    required String url,
    required Map<String, String> headers,
    required int port,
    bool pinProvided = false,
    Map<String, dynamic>? body,
  }) async {
    try {
      final response = await _dio.request<dynamic>(
        url,
        data: body,
        options: Options(
          method: method,
          headers: headers,
          contentType: Headers.jsonContentType,
          responseType: ResponseType.plain,
          validateStatus: (_) => true,
        ),
      );

      final code = response.statusCode ?? 0;
      Map<String, dynamic> parsed = <String, dynamic>{};
      final raw = response.data?.toString() ?? '';
      if (raw.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            parsed = Map<String, dynamic>.from(decoded);
          }
        } catch (_) {}
      }

      if (code == 401) {
        throw LanRemoteException(
          pinProvided
              ? invalidPinMessage
              : (parsed['message']?.toString() ??
                  'Cihaza erişildi. Eşleşmek için hedef ekrandaki 6 haneli PIN kodunu girin.'),
          statusCode: 401,
        );
      }
      if (code < 200 || code >= 300) {
        throw LanRemoteException(
          parsed['error']?.toString() ??
              'Alıcı cihaz isteği reddetti (HTTP $code).',
          statusCode: code,
        );
      }
      return parsed;
    } on LanRemoteException {
      rethrow;
    } on DioException {
      throw LanRemoteException(unreachableMessage(port));
    }
  }

  static String _randomHex(int bytes) {
    final rnd = Random.secure();
    return List<int>.generate(bytes, (_) => rnd.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  static String _detectDeviceName() {
    if (kIsWeb) return 'AuraTV Web';
    try {
      final host = Platform.localHostname.trim();
      if (host.isNotEmpty) return host;
    } catch (_) {}
    if (Platform.isWindows) return 'Windows PC';
    if (Platform.isAndroid) return 'Android / TV';
    return 'AuraTV Cihazı';
  }

  static String _detectPlatformLabel() {
    if (kIsWeb) return 'web';
    if (Platform.isWindows) return 'windows';
    if (Platform.isAndroid) return 'android';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isLinux) return 'linux';
    return 'unknown';
  }

  @override
  void dispose() {
    _beaconTimer?.cancel();
    _pruneTimer?.cancel();
    _sendByePacket();
    _udpSocket?.close();
    _udpSocket = null;
    _httpServer?.close(force: true);
    _httpServer = null;
    super.dispose();
  }
}
