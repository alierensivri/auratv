import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../models/media_models.dart';

class ActiveLanBroadcast {
  final String instanceId;
  final String hostIp;
  final int port;
  final String channelId;
  final String channelTitle;
  final String categoryName;
  final String? posterUrl;
  final String deviceName;
  final int generation;
  final int viewerCount;
  final DateTime lastSeen;

  const ActiveLanBroadcast({
    required this.instanceId,
    required this.hostIp,
    required this.port,
    required this.channelId,
    required this.channelTitle,
    required this.categoryName,
    this.posterUrl,
    required this.deviceName,
    required this.generation,
    this.viewerCount = 0,
    required this.lastSeen,
  });

  String get streamUrl => 'http://$hostIp:$port/live.ts?g=$generation';
  String get statusUrl => 'http://$hostIp:$port/status';
  String get switchUrl => 'http://$hostIp:$port/switch';

  MediaItem toMediaItem() => MediaItem(
        id: channelId,
        title: channelTitle,
        kind: MediaKind.live,
        categoryId: 'lan_relay',
        categoryName: categoryName,
        posterUrl: posterUrl,
        directStreamUrl: streamUrl,
      );

  factory ActiveLanBroadcast.fromJson(
    Map<String, dynamic> json, {
    String? fallbackHostIp,
  }) {
    final rawHost = (json['hostIp']?.toString() ?? '').trim();
    final host = (rawHost.isEmpty || rawHost == '0.0.0.0' || rawHost == '127.0.0.1')
        ? (fallbackHostIp ?? rawHost)
        : rawHost;
    return ActiveLanBroadcast(
      instanceId: json['instanceId']?.toString() ?? '',
      hostIp: host,
      port: int.tryParse('${json['port'] ?? ''}') ?? 49221,
      channelId: json['channelId']?.toString() ?? '',
      channelTitle: json['channelTitle']?.toString() ?? 'Ortak Yayın',
      categoryName: json['categoryName']?.toString() ?? '',
      posterUrl: json['posterUrl']?.toString(),
      deviceName: json['deviceName']?.toString() ?? 'AuraTV Cihazı',
      generation: int.tryParse('${json['generation'] ?? ''}') ?? 1,
      viewerCount: int.tryParse('${json['viewerCount'] ?? ''}') ?? 0,
      lastSeen: DateTime.now(),
    );
  }

  Map<String, dynamic> toJson() => {
        'type': 'auratv_relay_beacon',
        'instanceId': instanceId,
        'hostIp': hostIp,
        'port': port,
        'channelId': channelId,
        'channelTitle': channelTitle,
        'categoryName': categoryName,
        if (posterUrl != null) 'posterUrl': posterUrl,
        'deviceName': deviceName,
        'generation': generation,
        'viewerCount': viewerCount,
      };
}

class _RelaySubscriber {
  final HttpResponse response;
  final bool isRemoteLanClient;
  final int generation;

  _RelaySubscriber({
    required this.response,
    required this.isRemoteLanClient,
    required this.generation,
  });
}

/// Ev İçi Ortak Yayın Rölesi (LAN MPEG-TS Tee-Stream Relay).
///
/// Tek bağlantılı (`max_connections: 1`) IPTV aboneliklerinde sunucuya YALNIZCA 1 adet
/// bağlantı açar ve gelen canlı yayın akışını ev Wi-Fi/Ethernet ağı üzerinden
/// Google TV, Android Telefon ve Windows PC arasında kesintisiz paylaştırır.
/// Yalnızca canlı izleme sırasında yerel ağda çalışır; dış internete kapalıdır.
class LanStreamRelayService extends ChangeNotifier {
  static const int defaultHttpPort = 49221;
  static const int discoveryUdpPort = 49222;
  static const int _maxRingBufferBytes = 384 * 1024;

  final String instanceId = _generateId();
  final String deviceName = _detectDeviceName();

  HttpServer? _httpServer;
  HttpClient? _upstreamClient;
  StreamSubscription<List<int>>? _upstreamSub;

  RawDatagramSocket? _udpSocket;
  Timer? _beaconTimer;
  Timer? _pruneTimer;

  MediaItem? _activeItem;
  String? _localLanIp;
  int _generation = 0;
  bool _relayEnabledPref = false;
  void Function(String channelId)? _onRemoteSwitchRequested;

  final List<Uint8List> _ringChunks = <Uint8List>[];
  int _ringBytes = 0;
  final List<_RelaySubscriber> _subscribers = <_RelaySubscriber>[];
  final Map<String, ActiveLanBroadcast> _discovered =
      <String, ActiveLanBroadcast>{};

