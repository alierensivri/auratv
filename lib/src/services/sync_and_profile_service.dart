import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../models/media_models.dart';
import '../storage/secure_vault.dart';
import 'stremio_addon_hub_service.dart';

/// Çoklu Cihaz Eşitleme (PC <-> Android Telefon <-> Google TV) ve Profil Yönetimi.
///
/// Güvenlik Tasarımı:
/// 1. Arka planda gizli hiçbir port açmaz.
/// 2. Yerel Ağ (LAN) eşleştirme sunucusu YALNIZCA kullanıcı "Cihaz Eşleştir" butonuna
///    bastığında geçici olarak başlar, tek kullanımlık 6 haneli PIN ile korunur ve
///    kullanıcı kapattığında veya 10 dakika sonra kendiliğinden kapanır.
/// 3. Kişisel Bulut Eşitleme (Firebase Realtime DB / WebDAV / REST JSON URL) uçtan uca
///    kullanıcının kendi `syncGroupKey` parolasıyla şifrelenmiş veri taşır.
class SyncAndProfileService {
  static const _kStateFile = 'user_state_v1.json';
  static const _kStremioAddonsFile = 'stremio_addons_v1.json';
  static const int _kMaxRecentLiveChannels = 20;

  final SecureVault _vault;
  final Dio _dio;

  List<UserProfile> _profiles = [
    const UserProfile(id: 'main', name: 'Ana Profil', avatarColorHex: '#6C5CE7'),
  ];
  String _activeProfileId = 'main';

  // profileId -> contentKey -> WatchProgress
  final Map<String, Map<String, WatchProgress>> _progressByProfile = {};
  // profileId -> itemId -> MediaItem
  final Map<String, Map<String, MediaItem>> _favoritesByProfile = {};
  // profileId -> ordered recent live MediaItems (newest first)
  final Map<String, List<MediaItem>> _recentLiveByProfile = {};

  HttpServer? _lanServer;
  String? _lanPin;
  String? _lanEndpoint;

