import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:auratv/main.dart';
import 'package:auratv/src/models/media_models.dart';
import 'package:auratv/src/services/download_manager.dart';
import 'package:auratv/src/services/lan_stream_relay_service.dart';
import 'package:auratv/src/services/sync_and_profile_service.dart';
import 'package:auratv/src/services/xtream_client.dart';
import 'package:auratv/src/state/app_controller.dart';
import 'package:auratv/src/storage/secure_vault.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('auratv_test_');
    FlutterSecureStorage.setMockInitialValues({});
  });

  tearDown(() async {
    for (var attempt = 0; attempt < 6; attempt++) {
      if (!await tempDir.exists()) break;
      try {
        await tempDir.delete(recursive: true);
        break;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  test('XtreamCredentials sunucu adresini normalize eder ve doğrular', () {
    const creds = XtreamCredentials(
      name: 'Test IPTV',
      serverUrl: 'ornekpanel.com:8080/',
      username: 'ali',
      password: '123',
    );
    expect(creds.isValid, isTrue);
    expect(creds.normalizedServerUrl, 'http://ornekpanel.com:8080');

    final fromGetPhp = XtreamCredentials.smartParse(
      name: 'Otomatik',
      serverUrl: '',
      username: '',
      password: '',
      m3uUrl:
          'https://ornek.xyz:8080/get.php?username=deneme&password=sifre123&type=m3u_plus&output=mpegts',
    );
    expect(fromGetPhp.isM3uOnly, isFalse);
    expect(fromGetPhp.normalizedServerUrl, 'http://ornek.xyz:8080');
    expect(fromGetPhp.username, 'deneme');
    expect(fromGetPhp.password, 'sifre123');
  });

  test('M3U ayrıştırıcı canlı kanalları, filmleri ve dizileri doğru ayırır', () {
    const sampleM3u = '''
#EXTM3U
#EXTINF:-1 tvg-id="trt1" tvg-logo="https://example.com/logo.png" group-title="TR: ULUSAL HD",TRT 1 HD
http://panel.example.com:8080/live/u/p/101.m3u8
#EXTINF:-1 group-title="Filmler",Örnek Film (2024)
http://panel.example.com:8080/movie/u/p/555.mp4
#EXTINF:-1 group-title="TR: DİZİLER",Örnek Dizi S01E01
http://panel.example.com:8080/series/u/p/777.mkv
''';
    final items = XtreamAndCatalogClient.parseM3uContent(sampleM3u);
    expect(items.length, 3);
    expect(items[0].kind, MediaKind.live);
    expect(items[0].title, 'TRT 1 HD');
    expect(items[0].categoryName, 'TR: ULUSAL HD');
    expect(items[1].kind, MediaKind.movie);
    expect(items[1].directDownloadUrl, isNotNull);
    expect(items[2].kind, MediaKind.series);
    expect(items[2].directDownloadUrl, isNotNull);
  });

  test('Kaydedilmiş get.php M3U kimliği fromJson ile otomatik tam Xtream moduna yükselir',
      () {
    final upgraded = XtreamCredentials.fromJson({
      'name': 'IPTV Hesabım',
      'serverUrl': '',
      'username': '',
      'password': '',
      'm3uUrl':
          'http://88.88mdu.xyz:8080/get.php?username=ornekuser&password=orneksifre&type=m3u_plus&output=ts',
    });
    expect(upgraded.isM3uOnly, isFalse);
    expect(upgraded.normalizedServerUrl, 'http://88.88mdu.xyz:8080');
    expect(upgraded.username, 'ornekuser');
    expect(upgraded.password, 'orneksifre');

    const optGb = DownloadQualityOption(
      label: '1080p Full HD',
      detail: 'H264 • MKV',
      url: 'http://example.com/1.mkv',
      extension: 'mkv',
      sizeBytes: 2147483648,
    );
    expect(optGb.formattedSize, '2.00 GB');
  });

  test('Salted SHA-256 PIN doğrulama doğru ve hatalı PIN kodlarını ayırt eder', () {
    final pinRecord = SecureVault.hashPin('2580');
    expect(
      SecureVault.verifyPin(
        inputPin: '2580',
        salt: pinRecord.salt,
        expectedHash: pinRecord.hash,
      ),
      isTrue,
    );
    expect(
      SecureVault.verifyPin(
        inputPin: '0000',
        salt: pinRecord.salt,
        expectedHash: pinRecord.hash,
      ),
      isFalse,
    );
  });

  test('Uçtan uca şifreli cihaz eşitleme paketi CRDT zaman damgasıyla birleşir',
      () async {
    final vaultA = SecureVault(supportDirectory: tempDir);
    final syncA = SyncAndProfileService(vault: vaultA);
    await syncA.initialize();

    const sampleMovie = MediaItem(
      id: '99',
      title: 'Test Filmi',
      kind: MediaKind.movie,
      categoryId: '1',
    );
    await syncA.toggleFavorite(sampleMovie);
    await syncA.saveWatchProgress(
      WatchProgress(
        contentKey: 'movie_99',
        item: sampleMovie,
        positionSeconds: 420,
        durationSeconds: 3600,
        updatedAt: DateTime.utc(2026, 11, 28, 18, 0),
      ),
    );

    final encryptedBundle = await syncA.exportSyncBundle(
      encryptionPassphrase: 'gizli-ev-anahtari',
    );
    expect(encryptedBundle['sealed'], isTrue);

    final tempDirB = await Directory.systemTemp.createTemp('auratv_test_b_');
    try {
      final vaultB = SecureVault(supportDirectory: tempDirB);
      final syncB = SyncAndProfileService(vault: vaultB);
      await syncB.initialize();
      expect(
        () => syncB.mergeSyncBundle(
          encryptedBundle,
          encryptionPassphrase: 'yanlis-parola',
        ),
        throwsFormatException,
      );

      await syncB.mergeSyncBundle(
        encryptedBundle,
        encryptionPassphrase: 'gizli-ev-anahtari',
      );
      expect(syncB.isFavorite('99'), isTrue);
      expect(syncB.progressFor('movie_99')?.positionSeconds, 420);
    } finally {
      if (await tempDirB.exists()) {
        await tempDirB.delete(recursive: true);
      }
    }
  });

  test('Canlı TV kategori dil kodu ayrıştırma ve kalıcı dil tercihi çalışır',
      () async {
    const trCat = MediaCategory(
      id: '1135',
      name: 'TR: ULUSAL HD',
      kind: MediaKind.live,
    );
    const deCat = MediaCategory(
      id: '11',
      name: 'DE: NATIONAL',
      kind: MediaKind.live,
    );
    expect(trCat.languageCode, 'TR');
    expect(trCat.cleanFolderName, 'ULUSAL HD');
    expect(deCat.languageCode, 'DE');
    expect(deCat.cleanFolderName, 'NATIONAL');

    final vault1 = SecureVault(supportDirectory: tempDir);
    final ctrl1 = AppController(vault: vault1);
    await ctrl1.initialize();
    expect(ctrl1.liveLanguageFilter, 'TR'); // Varsayılan Türkçe

    await ctrl1.setLiveLanguageFilter('ALL');
    expect(ctrl1.liveLanguageFilter, 'ALL');
    // Tüm Diller seçildiğinde Türkçe (TR) seçeneği asla kaybolmamalı!
    expect(ctrl1.availableLiveLanguages, contains('TR'));
    expect(ctrl1.availableLiveLanguages, contains('ALL'));

    await ctrl1.setLiveLanguageFilter('DE');
    expect(ctrl1.liveLanguageFilter, 'DE');
    expect(ctrl1.availableLiveLanguages, contains('TR'));

    // Uygulama yeniden başlatıldığında seçilen dil kalıcı olarak yüklenmeli
    final ctrl2 = AppController(vault: vault1);
    await ctrl2.initialize();
    expect(ctrl2.liveLanguageFilter, 'DE');
  });

  test(
      'LanStreamRelayService tek 1 sunucu bağlantısıyla aynı anda 2 cihaza canlı yayın dağıtır ve yedek M3U ana hattı harcamaz',
      () async {
    final prevHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null; // Yerel 127.0.0.1 loopback soket testi için gerçek HttpClient'ı aç
    int upstreamConnections = 0;
    final upstreamDone = Completer<void>();

    // Sahte IPTV sunucusu (max_connections: 1 simülasyonu)
    final mockIptvServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    mockIptvServer.listen((req) async {
      upstreamConnections++;
      req.response.statusCode = HttpStatus.ok;
      req.response.bufferOutput = false;
      final packet = Uint8List(376);
      packet[0] = 0x47;
      packet[188] = 0x47;
      for (var i = 0; i < 6; i++) {
        req.response.add(packet);
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      await upstreamDone.future;
      await req.response.close();
    });

    final relay = LanStreamRelayService();
    String? remotelySwitchedChannelId;

    try {
      const channel = MediaItem(
        id: '101',
        title: 'BEIN SPORTS 1 HD',
        kind: MediaKind.live,
        categoryId: '1653',
        categoryName: 'TR: BEIN SPOR',
      );
      final localUrl = await relay.startOrSwitchHosting(
        item: channel,
        upstreamUrl: 'http://127.0.0.1:${mockIptvServer.port}/live/u/p/101.ts',
        preferredPort: 0,
        onRemoteSwitchRequested: (chId) => remotelySwitchedChannelId = chId,
      );

      final relayUri = Uri.parse(localUrl);
      final probed = await relay.probeHostByIp('127.0.0.1:${relayUri.port}');
      expect(probed, isNotNull);
      expect(probed!.channelTitle, 'BEIN SPORTS 1 HD');

      Future<int> readFirstChunk(String url) async {
        final cl = HttpClient();
        try {
          final req = await cl.getUrl(Uri.parse(url));
          final res = await req.close();
          final firstChunk = await res.first;
          return firstChunk.length;
        } finally {
          cl.close(force: true);
        }
      }

      // Google TV ve Telefon aynı anda bağlanır
      final bothBytes = await Future.wait([
        readFirstChunk(localUrl),
        readFirstChunk('http://127.0.0.1:${relayUri.port}/live.ts'),
      ]);

      expect(bothBytes[0], greaterThan(0));
      expect(bothBytes[1], greaterThan(0));
      // IPTV sunucusuna YALNIZCA 1 bağlantı açılmış olmalı!
      expect(upstreamConnections, 1);

      final switchedOk = await relay.requestRemoteChannelSwitch(probed, '102');
      expect(switchedOk, isTrue);
      expect(remotelySwitchedChannelId, '102');

      // Yedek M3U kanalları ana tekli hattı meşgul etmemeli
      final vault = SecureVault(supportDirectory: tempDir);
      final ctrl = AppController(vault: vault);
      await ctrl.initialize();
      await ctrl.saveSecondaryM3u('''
#EXTM3U
#EXTINF:-1 group-title="Ulusal",TRT 1 Açık Yayın
https://example.com/trt1.m3u8
''');
      final secStream =
          ctrl.liveStreams.firstWhere((s) => s.id.startsWith('sec_'));
      expect(ctrl.usesPrimarySingleConnectionLine(secStream), isFalse);

      // HEAD isteğinde 0 döndürüp Range: bytes=0-0 isteğinde Content-Range döndüren VOD sunucusu testi
      final mockVodEdge = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      mockVodEdge.listen((req) async {
        if (req.method == 'HEAD') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set(HttpHeaders.contentLengthHeader, '0');
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers
            .set(HttpHeaders.contentRangeHeader, 'bytes 0-0/1273335134');
        req.response.add(const [0x1A]);
        await req.response.close();
      });
      try {
        final exactSize = await ctrl.xtreamClient.probeExactRemoteSizeBytes(
          'http://127.0.0.1:${mockVodEdge.port}/movie/u/p/289065.mkv',
        );
        expect(exactSize, 1273335134);
        expect(
          DownloadQualityOption.formatByteSize(exactSize),
          '1.19 GB',
        );
      } finally {
        await mockVodEdge.close(force: true);
      }
    } finally {
      if (!upstreamDone.isCompleted) upstreamDone.complete();
      await relay.disposeAll();
      await mockIptvServer.close(force: true);
      HttpOverrides.global = prevHttpOverrides;
    }
  });

  test(
      'DownloadManager çoklu bölüm/sezon indirmelerini aynı anda değil kesin sırayla (1 bitince 2) indirir',
      () async {
    final prevHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;

    int activeOnServer = 0;
    int maxConcurrentObserved = 0;
    final requestOrder = <String>[];

    final epServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    epServer.listen((req) async {
      activeOnServer++;
      if (activeOnServer > maxConcurrentObserved) {
        maxConcurrentObserved = activeOnServer;
      }
      requestOrder.add(req.uri.path);
      req.response.statusCode = HttpStatus.ok;
      final payload = Uint8List.fromList(List.filled(4096, 0x42));
      req.response.headers
          .set(HttpHeaders.contentLengthHeader, '${payload.length}');
      req.response.add(payload);
      await Future<void>.delayed(const Duration(milliseconds: 45));
      await req.response.close();
      activeOnServer--;
    });

    final vault = SecureVault(supportDirectory: tempDir);
    final dlMgr = DownloadManager(
      vault: vault,
      queueCooldown: const Duration(milliseconds: 20),
    );
    await dlMgr.initialize();

    try {
      final added = await dlMgr.enqueueBatchSequential([
        (
          id: 'ep_s1_1',
          title: 'Dizi S1B1',
          subtitle: '1. Bölüm',
          posterUrl: null,
          sourceUrl: 'http://127.0.0.1:${epServer.port}/ep1.mkv',
          extension: 'mkv',
          expectedBytes: 4096,
        ),
        (
          id: 'ep_s1_2',
          title: 'Dizi S1B2',
          subtitle: '2. Bölüm',
          posterUrl: null,
          sourceUrl: 'http://127.0.0.1:${epServer.port}/ep2.mkv',
          extension: 'mkv',
          expectedBytes: 4096,
        ),
        (
          id: 'ep_s1_3',
          title: 'Dizi S1B3',
          subtitle: '3. Bölüm',
          posterUrl: null,
          sourceUrl: 'http://127.0.0.1:${epServer.port}/ep3.mkv',
          extension: 'mkv',
          expectedBytes: 4096,
        ),
      ]);
      expect(added, 3);

      // Tüm kuyruğun tamamlanmasını bekle
      final deadline = DateTime.now().add(const Duration(seconds: 6));
      while (dlMgr.hasActiveOrQueued && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }

      // Kesinlikle aynı anda en fazla 1 bağlantı açılmış ve sıra korunmuş olmalı!
      expect(maxConcurrentObserved, 1);
      expect(requestOrder, ['/ep1.mkv', '/ep2.mkv', '/ep3.mkv']);
      expect(dlMgr.completedLocalPathFor('ep_s1_1'), isNotNull);
      expect(dlMgr.completedLocalPathFor('ep_s1_2'), isNotNull);
      expect(dlMgr.completedLocalPathFor('ep_s1_3'), isNotNull);
    } finally {
      dlMgr.dispose();
      await epServer.close(force: true);
      HttpOverrides.global = prevHttpOverrides;
    }
  });

  test('Platformlar sekmesi harici JSON/M3U kaynaklarını ve düşük donanım modunu yönetir',
      () async {
    final vault = SecureVault(supportDirectory: tempDir);
    final ctrl = AppController(vault: vault);
    await ctrl.initialize();
    expect(ctrl.lowResourceMode, isTrue);

    await ctrl.addExternalSource(
      name: 'Test JSON Katalog',
      url:
          '[{"id":"doc1","name":"Örnek Belgesel","type":"movie","url":"https://example.com/doc1.mp4"}]',
    );
    expect(ctrl.externalSources.length, 1);
    expect(
      ctrl.platformBuckets.any((b) => b.name == 'Test JSON Katalog'),
      isTrue,
    );
    expect(ctrl.searchAll('Örnek Belgesel').length, 1);
  });

  testWidgets('AuraTvApp ana ekranı ve açık sinema seçkisini hatasız çizer',
      (tester) async {
    final vault = SecureVault(supportDirectory: tempDir);
    final ctrl = AppController(vault: vault);
    await tester.runAsync(() => ctrl.initialize());

    await tester.pumpWidget(AuraTvApp(controller: ctrl));
    await tester.pump();

    expect(find.textContaining('Merhaba, Ana Profil'), findsOneWidget);
    expect(
      find.text('Açık Sinema (Yasal & Doğrudan İndirilebilir)'),
      findsOneWidget,
    );
    expect(find.textContaining('Big Buck Bunny'), findsWidgets);
    // Sol barda tüm sekme isimleri (yeni Platformlar dahil) sürekli görünür olmalı
    expect(find.text('Keşfet'), findsOneWidget);
    expect(find.text('Canlı TV'), findsOneWidget);
    expect(find.text('Filmler'), findsOneWidget);
    expect(find.text('Diziler'), findsOneWidget);
    expect(find.text('Platformlar'), findsOneWidget);
    expect(find.text('İndirilenler'), findsOneWidget);

    await tester.tap(find.text('Platformlar'));
    await tester.pump();
    expect(find.text('Platformlar ve İnternet Kaynakları'), findsOneWidget);
  });
}