  bool get relayEnabledPref => _relayEnabledPref;
  bool get isHostingRelay => _httpServer != null && _activeItem != null;
  MediaItem? get hostedItem => _activeItem;
  String? get hostShareEndpoint => (_httpServer != null && _localLanIp != null)
      ? '$_localLanIp:${_httpServer!.port}'
      : null;

  int get connectedRemoteViewers =>
      _subscribers.where((s) => s.isRemoteLanClient).length;

  List<ActiveLanBroadcast> get discoveredBroadcasts =>
      _discovered.values.toList()
        ..sort((a, b) => b.lastSeen.compareTo(a.lastSeen));

  void setRelayEnabledPref(bool enabled) {
    if (_relayEnabledPref == enabled) return;
    _relayEnabledPref = enabled;
    if (!enabled) {
      stopHostingRelay();
    }
    notifyListeners();
  }

  /// Ev ağındaki diğer AuraTV cihazlarının paylaştığı ortak yayınları otomatik keşfeder.
  Future<void> startDiscovery() async {
    if (_udpSocket != null) return;
    try {
      _localLanIp = await findLocalIpv4();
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
          final map = jsonDecode(text);
          if (map is! Map<String, dynamic>) return;
          final remoteId = map['instanceId']?.toString() ?? '';
          if (remoteId.isEmpty || remoteId == instanceId) return;

          final msgType = map['type']?.toString() ?? '';
          if (msgType == 'auratv_relay_bye') {
            if (_discovered.remove(remoteId) != null) {
              notifyListeners();
            }
            return;
          }
          if (msgType == 'auratv_relay_beacon') {
            _discovered[remoteId] = ActiveLanBroadcast.fromJson(
              map,
              fallbackHostIp: dg.address.address,
            );
            notifyListeners();
          }
        } catch (_) {}
      });

      _pruneTimer = Timer.periodic(const Duration(seconds: 4), (_) {
        final cutoff = DateTime.now().subtract(const Duration(seconds: 11));
        final before = _discovered.length;
        _discovered.removeWhere((_, v) => v.lastSeen.isBefore(cutoff));
        if (_discovered.length != before) {
          notifyListeners();
        }
      });
    } catch (_) {
      // Kısıtlı ağ veya test ortamlarında sessizce devre dışı kalır
    }
  }

  Future<void> stopDiscovery() async {
    _pruneTimer?.cancel();
    _pruneTimer = null;
    _beaconTimer?.cancel();
    _beaconTimer = null;
    _udpSocket?.close();
    _udpSocket = null;
  }

  /// Manuel IP adresi (ör. "192.168.1.35" veya "192.168.1.35:49221") ile evdeki diğer cihaza bağlanır.
  Future<ActiveLanBroadcast?> probeHostByIp(String ipOrEndpoint) async {
    final cleaned = ipOrEndpoint
        .trim()
        .replaceFirst(RegExp(r'^https?://'), '')
        .replaceAll('/', '');
    if (cleaned.isEmpty) return null;

    String host = cleaned;
    int port = defaultHttpPort;
    if (cleaned.contains(':')) {
      final parts = cleaned.split(':');
      host = parts.first.trim();
      port = int.tryParse(parts.last.trim()) ?? defaultHttpPort;
    }

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await client.getUrl(Uri.parse('http://$host:$port/status'));
      final res = await req.close().timeout(const Duration(seconds: 4));
      if (res.statusCode != 200) return null;
      final body = await utf8.decoder.bind(res).join();
      final map = jsonDecode(body) as Map<String, dynamic>;
      final found = ActiveLanBroadcast.fromJson(map, fallbackHostIp: host);
      if (found.channelId.isNotEmpty) {
        _discovered[found.instanceId] = found;
        notifyListeners();
        return found;
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// İstemci cihazdan ana cihazdaki ortak yayının kanalını uzaktan değiştirmesini ister.
  Future<bool> requestRemoteChannelSwitch(
    ActiveLanBroadcast broadcast,
    String targetChannelId,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await client.postUrl(Uri.parse(broadcast.switchUrl));
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode({'channelId': targetChannelId}));
      final res = await req.close().timeout(const Duration(seconds: 4));
      return res.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  /// Canlı MPEG-TS akışını tek upstream bağlantıyla başlatır ve yerel oynatıcı URL'sini döndürür.
  Future<String> startOrSwitchHosting({
    required MediaItem item,
    required String upstreamUrl,
    void Function(String channelId)? onRemoteSwitchRequested,
    int preferredPort = defaultHttpPort,
  }) async {
    await _closeUpstreamAndSubscribers();

    _localLanIp ??= await findLocalIpv4();
    _httpServer ??= await _bindHttpServer(preferredPort);
    _activeItem = item;
    _onRemoteSwitchRequested = onRemoteSwitchRequested;
    _generation++;

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 12)
      ..badCertificateCallback = ((_, _, _) => true)
      ..autoUncompress = false;
    _upstreamClient = client;

    final req = await client.getUrl(Uri.parse(upstreamUrl));
    req.headers.set(HttpHeaders.userAgentHeader, 'VLC/3.0.20');
    req.followRedirects = true;
    req.maxRedirects = 5;

    final res = await req.close().timeout(const Duration(seconds: 12));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      await _closeUpstreamAndSubscribers();
      throw HttpException(
        'Canlı yayın sunucusu yanıt vermedi (HTTP ${res.statusCode})',
      );
    }

    final activeGen = _generation;
    _upstreamSub = res.listen(
      (chunk) {
        if (chunk.isEmpty || activeGen != _generation) return;
        final bytes = Uint8List.fromList(chunk);
        _appendToRing(bytes);
        if (_subscribers.isEmpty) return;

        final dead = <_RelaySubscriber>[];
        for (final sub in _subscribers) {
          if (sub.generation != activeGen) {
            dead.add(sub);
            continue;
          }
          try {
            sub.response.add(bytes);
          } catch (_) {
            dead.add(sub);
          }
        }
        if (dead.isNotEmpty) {
          for (final d in dead) {
            _removeSubscriber(d);
          }
        }
      },
      onError: (_) {
        if (activeGen == _generation) {
          _closeAllSubscribers();
        }
      },
      onDone: () {
        if (activeGen == _generation) {
          _closeAllSubscribers();
        }
      },
      cancelOnError: true,
    );

    _startBeaconing();
    notifyListeners();
    return 'http://127.0.0.1:${_httpServer!.port}/live.ts?g=$_generation';
  }

  Future<void> stopHostingRelay() async {
    _beaconTimer?.cancel();
    _beaconTimer = null;
    _sendByePacket();
    _activeItem = null;
    _onRemoteSwitchRequested = null;
    await _closeUpstreamAndSubscribers();
    final srv = _httpServer;
    _httpServer = null;
    if (srv != null) {
      try {
        await srv.close(force: true);
      } catch (_) {}
    }
    notifyListeners();
  }

  Future<void> disposeAll() async {
    await stopHostingRelay();
    await stopDiscovery();
  }

  Future<HttpServer> _bindHttpServer(int preferredPort) async {
    HttpServer srv;
    try {
      srv = await HttpServer.bind(
        InternetAddress.anyIPv4,
        preferredPort,
        shared: true,
      );
    } catch (_) {
      srv = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    }
    srv.listen(_handleHttpRequest, onError: (_) {});
    return srv;
  }

  Future<void> _handleHttpRequest(HttpRequest req) async {
    final path = req.uri.path;
    req.response.headers.set('Access-Control-Allow-Origin', '*');

    if (req.method == 'GET' && path == '/status') {
      final item = _activeItem;
      if (item == null || _httpServer == null) {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      final broadcast = ActiveLanBroadcast(
        instanceId: instanceId,
        hostIp: _localLanIp ?? '127.0.0.1',
        port: _httpServer!.port,
        channelId: item.id,
        channelTitle: item.title,
        categoryName: item.categoryName,
        posterUrl: item.posterUrl,
        deviceName: deviceName,
        generation: _generation,
        viewerCount: connectedRemoteViewers,
        lastSeen: DateTime.now(),
      );
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode(broadcast.toJson()));
      await req.response.close();
      return;
    }

    if (req.method == 'POST' && path == '/switch') {
      try {
        final body = await utf8.decoder.bind(req).join();
        final map = jsonDecode(body) as Map<String, dynamic>;
        final chId = map['channelId']?.toString() ?? '';
        if (chId.isNotEmpty && _onRemoteSwitchRequested != null) {
          _onRemoteSwitchRequested!(chId);
          req.response.statusCode = HttpStatus.ok;
          req.response.write('{"ok":true}');
          await req.response.close();
          return;
        }
      } catch (_) {}
      req.response.statusCode = HttpStatus.badRequest;
      await req.response.close();
      return;
    }

    if (req.method == 'GET' && path == '/live.ts') {
      if (_activeItem == null) {
        req.response.statusCode = HttpStatus.serviceUnavailable;
        await req.response.close();
        return;
      }
      final remoteAddr = req.connectionInfo?.remoteAddress.address ?? '';
      final isRemote = remoteAddr.isNotEmpty &&
          remoteAddr != '127.0.0.1' &&
          remoteAddr != '::1' &&
          remoteAddr != _localLanIp;

      req.response.statusCode = HttpStatus.ok;
      req.response.bufferOutput = false;
      req.response.headers
        ..contentType = ContentType('video', 'mp2t')
        ..set(HttpHeaders.cacheControlHeader, 'no-cache, no-store')
        ..set(HttpHeaders.connectionHeader, 'keep-alive');

      // Yeni bağlanan ekrana anında görüntü gelmesi için son MPEG-TS önbelleğini gönder
      if (_ringChunks.isNotEmpty) {
        try {
          final first = _ringChunks.first;
          final syncIdx = _findMpegTsSyncOffset(first);
          if (syncIdx > 0 && syncIdx < first.length) {
            req.response.add(Uint8List.sublistView(first, syncIdx));
          } else {
            req.response.add(first);
          }
          for (var i = 1; i < _ringChunks.length; i++) {
            req.response.add(_ringChunks[i]);
          }
        } catch (_) {
          try {
            await req.response.close();
          } catch (_) {}
          return;
        }
      }

      final sub = _RelaySubscriber(
        response: req.response,
        isRemoteLanClient: isRemote,
        generation: _generation,
      );
      _subscribers.add(sub);
      if (isRemote) notifyListeners();

      req.response.done.then((_) => _removeSubscriber(sub), onError: (_) {
        _removeSubscriber(sub);
      });
      return;
    }

    req.response.statusCode = HttpStatus.notFound;
    await req.response.close();
  }

  void _appendToRing(Uint8List bytes) {
    _ringChunks.add(bytes);
    _ringBytes += bytes.length;
    while (_ringBytes > _maxRingBufferBytes && _ringChunks.length > 1) {
      final removed = _ringChunks.removeAt(0);
      _ringBytes -= removed.length;
    }
  }

  static int _findMpegTsSyncOffset(Uint8List data) {
    // MPEG-TS paketleri 188 bayttır ve 0x47 senkron baytıyla başlar
    for (var i = 0; i + 188 < data.length; i++) {
      if (data[i] == 0x47 && data[i + 188] == 0x47) {
        return i;
      }
    }
    return 0;
  }

  void _removeSubscriber(_RelaySubscriber sub) {
    if (_subscribers.remove(sub)) {
      try {
        sub.response.close();
      } catch (_) {}
      if (sub.isRemoteLanClient) {
        notifyListeners();
      }
    }
  }

  void _closeAllSubscribers() {
    final copy = List<_RelaySubscriber>.from(_subscribers);
    _subscribers.clear();
    for (final s in copy) {
      try {
        s.response.close();
      } catch (_) {}
    }
  }

  Future<void> _closeUpstreamAndSubscribers() async {
    _ringChunks.clear();
    _ringBytes = 0;
    _closeAllSubscribers();
    final sub = _upstreamSub;
    _upstreamSub = null;
    if (sub != null) {
      try {
        await sub.cancel();
      } catch (_) {}
    }
    final cl = _upstreamClient;
    _upstreamClient = null;
    cl?.close(force: true);
  }

  void _startBeaconing() {
    _beaconTimer?.cancel();
    _sendBeaconPacket();
    _beaconTimer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => _sendBeaconPacket(),
    );
  }

  void _sendBeaconPacket() {
    final sock = _udpSocket;
    final item = _activeItem;
    final srv = _httpServer;
    if (sock == null || item == null || srv == null) return;
    try {
      final payload = ActiveLanBroadcast(
        instanceId: instanceId,
        hostIp: _localLanIp ?? '127.0.0.1',
        port: srv.port,
        channelId: item.id,
        channelTitle: item.title,
        categoryName: item.categoryName,
        posterUrl: item.posterUrl,
        deviceName: deviceName,
        generation: _generation,
        viewerCount: connectedRemoteViewers,
        lastSeen: DateTime.now(),
      ).toJson();
      final bytes = utf8.encode(jsonEncode(payload));
      sock.send(bytes, InternetAddress('255.255.255.255'), discoveryUdpPort);
    } catch (_) {}
  }

  void _sendByePacket() {
    final sock = _udpSocket;
    if (sock == null) return;
    try {
      final bytes = utf8.encode(
        jsonEncode({'type': 'auratv_relay_bye', 'instanceId': instanceId}),
      );
      sock.send(bytes, InternetAddress('255.255.255.255'), discoveryUdpPort);
    } catch (_) {}
  }

  static Future<String> findLocalIpv4() async {
    final valid = await listLocalLanIpv4Entries();
    if (valid.isNotEmpty) return valid.first.ip;
    return '127.0.0.1';
  }

  /// Sistemdeki tüm geçerli yerel ağ (Ethernet / Wi-Fi) IPv4 adaylarını döndürür;
  /// sanal ve VPN adaptörlerini (`WSL`, `vEthernet`, `Docker`, `Tailscale`, `tun` vb.) eler.
  static Future<List<({String interfaceName, String ip})>>
      listLocalLanIpv4Entries() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      return selectValidLanIpv4Entries([
        for (final iface in interfaces)
          (
            interfaceName: iface.name,
            addresses: [for (final a in iface.addresses) a.address],
          ),
      ]);
    } catch (_) {
      return const [];
    }
  }

  /// Sanal/VPN arayüzlerini (`vEthernet`, `WSL`, `Hyper-V`, `Docker`, `VirtualBox`, `VMware`,
  /// `Tailscale`, `ZeroTier`, `Hamachi`, `Radmin`, `CloudflareWARP`, `utun`, `tun`) ve
  /// loopback/link-local (`127.x`, `169.254.x`) adresleri eleyip tüm geçerli LAN IPv4 adaylarını sıralar.
  static List<({String interfaceName, String ip})> selectValidLanIpv4Entries(
    List<({String interfaceName, List<String> addresses})> candidates,
  ) {
    bool isVirtualOrVpnAdapter(String name) {
      final n = name.toLowerCase();
      return n.contains('vethernet') ||
          n.contains('wsl') ||
          n.contains('hyper-v') ||
          n.contains('docker') ||
          n.contains('virtualbox') ||
          n.contains('vbox') ||
          n.contains('vmware') ||
          n.contains('tailscale') ||
          n.contains('zerotier') ||
          n.contains('hamachi') ||
          n.contains('radmin') ||
          n.contains('warp') ||
          n.contains('cloudflare') ||
          n.contains('wireguard') ||
          n.startsWith('wg') ||
          n.contains('nordlynx') ||
          n.contains('proton') ||
          n.contains('openvpn') ||
          n.contains('wintun') ||
          n.startsWith('utun') ||
          n == 'tun' ||
          n.startsWith('tun0') ||
          n.startsWith('tun1') ||
          RegExp(r'(^|[^a-z])tun\d*($|[^a-z])').hasMatch(n) ||
          n.startsWith('tap') ||
          n.startsWith('ppp') ||
          n.contains('loopback');
    }

    int? privateLanPriority(String ip) {
      final trimmed = ip.trim();
      if (trimmed.startsWith('127.') || trimmed.startsWith('169.254.')) {
        return null;
      }
      if (trimmed.startsWith('192.168.')) return 0;
      if (trimmed.startsWith('10.')) return 1;
      if (trimmed.startsWith('172.')) {
        final parts = trimmed.split('.');
        final second = parts.length > 1 ? int.tryParse(parts[1]) : null;
        if (second != null && second >= 16 && second <= 31) {
          return 2;
        }
      }
      return null;
    }

    final scored = <({String interfaceName, String ip, int priority})>[];
    final seenIps = <String>{};

    for (final cand in candidates) {
      if (isVirtualOrVpnAdapter(cand.interfaceName)) continue;
      for (final rawIp in cand.addresses) {
        final ip = rawIp.trim();
        final prio = privateLanPriority(ip);
        if (prio == null || !seenIps.add(ip)) continue;
        scored.add((
          interfaceName: cand.interfaceName,
          ip: ip,
          priority: prio,
        ));
      }
    }

    scored.sort((a, b) => a.priority.compareTo(b.priority));
    return [
      for (final s in scored) (interfaceName: s.interfaceName, ip: s.ip),
    ];
  }

  /// Sanal VPN/WARP/Docker/WSL arayüzlerini atlayıp birincil gerçek yerel ağ IPv4 adresini seçer.
  static String selectBestLanIpv4(
    List<({String interfaceName, List<String> addresses})> candidates,
  ) {
    final valid = selectValidLanIpv4Entries(candidates);
    if (valid.isNotEmpty) return valid.first.ip;
    return '127.0.0.1';
  }

  static String _generateId() {
    final r = Random.secure();
    return List.generate(6, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
  }

  static String _detectDeviceName() {
    if (kIsWeb) return 'Web';
    if (Platform.isWindows) return 'Windows PC';
    if (Platform.isAndroid) return 'Android / Google TV';
    if (Platform.isMacOS) return 'macOS';
    if (Platform.isLinux) return 'Linux';
    return 'AuraTV Cihazı';
  }
}