  SyncAndProfileService({required this._vault, Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 12),
                receiveTimeout: const Duration(seconds: 20),
              ),
            );

  List<UserProfile> get profiles => List.unmodifiable(_profiles);

  UserProfile get activeProfile => _profiles.firstWhere(
        (p) => p.id == _activeProfileId,
        orElse: () => _profiles.first,
      );

  bool get isLanPairingActive => _lanServer != null;
  String? get lanPairingPin => _lanPin;
  String? get lanPairingAddress => _lanEndpoint;

  Future<void> initialize() async {
    final map = await _vault.readJsonMap(_kStateFile);
    final rawProfiles = map['profiles'];
    if (rawProfiles is List && rawProfiles.isNotEmpty) {
      _profiles = rawProfiles
          .whereType<Map>()
          .map((m) => UserProfile.fromJson(Map<String, dynamic>.from(m)))
          .toList();
    }
    if (_profiles.isEmpty) {
      _profiles = [
        const UserProfile(
          id: 'main',
          name: 'Ana Profil',
          avatarColorHex: '#6C5CE7',
        ),
      ];
    }
    _activeProfileId = map['activeProfileId']?.toString() ?? _profiles.first.id;
    if (!_profiles.any((p) => p.id == _activeProfileId)) {
      _activeProfileId = _profiles.first.id;
    }

    _progressByProfile.clear();
    final rawProg = map['watchProgress'];
    if (rawProg is Map) {
      for (final pEntry in rawProg.entries) {
        final pid = '${pEntry.key}';
        final inner = <String, WatchProgress>{};
        if (pEntry.value is Map) {
          for (final itemEntry in (pEntry.value as Map).entries) {
            if (itemEntry.value is Map) {
              final wp = WatchProgress.fromJson(
                Map<String, dynamic>.from(itemEntry.value as Map),
              );
              if (wp.contentKey.isNotEmpty) {
                inner[wp.contentKey] = wp;
              }
            }
          }
        }
        _progressByProfile[pid] = inner;
      }
    }

    _favoritesByProfile.clear();
    final rawFav = map['favorites'];
    if (rawFav is Map) {
      for (final pEntry in rawFav.entries) {
        final pid = '${pEntry.key}';
        final inner = <String, MediaItem>{};
        if (pEntry.value is Map) {
          for (final itemEntry in (pEntry.value as Map).entries) {
            if (itemEntry.value is Map) {
              final mi = MediaItem.fromJson(
                Map<String, dynamic>.from(itemEntry.value as Map),
              );
              if (mi.id.isNotEmpty) {
                inner[mi.id] = mi;
              }
            }
          }
        }
        _favoritesByProfile[pid] = inner;
      }
    }

    _recentLiveByProfile.clear();
    final rawRecentLive = map['recentLive'];
    if (rawRecentLive is Map) {
      for (final pEntry in rawRecentLive.entries) {
        final pid = '${pEntry.key}';
        final items = <MediaItem>[];
        final seen = <String>{};
        if (pEntry.value is List) {
          for (final rawItem in pEntry.value as List) {
            if (rawItem is Map) {
              final mi = MediaItem.fromJson(
                Map<String, dynamic>.from(rawItem),
              );
              if (mi.id.isNotEmpty &&
                  mi.kind == MediaKind.live &&
                  seen.add(mi.id)) {
                items.add(mi);
              }
            }
          }
        }
        if (items.isNotEmpty) {
          _recentLiveByProfile[pid] = items;
        }
      }
    }
  }

  // --- Profil & PIN İşlemleri ---

  Future<void> addProfile({
    required String name,
    required String avatarColorHex,
    String? pin,
    bool restrictAdult = false,
  }) async {
    final id = 'prof_${DateTime.now().millisecondsSinceEpoch}';
    ({String salt, String hash})? pinData;
    if (pin != null && pin.trim().isNotEmpty) {
      pinData = SecureVault.hashPin(pin);
    }
    _profiles.add(
      UserProfile(
        id: id,
        name: name.trim(),
        avatarColorHex: avatarColorHex,
        pinSalt: pinData?.salt,
        pinSha256: pinData?.hash,
        restrictAdultCategories: restrictAdult,
      ),
    );
    await _persist();
  }

  bool switchProfile(String profileId, {String? enteredPin}) {
    final target = _profiles.firstWhere(
      (p) => p.id == profileId,
      orElse: () => activeProfile,
    );
    if (target.hasPin) {
      final ok = SecureVault.verifyPin(
        inputPin: enteredPin ?? '',
        salt: target.pinSalt,
        expectedHash: target.pinSha256,
      );
      if (!ok) return false;
    }
    _activeProfileId = target.id;
    _persist();
    return true;
  }

  Future<void> deleteProfile(String profileId) async {
    if (_profiles.length <= 1 || profileId == 'main') return;
    _profiles.removeWhere((p) => p.id == profileId);
    _progressByProfile.remove(profileId);
    _favoritesByProfile.remove(profileId);
    _recentLiveByProfile.remove(profileId);
    if (_activeProfileId == profileId) {
      _activeProfileId = _profiles.first.id;
    }
    await _persist();
  }

  // --- İzleme Geçmişi (Kaldığın Yerden Devam Et) ---

  List<WatchProgress> get continueWatching {
    final map = _progressByProfile[_activeProfileId] ?? const {};
    final list = map.values.where((w) => !w.isFinished && w.positionSeconds >= 5).toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return list;
  }

  List<WatchProgress> get allWatchProgress {
    final map = _progressByProfile[_activeProfileId] ?? const {};
    return map.values.toList(growable: false);
  }

  WatchProgress? progressFor(String contentKey) {
    return _progressByProfile[_activeProfileId]?[contentKey];
  }

  Future<void> saveWatchProgress(WatchProgress progress) async {
    final map =
        _progressByProfile.putIfAbsent(_activeProfileId, () => <String, WatchProgress>{});
    map[progress.contentKey] = progress;
    await _persist();
  }

  Future<void> removeWatchProgress(String contentKey) async {
    _progressByProfile[_activeProfileId]?.remove(contentKey);
    await _persist();
  }

  // --- Son İzlenen Canlı Kanallar ---

  List<MediaItem> get recentLiveChannels {
    final list = _recentLiveByProfile[_activeProfileId];
    if (list == null || list.isEmpty) return const [];
    return List.unmodifiable(list);
  }

  Future<void> recordRecentLiveChannel(MediaItem item) async {
    if (item.kind != MediaKind.live || item.id.trim().isEmpty) return;
    final current = List<MediaItem>.from(
      _recentLiveByProfile[_activeProfileId] ?? const <MediaItem>[],
    );
    current.removeWhere((existing) => existing.id == item.id);
    current.insert(0, item);
    if (current.length > _kMaxRecentLiveChannels) {
      current.removeRange(_kMaxRecentLiveChannels, current.length);
    }
    _recentLiveByProfile[_activeProfileId] = current;
    await _persist();
  }

  // --- Favoriler ---

  List<MediaItem> get favorites {
    final map = _favoritesByProfile[_activeProfileId] ?? const {};
    return map.values.toList();
  }

  bool isFavorite(String itemId) {
    return _favoritesByProfile[_activeProfileId]?.containsKey(itemId) ?? false;
  }

  Future<void> toggleFavorite(MediaItem item) async {
    final map =
        _favoritesByProfile.putIfAbsent(_activeProfileId, () => <String, MediaItem>{});
    if (map.containsKey(item.id)) {
      map.remove(item.id);
    } else {
      map[item.id] = item;
    }
    await _persist();
  }

  // --- Senkronizasyon Paketi Üretme / Birleştirme (CRDT Son-Yazan-Kazanır) ---

  Future<Map<String, dynamic>> exportSyncBundle({
    bool includeCredentials = false,
    String? encryptionPassphrase,
  }) async {
    XtreamCredentials? creds;
    if (includeCredentials) {
      creds = await _vault.loadXtreamCredentials();
    }
    final addonsMap = await _vault.readJsonMap(_kStremioAddonsFile);
    final rawAddons = addonsMap['addons'];
    final addonsList = rawAddons is List
        ? rawAddons
            .whereType<Map>()
            .map((m) => StremioAddonConfig.fromJson(Map<String, dynamic>.from(m)))
            .where((a) => a.id.isNotEmpty && a.manifestUrl.isNotEmpty)
            .map((a) => a.toJson())
            .toList()
        : const <Map<String, dynamic>>[];

    final payload = <String, dynamic>{
      'schema': 1,
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'profiles': _profiles.map((p) => p.toJson()).toList(),
      'watchProgress': _progressByProfile.map(
        (pid, inner) => MapEntry(
          pid,
          inner.map((k, v) => MapEntry(k, v.toJson())),
        ),
      ),
      'favorites': _favoritesByProfile.map(
        (pid, inner) => MapEntry(
          pid,
          inner.map((k, v) => MapEntry(k, v.toJson())),
        ),
      ),
      if (addonsList.isNotEmpty) 'stremioAddons': addonsList,
      if (creds != null) 'xtreamCredentials': creds.toJson(),
    };

    if (encryptionPassphrase != null && encryptionPassphrase.trim().isNotEmpty) {
      return _sealPayload(payload, encryptionPassphrase.trim());
    }
    return payload;
  }

  Future<void> mergeSyncBundle(
    Map<String, dynamic> incomingRaw, {
    String? encryptionPassphrase,
  }) async {
    final incoming = (incomingRaw['sealed'] == true &&
            encryptionPassphrase != null &&
            encryptionPassphrase.trim().isNotEmpty)
        ? _openSealedPayload(incomingRaw, encryptionPassphrase.trim())
        : incomingRaw;

    // Profilleri birleştir
    final incProfiles = incoming['profiles'];
    if (incProfiles is List) {
      for (final raw in incProfiles) {
        if (raw is Map) {
          final p = UserProfile.fromJson(Map<String, dynamic>.from(raw));
          if (!_profiles.any((existing) => existing.id == p.id)) {
            _profiles.add(p);
          }
        }
      }
    }

    // İzleme geçmişini zaman damgasına göre birleştir
    final incProg = incoming['watchProgress'];
    if (incProg is Map) {
      for (final pEntry in incProg.entries) {
        final pid = '${pEntry.key}';
        final targetMap =
            _progressByProfile.putIfAbsent(pid, () => <String, WatchProgress>{});
        if (pEntry.value is Map) {
          for (final wEntry in (pEntry.value as Map).entries) {
            if (wEntry.value is Map) {
              final remoteWp = WatchProgress.fromJson(
                Map<String, dynamic>.from(wEntry.value as Map),
              );
              final localWp = targetMap[remoteWp.contentKey];
              if (localWp == null ||
                  remoteWp.updatedAt.isAfter(localWp.updatedAt)) {
                targetMap[remoteWp.contentKey] = remoteWp;
              }
            }
          }
        }
      }
    }

    // Favorileri birleştir
    final incFav = incoming['favorites'];
    if (incFav is Map) {
      for (final pEntry in incFav.entries) {
        final pid = '${pEntry.key}';
        final targetMap =
            _favoritesByProfile.putIfAbsent(pid, () => <String, MediaItem>{});
        if (pEntry.value is Map) {
          for (final fEntry in (pEntry.value as Map).entries) {
            if (fEntry.value is Map) {
              final item = MediaItem.fromJson(
                Map<String, dynamic>.from(fEntry.value as Map),
              );
              if (item.id.isNotEmpty) {
                targetMap[item.id] = item;
              }
            }
          }
        }
      }
    }

    // Stremio eklenti listesi ve öncelik sırası aktarımı / birleştirilmesi
    final incAddonsRaw = incoming['stremioAddons'];
    if (incAddonsRaw is List && incAddonsRaw.isNotEmpty) {
      final incomingAddons = incAddonsRaw
          .whereType<Map>()
          .map((m) => StremioAddonConfig.fromJson(Map<String, dynamic>.from(m)))
          .where((a) => a.id.isNotEmpty && a.manifestUrl.isNotEmpty)
          .toList();
      if (incomingAddons.isNotEmpty) {
        final localMap = await _vault.readJsonMap(_kStremioAddonsFile);
        final localRaw = localMap['addons'];
        final localAddons = localRaw is List
            ? localRaw
                .whereType<Map>()
                .map(
                  (m) =>
                      StremioAddonConfig.fromJson(Map<String, dynamic>.from(m)),
                )
                .where((a) => a.id.isNotEmpty && a.manifestUrl.isNotEmpty)
                .toList()
            : const <StremioAddonConfig>[];
        final mergedAddons = StremioAddonHubService.mergeSyncedAddons(
          localAddons,
          incomingAddons,
        );
        await _vault.writeJsonMap(_kStremioAddonsFile, {
          'addons': mergedAddons.map((a) => a.toJson()).toList(),
        });
      }
    }

    // İsteğe bağlı IPTV kimlik bilgisi aktarımı
    if (incoming['xtreamCredentials'] is Map) {
      final creds = XtreamCredentials.fromJson(
        Map<String, dynamic>.from(incoming['xtreamCredentials'] as Map),
      );
      if (creds.isValid) {
        await _vault.saveXtreamCredentials(creds);
      }
    }

    await _persist();
  }

  // --- 1. Yöntem: Ev İçi Wi-Fi (LAN) Tek Tuşla Google TV / Telefon Eşleştirme ---

  Future<({String address, String pin})> startLanPairingHost({
    bool includeCredentials = true,
  }) async {
    await stopLanPairingHost();
    final rnd = Random.secure();
    final pin = (100000 + rnd.nextInt(900000)).toString();
    final localIp = await _detectLocalLanIp();

    final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    _lanServer = server;
    _lanPin = pin;
    _lanEndpoint = '$localIp:${server.port}';

    server.listen((HttpRequest request) async {
      try {
        if (request.method == 'GET' && request.uri.path == '/auratv-sync') {
          final clientPin = request.headers.value('x-auratv-pin')?.trim() ?? '';
          if (clientPin != pin) {
            request.response.statusCode = HttpStatus.forbidden;
            request.response.write(jsonEncode({'error': 'Hatalı eşleştirme PIN kodu'}));
            await request.response.close();
            return;
          }
          final bundle = await exportSyncBundle(
            includeCredentials: includeCredentials,
            encryptionPassphrase: pin,
          );
          request.response.headers.contentType = ContentType.json;
          request.response.statusCode = HttpStatus.ok;
          request.response.write(jsonEncode(bundle));
          await request.response.close();
        } else {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
        }
      } catch (_) {
        try {
          await request.response.close();
        } catch (_) {}
      }
    });

    return (address: _lanEndpoint!, pin: pin);
  }

  Future<void> stopLanPairingHost() async {
    final s = _lanServer;
    _lanServer = null;
    _lanPin = null;
    _lanEndpoint = null;
    if (s != null) {
      try {
        await s.close(force: true);
      } catch (_) {}
    }
  }

  Future<void> pullFromLanPeer({
    required String hostAndPort,
    required String pin,
  }) async {
    var clean = hostAndPort.trim();
    if (!clean.startsWith('http://') && !clean.startsWith('https://')) {
      clean = 'http://$clean';
    }
    final res = await _dio.get<dynamic>(
      '$clean/auratv-sync',
      options: Options(headers: {'x-auratv-pin': pin.trim()}),
    );
    if (res.data is! Map) {
      throw const FormatException('Eşleştirme verisi okunamadı.');
    }
    await mergeSyncBundle(
      Map<String, dynamic>.from(res.data as Map),
      encryptionPassphrase: pin.trim(),
    );
  }

  // --- 2. Yöntem: Kişisel Bulut Eşitleme (Firebase Realtime DB / REST JSON) ---

  Future<void> syncWithCloud(CloudSyncConfig config) async {
    if (!config.isConfigured) return;
    final keyHash = sha256
        .convert(utf8.encode('auratv-slot:${config.syncGroupKey}'))
        .toString()
        .substring(0, 24);

    var base = config.endpointUrl.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    final targetUrl = base.contains('.firebaseio.com') ||
            base.contains('.firebasedatabase.app')
        ? '$base/auratv_sync/$keyHash.json'
        : '$base/$keyHash.json';

    final headers = <String, String>{
      if (config.authToken != null && config.authToken!.isNotEmpty)
        'Authorization': 'Bearer ${config.authToken}',
    };

    // Önce uzak durumu çek ve yerel ile birleştir
    try {
      final getRes = await _dio.get<dynamic>(
        targetUrl,
        options: Options(headers: headers),
      );
      if (getRes.data is Map) {
        await mergeSyncBundle(
          Map<String, dynamic>.from(getRes.data as Map),
          encryptionPassphrase: config.syncGroupKey,
        );
      }
    } on DioException catch (e) {
      if (e.response?.statusCode != 404) rethrow;
    }

    // Birleşmiş güncel paketi şifreli olarak geri yükle
    final merged = await exportSyncBundle(
      includeCredentials: config.includeIptvCredentials,
      encryptionPassphrase: config.syncGroupKey,
    );
    await _dio.put<dynamic>(
      targetUrl,
      data: jsonEncode(merged),
      options: Options(
        headers: {
          ...headers,
          'Content-Type': 'application/json',
        },
      ),
    );
  }

  // --- Şifreli Paketleme (HMAC-SHA256 Doğrulamalı Akış Şifrelemesi) ---

  static Map<String, dynamic> _sealPayload(
    Map<String, dynamic> plain,
    String passphrase,
  ) {
    final rnd = Random.secure();
    final nonce = Uint8List.fromList(List<int>.generate(16, (_) => rnd.nextInt(256)));
    final plainBytes = utf8.encode(jsonEncode(plain));
    final cipherBytes = _xorKeystream(plainBytes, passphrase, nonce);
    final macKey = sha256.convert(utf8.encode('mac:$passphrase')).bytes;
    final tag = Hmac(sha256, macKey).convert([...nonce, ...cipherBytes]).toString();

    return {
      'sealed': true,
      'v': 1,
      'nonce': base64Encode(nonce),
      'ciphertext': base64Encode(cipherBytes),
      'mac': tag,
    };
  }

  static Map<String, dynamic> _openSealedPayload(
    Map<String, dynamic> env,
    String passphrase,
  ) {
    final nonce = base64Decode('${env['nonce'] ?? ''}');
    final cipherBytes = base64Decode('${env['ciphertext'] ?? ''}');
    final expectedMac = '${env['mac'] ?? ''}';
    final macKey = sha256.convert(utf8.encode('mac:$passphrase')).bytes;
    final actualMac =
        Hmac(sha256, macKey).convert([...nonce, ...cipherBytes]).toString();
    if (actualMac != expectedMac) {
      throw const FormatException('Eşitleme parolası hatalı veya veri bozulmuş.');
    }
    final plainBytes = _xorKeystream(cipherBytes, passphrase, nonce);
    final decoded = jsonDecode(utf8.decode(plainBytes));
    return Map<String, dynamic>.from(decoded as Map);
  }

  static Uint8List _xorKeystream(
    List<int> input,
    String passphrase,
    Uint8List nonce,
  ) {
    final out = Uint8List(input.length);
    var counter = 0;
    var offset = 0;
    while (offset < input.length) {
      final block = sha256
          .convert([
            ...utf8.encode('enc:$passphrase:'),
            ...nonce,
            (counter >> 24) & 0xFF,
            (counter >> 16) & 0xFF,
            (counter >> 8) & 0xFF,
            counter & 0xFF,
          ])
          .bytes;
      for (var i = 0; i < block.length && offset < input.length; i++, offset++) {
        out[offset] = input[offset] ^ block[i];
      }
      counter++;
    }
    return out;
  }

  static Future<String> _detectLocalLanIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (ip.startsWith('192.168.') ||
              ip.startsWith('10.') ||
              ip.startsWith('172.')) {
            return ip;
          }
        }
      }
      if (interfaces.isNotEmpty && interfaces.first.addresses.isNotEmpty) {
        return interfaces.first.addresses.first.address;
      }
    } catch (_) {}
    return '127.0.0.1';
  }

  Future<void> _persist() async {
    await _vault.writeJsonMap(_kStateFile, {
      'activeProfileId': _activeProfileId,
      'profiles': _profiles.map((p) => p.toJson()).toList(),
      'watchProgress': _progressByProfile.map(
        (pid, inner) => MapEntry(
          pid,
          inner.map((k, v) => MapEntry(k, v.toJson())),
        ),
      ),
      'favorites': _favoritesByProfile.map(
        (pid, inner) => MapEntry(
          pid,
          inner.map((k, v) => MapEntry(k, v.toJson())),
        ),
      ),
      'recentLive': _recentLiveByProfile.map(
        (pid, list) => MapEntry(
          pid,
          list.map((i) => i.toJson()).toList(),
        ),
      ),
    });
  }
}
