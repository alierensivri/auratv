import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:auratv/main.dart';
import 'package:auratv/src/models/media_models.dart';
import 'package:auratv/src/services/android_exo_player.dart';
import 'package:auratv/src/services/catalog_filter_service.dart';
import 'package:auratv/src/services/download_manager.dart';
import 'package:auratv/src/services/hls_offline_downloader.dart';
import 'package:auratv/src/services/lan_remote_control_service.dart';
import 'package:auratv/src/services/lan_stream_relay_service.dart';
import 'package:auratv/src/services/playback_watchdog.dart';
import 'package:auratv/src/services/stremio_addon_client.dart';
import 'package:auratv/src/services/stremio_addon_hub_service.dart';
import 'package:auratv/src/services/sync_and_profile_service.dart';
import 'package:auratv/src/services/torrserver_client.dart';
import 'package:auratv/src/services/trakt_sync_service.dart';
import 'package:auratv/src/services/unified_vod_source_service.dart';
import 'package:auratv/src/services/vod_bridge_matcher.dart';
import 'package:auratv/src/services/voice_search_service.dart';
import 'package:auratv/src/services/webdav_client.dart';
import 'package:auratv/src/services/xtream_client.dart';
import 'package:auratv/src/state/app_controller.dart';
import 'package:auratv/src/storage/secure_vault.dart';
import 'package:auratv/src/ui/player/aura_player_screen.dart';
import 'package:auratv/src/ui/player/live_quick_zap_drawer.dart';
import 'package:auratv/src/ui/player/next_episode_overlay.dart';
import 'package:auratv/src/ui/theme/aura_theme.dart';
import 'package:auratv/src/ui/widgets/aura_search_field.dart';
import 'package:auratv/src/ui/widgets/catalog_filter_bar.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';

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

  testWidgets(
      'Mobil (360x780) görünümde hiçbir taşma olmaz ve aşağı kaydırınca filtre barı gizlenip yukarı kaydırınca geri gelir',
      (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final vault = SecureVault(supportDirectory: tempDir);
    final ctrl = AppController(vault: vault);
    await tester.runAsync(() async {
      await ctrl.initialize();
      final m3uBuf = StringBuffer('#EXTM3U\n');
      for (var i = 1; i <= 28; i++) {
        m3uBuf.writeln(
          '#EXTINF:-1 group-title="TR: ULUSAL VE HABER KANALLARI PAKETI $i",TRT HABER CANLI YAYIN KANALI $i HD',
        );
        m3uBuf.writeln('https://example.com/live/$i.m3u8');
      }
      await ctrl.saveSecondaryM3u(m3uBuf.toString());
    });

    await tester.pumpWidget(AuraTvApp(controller: ctrl));
    await tester.pumpAndSettle();

    // Alt navigasyon sekmeleri 360px telefonda taşmadan görünür
    expect(find.text('Keşfet'), findsOneWidget);
    expect(find.text('Canlı TV'), findsOneWidget);
    expect(find.text('Filmler'), findsOneWidget);
    expect(find.text('Diziler'), findsOneWidget);
    expect(find.text('Platformlar'), findsOneWidget);

    // Canlı TV sekmesine geç, 28 kanallık klasörü aç ve aşağı/yukarı kaydırmada filtre başlığının gizlenip geri geldiğini doğrula
    await tester.tap(find.text('Canlı TV'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Canlı TV Klasörleri'), findsOneWidget);

    await tester.tap(find.text('TÜM KANALLAR'));
    await tester.pumpAndSettle();

    final headerFinder = find.textContaining('Tüm Kanallar (28)');
    expect(headerFinder, findsOneWidget);

    // Aşağı doğru kaydır -> filtre barı tamamen gizlenmeli (ekrandan kaybolmalı)
    await tester.drag(find.byType(CustomScrollView).first, const Offset(0, -520));
    await tester.pumpAndSettle();
    expect(headerFinder, findsNothing);

    // Tekrar yukarı çık -> filtre barı geri görünür olmalı
    await tester.drag(find.byType(CustomScrollView).first, const Offset(0, 520));
    await tester.pumpAndSettle();
    expect(headerFinder, findsOneWidget);

    // Diğer tüm mobil sekmeleri ve üst bar ekranlarını gez (sıfır RenderFlex overflow kontrolü)
    await tester.tap(find.text('Filmler'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Diziler'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Platformlar'));
    await tester.pumpAndSettle();
    expect(find.text('Platformlar ve İnternet Kaynakları'), findsOneWidget);

    await tester.tap(find.byTooltip('İndirilenler'));
    await tester.pumpAndSettle();
    expect(find.text('Çevrimdışı İndirilenler'), findsOneWidget);

    await tester.tap(find.byTooltip('Ara'));
    await tester.pumpAndSettle();
    expect(find.text('Archive.org\'da Ara'), findsOneWidget);

    await tester.tap(find.byTooltip('Cihaz Eşitleme & Profiller'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('IPTV & Ayarlar'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Xtream Codes veya M3U'), findsOneWidget);
  });

  test(
      'Model genişletmeleri geriye dönük uyumludur ve HTTP başlıkları doğru birleştirilir',
      () {
    // Eski şemalı JSON (yeni alanlar yok) hatasız çözünmeli
    final legacyItem = MediaItem.fromJson({
      'id': '10',
      'title': 'Eski Kayıt',
      'kind': 'movie',
      'categoryId': '1',
    });
    expect(legacyItem.httpHeaders, isNull);
    expect(legacyItem.qualityVariants, isNull);
    expect(legacyItem.remoteSubtitles, isNull);

    final legacySource = ExternalSourceEntry.fromJson({
      'id': 's1',
      'name': 'Eski Kaynak',
      'url': 'https://example.com/list.m3u',
    });
    expect(legacySource.httpHeaders, isNull);

    // Yeni alanlar JSON gidiş-dönüşünde korunmalı
    const enriched = MediaItem(
      id: '20',
      title: 'Yeni Film',
      kind: MediaKind.movie,
      categoryId: 'ext_s1',
      httpHeaders: {'Referer': 'https://origin.example.com'},
      qualityVariants: [
        DownloadQualityOption(
          label: '1080p',
          detail: 'H264',
          url: 'https://cdn.example.com/1080.mp4',
          extension: 'mp4',
          sizeBytes: 1500000000,
        ),
      ],
      remoteSubtitles: [
        SubtitleSearchResult(
          id: 'sub1',
          fileId: 'sub1',
          language: 'TR',
          releaseName: 'Türkçe WebVTT',
          url: 'https://cdn.example.com/tr.vtt',
        ),
      ],
    );
    final roundTrip = MediaItem.fromJson(enriched.toJson());
    expect(roundTrip.httpHeaders?['Referer'], 'https://origin.example.com');
    expect(roundTrip.qualityVariants?.length, 1);
    expect(roundTrip.qualityVariants?.first.label, '1080p');
    expect(roundTrip.remoteSubtitles?.length, 1);
    expect(
      roundTrip.remoteSubtitles?.first.resolvedUri,
      'https://cdn.example.com/tr.vtt',
    );

    const ep = EpisodeItem(
      id: 'ep1',
      seasonNumber: 1,
      episodeNumber: 1,
      title: 'Pilot',
      httpHeaders: {'user-agent': 'CustomPlayer/2.0', 'X-Token': 'abc'},
    );

    final merged = PlaybackWatchdog.mergeHttpHeaders(
      sourceHeaders: {'Referer': 'https://src.example.com'},
      itemHeaders: enriched.httpHeaders,
      episodeHeaders: ep.httpHeaders,
    );
    expect(merged['Referer'], 'https://origin.example.com');
    expect(merged['X-Token'], 'abc');
    expect(merged['user-agent'], 'CustomPlayer/2.0');
    expect(merged.containsKey('User-Agent'), isFalse);

    final defaultOnly = PlaybackWatchdog.mergeHttpHeaders();
    expect(defaultOnly['User-Agent'], PlaybackWatchdog.defaultUserAgent);
  });

  test(
      'PlaybackWatchdog canlı donma/hatada önce .m3u8 yedeğine, 3 deneme sonrası sec_N yedek kanalına düşer',
      () async {
    const primaryChannel = MediaItem(
      id: '501',
      title: 'TR: TRT 1 FHD RAW',
      kind: MediaKind.live,
      categoryId: '10',
      directStreamUrl: 'http://panel.example.com/live/u/p/501.ts',
    );
    const secondaryChannels = [
      MediaItem(
        id: 'sec_1',
        title: 'NTV Haber HD',
        kind: MediaKind.live,
        categoryId: AppController.kSecondaryCategoryId,
        directStreamUrl: 'https://fta.example.com/ntv.m3u8',
      ),
      MediaItem(
        id: 'sec_2',
        title: 'TRT 1 Açık Yayın',
        kind: MediaKind.live,
        categoryId: AppController.kSecondaryCategoryId,
        directStreamUrl: 'https://fta.example.com/trt1.m3u8',
      ),
    ];

    // Kanal eşleştirici doğrulaması (Türkçe karakter ve kalite etiketi temizliği)
    expect(
      PlaybackWatchdog.findBestBackupChannel(primaryChannel, secondaryChannels)
          ?.id,
      'sec_2',
    );
    const unrelated = MediaItem(
      id: '999',
      title: 'TR: BEIN SPORTS MAX 2 4K',
      kind: MediaKind.live,
      categoryId: '10',
    );
    expect(
      PlaybackWatchdog.findBestBackupChannel(unrelated, secondaryChannels),
      isNull,
    );

    final reconnectUrls = <String>[];
    final notifications = <String>[];
    MediaItem? switchedBackup;

    final watchdog = PlaybackWatchdog(
      stallThreshold: const Duration(milliseconds: 90),
      pollInterval: const Duration(milliseconds: 25),
      retryDelays: const [
        Duration(milliseconds: 30),
        Duration(milliseconds: 40),
        Duration(milliseconds: 50),
      ],
      onReconnectUrl: (url) async {
        reconnectUrls.add(url);
      },
      onBuildTsFallbackUrl: () => 'http://panel.example.com/live/u/p/501.m3u8',
      onFindBackupChannel: () => PlaybackWatchdog.findBestBackupChannel(
        primaryChannel,
        secondaryChannels,
      ),
      onSwitchToBackupChannel: (backup) async {
        switchedBackup = backup;
      },
      onNotifyUser: notifications.add,
    );

    try {
      watchdog.startMonitoring(
        activeUrl: primaryChannel.directStreamUrl!,
        isLive: true,
      );

      // İlk hata: .ts -> .m3u8 tek seferlik geçiş
      watchdog.onStreamError('connection reset');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(watchdog.triedTsFallback, isTrue);
      expect(reconnectUrls, ['http://panel.example.com/live/u/p/501.m3u8']);

      // Akış ilerlemezse bekçi 3 kademeli denemeyi yapıp sec_2 yedeğine düşmeli
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while (switchedBackup == null && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }

      expect(reconnectUrls.length, 4); // 1 HLS geçişi + 3 kademeli yeniden bağlanma
      expect(switchedBackup?.id, 'sec_2');
      expect(watchdog.usedBackupChannel, isTrue);
      expect(
        notifications.any((m) => m.contains('TRT 1 Açık Yayın')),
        isTrue,
      );
    } finally {
      watchdog.dispose();
    }
  });

  test(
      'PlayerComfortPrefs SecureVault ile saklanır, yerel yan altyazı ve video izi sıralaması doğru çalışır',
      () async {
    final vault = SecureVault(supportDirectory: tempDir);
    const saved = PlayerComfortPrefs(
      liveBufferProfile: LiveBufferProfile.stable,
      subtitleFontSize: 48.0,
      subtitlePos: 85,
      subtitleBackgroundBox: false,
      nightModeAudio: true,
      aspectMode: VideoAspectMode.zoom,
    );
    await saved.save(vault);

    final loaded = await PlayerComfortPrefs.load(vault);
    expect(loaded.liveBufferProfile, LiveBufferProfile.stable);
    expect(loaded.liveBufferProfile.cacheSecs, '12');
    expect(loaded.liveBufferProfile.demuxerMaxBytes, '32MiB');
    expect(LiveBufferProfile.lowLatency.cacheSecs, '2');
    expect(LiveBufferProfile.lowLatency.demuxerMaxBytes, '8MiB');
    expect(loaded.subtitleFontSize, 48.0);
    expect(loaded.subtitlePos, 85);
    expect(loaded.subtitleBackgroundBox, isFalse);
    expect(loaded.nightModeAudio, isTrue);
    expect(loaded.aspectMode, VideoAspectMode.zoom);

    // Ekran oranı döngüsü: Sığdır -> Doldur -> 16:9 -> Yakınlaştır -> Sığdır
    expect(VideoAspectMode.fit.next(), VideoAspectMode.fill);
    expect(VideoAspectMode.fill.next(), VideoAspectMode.ratio16x9);
    expect(VideoAspectMode.ratio16x9.next(), VideoAspectMode.zoom);
    expect(VideoAspectMode.zoom.next(), VideoAspectMode.fit);

    // Yerel yan altyazı bulucu (.tr.srt ve birebir .vtt)
    final videoFile =
        File('${tempDir.path}${Platform.pathSeparator}ornek_film.mp4');
    await videoFile.writeAsBytes(const [0, 1, 2]);
    final trSrt =
        File('${tempDir.path}${Platform.pathSeparator}ornek_film.tr.srt');
    await trSrt.writeAsString('1\n00:00:01,000 --> 00:00:02,000\nMerhaba\n');
    expect(
      PlaybackWatchdog.findLocalSidecarSubtitle(videoFilePath: videoFile.path),
      trSrt.path,
    );
    final exactVtt =
        File('${tempDir.path}${Platform.pathSeparator}ornek_film.vtt');
    await exactVtt.writeAsString('WEBVTT\n');
    expect(
      PlaybackWatchdog.findLocalSidecarSubtitle(videoFilePath: videoFile.path),
      exactVtt.path,
    );

    // HLS/DASH video izi sıralaması (yüksek çözünürlükten düşüğe)
    final tracks = PlaybackWatchdog.selectableVideoTracks([
      VideoTrack.auto(),
      VideoTrack.no(),
      const VideoTrack('1', null, null, w: 854, h: 480, bitrate: 1200000),
      const VideoTrack('2', null, null, w: 1920, h: 1080, bitrate: 5400000, codec: 'h264'),
      const VideoTrack('3', null, null, w: 1280, h: 720, bitrate: 2600000),
      const VideoTrack('4', null, null, image: true),
    ]);
    expect(tracks.map((t) => t.id).toList(), ['2', '3', '1']);
    expect(
      PlaybackWatchdog.formatVideoTrackLabel(tracks.first),
      '1080p • 5.4 Mbps • H264',
    );
  });

  testWidgets(
      'NextEpisodeCountdownOverlay geri sayımla geçiş yapar ve İptal ile durur',
      (tester) async {
    var playedNext = false;
    var cancelled = false;
    const ep2 = EpisodeItem(
      id: 'e2',
      seasonNumber: 1,
      episodeNumber: 2,
      title: 'İkinci Bölüm',
      directUrl: 'https://example.com/e2.mp4',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              const ReconnectingStatusBadge(
                message: 'Yeniden bağlanıyor... (1/3)',
              ),
              NextEpisodeCountdownOverlay(
                nextEpisode: ep2,
                countdownSeconds: 2,
                onPlayNext: () => playedNext = true,
                onCancel: () => cancelled = true,
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('Yeniden bağlanıyor... (1/3)'), findsOneWidget);
    expect(find.text('Sonraki Bölüm (2 sn)'), findsOneWidget);
    expect(find.text('S1B2 • İkinci Bölüm'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Sonraki Bölüm (1 sn)'), findsOneWidget);
    expect(playedNext, isFalse);

    await tester.pump(const Duration(seconds: 1));
    expect(playedNext, isTrue);

    // İptal düğmesi akışı durdurur
    playedNext = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NextEpisodeCountdownOverlay(
            key: const ValueKey('cancel_test'),
            nextEpisode: ep2,
            countdownSeconds: 5,
            onPlayNext: () => playedNext = true,
            onCancel: () => cancelled = true,
          ),
        ),
      ),
    );
    await tester.tap(find.text('İptal'));
    await tester.pump(const Duration(seconds: 6));
    expect(cancelled, isTrue);
    expect(playedNext, isFalse);
  });

  test(
      'StremioAddonClient doğrudan HTTP akışlarını ve proxyHeaders başlıklarını çözer, P2P infoHash kayıtlarını çökmeden filtreler ve TR altyazıları öne alır',
      () {
    expect(
      StremioAddonClient.normalizeManifestUrl(
        '  [https://addon.example.com/manifest.json](https://addon.example.com/manifest.json)  ',
      ),
      'https://addon.example.com/manifest.json',
    );
    expect(
      StremioAddonClient.normalizeManifestUrl(
        '  "[Demo Eklenti](https://addon.example.com/v1)"  ',
      ),
      'https://addon.example.com/v1/manifest.json',
    );
    expect(
      StremioAddonClient.normalizeManifestUrl(
        "  '`stremio://addon.example.com/sub`'  ",
      ),
      'https://addon.example.com/sub/manifest.json',
    );

    // 1) Manifest ayrıştırma (string + object resources & search destekli katalog)
    final cfg = StremioAddonClient.parseManifestResponse(
      {
        'id': 'org.auratv.demo',
        'name': 'Demo HTTP Addon',
        'types': ['movie', 'series'],
        'resources': [
          'catalog',
          {'name': 'meta', 'types': ['movie', 'series']},
          'stream',
          'subtitles',
        ],
        'catalogs': [
          {
            'type': 'movie',
            'id': 'top',
            'name': 'Popüler Filmler',
            'extra': [
              {'name': 'search'},
            ],
          },
        ],
      },
      manifestUrl: 'https://addon.example.com/manifest.json',
    );
    expect(cfg.id, 'org.auratv.demo');
    expect(cfg.baseUrl, 'https://addon.example.com');
    expect(cfg.supportsResource('stream'), isTrue);
    expect(cfg.supportsResource('meta'), isTrue);
    expect(cfg.catalogs.single.supportsSearch, isTrue);

    // 2) Karışık /stream yanıtı: doğrudan HTTP + proxyHeaders + P2P infoHash + bozuk kayıt
    final mixed = StremioAddonClient.parseStreamsResponse(
      {
        'streams': [
          {
            'name': '1080p CDN',
            'title': 'Direct MP4',
            'url': 'https://cdn.example.com/movie_1080p.mp4',
            'behaviorHints': {
              'videoSize': 1800000000,
              'proxyHeaders': {
                'request': {
                  'Referer': 'https://player.example.com',
                  'X-Custom-Key': 'secret123',
                },
              },
            },
          },
          {
            'name': 'Torrent 4K',
            'infoHash': '0123456789abcdef0123456789abcdef01234567',
          },
          {
            'name': 'Magnet',
            'url': 'magnet:?xt=urn:btih:abcdef',
            'infoHash': 'abcdef',
          },
          'bozuk-satir',
        ],
      },
      addonName: cfg.name,
    );
    expect(mixed.hasPlayableStreams, isTrue);
    expect(mixed.qualityVariants.length, 1);
    expect(mixed.qualityVariants.first.url, 'https://cdn.example.com/movie_1080p.mp4');
    expect(mixed.qualityVariants.first.sizeBytes, 1800000000);
    expect(mixed.primaryHeaders?['Referer'], 'https://player.example.com');
    expect(mixed.primaryHeaders?['X-Custom-Key'], 'secret123');
    expect(mixed.filteredP2pCount, 2);
    expect(mixed.onlyP2pFound, isFalse);

    // 3) Yalnızca P2P infoHash dönen /stream yanıtı -> çökmeden uyarı üretmeli
    final p2pOnly = StremioAddonClient.parseStreamsResponse({
      'streams': [
        {
          'name': 'Torrent Only',
          'infoHash': 'deadbeef0123456789deadbeef0123456789dead',
        },
      ],
    });
    expect(p2pOnly.hasPlayableStreams, isFalse);
    expect(p2pOnly.onlyP2pFound, isTrue);
    expect(p2pOnly.warningMessage, contains('yalnızca doğrudan HTTP akışı desteklenir'));

    // 4) /subtitles yanıtı: Türkçe ('tr'/'tur') altyazılar en üstte olmalı
    final subs = StremioAddonClient.parseSubtitlesResponse(
      {
        'subtitles': [
          {'id': 'en1', 'lang': 'eng', 'url': 'https://subs.example.com/en.vtt'},
          {'id': 'tr1', 'lang': 'tur', 'url': 'https://subs.example.com/tr.srt'},
          {'id': 'de1', 'lang': 'de', 'url': 'https://subs.example.com/de.vtt'},
          {'id': 'tr2', 'lang': 'tr', 'url': 'https://subs.example.com/tr2.vtt'},
        ],
      },
      addonName: cfg.name,
    );
    expect(subs.length, 4);
    expect(subs[0].language, 'TR');
    expect(subs[1].language, 'TR');
    expect(subs[0].resolvedUri, startsWith('https://subs.example.com/tr'));
  });

  test(
      'WebDavClient saf Dart XML parser (d:, D: ve ön eksiz namespace), dosya adı temizleme ve PROPFIND 207 akışı doğru çalışır',
      () async {
    // 1) Karışık namespace ön ekli (`d:`, `D:` ve ön eksiz) multistatus XML testi
    const sampleXml = '''<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response>
    <D:href>/dav/Filmler/</D:href>
    <D:propstat>
      <D:prop>
        <D:resourcetype><D:collection/></D:resourcetype>
        <D:displayname>Filmler</D:displayname>
      </D:prop>
    </D:propstat>
  </D:response>
  <d:response xmlns:d="DAV:">
    <d:href>/dav/Filmler/Aksiyon%202025/</d:href>
    <d:propstat>
      <d:prop>
        <d:resourcetype><d:collection /></d:resourcetype>
        <d:displayname>Aksiyon &amp; Bilim</d:displayname>
      </d:prop>
    </d:propstat>
  </d:response>
  <response>
    <href>/dav/Filmler/Dune.Part.Two.2024.2160p.WEB-DL.x265.mkv</href>
    <propstat>
      <prop>
        <resourcetype/>
        <getcontentlength>4294967296</getcontentlength>
        <getcontenttype>video/x-matroska</getcontenttype>
        <getlastmodified>Mon, 20 Jan 2025 14:30:00 GMT</getlastmodified>
      </prop>
    </propstat>
  </response>
  <D:response>
    <D:href>/dav/Filmler/Dune.Part.Two.2024.2160p.WEB-DL.x265.tr.srt</D:href>
    <D:propstat>
      <D:prop>
        <D:resourcetype/>
        <D:getcontentlength>54210</D:getcontentlength>
      </D:prop>
    </D:propstat>
  </D:response>
</D:multistatus>''';

    final entries = WebDavClient.parseMultistatusXml(
      sampleXml,
      requestedPath: '/dav/Filmler/',
    );
    // İstenen klasörün kendisi (`/dav/Filmler/`) filtrelenmiş olmalı -> 3 öğe
    expect(entries.length, 3);
    // Klasör önce sıralanmalı
    expect(entries[0].isDirectory, isTrue);
    expect(entries[0].name, 'Aksiyon & Bilim');

    final video = entries.firstWhere((e) => e.isVideo);
    expect(video.name, 'Dune.Part.Two.2024.2160p.WEB-DL.x265.mkv');
    expect(video.sizeBytes, 4294967296);
    expect(video.contentType, 'video/x-matroska');
    expect(video.lastModified, isNotNull);

    // Aynı klasördeki eşleşen .tr.srt altyazısı otomatik bulunmalı
    final matchedSub = WebDavClient.findMatchingSubtitleEntry(video, entries);
    expect(matchedSub, isNotNull);
    expect(matchedSub!.name, endsWith('.tr.srt'));

    // 2) Sürüm etiketi temizleyici (Film & Dizi)
    final parsedMovie = WebDavClient.parseReleaseFileName(
      'Dune.Part.Two.2024.2160p.WEB-DL.DDP5.1.x265-GRP.mkv',
    );
    expect(parsedMovie.title, 'Dune Part Two');
    expect(parsedMovie.year, '2024');
    expect(parsedMovie.season, isNull);

    final parsedEp = WebDavClient.parseReleaseFileName(
      '[Fansub] Severance.S02E03.1080p.HEVC.10bit.DUAL.TR.mkv',
    );
    expect(parsedEp.title, 'Severance');
    expect(parsedEp.season, 2);
    expect(parsedEp.episode, 3);

    // 3) Basic & Bearer Auth başlıkları + SecureVault/flutter_secure_storage ayrımı
    final basicAuth = WebDavClient.buildAuthHeaders(
      username: 'ali',
      secret: 'sifre123',
    );
    expect(basicAuth['Authorization'], startsWith('Basic '));

    final bearerAuth = WebDavClient.buildAuthHeaders(
      username: '',
      secret: 'my-token-xyz',
      useBearerAuth: true,
    );
    expect(bearerAuth['Authorization'], 'Bearer my-token-xyz');

    final vault = SecureVault(supportDirectory: tempDir);
    final ctrl = AppController(vault: vault);
    await ctrl.initialize();
    const acc = WebDavAccount(
      id: 'wd_1',
      name: 'Ev NAS',
      baseUrl: 'https://nas.example.com/dav',
      username: 'ali',
      rootPath: '/Filmler',
    );
    await ctrl.addOrUpdateWebDavAccount(acc, secret: 'cok-gizli-parola');
    // JSON dosyasında parola bulunmamalı, şifreli kasadan okunmalı
    final rawAccountsJson = await vault.readJsonMap('webdav_accounts_v1.json');
    expect(rawAccountsJson.toString(), isNot(contains('cok-gizli-parola')));
    expect(await ctrl.loadWebDavSecret('wd_1'), 'cok-gizli-parola');

    // 4) Yerel 127.0.0.1 loopback PROPFIND (207 Multi-Status) uçtan uca istemci testi
    final prevHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    final mockDav = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    String? receivedAuth;
    String? receivedDepth;
    mockDav.listen((req) async {
      receivedAuth = req.headers.value(HttpHeaders.authorizationHeader);
      receivedDepth = req.headers.value('Depth');
      req.response.statusCode = 207;
      req.response.headers.contentType =
          ContentType('application', 'xml', charset: 'utf-8');
      req.response.write(sampleXml);
      await req.response.close();
    });

    try {
      final localAcc = WebDavAccount(
        id: 'wd_local',
        name: 'Loopback DAV',
        baseUrl: 'http://127.0.0.1:${mockDav.port}/dav',
        username: 'testuser',
        rootPath: '/Filmler',
      );
      final davClient = WebDavClient();
      final ok = await davClient.testConnection(
        account: localAcc,
        secret: 'testpass',
      );
      expect(ok, isTrue);
      expect(receivedAuth, startsWith('Basic '));
      expect(receivedDepth, '1');

      final listed = await davClient.listDirectory(
        account: localAcc,
        secret: 'testpass',
      );
      expect(listed.length, 3);
      expect(
        WebDavClient.resolveEntryUrl(localAcc, listed.firstWhere((e) => e.isVideo)),
        'http://127.0.0.1:${mockDav.port}/dav/Filmler/Dune.Part.Two.2024.2160p.WEB-DL.x265.mkv',
      );
    } finally {
      await mockDav.close(force: true);
      HttpOverrides.global = prevHttpOverrides;
    }
  });

  test(
      'VodBridgeMatcher Cinemeta/Stremio film ve dizi bölümlerini mevcut IPTV VOD kataloğuyla doğru eşleştirir',
      () {
    // Türkçe karakter, ön ek, yıl ve kalite etiketi temizliği
    expect(
      VodBridgeMatcher.normalizeTitle('TR: DUNE: PART TWO (2024) 4K HDR DUBLAJ'),
      'dune part two',
    );
    expect(
      VodBridgeMatcher.normalizeTitle('NF - İstanbul İşgali 1080p WEB-DL'),
      'istanbul isgali',
    );

    const cinemetaMovie = MediaItem(
      id: 'stremio::com.linvo.cinemeta|movie|tt15239678',
      title: 'Dune: Part Two',
      kind: MediaKind.movie,
      categoryId: 'stremio_cinemeta_movie_top',
      year: '2024',
    );
    const iptvMovies = [
      MediaItem(
        id: '101',
        title: 'TR: Dune (1984) FHD',
        kind: MediaKind.movie,
        categoryId: '5',
        year: '1984',
        directStreamUrl: 'http://panel.example.com/movie/u/p/101.mp4',
      ),
      MediaItem(
        id: '102',
        title: 'TR: DUNE PART TWO (2024) 4K HEVC',
        kind: MediaKind.movie,
        categoryId: '5',
        year: '2024',
        directStreamUrl: 'http://panel.example.com/movie/u/p/102.mkv',
      ),
      MediaItem(
        id: '103',
        title: 'TR: Yıldızlararası (2014) 1080p',
        kind: MediaKind.movie,
        categoryId: '5',
        year: '2014',
        directStreamUrl: 'http://panel.example.com/movie/u/p/103.mp4',
      ),
    ];

    final matchedMovie = VodBridgeMatcher.findMatchingVodItem(
      stremioItem: cinemetaMovie,
      iptvCatalog: iptvMovies,
    );
    expect(matchedMovie?.id, '102');

    const unrelatedMovie = MediaItem(
      id: 'stremio::com.linvo.cinemeta|movie|tt9999999',
      title: 'Totally Different Documentary',
      kind: MediaKind.movie,
      categoryId: 'stremio_cinemeta_movie_top',
      year: '2025',
    );
    expect(
      VodBridgeMatcher.findMatchingVodItem(
        stremioItem: unrelatedMovie,
        iptvCatalog: iptvMovies,
      ),
      isNull,
    );

    // Dizi sezon/bölüm eşleştirmesi
    const iptvSeries = MediaItem(
      id: 's_44',
      title: 'TR: SEVERANCE (2022) 4K',
      kind: MediaKind.series,
      categoryId: '8',
      year: '2022',
    );
    const iptvDetails = SeriesDetails(
      series: iptvSeries,
      seasons: {
        1: [
          EpisodeItem(
            id: 'ep_11',
            seasonNumber: 1,
            episodeNumber: 1,
            title: '1. Bölüm',
            directUrl: 'http://panel.example.com/series/u/p/ep11.mkv',
          ),
        ],
        2: [
          EpisodeItem(
            id: 'ep_23',
            seasonNumber: 2,
            episodeNumber: 3,
            title: '3. Bölüm',
            containerExtension: 'mkv',
            directUrl: 'http://panel.example.com/series/u/p/ep23.mkv',
            sizeBytes: 1600000000,
          ),
        ],
      },
    );
    final matchedEp = VodBridgeMatcher.findMatchingEpisode(
      iptvSeriesDetails: iptvDetails,
      seasonNumber: 2,
      episodeNumber: 3,
    );
    expect(matchedEp?.id, 'ep_23');
    final opt = VodBridgeMatcher.buildIptvQualityOption(
      url: matchedEp!.directUrl!,
      extension: matchedEp.containerExtension,
      sizeBytes: matchedEp.sizeBytes,
    );
    expect(opt.label, 'IPTV VOD • Mevcut Katalog');
    expect(opt.url, 'http://panel.example.com/series/u/p/ep23.mkv');
  });

  test(
      'TorrServerClient infoHash + 0-tabanlı fileIdx değerini 1-tabanlı HTTP akışına çevirir ve /echo loopback bağlantısını doğrular',
      () async {
    // 1) StremioStreamCandidate yakalama (infoHash, fileIdx, sources)
    final res = StremioAddonClient.parseStreamsResponse({
      'streams': [
        {
          'name': '4K REMUX',
          'title': 'Dune.Part.Two.2024.2160p.REMUX.mkv',
          'infoHash': 'abcdef0123456789abcdef0123456789abcdef01',
          'fileIdx': 2,
          'sources': ['tracker:udp://tracker.example.com:80'],
          'behaviorHints': {
            'videoSize': 5000000000,
            'filename': 'Dune.Part.Two.2024.2160p.REMUX.mkv',
          },
        },
        {
          'name': '1080p',
          'title': 'Dune.Part.Two.1080p.mp4',
          'infoHash': '1111111111111111111111111111111111111111',
        },
      ],
    });
    expect(res.p2pCandidates.length, 2);
    expect(res.p2pCandidates.first.fileIdx, 2);
    expect(
      res.p2pCandidates.first.sources,
      contains('tracker:udp://tracker.example.com:80'),
    );
    expect(res.warningMessage, contains('TorrServer RAM Köprüsü'));

    // 2) 0-tabanlı fileIdx -> 1-tabanlı TorrServer index dönüşümü
    const cfg = TorrServerConfig(
      enabled: true,
      baseUrl: 'http://127.0.0.1:8090/',
      username: 'admin',
    );
    expect(
      TorrServerClient.buildStreamUrl(
        config: cfg,
        infoHash: res.p2pCandidates[0].infoHash,
        fileIdx: res.p2pCandidates[0].fileIdx,
      ),
      'http://127.0.0.1:8090/stream/video?link=abcdef0123456789abcdef0123456789abcdef01&index=3&play',
    );
    expect(
      TorrServerClient.buildStreamUrl(
        config: cfg,
        infoHash: res.p2pCandidates[1].infoHash,
        fileIdx: res.p2pCandidates[1].fileIdx,
      ),
      'http://127.0.0.1:8090/stream/video?link=1111111111111111111111111111111111111111&index=1&play',
    );

    final opt4k = TorrServerClient.buildQualityOption(
      config: cfg,
      candidate: res.p2pCandidates[0],
    );
    expect(opt4k.label, '4K • TorrServer RAM');
    expect(opt4k.url, endsWith('&index=3&play'));
    expect(opt4k.sizeBytes, 5000000000);

    // 3) SecureVault + flutter_secure_storage ayrımı
    final vault = SecureVault(supportDirectory: tempDir);
    await TorrServerClient.saveConfig(vault, cfg, password: 'ram-secret-pass');
    final rawJson = await vault.readJsonMap(TorrServerClient.kConfigFile);
    expect(rawJson.toString(), isNot(contains('ram-secret-pass')));
    final loadedCfg = await TorrServerClient.loadConfig(vault);
    expect(loadedCfg.enabled, isTrue);
    expect(loadedCfg.username, 'admin');
    expect(await vault.loadTorrServerPassword(), 'ram-secret-pass');

    // 4) Loopback GET /echo doğrulaması
    final prevHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    final mockTorr = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    String? seenAuth;
    mockTorr.listen((req) async {
      if (req.uri.path == '/echo') {
        seenAuth = req.headers.value(HttpHeaders.authorizationHeader);
        req.response.statusCode = HttpStatus.ok;
        req.response.write('MatriX.136');
      } else {
        req.response.statusCode = HttpStatus.notFound;
      }
      await req.response.close();
    });

    try {
      final version = await TorrServerClient().testEcho(
        config: TorrServerConfig(
          enabled: true,
          baseUrl: 'http://127.0.0.1:${mockTorr.port}',
          username: 'admin',
        ),
        password: 'ram-secret-pass',
      );
      expect(version, 'MatriX.136');
      expect(seenAuth, startsWith('Basic '));
    } finally {
      await mockTorr.close(force: true);
      HttpOverrides.global = prevHttpOverrides;
    }
  });

  test(
      'DownloadTaskItem eski localSubtitlePath alanını localSubtitlePaths listesine taşır ve DownloadStoragePolicy saklanır',
      () async {
    // Eski downloads_v1.json şeması (yalnızca tekil localSubtitlePath var)
    final migrated = DownloadTaskItem.fromJson({
      'id': 'movie_77',
      'title': 'Eski İndirme',
      'sourceUrl': 'https://example.com/77.mp4',
      'localFilePath': '/dl/77.mp4',
      'localSubtitlePath': '/dl/77.tr.srt',
      'status': 'completed',
      'receivedBytes': 1024,
      'totalBytes': 1024,
      'createdAt': '2026-11-29T10:00:00Z',
    });
    expect(migrated.localSubtitlePaths, ['/dl/77.tr.srt']);
    expect(migrated.localSubtitlePath, '/dl/77.tr.srt');
    expect(migrated.pendingAutoDelete, isFalse);

    // Çoklu altyazı eklendiğinde birincil localSubtitlePath ilk öğeyle tutarlı kalmalı
    final updated = migrated.copyWith(
      localSubtitlePaths: ['/dl/77.tr.srt', '/dl/77.en.vtt'],
      completedAt: DateTime.utc(2026, 12, 1, 12, 0),
      lastPlayedAt: DateTime.utc(2026, 12, 1, 13, 0),
      pendingAutoDelete: true,
    );
    final roundTrip = DownloadTaskItem.fromJson(updated.toJson());
    expect(roundTrip.localSubtitlePaths, ['/dl/77.tr.srt', '/dl/77.en.vtt']);
    expect(roundTrip.localSubtitlePath, '/dl/77.tr.srt');
    expect(roundTrip.completedAt, DateTime.utc(2026, 12, 1, 12, 0));
    expect(roundTrip.lastPlayedAt, DateTime.utc(2026, 12, 1, 13, 0));
    expect(roundTrip.pendingAutoDelete, isTrue);

    // DownloadStoragePolicy SecureVault kalıcılığı (player_prefs_v1.json'dan bağımsız)
    final vault = SecureVault(supportDirectory: tempDir);
    final dlMgr = DownloadManager(vault: vault);
    await dlMgr.initialize();
    expect(dlMgr.policy.maxQuotaMb, 4096);
    expect(dlMgr.policy.autoDeleteWatched, isTrue);

    await dlMgr.updatePolicy(
      const DownloadStoragePolicy(
        maxQuotaMb: 2048,
        autoDeleteWatched: false,
        watchedDeleteThreshold: 0.85,
        autoEvictOldestWhenFull: false,
      ),
    );
    final dlMgr2 = DownloadManager(vault: vault);
    await dlMgr2.initialize();
    expect(dlMgr2.policy.maxQuotaMb, 2048);
    expect(dlMgr2.policy.autoDeleteWatched, isFalse);
    expect(dlMgr2.policy.watchedDeleteThreshold, 0.85);
    expect(dlMgr2.policy.autoEvictOldestWhenFull, isFalse);
    dlMgr.dispose();
    dlMgr2.dispose();
  });

  test(
      'Kota aşımında en eski izlenmiş görev (HLS klasörü + yan altyazılarıyla) otomatik silinir, yer yetmezse indirme reddedilir',
      () async {
    final vault = SecureVault(supportDirectory: tempDir);
    final dlDir = await vault.getDownloadsDirectory();

    // 1) Eski izlenmiş HLS görevi (~700 KB) + yan altyazısı
    final oldHlsDir =
        Directory('${dlDir.path}${Platform.pathSeparator}old_hls_task');
    await oldHlsDir.create(recursive: true);
    final oldM3u8 =
        File('${oldHlsDir.path}${Platform.pathSeparator}local.m3u8');
    await oldM3u8.writeAsString('#EXTM3U\nseg_00000.ts\n#EXT-X-ENDLIST\n');
    final oldSeg =
        File('${oldHlsDir.path}${Platform.pathSeparator}seg_00000.ts');
    await oldSeg.writeAsBytes(List<int>.filled(700 * 1024, 0x11));
    final oldSub =
        File('${oldHlsDir.path}${Platform.pathSeparator}old.tr.srt');
    await oldSub.writeAsString('1\n00:00:01,000 --> 00:00:02,000\nEski\n');

    // 2) İzlenmemiş MP4 görevi (~600 KB) -> asla otomatik silinmemeli!
    final unwatchedFile =
        File('${dlDir.path}${Platform.pathSeparator}unwatched.mp4');
    await unwatchedFile.writeAsBytes(List<int>.filled(600 * 1024, 0x22));

    await vault.writeJsonMap('downloads_v1.json', {
      'items': [
        DownloadTaskItem(
          id: 'old_watched_hls',
          title: 'Eski İzlenen HLS',
          sourceUrl: 'https://example.com/old.m3u8',
          localFilePath: oldM3u8.path,
          localSubtitlePaths: [oldSub.path],
          status: DownloadStatus.completed,
          receivedBytes: 700 * 1024,
          totalBytes: 700 * 1024,
          createdAt: DateTime.utc(2026, 11, 20),
          completedAt: DateTime.utc(2026, 11, 20),
          lastPlayedAt: DateTime.utc(2026, 11, 21),
        ).toJson(),
        DownloadTaskItem(
          id: 'unwatched_mp4',
          title: 'İzlenmemiş Film',
          sourceUrl: 'https://example.com/unwatched.mp4',
          localFilePath: unwatchedFile.path,
          status: DownloadStatus.completed,
          receivedBytes: 600 * 1024,
          totalBytes: 600 * 1024,
          createdAt: DateTime.utc(2026, 11, 25),
          completedAt: DateTime.utc(2026, 11, 25),
        ).toJson(),
      ],
    });

    final dlMgr = DownloadManager(
      vault: vault,
      watchRatioLookup: (t) => t.id == 'old_watched_hls' ? 0.95 : 0.10,
    );
    await dlMgr.initialize();
    // Kota: 1 MB (1024 KB). Mevcut kullanım ~1300 KB -> 300 KB yeni görev eski izleneni silerek sığmalı!
    await dlMgr.updatePolicy(
      const DownloadStoragePolicy(
        maxQuotaMb: 1,
        autoEvictOldestWhenFull: true,
        watchedDeleteThreshold: 0.90,
      ),
    );

    final checkFit = await dlMgr.ensureQuotaForIncomingBytes(300 * 1024);
    expect(checkFit.allowed, isTrue);
    expect(checkFit.evictedCount, 1);
    expect(await oldHlsDir.exists(), isFalse);
    expect(await oldSub.exists(), isFalse);
    expect(await unwatchedFile.exists(), isTrue);
    expect(dlMgr.taskFor('old_watched_hls'), isNull);

    // Şimdi yalnızca 600 KB izlenmemiş dosya kaldı; 800 KB yeni görev kotayı aşar ve reddedilmelidir!
    final addedRejected = await dlMgr.enqueueDownload(
      id: 'too_big',
      title: 'Çok Büyük Film',
      sourceUrl: 'https://example.com/big.mp4',
      expectedBytes: 800 * 1024,
    );
    expect(addedRejected, 0);
    expect(dlMgr.lastQuotaError, contains('kotası dolu'));
    expect(dlMgr.taskFor('too_big'), isNull);
    dlMgr.dispose();
  });

  test(
      'İzle & Sil oynatma sırasında dosyayı silmez, pendingAutoDelete işaretler ve kapanış temizliğinde güvenle siler',
      () async {
    final vault = SecureVault(supportDirectory: tempDir);
    final dlDir = await vault.getDownloadsDirectory();
    final vidFile = File('${dlDir.path}${Platform.pathSeparator}watched_ep.mp4');
    await vidFile.writeAsBytes(List<int>.filled(4096, 0x33));
    final subFile =
        File('${dlDir.path}${Platform.pathSeparator}watched_ep.tr.srt');
    await subFile.writeAsString('1\n00:00:01,000 --> 00:00:02,000\nTest\n');

    await vault.writeJsonMap('downloads_v1.json', {
      'items': [
        DownloadTaskItem(
          id: 'ep_1_1',
          title: 'Dizi S1B1',
          sourceUrl: 'https://example.com/ep1.mp4',
          localFilePath: vidFile.path,
          localSubtitlePaths: [subFile.path],
          status: DownloadStatus.completed,
          receivedBytes: 4096,
          totalBytes: 4096,
          createdAt: DateTime.utc(2026, 12, 1),
          completedAt: DateTime.utc(2026, 12, 1),
        ).toJson(),
      ],
    });

    final dlMgr = DownloadManager(vault: vault);
    await dlMgr.initialize();

    // Oynatma sırasında %92 izlendi -> dosya kilitli olabileceğinden silinmez, yalnızca işaretlenir!
    await dlMgr.markTaskPlayedProgress('ep_1_1', 0.92);
    expect(dlMgr.taskFor('ep_1_1')?.pendingAutoDelete, isTrue);
    expect(dlMgr.taskFor('ep_1_1')?.lastPlayedAt, isNotNull);
    expect(await vidFile.exists(), isTrue);
    expect(await subFile.exists(), isTrue);

    // Oynatıcı kapandıktan (player.dispose()) sonra temizlik çalışır
    final cleaned = await dlMgr.cleanupPendingWatchedDownloads();
    expect(cleaned, 1);
    expect(await vidFile.exists(), isFalse);
    expect(await subFile.exists(), isFalse);
    expect(dlMgr.taskFor('ep_1_1'), isNull);
    dlMgr.dispose();
  });

  test(
      'HlsOfflineDownloader playlisti göreli yerel segmentler + EXT-X-MAP + local.m3u8 olarak yeniden yazar ve mevcut segmenti atlayarak devam eder',
      () async {
    // 1) Saf playlist yeniden yazma doğrulaması
    const mediaPlaylist = '''#EXTM3U
#EXT-X-VERSION:7
#EXT-X-TARGETDURATION:6
#EXT-X-MAP:URI="init/header.mp4"
#EXT-X-KEY:METHOD=AES-128,URI="keys/enc.key"
#EXTINF:6.0,
chunks/part0.m4s
#EXTINF:5.5,
https://cdn.example.com/vod/chunks/part1.m4s
#EXT-X-ENDLIST
''';
    final parsed = HlsOfflineDownloader.parseAndRewriteMediaPlaylist(
      mediaPlaylist,
      Uri.parse('https://cdn.example.com/vod/index.m3u8'),
    );
    expect(parsed.auxiliaryFiles.length, 2);
    expect(parsed.auxiliaryFiles[0].localFileName, 'init_0.mp4');
    expect(
      parsed.auxiliaryFiles[0].remoteUrl,
      'https://cdn.example.com/vod/init/header.mp4',
    );
    expect(parsed.auxiliaryFiles[1].localFileName, 'key_0.key');
    expect(parsed.segments.length, 2);
    expect(parsed.segments[0].localFileName, 'seg_00000.m4s');
    expect(parsed.segments[1].localFileName, 'seg_00001.m4s');
    expect(parsed.totalDurationSeconds, closeTo(11.5, 0.01));
    expect(parsed.rewrittenPlaylist, contains('#EXT-X-MAP:URI="init_0.mp4"'));
    expect(
      parsed.rewrittenPlaylist,
      contains('#EXT-X-KEY:METHOD=AES-128,URI="key_0.key"'),
    );
    expect(parsed.rewrittenPlaylist, contains('seg_00000.m4s'));
    expect(parsed.rewrittenPlaylist, contains('seg_00001.m4s'));

    // 2) Loopback HTTP sunucusuyla indirme + mevcut segmenti atlayarak devam etme testi
    final prevHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    final requestedPaths = <String>[];
    final hlsServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    hlsServer.listen((req) async {
      requestedPaths.add(req.uri.path);
      if (req.uri.path == '/master.m3u8') {
        req.response.statusCode = HttpStatus.ok;
        req.response.write('''#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=2500000,RESOLUTION=1280x720
media_720.m3u8
''');
      } else if (req.uri.path == '/media_720.m3u8') {
        req.response.statusCode = HttpStatus.ok;
        req.response.write('''#EXTM3U
#EXT-X-VERSION:7
#EXT-X-TARGETDURATION:4
#EXT-X-MAP:URI="init.mp4"
#EXTINF:4.0,
seg0.m4s
#EXTINF:4.0,
seg1.m4s
#EXT-X-ENDLIST
''');
      } else {
        req.response.statusCode = HttpStatus.ok;
        req.response.add(List<int>.filled(512, 0x55));
      }
      await req.response.close();
    });

    try {
      final targetDir =
          Directory('${tempDir.path}${Platform.pathSeparator}hls_out');
      await targetDir.create(recursive: true);

      // İlk segmentin daha önce indirilmiş olduğunu simüle et (duraklat/devam et)
      final preExistingSeg0 =
          File('${targetDir.path}${Platform.pathSeparator}seg_00000.m4s');
      await preExistingSeg0.writeAsBytes(List<int>.filled(512, 0x99));

      final downloader = HlsOfflineDownloader();
      final result = await downloader.downloadToFolder(
        playlistUrl: 'http://127.0.0.1:${hlsServer.port}/master.m3u8',
        targetDir: targetDir,
      );

      expect(result.totalSegments, 2);
      expect(result.skippedSegments, 1);
      expect(File(result.localPlaylistPath).existsSync(), isTrue);
      expect(
        File('${targetDir.path}${Platform.pathSeparator}init_0.mp4')
            .existsSync(),
        isTrue,
      );
      expect(
        File('${targetDir.path}${Platform.pathSeparator}seg_00001.m4s')
            .existsSync(),
        isTrue,
      );
      // seg0 zaten diskte olduğu için sunucudan tekrar çekilmemiş olmalı!
      expect(requestedPaths, isNot(contains('/seg0.m4s')));
      expect(requestedPaths, contains('/seg1.m4s'));
      expect(requestedPaths, contains('/init.mp4'));
      final writtenM3u8 = await File(result.localPlaylistPath).readAsString();
      expect(writtenM3u8, contains('URI="init_0.mp4"'));
      expect(writtenM3u8, contains('seg_00000.m4s'));
      expect(writtenM3u8, contains('seg_00001.m4s'));
    } finally {
      await hlsServer.close(force: true);
      HttpOverrides.global = prevHttpOverrides;
    }
  });

  test(
      'LanRemoteControlService PIN/token doğrulaması, yetkisiz 401 ve yerel 127.0.0.1 /remote/play + /remote/command akışını yürütür',
      () async {
    final prevHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;

    final receiverVault = SecureVault(supportDirectory: tempDir);
    final senderDir =
        await Directory('${tempDir.path}${Platform.pathSeparator}sender')
            .create(recursive: true);
    final senderVault = SecureVault(supportDirectory: senderDir);

    final receiver = LanRemoteControlService(
      vault: receiverVault,
      deviceName: 'Salon Google TV',
      platformLabel: 'android',
    );
    final sender = LanRemoteControlService(
      vault: senderVault,
      deviceName: 'Ali Telefon',
      platformLabel: 'android',
    );

    LanRemotePlayRequest? receivedPlay;
    final receivedCommands = <LanRemoteCommand>[];
    var simulatedPlaying = true;
    var simulatedPosition = 120;
    var simulatedVolume = 85.0;

    receiver.onIncomingPlayRequest = (req) async {
      receivedPlay = req;
      receiver.registerActivePlayer(
        LanRemoteActivePlayerBridge(
          getStatus: () => LanRemotePlaybackStatus(
            hasActivePlayer: true,
            playing: simulatedPlaying,
            itemId: req.item.id,
            title: req.item.title,
            kind: req.item.kind.name,
            positionSeconds: simulatedPosition,
            durationSeconds: 3600,
            volume: simulatedVolume,
          ),
          onReplacePlayback: (next) async {
            receivedPlay = next;
          },
          onCommand: (cmd) async {
            receivedCommands.add(cmd);
            if (cmd.command == 'togglePlay') {
              simulatedPlaying = !simulatedPlaying;
            } else if (cmd.command == 'seekDelta') {
              simulatedPosition += cmd.deltaSeconds ?? 0;
            } else if (cmd.command == 'setVolume') {
              simulatedVolume = cmd.volume ?? simulatedVolume;
            }
          },
        ),
      );
    };

    try {
      await receiver.initialize(
        startReceiverImmediately: false,
        startDiscoveryImmediately: false,
      );
      await sender.initialize(
        startReceiverImmediately: false,
        startDiscoveryImmediately: false,
      );
      final boundPort = await receiver.startReceiver(
        port: 0,
        bindAddress: InternetAddress.loopbackIPv4,
      );
      expect(boundPort, isNotNull);
      expect(receiver.receiverPin.length, 6);

      final peer = sender.addManualPeer('127.0.0.1:$boundPort')!;

      // 1) PIN veya token olmadan yapılan istek 401 Unauthorized dönmeli
      await expectLater(
        () => sender.fetchPeerInfo(peer),
        throwsA(
          isA<LanRemoteException>().having((e) => e.statusCode, 'status', 401),
        ),
      );

      // 2) Yanlış PIN ile yapılan istek de 401 dönmeli
      final wrongPin = receiver.receiverPin == '000000' ? '111111' : '000000';
      await expectLater(
        () => sender.fetchPeerInfo(peer, pin: wrongPin),
        throwsA(
          isA<LanRemoteException>().having((e) => e.statusCode, 'status', 401),
        ),
      );

      // 3) Doğru 6 haneli PIN ile /remote/info çağrısı eşleşme token'ı üretip kaydetmeli
      final info = await sender.fetchPeerInfo(peer, pin: receiver.receiverPin);
      expect(info.deviceName, 'Salon Google TV');
      expect(info.issuedToken, isNotNull);
      expect(sender.hasSavedTokenForPeer(peer), isTrue);

      // 4) Eşleşme sonrası PIN vermeden yalnızca Bearer token ile /remote/play gönder
      const castItem = MediaItem(
        id: 'vod_42',
        title: 'Dune: Part Two',
        kind: MediaKind.movie,
        categoryId: 'movies',
        directStreamUrl: 'https://cdn.example.com/dune2.m3u8',
        httpHeaders: {'Referer': 'https://cdn.example.com/'},
      );
      await sender.sendPlay(
        peer,
        const LanRemotePlayRequest(
          item: castItem,
          streamUrl: 'https://cdn.example.com/dune2.m3u8',
          startPositionSeconds: 120,
          httpHeaders: {'Referer': 'https://cdn.example.com/'},
        ),
      );
      expect(receivedPlay, isNotNull);
      expect(receivedPlay!.item.title, 'Dune: Part Two');
      expect(receivedPlay!.startPositionSeconds, 120);
      expect(receivedPlay!.httpHeaders?['Referer'], 'https://cdn.example.com/');

      // 5) Mini kumanda komutları (/remote/command) Bearer token ile çalışmalı
      final afterSeek = await sender.sendCommand(
        peer,
        'seekDelta',
        deltaSeconds: 85,
      );
      expect(afterSeek.positionSeconds, 205);

      final afterToggle = await sender.sendCommand(peer, 'togglePlay');
      expect(afterToggle.playing, isFalse);

      final afterVol = await sender.sendCommand(
        peer,
        'setVolume',
        volume: 40.0,
      );
      expect(afterVol.volume, 40.0);
      expect(receivedCommands.map((c) => c.command).toList(), [
        'seekDelta',
        'togglePlay',
        'setVolume',
      ]);
    } finally {
      await receiver.stopReceiver();
      receiver.dispose();
      sender.dispose();
      HttpOverrides.global = prevHttpOverrides;
    }
  });

  test(
      'TraktSyncService Device Code akışı, token yenileme, Up Next eşitleme ve VodBridgeMatcher eşleştirmesini doğrular',
      () async {
    final prevHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;

    var pollCount = 0;
    var refreshCalled = false;
    var scrobbleCount = 0;

    final mockTrakt = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    mockTrakt.listen((req) async {
      final path = req.uri.path;
      req.response.headers.contentType = ContentType.json;

      if (path == '/oauth/device/code' && req.method == 'POST') {
        req.response.statusCode = 200;
        req.response.write(
          jsonEncode({
            'device_code': 'dev_code_999',
            'user_code': 'AURA-2026',
            'verification_url': 'https://trakt.tv/activate',
            'expires_in': 600,
            'interval': 1,
          }),
        );
      } else if (path == '/oauth/device/token' && req.method == 'POST') {
        pollCount++;
        if (pollCount == 1) {
          req.response.statusCode = 400; // pending
        } else if (pollCount == 2) {
          req.response.statusCode = 429; // slow down
          req.response.headers.set('Retry-After', '6');
        } else {
          req.response.statusCode = 200;
          req.response.write(
            jsonEncode({
              'access_token': 'acc_initial_1',
              'refresh_token': 'ref_initial_1',
              'expires_in': 60, // 5 dk içinde dolacak -> refresh tetiklenmeli
              'created_at': DateTime.now().millisecondsSinceEpoch ~/ 1000,
            }),
          );
        }
      } else if (path == '/oauth/token' && req.method == 'POST') {
        final body = await utf8.decoder.bind(req).join();
        final map = jsonDecode(body) as Map<String, dynamic>;
        if (map['grant_type'] == 'refresh_token' &&
            map['refresh_token'] == 'ref_initial_1') {
          refreshCalled = true;
          req.response.statusCode = 200;
          req.response.write(
            jsonEncode({
              'access_token': 'acc_refreshed_2',
              'refresh_token': 'ref_refreshed_2',
              'expires_in': 7776000,
              'created_at': DateTime.now().millisecondsSinceEpoch ~/ 1000,
            }),
          );
        } else {
          req.response.statusCode = 400;
        }
      } else if (path == '/sync/watched/shows' && req.method == 'GET') {
        final auth = req.headers.value(HttpHeaders.authorizationHeader);
        if (auth != 'Bearer acc_refreshed_2') {
          req.response.statusCode = 401;
        } else {
          req.response.statusCode = 200;
          req.response.write(
            jsonEncode([
              {
                'last_watched_at': '2026-11-30T20:00:00.000Z',
                'show': {
                  'title': 'Severance',
                  'year': 2022,
                  'ids': {
                    'trakt': 170560,
                    'slug': 'severance',
                    'imdb': 'tt11280740',
                    'tmdb': 95396,
                  },
                },
              },
              {
                'last_watched_at': '2026-11-29T18:00:00.000Z',
                'show': {
                  'title': 'İstanbul İşgali',
                  'year': 2024,
                  'ids': {
                    'trakt': 999001,
                    'slug': 'istanbul-isgali',
                  },
                },
              },
            ]),
          );
        }
      } else if (path == '/shows/severance/progress/watched') {
        req.response.statusCode = 200;
        req.response.write(
          jsonEncode({
            'aired': 19,
            'completed': 12,
            'next_episode': {
              'season': 2,
              'number': 4,
              'title': 'Woe\'s Hollow',
            },
          }),
        );
      } else if (path == '/shows/istanbul-isgali/progress/watched') {
        req.response.statusCode = 200;
        req.response.write(
          jsonEncode({
            'aired': 8,
            'completed': 3,
            'next_episode': {
              'season': 1,
              'number': 4,
              'title': 'Dördüncü Gece',
            },
          }),
        );
      } else if (path.startsWith('/scrobble/')) {
        scrobbleCount++;
        req.response.statusCode = 201;
        req.response.write(jsonEncode({'ok': true}));
      } else {
        req.response.statusCode = 404;
      }
      await req.response.close();
    });

    try {
      final vault = SecureVault(supportDirectory: tempDir);
      final trakt = TraktSyncService(
        vault: vault,
        baseUrl: 'http://127.0.0.1:${mockTrakt.port}',
        requestDelay: Duration.zero,
      );
      await trakt.initialize();
      await trakt.saveCredentials(
        clientId: 'user_client_id_abc',
        clientSecret: 'user_client_secret_xyz',
      );

      final session = await trakt.requestDeviceCode();
      expect(session.userCode, 'AURA-2026');

      final p1 = await trakt.pollDeviceTokenOnce(session);
      expect(p1.outcome, TraktPollOutcome.pending);

      final p2 = await trakt.pollDeviceTokenOnce(session);
      expect(p2.outcome, TraktPollOutcome.slowDown);
      expect(p2.retryAfterSeconds, 6);

      final p3 = await trakt.pollDeviceTokenOnce(session);
      expect(p3.outcome, TraktPollOutcome.authorized);
      expect(trakt.isConnected, isTrue);

      // Access token süresi yakında dolduğu için syncUpNext otomatik refresh yapmalı
      final upNext = await trakt.syncUpNext();
      expect(refreshCalled, isTrue);
      expect(upNext.length, 2);
      expect(upNext.first.showTitle, 'Severance');
      expect(upNext.first.episodeCode, 'S02E04');

      // Scrobble çağrısı çalışmalı
      final scrobbled = await trakt.scrobble(
        action: 'stop',
        item: const MediaItem(
          id: 'series_1',
          title: 'Severance',
          kind: MediaKind.series,
          categoryId: 'cat',
          tmdbId: 95396,
        ),
        episode: const EpisodeItem(
          id: 'ep_2_4',
          title: 'Woe\'s Hollow',
          seasonNumber: 2,
          episodeNumber: 4,
        ),
        progressPercent: 88.5,
      );
      expect(scrobbled, isTrue);
      expect(scrobbleCount, 1);

      // UpNext -> VodBridgeMatcher katalog eşleştirme doğrulaması (ID + Türkçe başlık)
      const catalog = [
        MediaItem(
          id: 'iptv_sev',
          title: 'APPLE: Severance (2022) 4K',
          kind: MediaKind.series,
          categoryId: 'series_1',
          tmdbId: 95396,
        ),
        MediaItem(
          id: 'iptv_ist',
          title: 'TR: ISTANBUL ISGALI (2024) 1080p',
          kind: MediaKind.series,
          categoryId: 'series_2',
          year: '2024',
        ),
      ];
      final m1 = TraktSyncService.matchUpNextToCatalog(upNext[0], catalog);
      expect(m1?.id, 'iptv_sev');

      final m2 = TraktSyncService.matchUpNextToCatalog(upNext[1], catalog);
      expect(m2?.id, 'iptv_ist');

      trakt.dispose();
    } finally {
      await mockTrakt.close(force: true);
      HttpOverrides.global = prevHttpOverrides;
    }
  });

  test(
      'VoiceSearchService mock MethodChannel başarı, iptal (null) ve PlatformException durumlarını güvenle yönetir',
      () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel(VoiceSearchService.channelName);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    final voiceAndroid = const VoiceSearchService(
      channel: channel,
      overrideIsAndroid: true,
      overrideIsWindows: false,
    );

    try {
      // 1) Başarılı ses tanıma
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'startVoiceSearch');
        final args = Map<String, dynamic>.from(call.arguments as Map);
        expect(args['language'], 'tr-TR');
        return 'Kurtlar Vadisi';
      });
      final ok = await voiceAndroid.startVoiceSearch();
      expect(ok.status, VoiceSearchStatus.recognized);
      expect(ok.hasText, isTrue);
      expect(ok.text, 'Kurtlar Vadisi');

      // 2) Kullanıcı iptali (null dönüşü)
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      final cancelled = await voiceAndroid.startVoiceSearch();
      expect(cancelled.status, VoiceSearchStatus.cancelled);
      expect(cancelled.hasText, isFalse);

      // 3) PlatformException (cihazda konuşma tanıma servisi yok)
      messenger.setMockMethodCallHandler(channel, (_) async {
        throw PlatformException(
          code: 'SPEECH_UNAVAILABLE',
          message: 'Bu cihazda yerleşik ses tanıma servisi bulunamadı.',
        );
      });
      final err = await voiceAndroid.startVoiceSearch();
      expect(err.status, VoiceSearchStatus.unavailable);
      expect(err.message, contains('ses tanıma'));

      // 4) Windows Win + H tetikleme ve yedek ipucu testi
      final voiceWinOk = VoiceSearchService(
        overrideIsAndroid: false,
        overrideIsWindows: true,
        windowsDictationTrigger: () async => true,
      );
      final winOk = await voiceWinOk.startVoiceSearch();
      expect(winOk.status, VoiceSearchStatus.windowsDictationTriggered);

      final voiceWinFallback = VoiceSearchService(
        overrideIsAndroid: false,
        overrideIsWindows: true,
        windowsDictationTrigger: () async => false,
      );
      final winFb = await voiceWinFallback.startVoiceSearch();
      expect(winFb.status, VoiceSearchStatus.unavailable);
      expect(winFb.message, contains('Win + H'));
    } finally {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  testWidgets(
      'AuraSearchField Windows Win+H diktesinde noktalamayı temizler, 650ms sonra otomatik arar ve Android sesli aramada anında tetikler',
      (tester) async {
    // 1) Dikte noktalama temizleyici birim doğrulaması
    expect(
      VoiceSearchService.sanitizeDictatedQuery('  Kurtlar Vadisi.  '),
      'Kurtlar Vadisi',
    );
    expect(
      VoiceSearchService.sanitizeDictatedQuery('Mr. Robot?! '),
      'Mr. Robot',
    );
    expect(
      VoiceSearchService.sanitizeDictatedQuery('Dune,   Part   Two...'),
      'Dune, Part Two',
    );

    // 2) Windows Win+H dikte -> 650ms debounce ile otomatik submit + nokta temizliği
    final winCtrl = TextEditingController();
    final submitted = <String>[];
    final changed = <String>[];

    final winVoice = VoiceSearchService(
      overrideIsAndroid: false,
      overrideIsWindows: true,
      windowsDictationTrigger: () async => true,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: AuraSearchField(
              controller: winCtrl,
              hintText: 'Ara...',
              voiceService: winVoice,
              onChanged: changed.add,
              onSubmitted: submitted.add,
            ),
          ),
        ),
      ),
    );

    // Mikrofon butonuna bas -> Windows dikte oturumu aktif olur
    await tester.tap(find.byIcon(Icons.mic_rounded));
    await tester.pump();

    // Windows Win+H Enter basmadan sonuna nokta ekleyerek metni yazar
    await tester.enterText(find.byType(TextField), '  Kurtlar Vadisi. ');
    await tester.pump(const Duration(milliseconds: 300));
    expect(submitted, isEmpty);

    // 650ms eşiği geçince nokta temizlenip onSubmitted otomatik tetiklenmeli
    await tester.pump(const Duration(milliseconds: 400));
    expect(winCtrl.text, 'Kurtlar Vadisi');
    expect(submitted, ['Kurtlar Vadisi']);
    expect(changed.last, 'Kurtlar Vadisi');

    winCtrl.dispose();

    // 3) Android MethodChannel sesli arama -> anında temizlenmiş onChanged + onSubmitted
    const channel = MethodChannel(VoiceSearchService.channelName);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => 'Breaking Bad?!');

    try {
      final androidCtrl = TextEditingController();
      final androidChanged = <String>[];
      final androidSubmitted = <String>[];
      const androidVoice = VoiceSearchService(
        channel: channel,
        overrideIsAndroid: true,
        overrideIsWindows: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: AuraSearchField(
                controller: androidCtrl,
                hintText: 'Ara...',
                voiceService: androidVoice,
                onChanged: androidChanged.add,
                onSubmitted: androidSubmitted.add,
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byIcon(Icons.mic_rounded));
      await tester.pump();

      expect(androidCtrl.text, 'Breaking Bad');
      expect(androidChanged, ['Breaking Bad']);
      expect(androidSubmitted, ['Breaking Bad']);
      androidCtrl.dispose();
    } finally {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  test(
      'CatalogFilterService puan ayrıştırma ve IMDb yüksekten/düşükten sıralamada puansızları her zaman en sonda tutar',
      () {
    expect(CatalogFilterService.parseImdbRating('8,4'), 8.4);
    expect(CatalogFilterService.parseImdbRating('7.5/10'), 7.5);
    expect(CatalogFilterService.parseImdbRating('IMDb 9.1'), 9.1);
    expect(CatalogFilterService.parseImdbRating('N/A'), isNull);
    expect(CatalogFilterService.parseImdbRating('0'), isNull);
    expect(CatalogFilterService.parseImdbRating(''), isNull);
    expect(CatalogFilterService.parseImdbRating(null), isNull);
    expect(CatalogFilterService.parseImdbRating(11.2), isNull);
    expect(CatalogFilterService.parseImdbRating(-3), isNull);
    // 5'lik Xtream puanı 10'luk IMDb ölçeğine çevrilmeli
    expect(CatalogFilterService.parseXtreamRating(null, '4.3'), 8.6);
    expect(CatalogFilterService.parseXtreamRating('7.8', '4.3'), 7.8);

    final original = [
      const MediaItem(
        id: 'u1',
        title: 'Zeynep Belgeseli',
        kind: MediaKind.movie,
        categoryId: '1',
      ),
      const MediaItem(
        id: 'm1',
        title: 'Orta Film',
        kind: MediaKind.movie,
        categoryId: '1',
        rating: 7.4,
      ),
      const MediaItem(
        id: 'u2',
        title: 'Alfa Puansız',
        kind: MediaKind.movie,
        categoryId: '1',
        rating: 0,
      ),
      const MediaItem(
        id: 'm2',
        title: 'Zirve Film',
        kind: MediaKind.movie,
        categoryId: '1',
        rating: 9.2,
      ),
      const MediaItem(
        id: 'm3',
        title: 'Düşük Puanlı Film',
        kind: MediaKind.movie,
        categoryId: '1',
        rating: 5.1,
      ),
    ];

    final desc = CatalogFilterService.filterAndSort(
      items: original,
      sortOption: CatalogSortOption.ratingDesc,
    );
    expect(desc.map((e) => e.id).toList(), ['m2', 'm1', 'm3', 'u2', 'u1']);

    final asc = CatalogFilterService.filterAndSort(
      items: original,
      sortOption: CatalogSortOption.ratingAsc,
    );
    // Düşükten yükseğe sıralarken de puansızlar (u2, u1) en sonda kalmalı!
    expect(asc.map((e) => e.id).toList(), ['m3', 'm1', 'm2', 'u2', 'u1']);

    // Orijinal liste mutate edilmemiş olmalı
    expect(original.map((e) => e.id).toList(), ['u1', 'm1', 'u2', 'm2', 'm3']);
  });

  test(
      'CatalogFilterService İngilizce/Türkçe tür ve kategori yedek normalizasyonu ile yıl sıralamasını doğru uygular',
      () {
    expect(
      CatalogFilterService.parseGenresFromRaw('Science Fiction, Action'),
      ['Bilim Kurgu', 'Aksiyon'],
    );
    expect(
      CatalogFilterService.parseGenresFromRaw('Sci-Fi & Fantasy / Drama'),
      ['Bilim Kurgu', 'Fantastik', 'Dram'],
    );
    expect(
      CatalogFilterService.extractFallbackGenresFromCategory(
        'NETFLIX: ANİMASYON',
      ),
      ['Animasyon'],
    );
    expect(
      CatalogFilterService.extractFallbackGenresFromCategory(
        'TR: KORKU / GERİLİM FİLMLERİ',
      ),
      ['Korku', 'Gerilim'],
    );

    // Geriye dönük uyumluluk: genres alanı olmayan eski JSON önbelleği hatasız açılmalı
    final legacyItem = MediaItem.fromJson({
      'id': 'legacy_1',
      'title': 'Eski Film (2019)',
      'kind': 'movie',
      'categoryId': '10',
      'categoryName': 'TR: AKSİYON',
    });
    expect(legacyItem.genres, isEmpty);
    expect(CatalogFilterService.resolveGenresForItem(legacyItem), ['Aksiyon']);
    expect(CatalogFilterService.parseReleaseYear(legacyItem), 2019);

    final pool = [
      const MediaItem(
        id: 's1',
        title: 'Dune: Part Two',
        kind: MediaKind.movie,
        categoryId: '1',
        year: '2024',
        genres: ['Science Fiction', 'Action'],
      ),
      const MediaItem(
        id: 's2',
        title: 'Kayıp Yılsız Film',
        kind: MediaKind.movie,
        categoryId: '1',
        categoryName: 'NETFLIX: ANİMASYON',
      ),
      const MediaItem(
        id: 's3',
        title: 'Breaking Bad',
        kind: MediaKind.series,
        categoryId: '2',
        year: '2008–2013',
        genres: ['Crime', 'Drama'],
      ),
    ];

    final buckets = CatalogFilterService.extractAvailableGenres(pool);
    final names = buckets.map((b) => b.name).toSet();
    expect(names, containsAll(['Bilim Kurgu', 'Aksiyon', 'Animasyon', 'Suç', 'Dram']));
    // Boş sonuç veren ölü tür olmamalı
    expect(names, isNot(contains('Western')));

    final byYearDesc = CatalogFilterService.filterAndSort(
      items: pool,
      sortOption: CatalogSortOption.yearDesc,
    );
    expect(byYearDesc.map((e) => e.id).toList(), ['s1', 's3', 's2']);

    final byYearAsc = CatalogFilterService.filterAndSort(
      items: pool,
      sortOption: CatalogSortOption.yearAsc,
    );
    // Yılsız s2 her iki yönde de en sonda kalmalı
    expect(byYearAsc.map((e) => e.id).toList(), ['s3', 's1', 's2']);

    final animOnly = CatalogFilterService.filterAndSort(
      items: pool,
      selectedGenres: {'Animasyon'},
    );
    expect(animOnly.map((e) => e.id).toList(), ['s2']);
  });

  testWidgets(
      'CatalogFilterBar tür seçimi, IMDb yüksekten düşüğe sıralama ve Temizle düğmesini doğru çalıştırır',
      (tester) async {
    var selectedGenres = <String>{};
    var sortOption = CatalogSortOption.defaultOrder;
    var clearedCount = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              return Padding(
                padding: const EdgeInsets.all(16),
                child: CatalogFilterBar(
                  availableGenres: const [
                    GenreBucket(name: 'Aksiyon', count: 12),
                    GenreBucket(name: 'Bilim Kurgu', count: 5),
                  ],
                  selectedGenres: selectedGenres,
                  sortOption: sortOption,
                  resultCount: selectedGenres.contains('Aksiyon') ? 12 : 17,
                  totalCount: 17,
                  onToggleGenre: (g) => setState(() {
                    final next = Set<String>.from(selectedGenres);
                    if (!next.remove(g)) next.add(g);
                    selectedGenres = next;
                  }),
                  onClearGenres: () => setState(() => selectedGenres = {}),
                  onSortChanged: (opt) => setState(() => sortOption = opt),
                  onClearAll: () => setState(() {
                    clearedCount++;
                    selectedGenres = {};
                    sortOption = CatalogSortOption.defaultOrder;
                  }),
                ),
              );
            },
          ),
        ),
      ),
    );

    // Başlangıçta Temizle düğmesi görünmemeli
    expect(find.text('Temizle'), findsNothing);
    expect(find.text('Sırala: Varsayılan'), findsOneWidget);

    // Tür çipine tıkla
    await tester.tap(find.text('Aksiyon (12)'));
    await tester.pumpAndSettle();
    expect(selectedGenres, {'Aksiyon'});
    expect(find.text('12 / 17 içerik'), findsOneWidget);
    expect(find.text('Temizle'), findsOneWidget);

    // Sırala menüsünü açıp IMDb Puanı: Yüksekten Düşüğe seç
    await tester.tap(find.text('Sırala: Varsayılan'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('IMDb Puanı: Yüksekten Düşüğe'));
    await tester.pumpAndSettle();
    expect(sortOption, CatalogSortOption.ratingDesc);
    expect(find.text('Sırala: IMDb ↓'), findsOneWidget);

    // Temizle düğmesine tıkla -> her şey sıfırlanmalı
    await tester.tap(find.text('Temizle'));
    await tester.pumpAndSettle();
    expect(clearedCount, 1);
    expect(selectedGenres, isEmpty);
    expect(sortOption, CatalogSortOption.defaultOrder);
    expect(find.text('Sırala: Varsayılan'), findsOneWidget);
    expect(find.text('Temizle'), findsNothing);
  });

  testWidgets(
      'AuraSearchField Google TV D-Pad modunda klavye tuzağı oluşturmadan sağdaki mikrofona, yukarı/aşağıya geçer ve OK ile yazma modunu açar',
      (tester) async {
    final topFocus = FocusNode(debugLabel: 'TopBtn');
    final bottomFocus = FocusNode(debugLabel: 'BottomBtn');
    final textFocus = FocusNode(debugLabel: 'InnerText');
    final searchCtrl = TextEditingController();

    await tester.pumpWidget(
      MaterialApp(
        shortcuts: <ShortcutActivator, Intent>{
          ...WidgetsApp.defaultShortcuts,
          const SingleActivator(LogicalKeyboardKey.select):
              const ActivateIntent(),
        },
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FilledButton(
                  focusNode: topFocus,
                  autofocus: true,
                  onPressed: () {},
                  child: const Text('Üst Buton'),
                ),
                const SizedBox(height: 16),
                AuraSearchField(
                  controller: searchCtrl,
                  focusNode: textFocus,
                  hintText: 'TV Arama...',
                  tvTwoStageFocus: true,
                ),
                const SizedBox(height: 16),
                FilledButton(
                  focusNode: bottomFocus,
                  onPressed: () {},
                  child: const Text('Alt Buton'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(topFocus.hasFocus, isTrue);
    expect(textFocus.hasFocus, isFalse);

    // 1) Aşağı ok: dış arama kapsayıcısına geçer, iç TextField klavyeyi açmaz!
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(topFocus.hasFocus, isFalse);
    expect(textFocus.hasFocus, isFalse);
    expect(bottomFocus.hasFocus, isFalse);

    // 2) Sağ ok: klavyeye takılmadan doğrudan kardeş Mikrofon butonuna geçer
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    final micContext = tester.element(find.byIcon(Icons.mic_rounded));
    final micFocusNode = Focus.of(micContext);
    expect(micFocusNode.hasFocus, isTrue);
    expect(textFocus.hasFocus, isFalse);

    // 3) Sol ok -> tekrar dış arama kapsayıcısı, ardından Aşağı ok -> Alt Buton
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(textFocus.hasFocus, isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(bottomFocus.hasFocus, isTrue);

    // 4) Yukarı ok -> dış arama kapsayıcısı, OK (select) -> iç TextField yazma modu açılır
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(bottomFocus.hasFocus, isFalse);
    expect(textFocus.hasFocus, isFalse);

    final beforeSelect = FocusManager.instance.primaryFocus?.debugLabel;
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(
      textFocus.hasFocus,
      isTrue,
      reason:
          'beforeSelect=$beforeSelect afterSelect=${FocusManager.instance.primaryFocus?.debugLabel}',
    );

    // 5) Yazma modunda Escape/Back -> yazma modundan çıkıp dış kapsayıcıya döner
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(textFocus.hasFocus, isFalse);

    // 6) Tekrar OK ile yazma moduna girip Aşağı ok ile Alt Buton'a çıkılabilmeli
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(textFocus.hasFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(textFocus.hasFocus, isFalse);
    expect(bottomFocus.hasFocus, isTrue);

    topFocus.dispose();
    bottomFocus.dispose();
    textFocus.dispose();
    searchCtrl.dispose();
  });

  test(
      'Canlı TV .ts <-> .m3u8 yedek URL üretimi, Android libmpv varsayılan seçenekleri ve hata teşhisi doğru çalışır',
      () {
    // 1) .ts <-> .m3u8 ve uzantısız canlı URL yedek dönüşümleri
    expect(
      PlaybackWatchdog.buildAlternateLiveFormatUrl(
        'http://iptv.example.com:8080/live/user/pass/1234.ts',
      ),
      'http://iptv.example.com:8080/live/user/pass/1234.m3u8',
    );
    expect(
      PlaybackWatchdog.buildAlternateLiveFormatUrl(
        'https://iptv.example.com/live/user/pass/1234.m3u8?token=abc',
      ),
      'https://iptv.example.com/live/user/pass/1234.ts?token=abc',
    );
    expect(
      PlaybackWatchdog.buildAlternateLiveFormatUrl(
        'http://iptv.example.com:8080/user/pass/9876',
      ),
      'http://iptv.example.com:8080/user/pass/9876.m3u8',
    );
    // LAN relay ve VOD uzantılarına dokunulmamalı
    expect(
      PlaybackWatchdog.buildAlternateLiveFormatUrl(
        'http://127.0.0.1:49221/live.ts?g=1',
      ),
      isNull,
    );
    expect(
      PlaybackWatchdog.buildAlternateLiveFormatUrl(
        'https://cdn.example.com/movie/film.mp4',
      ),
      isNull,
    );

    // 2) Android libmpv varsayılan özellikleri (tls-verify, timeout, reconnect, VLC UA, hwdec)
    final androidAuto = PlaybackWatchdog.buildNativeMpvNetworkProperties(
      mergedHeaders: PlaybackWatchdog.mergeHttpHeaders(),
      decoderMode: VideoDecoderMode.auto,
      isAndroidOverride: true,
    );
    expect(androidAuto['tls-verify'], 'no');
    expect(androidAuto['network-timeout'], '15');
    expect(
      androidAuto['demuxer-lavf-o'],
      contains('reconnect=1,reconnect_streamed=1,reconnect_delay_max=5'),
    );
    expect(androidAuto['user-agent'], 'VLC/3.0.20');
    expect(androidAuto['hwdec'], 'auto-safe');

    // Özel User-Agent ve Yazılımsal Çözücü (SW) tercihi
    final androidSwCustom = PlaybackWatchdog.buildNativeMpvNetworkProperties(
      mergedHeaders: PlaybackWatchdog.mergeHttpHeaders(
        itemHeaders: const {'user-agent': 'CustomTV/2.1'},
      ),
      decoderMode: VideoDecoderMode.software,
      isAndroidOverride: true,
    );
    expect(androidSwCustom['user-agent'], 'CustomTV/2.1');
    expect(androidSwCustom['hwdec'], 'no');

    // Masaüstü Windows'ta da bozuk IPTV SSL sertifikaları için tls-verify=no uygulanmalı
    final desktopProps = PlaybackWatchdog.buildNativeMpvNetworkProperties(
      mergedHeaders: PlaybackWatchdog.mergeHttpHeaders(),
      decoderMode: VideoDecoderMode.auto,
      isAndroidOverride: false,
    );
    expect(desktopProps['tls-verify'], 'no');
    expect(desktopProps['network-timeout'], '15');
    expect(desktopProps['user-agent'], 'VLC/3.0.20');

    // 3) Hata teşhisi sınıflandırması ve decoderMode JSON kalıcılığı
    expect(
      PlaybackWatchdog.formatPlaybackDiagnostic(
        lastLog: 'ffmpeg: HTTP error 403 Forbidden',
      ),
      contains('HTTP 403'),
    );
    expect(
      PlaybackWatchdog.formatPlaybackDiagnostic(
        lastLog: 'tls: certificate handshake failed',
      ),
      contains('TLS'),
    );
    expect(
      PlaybackWatchdog.formatPlaybackDiagnostic(
        lastError: 'MediaCodec decoder failed',
      ),
      contains('Codec'),
    );

    final prefs = const PlayerComfortPrefs(
      decoderMode: VideoDecoderMode.software,
    );
    final restored = PlayerComfortPrefs.fromJson(prefs.toJson());
    expect(restored.decoderMode, VideoDecoderMode.software);
  });

  test(
      'Canlı TV .ts <-> .m3u8 format yedeği, IPTVSmartersPro UA yedeği, URL/EXTVLCOPT başlık temizliği ve şifre maskeleme sırayla çalışır',
      () async {
    // 1) Gizli yeni satır, eksik şema ve çift eğik çizgi temizliği
    expect(
      PlaybackWatchdog.sanitizeStreamUrl(
        '  \r\npanel.example.com:8080//live///ali//gizli123//501.ts?token=a//b\r\n  ',
      ),
      'http://panel.example.com:8080/live/ali/gizli123/501.ts?token=a//b',
    );
    // Şifre ve token maskeleme
    final masked = PlaybackWatchdog.maskUrlCredentials(
      'http://panel.example.com:8080/live/ali/gizli123/501.ts?token=secret999&type=ts',
    );
    expect(masked, isNot(contains('ali')));
    expect(masked, isNot(contains('gizli123')));
    expect(masked, isNot(contains('secret999')));
    expect(masked, contains('***'));

    // 2) M3U #EXTVLCOPT (User-Agent, Referer, Origin) ayrıştırma ve yönlendirme özellikleri
    const vlcM3u = '''
#EXTM3U
#EXTINF:-1 group-title="TR: SPOR",SPOR HD
#EXTVLCOPT:http-user-agent=MyCustomIPTV/4.0
#EXTVLCOPT:http-referrer=https://origin.panel.tv/player
#EXTVLCOPT:http-origin=https://origin.panel.tv
  http://edge.panel.tv:8080//live//u/p/777.ts\r
''';
    final parsedM3u = XtreamAndCatalogClient.parseM3uContent(vlcM3u);
    expect(parsedM3u.length, 1);
    expect(
      parsedM3u.single.directStreamUrl,
      'http://edge.panel.tv:8080/live/u/p/777.ts',
    );
    expect(parsedM3u.single.httpHeaders?['User-Agent'], 'MyCustomIPTV/4.0');
    expect(
      parsedM3u.single.httpHeaders?['Referer'],
      'https://origin.panel.tv/player',
    );
    expect(
      parsedM3u.single.httpHeaders?['Origin'],
      'https://origin.panel.tv',
    );
    expect(
      PlaybackWatchdog.hasCustomUserAgent(
        itemHeaders: parsedM3u.single.httpHeaders,
      ),
      isTrue,
    );
    final mpvProps = PlaybackWatchdog.buildNativeMpvNetworkProperties(
      mergedHeaders: PlaybackWatchdog.mergeHttpHeaders(
        itemHeaders: parsedM3u.single.httpHeaders,
      ),
    );
    expect(mpvProps['user-agent'], 'MyCustomIPTV/4.0');
    expect(mpvProps['referrer'], 'https://origin.panel.tv/player');
    expect(mpvProps['demuxer-lavf-o'], contains('protocol_whitelist='));
    expect(
      mpvProps['demuxer-lavf-o'],
      contains('reconnect=1,reconnect_streamed=1,reconnect_delay_max=5'),
    );

    // 3) Sıralı kurtarma zinciri: önce .ts -> .m3u8 format yedeği, sonra tek seferlik IPTVSmartersPro UA yedeği
    final events = <String>[];
    var exhausted = false;
    final watchdog = PlaybackWatchdog(
      stallThreshold: const Duration(seconds: 10),
      retryDelays: const [Duration(milliseconds: 20)],
      onReconnectUrl: (url) async {
        events.add('reconnect:$url');
      },
      shouldTryUserAgentFallback: () => true,
      onReconnectWithUserAgent: (url, ua) async {
        events.add('ua:$ua:$url');
      },
      onExhausted: () => exhausted = true,
    );

    try {
      watchdog.startMonitoring(
        activeUrl: 'http://panel.example.com:8080/live/u/p/900?token=xyz',
        isLive: true,
      );

      // Adım a: Uzantısız canlı URL -> query korunarak .m3u8 yedeği
      watchdog.onStreamError('HTTP 403 Forbidden');
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(watchdog.triedTsFallback, isTrue);
      expect(watchdog.triedUaFallback, isFalse);

      // Adım b: .m3u8 de 403 döndürünce tek seferlik IPTVSmartersPro UA yedeği
      watchdog.onStreamError('HTTP 403 Forbidden');
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(watchdog.triedUaFallback, isTrue);

      // Sonraki hatalarda sonsuz döngüye girmeden kademeli denemeyi bitirip onExhausted çağırır
      watchdog.onStreamError('HTTP 403 Forbidden');
      await Future<void>.delayed(const Duration(milliseconds: 45));
      watchdog.onStreamError('HTTP 403 Forbidden');
      await Future<void>.delayed(const Duration(milliseconds: 15));

      expect(events, [
        'reconnect:http://panel.example.com:8080/live/u/p/900.m3u8?token=xyz',
        'ua:IPTVSmartersPro:http://panel.example.com:8080/live/u/p/900.m3u8?token=xyz',
        'reconnect:http://panel.example.com:8080/live/u/p/900.m3u8?token=xyz',
      ]);
      expect(exhausted, isTrue);
    } finally {
      watchdog.dispose();
    }
  });

  testWidgets(
      'TV modunda AuraSearchField satır içi TextField üretmez, OK/Select ile TV Arama Diyaloğu açar ve Back/Escape ile kapatır',
      (tester) async {
    // 1) isAndroidTv MethodChannel doğrulaması
    const channel = MethodChannel(VoiceSearchService.channelName);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'isAndroidTv') return true;
      return null;
    });
    try {
      const tvVoice = VoiceSearchService(
        channel: channel,
        overrideIsAndroid: true,
        overrideIsWindows: false,
      );
      expect(await tvVoice.detectAndroidTv(), isTrue);
    } finally {
      messenger.setMockMethodCallHandler(channel, null);
    }

    // 2) TV Modu aktifken ana ekranda sıfır satır içi TextField + Diyalog akışı
    final searchCtrl = TextEditingController();
    final submitted = <String>[];
    final topBtnFocus = FocusNode(debugLabel: 'TvTopBtn');

    await tester.pumpWidget(
      AuraTvModeScope(
        isTvMode: true,
        child: MaterialApp(
          shortcuts: <ShortcutActivator, Intent>{
            ...WidgetsApp.defaultShortcuts,
            const SingleActivator(LogicalKeyboardKey.select):
                const ActivateIntent(),
          },
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  FilledButton(
                    focusNode: topBtnFocus,
                    autofocus: true,
                    onPressed: () {},
                    child: const Text('Üst Sekme'),
                  ),
                  const SizedBox(height: 16),
                  AuraSearchField(
                    controller: searchCtrl,
                    hintText: 'TV Kanal veya Film Ara...',
                    onSubmitted: submitted.add,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Ana ekranda kesinlikle satır içi TextField olmamalı!
    expect(find.byType(TextField), findsNothing);
    expect(find.text('TV Kanal veya Film Ara...'), findsOneWidget);

    // Aşağı ok ile arama butonuna geçince klavye / TextField açılmamalı
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);

    // OK (select) basılınca TV Arama Diyaloğu açılmalı (yalnızca diyalog içinde 1 TextField)
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);

    // Escape / Back basılınca diyalog kapanmalı ve ana ekranda yine TextField olmamalı
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(TextField), findsNothing);

    // Tekrar OK ile açıp metin girip Ara'ya basınca sorgu iletilmeli ve diyalog kapanmalı
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '  Ezel. ');
    await tester.pump();
    await tester.tap(find.text('Ara'));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
    expect(searchCtrl.text, 'Ezel');
    expect(submitted, ['Ezel']);

    topBtnFocus.dispose();
    searchCtrl.dispose();
  });

  test(
      'LAN akıllı IPv4 seçici sanal adaptörleri (WSL/vEthernet/WARP) eler ve gerçek HttpServer üzerinde GET /health + PIN + kumanda uçtan uca çalışır',
      () async {
    // 1) Sanal adaptör ve link-local temizliği + çoklu gerçek adaptör sıralaması
    final entries = LanStreamRelayService.selectValidLanIpv4Entries([
      (interfaceName: 'vEthernet (WSL)', addresses: ['172.24.16.1']),
      (interfaceName: 'CloudflareWARP', addresses: ['172.16.0.2']),
      (interfaceName: 'Tailscale', addresses: ['100.88.1.4']),
      (interfaceName: 'Ethernet 2', addresses: ['169.254.10.20']),
      (interfaceName: 'Ethernet', addresses: ['10.0.0.45']),
      (interfaceName: 'Wi-Fi', addresses: ['192.168.1.38']),
    ]);
    expect(
      entries.map((e) => e.ip).toList(),
      ['192.168.1.38', '10.0.0.45'],
    );
    expect(
      LanStreamRelayService.selectBestLanIpv4([
        (interfaceName: 'vEthernet (WSL)', addresses: ['172.24.16.1']),
        (interfaceName: 'Wi-Fi', addresses: ['192.168.1.38']),
      ]),
      '192.168.1.38',
    );

    // Manuel IP giriş temizliği (varsayılan :49225 ekleme)
    final norm = LanRemoteControlService.normalizeManualEndpoint(
      '  http://192.168.1.55/  ',
    );
    expect(norm?.host, '192.168.1.55');
    expect(norm?.port, 49225);

    // 2) Gerçek HttpServer (0.0.0.0) üzerinde /health, yanlış PIN teşhisi, ulaşılamayan port teşhisi ve kumanda komutları
    final prevHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;

    final receiverVault = SecureVault(supportDirectory: tempDir);
    final senderDir =
        await Directory('${tempDir.path}${Platform.pathSeparator}sender_v133')
            .create(recursive: true);
    final senderVault = SecureVault(supportDirectory: senderDir);

    final receiver = LanRemoteControlService(
      vault: receiverVault,
      deviceName: 'Oturma Odası PC',
      platformLabel: 'windows',
    );
    final sender = LanRemoteControlService(
      vault: senderVault,
      deviceName: 'Cep Telefonu',
      platformLabel: 'android',
    );

    var playing = true;
    var position = 30;
    var volume = 90.0;
    var stopped = false;

    receiver.registerActivePlayer(
      LanRemoteActivePlayerBridge(
        getStatus: () => LanRemotePlaybackStatus(
          hasActivePlayer: !stopped,
          playing: playing,
          itemId: 'ch_1',
          title: 'TRT 1 HD',
          kind: 'live',
          positionSeconds: position,
          durationSeconds: 0,
          volume: volume,
        ),
        onReplacePlayback: (_) async {},
        onCommand: (cmd) async {
          if (cmd.command == 'togglePlay') playing = !playing;
          if (cmd.command == 'seekDelta') position += cmd.deltaSeconds ?? 0;
          if (cmd.command == 'setVolume') volume = cmd.volume ?? volume;
          if (cmd.command == 'stop') stopped = true;
        },
      ),
    );

    try {
      await receiver.initialize(
        startReceiverImmediately: false,
        startDiscoveryImmediately: false,
      );
      await sender.initialize(
        startReceiverImmediately: false,
        startDiscoveryImmediately: false,
      );

      // InternetAddress.anyIPv4 (0.0.0.0) ile gerçek soket bağlama
      final port = await receiver.startReceiver(port: 0);
      expect(port, isNotNull);
      expect(receiver.receiverBindAddress, '0.0.0.0');
      expect(receiver.receiverBindError, isNull);

      final peer = sender.addManualPeer('http://127.0.0.1:$port/')!;

      // a) PIN olmadan GET /health 200 dönmeli
      final health = await sender.checkHealth(peer);
      expect(health.ok, isTrue);
      expect(health.deviceName, 'Oturma Odası PC');
      expect(health.platform, 'windows');
      expect(health.version, '1.3.3');
      expect(health.port, port);

      // b) /health 200 dönüp yanlış PIN verilirse net Türkçe PIN hatası vermeli
      final badPin = receiver.receiverPin == '123456' ? '654321' : '123456';
      await expectLater(
        () => sender.fetchPeerInfo(peer, pin: badPin),
        throwsA(
          isA<LanRemoteException>()
              .having((e) => e.statusCode, 'statusCode', 401)
              .having(
                (e) => e.message,
                'message',
                contains('6 haneli PIN hatalı'),
              ),
        ),
      );

      // c) Kapalı bir porta bağlanmaya çalışınca net Türkçe ağ/güvenlik duvarı hatası vermeli
      final closedServer =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final closedPort = closedServer.port;
      await closedServer.close(force: true);
      final deadPeer = sender.addManualPeer('127.0.0.1:$closedPort')!;
      await expectLater(
        () => sender.checkHealth(
          deadPeer,
          timeout: const Duration(milliseconds: 500),
        ),
        throwsA(
          isA<LanRemoteException>().having(
            (e) => e.message,
            'message',
            contains('Windows Güvenlik Duvarı'),
          ),
        ),
      );

      // d) Doğru PIN ile eşleşip tüm kumanda komutlarını doğrula
      final info = await sender.fetchPeerInfo(peer, pin: receiver.receiverPin);
      expect(info.playback.title, 'TRT 1 HD');

      expect((await sender.sendCommand(peer, 'togglePlay')).playing, isFalse);
      expect(
        (await sender.sendCommand(peer, 'seekDelta', deltaSeconds: 15))
            .positionSeconds,
        45,
      );
      expect(
        (await sender.sendCommand(peer, 'setVolume', volume: 55)).volume,
        55.0,
      );
      expect(
        (await sender.sendCommand(peer, 'stop')).hasActivePlayer,
        isFalse,
      );
    } finally {
      await receiver.stopReceiver();
      receiver.dispose();
      sender.dispose();
      HttpOverrides.global = prevHttpOverrides;
    }
  });

  test(
      'Canlı TV varsayılan akış formatı .ts olur, hata halinde .m3u8 yedeğine düşer ve manuel format tercihi kalıcı kaydedilir',
      () async {
    // 1) M3U canlı kanalları varsayılan olarak doğrudan .ts formatına çevrilir; VOD ve statik CDN master.m3u8 korunur
    const sampleM3u = '''
#EXTM3U
#EXTINF:-1 group-title="TR: ULUSAL",KANAL 1 HD
http://panel.example.com:8080/live/ali/sifre/101.m3u8
#EXTINF:-1 group-title="TR: SPOR",SPOR 1 FHD
http://panel.example.com:8080/play/live.php?mac=00:11&stream=202&extension=m3u8
#EXTINF:-1 group-title="Açık Yayın",TRT 1 CDN
https://cdn.example.com/hls/master.m3u8
#EXTINF:-1 group-title="Filmler",Örnek Film
http://panel.example.com:8080/movie/ali/sifre/999.mkv
''';
    final parsed = XtreamAndCatalogClient.parseM3uContent(sampleM3u);
    expect(parsed.length, 4);
    expect(
      parsed[0].directStreamUrl,
      'http://panel.example.com:8080/live/ali/sifre/101.ts',
    );
    expect(
      parsed[1].directStreamUrl,
      'http://panel.example.com:8080/play/live.php?mac=00%3A11&stream=202&extension=ts',
    );
    expect(
      parsed[2].directStreamUrl,
      'https://cdn.example.com/hls/master.m3u8',
    );
    expect(
      parsed[3].directStreamUrl,
      'http://panel.example.com:8080/movie/ali/sifre/999.mkv',
    );

    // 2) Önbellekte kalmış eski .m3u8 veya uzantısız /live/ URL'leri de tercih edilen formata göre dönüştürülür
    expect(
      PlaybackWatchdog.applyPreferredLiveFormatUrl(
        'http://panel.example.com:8080/live/u/p/555',
        LiveStreamFormat.ts,
      ),
      'http://panel.example.com:8080/live/u/p/555.ts',
    );
    expect(
      PlaybackWatchdog.applyPreferredLiveFormatUrl(
        'http://panel.example.com:8080/live/u/p/555.ts',
        LiveStreamFormat.m3u8,
      ),
      'http://panel.example.com:8080/live/u/p/555.m3u8',
    );

    // 3) PlayerComfortPrefs varsayılanı .ts olmalı ve manuel .m3u8 / .ts seçimi SecureVault ile kalıcı saklanmalı
    final vault = SecureVault(supportDirectory: tempDir);
    final defaultPrefs = await PlayerComfortPrefs.load(vault);
    expect(defaultPrefs.liveStreamFormat, LiveStreamFormat.ts);

    await defaultPrefs
        .copyWith(liveStreamFormat: LiveStreamFormat.m3u8)
        .save(vault);
    final reloadedM3u8 = await PlayerComfortPrefs.load(vault);
    expect(reloadedM3u8.liveStreamFormat, LiveStreamFormat.m3u8);

    await reloadedM3u8
        .copyWith(liveStreamFormat: LiveStreamFormat.ts)
        .save(vault);
    final reloadedTs = await PlayerComfortPrefs.load(vault);
    expect(reloadedTs.liveStreamFormat, LiveStreamFormat.ts);
  });

  test(
      'Kanal bazlı çalışan format hafızası, Windows HQ ölçekleme/hls-bitrate=max ve anlık çözünürlük etiketi doğru çalışır',
      () async {
    final vault = SecureVault(supportDirectory: tempDir);
    var prefs = await PlayerComfortPrefs.load(vault);

    // 1) Genel varsayılan .ts iken belirli bir kanal (ör. beIN UHD id=1653) .m3u8 olarak hatırlanmalı
    prefs = prefs.rememberWorkingChannelFormat(
      itemId: '1653',
      rawUrl: 'http://panel.example.com:8080/live/ali/gizli/1653.m3u8',
      format: LiveStreamFormat.m3u8,
    );
    await prefs.save(vault);

    final reloaded = await PlayerComfortPrefs.load(vault);
    expect(
      reloaded.resolveFormatForLiveChannel(
        itemId: '1653',
        rawUrl: 'http://panel.example.com:8080/live/ali/gizli/1653.ts',
      ),
      LiveStreamFormat.m3u8,
    );
    // Kaydı olmayan başka bir kanal genel varsayılan (.ts) ile açılmaya devam etmeli
    expect(
      reloaded.resolveFormatForLiveChannel(
        itemId: '1654',
        rawUrl: 'http://panel.example.com:8080/live/ali/gizli/1654.ts',
      ),
      LiveStreamFormat.ts,
    );
    // Şifre/kullanıcı adı kanal anahtarına sızmamalı
    expect(reloaded.toJson().toString(), isNot(contains('gizli')));

    // 2) Windows yüksek kalite mpv özellikleri + hls-bitrate=max + FHD/UHD probesize
    final winProps = PlaybackWatchdog.buildNativeMpvNetworkProperties(
      mergedHeaders: PlaybackWatchdog.mergeHttpHeaders(),
      decoderMode: VideoDecoderMode.auto,
      isLive: true,
      isAndroidOverride: false,
      isWindowsOverride: true,
    );
    expect(winProps['hls-bitrate'], 'max');
    expect(winProps['cache-secs'], '3');
    expect(winProps['demuxer-readahead-secs'], '1.5');
    expect(winProps['demuxer-lavf-probesize'], '5000000');
    expect(winProps['demuxer-lavf-analyzeduration'], '2.5');
    expect(winProps['hwdec'], 'auto-safe');
    expect(winProps['deinterlace'], 'auto');
    expect(winProps['scale'], 'spline36');
    expect(winProps['cscale'], 'spline36');
    expect(winProps['dscale'], 'mitchell');
    expect(winProps['correct-downscaling'], 'yes');
    expect(winProps['dither-depth'], 'auto');
    expect(winProps.containsKey('vd-lavc-fast'), isFalse);

    // 3) Anlık çözünürlük ve çözücü etiketi
    expect(
      PlaybackWatchdog.formatStreamTechBadge(
        width: 1920,
        height: 1080,
        isHardwareDecoded: true,
        formatShortLabel: '.ts',
      ),
      '1920x1080 • HW • .ts',
    );
    expect(
      PlaybackWatchdog.formatStreamTechBadge(
        width: 3840,
        height: 2160,
        isHardwareDecoded: true,
        formatShortLabel: '.m3u8',
      ),
      '3840x2160 • HW • .m3u8',
    );
    expect(
      PlaybackWatchdog.formatStreamTechBadge(
        width: 1920,
        height: 1080,
        isHardwareDecoded: false,
        formatShortLabel: '.ts',
      ),
      '1920x1080 • SW • .ts',
    );
  });

  test(
      'AndroidExoPlayerController MethodChannel/olay köprüsü ve AndroidPlayerEngine tercihi (ExoPlayer varsayılan, libmpv yedek) doğru çalışır',
      () async {
    // 1) AndroidPlayerEngine varsayılanı exoPlayer olmalı ve kalıcı saklanmalı
    final vault = SecureVault(supportDirectory: tempDir);
    final initialPrefs = await PlayerComfortPrefs.load(vault);
    expect(initialPrefs.androidPlayerEngine, AndroidPlayerEngine.exoPlayer);

    await initialPrefs
        .copyWith(androidPlayerEngine: AndroidPlayerEngine.libmpv)
        .save(vault);
    final savedMpv = await PlayerComfortPrefs.load(vault);
    expect(savedMpv.androidPlayerEngine, AndroidPlayerEngine.libmpv);

    // 2) EXO çözünürlük etiketi doğrulaması
    expect(
      PlaybackWatchdog.formatStreamTechBadge(
        width: 1920,
        height: 1080,
        isHardwareDecoded: true,
        formatShortLabel: '.ts',
        customEngineLabel: 'EXO',
      ),
      '1920x1080 • EXO • .ts',
    );
    expect(
      PlaybackWatchdog.formatStreamTechBadge(
        width: 3840,
        height: 2160,
        isHardwareDecoded: true,
        formatShortLabel: '.m3u8',
        customEngineLabel: 'EXO',
      ),
      '3840x2160 • EXO • .m3u8',
    );

    // 3) AndroidExoPlayerController kanal çağrıları ve yerel olay akışı
    const exoMethod = MethodChannel('auratv/exoplayer_test');
    const exoEvents = EventChannel('auratv/exoplayer_events_test');
    final recordedCalls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(exoMethod, (call) async {
      recordedCalls.add(call);
      if (call.method == 'create') {
        return <String, dynamic>{'textureId': 42};
      }
      return null;
    });
    messenger.setMockStreamHandler(
      exoEvents,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );

    final exo = AndroidExoPlayerController(
      methodChannel: exoMethod,
      eventChannel: exoEvents,
    );
    try {
      final emittedErrors = <String>[];
      final emittedWidths = <int?>[];
      final errSub = exo.errorStream.listen(emittedErrors.add);
      final widthSub = exo.widthStream.listen(emittedWidths.add);

      final texId = await exo.initialize(isLive: true, stableBuffer: false);
      expect(texId, 42);
      expect(exo.textureId, 42);

      await exo.open(
        url: 'http://panel.example.com:8080/live/u/p/101.ts',
        headers: const {'User-Agent': 'VLC/3.0.20'},
        isLive: true,
      );
      await exo.setVolume(65.0);
      await exo.seek(const Duration(seconds: 30));
      await exo.selectAudioTrack('0:1');
      await exo.selectSubtitleTrack('no');

      exo.handleEventForTest(const <String, dynamic>{
        'type': 'videoSize',
        'width': 1920,
        'height': 1080,
      });
      exo.handleEventForTest(const <String, dynamic>{
        'type': 'tracks',
        'tracks': {
          'audio': [
            {'id': '0:0', 'title': 'Türkçe', 'language': 'tr'},
          ],
          'subtitle': [
            {'id': '1:0', 'title': 'Türkçe Altyazı', 'language': 'tr'},
          ],
          'video': [
            {
              'id': '2:0',
              'width': 1920,
              'height': 1080,
              'bitrate': 6200000,
              'fps': 50.0,
              'codec': 'hevc',
            },
          ],
          'selectedAudioId': '0:0',
          'selectedSubtitleId': '1:0',
          'selectedVideoId': 'auto',
        },
      });
      exo.handleEventForTest(const <String, dynamic>{
        'type': 'cues',
        'cueText': 'Merhaba AuraTV',
      });
      exo.handleEventForTest(const <String, dynamic>{
        'type': 'error',
        'code': 2004,
        'codeName': 'ERROR_CODE_IO_BAD_HTTP_STATUS',
        'message': 'HTTP error 403 (ERROR_CODE_IO_BAD_HTTP_STATUS)',
      });
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(exo.width, 1920);
      expect(exo.height, 1080);
      expect(emittedWidths, [1920]);
      expect(exo.tracks.audio.single.title, 'Türkçe');
      expect(
        exo.tracks.video.single.formattedVideoLabel,
        '1080p • 6.2 Mbps • 50 fps • HEVC',
      );
      expect(exo.activeCueText, 'Merhaba AuraTV');
      expect(emittedErrors.single, contains('HTTP error 403'));
      expect(
        recordedCalls.map((c) => c.method).toList(),
        containsAll([
          'create',
          'open',
          'setVolume',
          'seekTo',
          'setAudioTrack',
          'setSubtitleTrack',
        ]),
      );

      await errSub.cancel();
      await widthSub.cancel();
    } finally {
      await exo.disposeController();
      messenger.setMockMethodCallHandler(exoMethod, null);
      messenger.setMockStreamHandler(exoEvents, null);
    }
    expect(recordedCalls.last.method, 'dispose');
  });

  test(
      'Adaptif canlı yayın tamponu (Koruma Aktif + kademeli düşüş) ve kanal alternatifleri eşleştiricisi doğru çalışır',
      () async {
    // 1) Varsayılan canlı tampon profili Otomatik (Adaptif) olmalı
    final vault = SecureVault(supportDirectory: tempDir);
    final defPrefs = await PlayerComfortPrefs.load(vault);
    expect(defPrefs.liveBufferProfile, LiveBufferProfile.adaptive);
    expect(LiveBufferProfile.adaptive.label, 'Otomatik (Adaptif)');
    expect(LiveBufferProfile.stable.label, 'Büyük Tampon');

    // 2) AdaptiveLiveBufferTracker: 60 sn içinde 2+ buffering -> Koruma Aktif (kademe artışı),
    // kesintisiz akışta kademeli geri düşüş -> Koruma kapanır
    var now = DateTime.utc(2026, 12, 6, 13, 0, 0);
    final appliedTiers = <int>[];
    final tracker = AdaptiveLiveBufferTracker(
      stallWindow: const Duration(seconds: 60),
      smoothStepDownInterval: const Duration(milliseconds: 35),
      clock: () => now,
      onApplyTier: (tier) async => appliedTiers.add(tier),
    );
    try {
      tracker.reset(enabled: true);
      expect(tracker.isProtectionActive, isFalse);

      // İlk kare gelmeden önceki başlangıç tamponlaması kademe yükseltmemeli
      tracker.onBufferingChanged(true);
      tracker.onBufferingChanged(false);
      expect(tracker.currentTier, 0);

      tracker.onFirstFrameRendered();
      tracker.onBufferingChanged(true);
      tracker.onBufferingChanged(false);
      expect(tracker.isProtectionActive, isFalse);

      now = now.add(const Duration(seconds: 15));
      tracker.onBufferingChanged(true);
      tracker.onBufferingChanged(false);
      expect(tracker.currentTier, 1);
      expect(tracker.isProtectionActive, isTrue);
      expect(appliedTiers, [1]);

      // Kesintisiz akış süresi dolunca kademe 0'a inmeli ve Koruma Aktif kapanmalı
      await Future<void>.delayed(const Duration(milliseconds: 65));
      expect(tracker.currentTier, 0);
      expect(tracker.isProtectionActive, isFalse);
      expect(appliedTiers, [1, 0]);
    } finally {
      tracker.dispose();
    }

    // 3) Aynı kanalın alternatif/yedek kaliteleri (BEIN / BIEN yazım farkı dahil; kanal no ve alt kuşak karışmadan)
    const currentUhd = MediaItem(
      id: '101',
      title: 'TR: BEIN SPORTS 1 UHD 4K',
      kind: MediaKind.live,
      categoryId: '1',
      directStreamUrl: 'http://panel.example.com:8080/live/u/p/101.ts',
    );
    const pool = [
      currentUhd,
      MediaItem(
        id: '102',
        title: 'TR: BIEN SPORTS 1 FHD HEVC',
        kind: MediaKind.live,
        categoryId: '1',
        directStreamUrl: 'http://panel.example.com:8080/live/u/p/102.ts',
      ),
      MediaItem(
        id: '103',
        title: 'TR: BEIN SPORT 1 HD',
        kind: MediaKind.live,
        categoryId: '1',
        directStreamUrl: 'http://panel.example.com:8080/live/u/p/103.ts',
      ),
      MediaItem(
        id: '104',
        title: 'TR: BEIN SPORTS 1 YEDEK',
        kind: MediaKind.live,
        categoryId: '1',
        directStreamUrl: 'http://panel.example.com:8080/live/u/p/104.ts',
      ),
      MediaItem(
        id: '201',
        title: 'TR: BEIN SPORTS 2 FHD',
        kind: MediaKind.live,
        categoryId: '1',
        directStreamUrl: 'http://panel.example.com:8080/live/u/p/201.ts',
      ),
      MediaItem(
        id: '202',
        title: 'TR: BEIN SPORTS MAX 1 HD',
        kind: MediaKind.live,
        categoryId: '1',
        directStreamUrl: 'http://panel.example.com:8080/live/u/p/202.ts',
      ),
      MediaItem(
        id: '203',
        title: 'TR: BEIN SPORTS HABER HD',
        kind: MediaKind.live,
        categoryId: '1',
        directStreamUrl: 'http://panel.example.com:8080/live/u/p/203.ts',
      ),
    ];

    final alts =
        PlaybackWatchdog.findChannelQualityAlternatives(currentUhd, pool);
    expect(alts.map((a) => a.item.id).toList(), ['102', '103', '104']);
    expect(alts.first.qualityBadge, 'FHD HEVC');
    expect(alts.last.qualityBadge, contains('Yedek'));
  });

  testWidgets(
      'LiveQuickZapDrawer kaydırınca üst başlık/arama bloğunu gizler; merkez kontroller, Koruma Aktif ve Kilit Aç çalışır',
      (tester) async {
    final searchCtrl = TextEditingController();
    final searchFocus = FocusNode();
    var unlocked = false;
    var playPaused = false;
    MediaItem? selectedChannel;

    final channels = List<MediaItem>.generate(
      30,
      (i) => MediaItem(
        id: 'ch_${i + 1}',
        title: 'KANAL ${i + 1} FHD',
        kind: MediaKind.live,
        categoryId: 'cat_1',
        categoryName: 'TR: ULUSAL',
        directStreamUrl: 'http://panel.example.com:8080/live/u/p/${i + 1}.ts',
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              const Align(
                alignment: Alignment.topLeft,
                child: BufferProtectionBadge(),
              ),
              Center(
                child: PlayerCenterControlCluster(
                  isLive: true,
                  playingStream: const Stream<bool>.empty(),
                  initialPlaying: true,
                  onPlayPause: () => playPaused = true,
                  onSecondaryLeft: () {},
                  onSecondaryRight: () {},
                ),
              ),
              ScreenUnlockCornerButton(
                onUnlock: () => unlocked = true,
              ),
              LiveQuickZapDrawer(
                folders: const [
                  MediaCategory(
                    id: 'cat_1',
                    name: 'TR: ULUSAL',
                    kind: MediaKind.live,
                  ),
                ],
                filteredChannels: channels,
                currentChannelId: 'ch_1',
                selectedCategoryId: '__CURRENT__',
                searchController: searchCtrl,
                searchFocusNode: searchFocus,
                searchQuery: '',
                onCategoryChanged: (_) {},
                onSearchChanged: (_) {},
                onClearSearch: () {},
                onSelectChannel: (ch) => selectedChannel = ch,
                onClose: () {},
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Koruma Aktif'), findsOneWidget);
    expect(find.text('Kilit Aç'), findsOneWidget);
    expect(find.text('Hızlı Kanal Değiştir (30)'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('quick_zap_custom_scroll_view')),
      findsOneWidget,
    );

    // Kaydırma öncesi üst başlık görünür olmalı; CustomScrollView aşağı kaydırıldığında
    // SliverToBoxAdapter içindeki başlık ve arama kutusu yukarı çıkıp ekrandan kaybolmalı!
    await tester.drag(
      find.byKey(const ValueKey('quick_zap_custom_scroll_view')),
      const Offset(0, -520),
    );
    await tester.pumpAndSettle();
    expect(find.text('Hızlı Kanal Değiştir (30)'), findsNothing);
    expect(find.text('KANAL 15 FHD'), findsOneWidget);

    await tester.tap(find.text('KANAL 15 FHD'));
    await tester.pump();
    expect(selectedChannel?.id, 'ch_15');

    // Tekrar yukarı kaydırıldığında üst başlık geri gelmeli
    await tester.drag(
      find.byKey(const ValueKey('quick_zap_custom_scroll_view')),
      const Offset(0, 600),
    );
    await tester.pumpAndSettle();
    expect(find.text('Hızlı Kanal Değiştir (30)'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('player_center_play_pause_btn')));
    await tester.tap(find.byKey(const ValueKey('player_screen_unlock_btn')));
    await tester.pump();
    expect(playPaused, isTrue);
    expect(unlocked, isTrue);

    searchFocus.dispose();
    searchCtrl.dispose();
  });

  testWidgets(
      'Ayarlar ekranı yatay sekmelere bölünür ve Depolama Kotası yalnızca İndirilenler ekranında yer alır',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final vault = SecureVault(supportDirectory: tempDir);
    final ctrl = AppController(vault: vault);
    await tester.runAsync(() => ctrl.initialize());

    await tester.pumpWidget(AuraTvApp(controller: ctrl));
    await tester.pumpAndSettle();

    // IPTV / Ayar sekmesine geç
    await tester.tap(find.text('IPTV / Ayar'));
    await tester.pumpAndSettle();

    expect(find.text('IPTV & Oynatıcı'), findsOneWidget);
    expect(find.text('Eklentiler & Bulut'), findsOneWidget);
    expect(find.text('Cihazlar & LAN'), findsOneWidget);

    // Sekme 0: IPTV & Oynatıcı (varsayılan)
    expect(find.text('Xtream Codes veya M3U Bağlantısı'), findsOneWidget);
    expect(
      find.text('Çoklu Ekran (Google TV + Telefon Aynı Anda İzleme)'),
      findsOneWidget,
    );
    expect(find.textContaining('Depolama Kotası'), findsNothing);

    // Sekme 1: Eklentiler & Bulut
    await tester.tap(find.text('Eklentiler & Bulut'));
    await tester.pumpAndSettle();
    expect(find.text('Xtream Codes veya M3U Bağlantısı'), findsNothing);
    expect(
      find.text('Zengin Afiş (TMDB) ve Çevrimiçi Altyazı (OpenSubtitles) Anahtarları'),
      findsOneWidget,
    );
    expect(find.textContaining('Depolama Kotası'), findsNothing);
    await tester.drag(find.byType(ListView).last, const Offset(0, -420));
    await tester.pumpAndSettle();
    expect(find.textContaining('Trakt'), findsWidgets);
    expect(find.textContaining('Depolama Kotası'), findsNothing);
    await tester.drag(find.byType(ListView).last, const Offset(0, 420));
    await tester.pumpAndSettle();

    // Sekme 2: Cihazlar & LAN
    await tester.tap(find.text('Cihazlar & LAN'));
    await tester.pumpAndSettle();
    expect(find.text('LAN Uzaktan Kontrol ve Yayın Gönderme'), findsOneWidget);
    expect(find.textContaining('Depolama Kotası'), findsNothing);

    // İndirilenler ekranında ise Depolama Kotası ve İzle & Sil korunmalı
    await tester.tap(find.text('İndirilenler'));
    await tester.pumpAndSettle();
    expect(find.text('Depolama Kotası ve İzle & Sil'), findsOneWidget);
  });

  testWidgets(
      'Keşfet Son İzlenen Canlı Kanallar şeridi, Kaldığın Yerden Devam Et alt ilerleme çubuğu, Platform monogram rozetleri ve Filmler kaydırınca gizlenen üst barı çalışır',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final vault = SecureVault(supportDirectory: tempDir);
    final m3uBuf = StringBuffer('#EXTM3U\n');
    const platformSamples = [
      ('NETFLIX', 'Stranger Sample'),
      ('DISNEY', 'Mandalorian Sample'),
      ('AMAZON PRIME', 'Boys Sample'),
      ('BLUTV HBO MAX', 'Prens Sample'),
      ('EXXEN', 'Gibi Sample'),
      ('GAİN', 'Ayak İşleri Sample'),
      ('TABİİ', 'Gassal Sample'),
      ('TOD BEIN CONNECT', 'Sorgu Sample'),
      ('APPLE TV', 'Severance Sample'),
      ('MUBI FESTIVAL', 'Kuru Otlar Sample'),
    ];
    for (var i = 0; i < platformSamples.length; i++) {
      final p = platformSamples[i];
      m3uBuf.writeln('#EXTINF:-1 group-title="${p.$1}",${p.$2} (2024)');
      m3uBuf.writeln('http://panel.example.com/movie/u/p/${100 + i}.mp4');
    }
    for (var i = 1; i <= 36; i++) {
      m3uBuf.writeln('#EXTINF:-1 group-title="TR: AKSİYON",Aksiyon Filmi $i (2024)');
      m3uBuf.writeln('http://panel.example.com/movie/u/p/${500 + i}.mp4');
    }
    m3uBuf.writeln('#EXTINF:-1 group-title="TR: SPOR",BEIN SPORTS 1 FHD');
    m3uBuf.writeln('http://panel.example.com/live/u/p/9001.ts');

    final ctrl = AppController(vault: vault);
    await tester.runAsync(() async {
      await ctrl.initialize();
      await ctrl.saveAndConnectXtream(
        XtreamCredentials(
          name: 'Test M3U',
          serverUrl: '',
          username: '',
          password: '',
          m3uUrl: m3uBuf.toString(),
        ),
      );
    });

    await tester.pumpWidget(AuraTvApp(controller: ctrl));
    await tester.pumpAndSettle();

    // 1) Hiç canlı kanal izlenmediyse Son İzlenen Canlı Kanallar gizli olmalı
    expect(find.text('Son İzlenen Canlı Kanallar'), findsNothing);

    // 2) Bir film için izleme kaydı (900 / 3600 = %25) ve bir canlı kanal izleme kaydı ekle
    final sampleMovie = ctrl.movies.first;
    final sampleLive = ctrl.liveStreams.first;
    await tester.runAsync(() async {
      await ctrl.recordWatchProgress(
        item: sampleMovie,
        positionSeconds: 900,
        durationSeconds: 3600,
      );
      await ctrl.recordRecentLiveChannel(sampleLive);
    });
    await tester.pumpAndSettle();

    expect(find.text('Son İzlenen Canlı Kanallar'), findsOneWidget);
    expect(find.text('Kaldığın Yerden Devam Et'), findsOneWidget);
    // Son İzlenen Canlı Kanallar şeridi, Kaldığın Yerden Devam Et'in hemen üstünde olmalı
    expect(
      tester.getTopLeft(find.text('Son İzlenen Canlı Kanallar')).dy,
      lessThan(tester.getTopLeft(find.text('Kaldığın Yerden Devam Et')).dy),
    );

    final progressBarFinder = find.byKey(
      ValueKey('poster_progress_${sampleMovie.id}'),
    );
    expect(progressBarFinder, findsOneWidget);
    final barWidget = tester.widget<LinearProgressIndicator>(progressBarFinder);
    expect(barWidget.value, closeTo(0.25, 0.001));

    // Son izlenen canlı kanal diske kalıcı yazılmış olmalı
    final reloadedSync = SyncAndProfileService(vault: vault);
    await tester.runAsync(() => reloadedSync.initialize());
    expect(reloadedSync.recentLiveChannels.map((c) => c.id), [sampleLive.id]);

    // 3) Platformlar sekmesinde her platforma özgü monogram rozetleri görünmeli
    await tester.tap(find.text('Platformlar'));
    await tester.pumpAndSettle();
    const expectedBadges = <String, String>{
      'plt_netflix': 'N',
      'plt_disney': 'D+',
      'plt_prime': 'Prime',
      'plt_blutv_max': 'MAX',
      'plt_exxen': 'E',
      'plt_gain': 'G',
      'plt_tabii': 'tabii',
      'plt_tod': 'TOD',
      'plt_apple': 'tv+',
      'plt_mubi': 'MUBI',
    };
    for (final entry in expectedBadges.entries) {
      final badgeFinder = find.byKey(ValueKey('platform_badge_${entry.key}'));
      expect(badgeFinder, findsOneWidget);
      expect(
        find.descendant(of: badgeFinder, matching: find.text(entry.value)),
        findsOneWidget,
      );
    }
    expect(find.byIcon(Icons.local_movies_rounded), findsWidgets);

    // 4) Filmler (VOD) ekranında üst filtre barı aşağı kaydırınca kaybolmalı, yukarı çıkınca geri gelmeli
    await tester.tap(find.text('Filmler'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('TÜM FİLMLER'));
    await tester.pumpAndSettle();

    expect(find.text('Sırala: Varsayılan'), findsOneWidget);
    await tester.drag(find.byType(CustomScrollView).first, const Offset(0, -620));
    await tester.pumpAndSettle();
    expect(find.text('Sırala: Varsayılan'), findsNothing);

    await tester.drag(find.byType(CustomScrollView).first, const Offset(0, 620));
    await tester.pumpAndSettle();
    expect(find.text('Sırala: Varsayılan'), findsOneWidget);
  });

  test(
      'VodHoldScrubController kısa basışta ±10 sn, basılı tutmada kademeli (10/30/60 sn) ara seek atmadan tek seferde konumlanır',
      () async {
    var currentPos = const Duration(minutes: 40, seconds: 40);
    const totalDur = Duration(hours: 2);
    var fakeNow = DateTime.utc(2026, 12, 6, 18, 0, 0);
    final committedSeeks = <Duration>[];

    final scrub = VodHoldScrubController(
      getCurrentPosition: () => currentPos,
      getDuration: () => totalDur,
      onCommitSeek: (target) {
        committedSeeks.add(target);
        currentPos = target;
      },
      onStateChanged: () {},
      clock: () => fakeNow,
      releaseTimeout: const Duration(milliseconds: 80),
    );

    try {
      // 1) Kısa tek basış: KeyDown -> KeyUp -> anında tek 1 kez +10 sn seek
      scrub.onKeyDown(1);
      expect(scrub.isScrubbing, isFalse);
      expect(committedSeeks, isEmpty);
      scrub.onKeyUp();
      expect(committedSeeks, [const Duration(minutes: 40, seconds: 50)]);
      committedSeeks.clear();

      // 2) Basılı tutma (KeyRepeat): ara tekrarlarda 0 seek, kademeli 10 -> 30 -> 60 sn artış
      currentPos = const Duration(minutes: 40, seconds: 40);
      scrub.onKeyDown(1); // +10 -> 40:50
      fakeNow = fakeNow.add(const Duration(milliseconds: 500));
      scrub.onKeyRepeat(1); // < 1.5s: +10 -> 41:00
      fakeNow = fakeNow.add(const Duration(milliseconds: 500));
      scrub.onKeyRepeat(1); // < 1.5s: +10 -> 41:10
      fakeNow = fakeNow.add(const Duration(milliseconds: 600)); // toplam 1.6s
      scrub.onKeyRepeat(1); // >= 1.5s: +30 -> 41:40
      fakeNow = fakeNow.add(const Duration(milliseconds: 400)); // toplam 2.0s
      scrub.onKeyRepeat(1); // >= 1.5s: +30 -> 42:10

      expect(scrub.isScrubbing, isTrue);
      expect(committedSeeks, isEmpty); // Basılı tutulurken asla seekTo yollanmamalı!
      expect(
        VodHoldScrubController.formatScrubPreviewBadge(
          scrub.targetPosition!,
          scrub.originPosition!,
        ),
        '00:42:10 (+01:30)',
      );

      fakeNow = fakeNow.add(const Duration(milliseconds: 1700)); // toplam 3.7s
      scrub.onKeyRepeat(1); // >= 3.5s: +60 -> 43:10
      expect(scrub.targetPosition, const Duration(minutes: 43, seconds: 10));
      expect(committedSeeks, isEmpty);

      // Tuş bırakıldığında tek 1 kez birikmiş hedefe konumlanmalı
      scrub.onKeyUp();
      expect(scrub.isScrubbing, isFalse);
      expect(committedSeeks, [const Duration(minutes: 43, seconds: 10)]);
      committedSeeks.clear();

      // 3) Geri sarma alt sınır (00:00:00) clamp ve 350ms hareketsizlik zaman aşımı ile tekil commit
      currentPos = const Duration(seconds: 15);
      scrub.onKeyDown(-1); // 00:05
      scrub.onKeyRepeat(-1); // 00:00 (clamp)
      expect(scrub.targetPosition, Duration.zero);
      expect(
        VodHoldScrubController.formatScrubPreviewBadge(
          scrub.targetPosition!,
          scrub.originPosition!,
        ),
        '00:00:00 (-00:15)',
      );
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(committedSeeks, [Duration.zero]);
    } finally {
      scrub.dispose();
    }
  });

  testWidgets(
      'AuraTvFormField TV modunda D-Pad ile klavyesiz gezer, OK ile TextInput.show çağırıp sonraki alana geçer ve Geri ile aynı alanda kalır',
      (tester) async {
    final serverCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    final serverFocus = FocusNode(debugLabel: 'ServerField');
    final passFocus = FocusNode(debugLabel: 'PassField');
    final saveBtnFocus = FocusNode(debugLabel: 'SaveBtn');
    var textInputShowCount = 0;

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.textInput, (call) async {
      if (call.method == 'TextInput.show') {
        textInputShowCount++;
      }
      return null;
    });

    try {
      await tester.pumpWidget(
        AuraTvModeScope(
          isTvMode: true,
          child: MaterialApp(
            shortcuts: <ShortcutActivator, Intent>{
              ...WidgetsApp.defaultShortcuts,
              const SingleActivator(LogicalKeyboardKey.select):
                  const ActivateIntent(),
            },
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    AuraTvFormField(
                      controller: serverCtrl,
                      focusNode: serverFocus,
                      labelText: 'Xtream Sunucu Adresi',
                      textInputAction: TextInputAction.next,
                    ),
                    const SizedBox(height: 12),
                    AuraTvFormField(
                      controller: passCtrl,
                      focusNode: passFocus,
                      obscureText: true,
                      labelText: 'Şifre',
                      textInputAction: TextInputAction.done,
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      focusNode: saveBtnFocus,
                      onPressed: () {},
                      child: const Text('Kaydet'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      serverFocus.requestFocus();
      await tester.pumpAndSettle();

      // 1) TV modunda ana ekranda satır içi TextField bulunmamalı ve klavye açılmamalı
      expect(find.byType(TextField), findsNothing);
      expect(serverFocus.hasFocus, isTrue);

      // 2) Aşağı/Yukarı ok ile kutular arasında klavye açılmadan gezilebilmeli
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(passFocus.hasFocus, isTrue);
      expect(find.byType(TextField), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(serverFocus.hasFocus, isTrue);

      // 3) OK / Select ile diyalog açılır ve TextInput.show garantili tetiklenir
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.byKey(const ValueKey('tv_form_dialog_textfield')), findsOneWidget);
      expect(textInputShowCount, greaterThanOrEqualTo(1));

      // 4) Metin yazılıp Tamam/onSubmitted yapıldığında değer yazılır, diyalog kapanır ve odak Şifre kutusuna geçer
      await tester.enterText(
        find.byKey(const ValueKey('tv_form_dialog_textfield')),
        'http://ornek.tv:8080',
      );
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      expect(serverCtrl.text, 'http://ornek.tv:8080');
      expect(passFocus.hasFocus, isTrue);

      // 5) Şifre kutusunda OK basıp Geri (Escape/goBack) basılınca diyalog kapanır ve odak AYNI kutuda kalır
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      final dlgField = tester.widget<TextField>(
        find.byKey(const ValueKey('tv_form_dialog_textfield')),
      );
      expect(dlgField.obscureText, isTrue);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(passCtrl.text, isEmpty);
      expect(passFocus.hasFocus, isTrue);

      // 6) Şifre onaylanınca odak bir sonraki Kaydet butonuna geçer
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('tv_form_dialog_textfield')),
        'gizli123',
      );
      await tester.tap(find.text('Tamam'));
      await tester.pumpAndSettle();
      expect(passCtrl.text, 'gizli123');
      expect(saveBtnFocus.hasFocus, isTrue);
    } finally {
      messenger.setMockMethodCallHandler(SystemChannels.textInput, null);
      serverFocus.dispose();
      passFocus.dispose();
      saveBtnFocus.dispose();
      serverCtrl.dispose();
      passCtrl.dispose();
    }
  });

  testWidgets(
      'Canlı kanal oynatıcıda Android ekran uyanık tutma (setKeepScreenOn) çalışır ve Geri tuşuyla çıkınca aktif klasör korunur',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final wakelockStates = <bool>[];
    const exoMethod = MethodChannel('auratv/exoplayer');
    const exoEvents = EventChannel('auratv/exoplayer_events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    messenger.setMockMethodCallHandler(AuraPlayerScreen.wakelockChannel,
        (call) async {
      if (call.method == 'setKeepScreenOn') {
        final args = Map<String, dynamic>.from(call.arguments as Map);
        wakelockStates.add(args['enabled'] == true);
      }
      return true;
    });
    messenger.setMockMethodCallHandler(exoMethod, (call) async {
      if (call.method == 'create') {
        return <String, dynamic>{'textureId': 7};
      }
      return null;
    });
    messenger.setMockStreamHandler(
      exoEvents,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );

    try {
      final vault = SecureVault(supportDirectory: tempDir);
      final ctrl = AppController(vault: vault);
      await tester.runAsync(() async {
        await ctrl.initialize();
        await ctrl.saveAndConnectXtream(
          const XtreamCredentials(
            name: 'Test Spor M3U',
            serverUrl: '',
            username: '',
            password: '',
            m3uUrl: '''#EXTM3U
#EXTINF:-1 group-title="TR: BEIN SPOR",BEIN SPORTS 1 FHD
http://panel.example.com/live/u/p/101.ts
#EXTINF:-1 group-title="TR: ULUSAL",TRT 1 HD
http://panel.example.com/live/u/p/102.ts
''',
          ),
        );
      });

      await tester.pumpWidget(AuraTvApp(controller: ctrl));
      await tester.pumpAndSettle();

      // 1) Canlı TV -> BEIN SPOR klasörünün içine gir
      await tester.tap(find.text('Canlı TV'));
      await tester.pumpAndSettle();
      expect(find.text('BEIN SPOR'), findsOneWidget);

      await tester.tap(find.text('BEIN SPOR'));
      await tester.pumpAndSettle();
      final liveItem = ctrl.liveStreams.firstWhere(
        (c) => c.title.contains('BEIN SPORTS 1'),
      );
      expect(find.text('BEIN SPOR (1)'), findsOneWidget);
      expect(find.byKey(ValueKey('live_card_${liveItem.id}')), findsOneWidget);

      // 2) Android modunda canlı oynatıcıyı aç -> setKeepScreenOn(true) çağrılmalı
      final navContext = tester.element(find.text('BEIN SPOR (1)'));
      unawaited(
        Navigator.of(navContext).push(
          MaterialPageRoute<void>(
            builder: (_) => AuraPlayerScreen(
              controller: ctrl,
              item: liveItem,
              streamUrl: liveItem.directStreamUrl!,
              isAndroidOverride: true,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pump();
      expect(wakelockStates, contains(true));

      // 3) Kumandadan Geri (goBack KeyDown + KeyUp) VE eşzamanlı Android sistem Pop (handlePopRoute)
      // geldiğinde oynatıcı yalnızca 1 kez kapanmalı, setKeepScreenOn(false) çağrılmalı ve BEIN SPOR klasörü açık kalmalı!
      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(wakelockStates.last, isFalse);
      expect(find.byType(AuraPlayerScreen), findsNothing);
      // Hâlâ BEIN SPOR klasörünün içinde olmalı (Canlı TV Klasörleri köküne atmamalı!)
      expect(find.text('BEIN SPOR (1)'), findsOneWidget);
      expect(find.byKey(ValueKey('live_card_${liveItem.id}')), findsOneWidget);
    } finally {
      messenger.setMockMethodCallHandler(
        AuraPlayerScreen.wakelockChannel,
        null,
      );
      messenger.setMockMethodCallHandler(exoMethod, null);
      messenger.setMockStreamHandler(exoEvents, null);
    }
  });

  testWidgets(
      '46. Google TV sol kenar menüsünde D-Pad odak değişince 150ms debounce ile sekme otomatik açılır, odak menüde kalır, Sağ ok içeriğe geçirir ve aktif klasör korunur',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final vault = SecureVault(supportDirectory: tempDir);
    final ctrl = AppController(vault: vault);
    await tester.runAsync(() async {
      await ctrl.initialize();
      await ctrl.setTvNavigationMode(TvNavigationMode.enabled);
      await ctrl.saveAndConnectXtream(
        const XtreamCredentials(
          name: 'TV Kenar Menü Test',
          serverUrl: '',
          username: '',
          password: '',
          m3uUrl: '''#EXTM3U
#EXTINF:-1 group-title="TR: BEIN SPOR",BEIN SPORTS 1 FHD
http://panel.example.com/live/u/p/101.ts
#EXTINF:-1 group-title="TR: AKSİYON FİLMLERİ",Hızlı Aksiyon (2025)
http://panel.example.com/movie/u/p/201.mkv
''',
        ),
      );
    });

    await tester.pumpWidget(AuraTvApp(controller: ctrl));
    await tester.pumpAndSettle();

    FocusNode sidebarFocusOf(int index) {
      final tileFinder = find.byKey(ValueKey('sidebar_tab_$index'));
      final focusFinder = find.descendant(
        of: tileFinder,
        matching: find.byWidgetPredicate(
          (w) => w is Focus && w.focusNode != null,
        ),
      );
      return tester.widget<Focus>(focusFinder.first).focusNode!;
    }

    // 1) Başlangıçta Keşfet açık; odağı Keşfet'e verip hızlıca Canlı TV üzerinden Filmler'e in (debounce testi)
    final focus0 = sidebarFocusOf(0);
    final focus1 = sidebarFocusOf(1);
    final focus2 = sidebarFocusOf(2);
    focus0.requestFocus();
    await tester.pump();
    expect(focus0.hasPrimaryFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 40)); // 150ms dolmadan devam et!
    expect(focus1.hasPrimaryFocus, isTrue);
    expect(find.text('BEIN SPOR'), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 40));
    expect(focus2.hasPrimaryFocus, isTrue);

    // 150ms debounce dolduğunda OK basmadan Filmler sekmesi açılmalı VE odak sol menüde kalmalı
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.text('AKSİYON FİLMLERİ'), findsOneWidget);
    expect(focus2.hasPrimaryFocus, isTrue);

    // 2) Yukarı ok ile Canlı TV'ye çık -> 150ms sonra otomatik açılsın, odak hâlâ sol menüde kalsın
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.text('BEIN SPOR'), findsOneWidget);
    expect(focus1.hasPrimaryFocus, isTrue);

    // 3) Sağ ok tuşu odağı sol menüden sağ içerik alanına geçirmeli
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(focus1.hasPrimaryFocus, isFalse);

    // 4) BEIN SPOR klasörünün içine gir, sonra odağı tekrar sol menüdeki aktif Canlı TV sekmesine döndür:
    // aynı sekmeye dönüşte aktif klasör sıfırlanmamalı!
    await tester.tap(find.text('BEIN SPOR'));
    await tester.pumpAndSettle();
    expect(find.text('BEIN SPOR (1)'), findsOneWidget);

    focus1.requestFocus();
    await tester.pump(const Duration(milliseconds: 220));
    await tester.pumpAndSettle();
    expect(focus1.hasPrimaryFocus, isTrue);
    expect(find.text('BEIN SPOR (1)'), findsOneWidget);

    // 5) Masaüstü (TV modu kapalı) modunda odak değişimi otomatik sekme değiştirmemeli
    await tester.runAsync(
      () => ctrl.setTvNavigationMode(TvNavigationMode.disabled),
    );
    await tester.pumpAndSettle();
    focus2.requestFocus();
    await tester.pump(const Duration(milliseconds: 220));
    await tester.pumpAndSettle();
    expect(find.text('BEIN SPOR (1)'), findsOneWidget);
  });

  testWidgets(
      '47. AuraPrecisionSeekBar dış yatay boşluklardan etkilenmeden yerel koordinatla hesaplar, sürüklerken ara seekTo atmaz, önizleme balonu + dikey ince sarma uygular ve bırakınca tek 1 kez seekTo çağırır',
      (tester) async {
    expect(
      AuraPrecisionSeekBar.computeLocalRatio(localDx: 200, trackWidth: 400),
      closeTo(0.5, 1e-6),
    );
    expect(
      AuraPrecisionSeekBar.computeLocalRatio(localDx: -35, trackWidth: 400),
      0.0,
    );
    expect(
      AuraPrecisionSeekBar.computeLocalRatio(localDx: 520, trackWidth: 400),
      1.0,
    );
    expect(AuraPrecisionSeekBar.fineScrubMultiplierForDy(0), 1.0);
    expect(AuraPrecisionSeekBar.fineScrubMultiplierForDy(-40), 0.50);
    expect(AuraPrecisionSeekBar.fineScrubMultiplierForDy(-120), 0.25);
    expect(AuraPrecisionSeekBar.fineScrubMultiplierForDy(-190), 0.10);
    expect(
      AuraPrecisionSeekBar.formatScrubBubble(
        const Duration(minutes: 42, seconds: 15),
        const Duration(minutes: 40, seconds: 55),
      ),
      '00:42:15 • +01:20',
    );

    var scrubStarts = 0;
    final scrubUpdates = <Duration>[];
    final committedSeeks = <Duration>[];
    var simulatedStreamPosition = const Duration(minutes: 10);
    late StateSetter outerSetState;

    // Yatay SafeArea çentiği + sol/sağ süre etiketlerini simüle eden asimetrik dış boşluklar:
    // Sol boşluk 110px, sağ boşluk 90px, toplam genişlik 600px -> SeekBar'ın gerçek trackWidth'i tam 400px!
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 600,
              height: 260,
              child: StatefulBuilder(
                builder: (context, setState) {
                  outerSetState = setState;
                  return Align(
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 110, right: 90),
                      child: AuraPrecisionSeekBar(
                        key: const ValueKey('test_precision_seek_bar'),
                        currentPosition: simulatedStreamPosition,
                        duration: const Duration(minutes: 60),
                        onScrubStart: () => scrubStarts++,
                        onScrubUpdate: scrubUpdates.add,
                        onScrubCommit: committedSeeks.add,
                        onScrubCancel: () {},
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );

    final barFinder = find.byKey(const ValueKey('test_precision_seek_bar'));
    final barRect = tester.getRect(barFinder);
    expect(barRect.width, 400.0);

    // 1) Çubuğun tam ortasına (localDx = 200px, globalDx != 300px) dokunulduğunda
    // asimetrik sol boşluktan etkilenmeden tam %50 = 30:00'a tek 1 kez seek etmeli!
    await tester.tapAt(Offset(barRect.left + 200, barRect.center.dy));
    await tester.pump();
    expect(committedSeeks.length, 1);
    expect(committedSeeks.single.inSeconds, 1800);

    committedSeeks.clear();
    scrubUpdates.clear();
    scrubStarts = 0;

    // 2) Çubuğun %25 noktasından (15:00 -> localDx = 100px) sürüklemeyi başlatıp %75'e (45:00 -> localDx = 300px) çek:
    // Sürükleme boyunca 0 adet seekTo gitmeli, önizleme balonu görünmeli ve dış stream güncellemeleri thumb'ı geri çekmemeli!
    final gesture = await tester.startGesture(
      Offset(barRect.left + 100, barRect.center.dy),
    );
    await tester.pump();
    await gesture.moveBy(const Offset(200, 0));
    await tester.pump();

    expect(scrubStarts, greaterThanOrEqualTo(1));
    expect(committedSeeks, isEmpty);
    expect(scrubUpdates.last.inSeconds, 2700); // 45:00
    expect(
      find.byKey(const ValueKey('seek_bar_scrub_bubble')),
      findsOneWidget,
    );
    expect(find.text('00:45:00 • +35:00'), findsOneWidget);

    // Oynatıcıdan eski konum akışı (10:05) gelse bile sürükleme konumu (45:00) geri zıplamamalı
    outerSetState(() {
      simulatedStreamPosition = const Duration(minutes: 10, seconds: 5);
    });
    await tester.pump();
    expect(find.text('00:45:00 • +35:00'), findsOneWidget);
    expect(committedSeeks, isEmpty);

    // 3) Parmağı çubuktan dikey 120px yukarı kaldırarak (%25 ince sarma hızı) yatay +80px sürükle:
    // Normalde +80px / 400px = +%20 (+12 dk) ilerleyecekken 0.25x ince sarmayla yalnızca +%5 (+3 dk -> 48:00) ilerlemeli!
    await gesture.moveBy(const Offset(0, -120));
    await tester.pump();
    await gesture.moveBy(const Offset(80, 0));
    await tester.pump();

    expect(find.text('İnce Sarma (25%)'), findsOneWidget);
    expect(scrubUpdates.last.inSeconds, 2880); // 48:00
    expect(committedSeeks, isEmpty);

    // 4) Parmağı bırakınca tek 1 kez onScrubCommit(48:00) çağrılmalı ve balon kapanmalı
    await gesture.up();
    await tester.pump();

    expect(committedSeeks.length, 1);
    expect(committedSeeks.single.inSeconds, 2880);
    expect(find.byKey(const ValueKey('seek_bar_scrub_bubble')), findsNothing);
  });

  test(
      '48. Auto-Failover HEVC -> FHD -> HD -> Yedek -> SD (4K en son) sırasını izler, 5 dk kara liste döngüyü önler ve İptal oturumu susturur',
      () async {
    const originRaw = MediaItem(
      id: '100',
      title: 'TR: BEIN SPORTS 1 RAW',
      kind: MediaKind.live,
      categoryId: '1',
      directStreamUrl: 'http://panel.example.com:8080/live/u/p/100.ts',
    );
    const pool = <MediaItem>[
      originRaw,
      MediaItem(
        id: '101',
        title: 'TR: BEIN SPORTS 1 4K UHD',
        kind: MediaKind.live,
        categoryId: '1',
        directStreamUrl: 'http://panel.example.com:8080/live/u/p/101.ts',
      ),
      MediaItem(
        id: '102',
        title: 'TR: BEIN SPORTS 1 SD',
        kind: MediaKind.live,
        categoryId: '1',
        directStreamUrl: 'http://panel.example.com:8080/live/u/p/102.ts',
      ),
      MediaItem(
        id: '103',
        title: 'TR: BEIN SPORTS 1 YEDEK',
        kind: MediaKind.live,
        categoryId: '1',
        directStreamUrl: 'http://panel.example.com:8080/live/u/p/103.ts',
      ),
      MediaItem(
        id: '104',
        title: 'TR: BEIN SPORTS 1 HD',
        kind: MediaKind.live,
        categoryId: '1',
        directStreamUrl: 'http://panel.example.com:8080/live/u/p/104.ts',
      ),
      MediaItem(
        id: '105',
        title: 'TR: BEIN SPORTS 1 FHD',
        kind: MediaKind.live,
        categoryId: '1',
        directStreamUrl: 'http://panel.example.com:8080/live/u/p/105.ts',
      ),
      MediaItem(
        id: '106',
        title: 'TR: BEIN SPORTS 1 FHD HEVC',
        kind: MediaKind.live,
        categoryId: '1',
        directStreamUrl: 'http://panel.example.com:8080/live/u/p/106.ts',
      ),
    ];

    final alts = PlaybackWatchdog.findChannelQualityAlternatives(originRaw, pool);
    final ranked = PlaybackWatchdog.rankAlternativesForAutoFailover(alts);
    // Akıllı kalite sırası: HEVC -> FHD -> HD -> Yedek -> SD -> 4K/UHD (en sonda!)
    expect(
      ranked.map((a) => a.item.id).toList(),
      ['106', '105', '104', '103', '102', '101'],
    );

    // HTTP 502/503/404 algılayıcı URL içindeki kanal ID'lerinden (1404.ts vb.) etkilenmemeli
    expect(
      PlaybackWatchdog.isImmediateFailoverHttpError(
        'HTTP error 502 (ERROR_CODE_IO_BAD_HTTP_STATUS)',
      ),
      isTrue,
    );
    expect(
      PlaybackWatchdog.isImmediateFailoverHttpError(
        'http: Server returned 404 Not Found',
      ),
      isTrue,
    );
    expect(
      PlaybackWatchdog.isImmediateFailoverHttpError(
        'connection reset http://panel.example.com:8502/live/u/p/1404.ts',
      ),
      isFalse,
    );

    var fakeNow = DateTime(2026, 12, 6, 22, 0, 0);
    final committedIds = <String>[];
    final failover = LiveAutoFailoverController(
      countdownSeconds: 1,
      clock: () => fakeNow,
      onCommitFailover: (alt) async {
        committedIds.add(alt.item.id);
      },
    );
    addTearDown(failover.dispose);

    // 45 sn içinde 3 takılma -> ilk 2 takılmada önermez, 3. takılmada HEVC (106) için geri sayım başlatır
    expect(
      failover.recordStallOrError(currentItem: originRaw, alternatives: alts),
      isFalse,
    );
    fakeNow = fakeNow.add(const Duration(seconds: 12));
    expect(
      failover.recordStallOrError(currentItem: originRaw, alternatives: alts),
      isFalse,
    );
    fakeNow = fakeNow.add(const Duration(seconds: 15));
    expect(
      failover.recordStallOrError(currentItem: originRaw, alternatives: alts),
      isTrue,
    );
    expect(failover.isCountdownActive, isTrue);
    expect(failover.pendingAlternative?.item.id, '106'); // HEVC

    // Geri sayım tamamlanınca otomatik olarak 106'ya (FHD HEVC) geçmeli ve 100 + 106 5 dk kara listeye girmeli
    await Future<void>.delayed(const Duration(milliseconds: 1150));
    expect(committedIds, ['106']);
    expect(failover.isBlacklisted(itemId: '100'), isTrue);
    expect(failover.isBlacklisted(itemId: '106'), isTrue);

    // Şimdi 106 (HEVC) izlenirken HTTP 502 alınırsa ne 100'e ne 106'ya dönmemeli, sıradaki FHD'yi (105) seçmeli!
    final hevcItem = pool.firstWhere((c) => c.id == '106');
    final altsFromHevc =
        PlaybackWatchdog.findChannelQualityAlternatives(hevcItem, pool);
    fakeNow = fakeNow.add(const Duration(seconds: 30));
    expect(
      failover.recordStallOrError(
        currentItem: hevcItem,
        alternatives: altsFromHevc,
        immediateHttpError: true,
      ),
      isTrue,
    );
    expect(failover.pendingAlternative?.item.id, '105'); // FHD

    // Kullanıcı [İptal] butonuna basarsa geri sayım durmalı ve aynı kanal oturumunda tekrar önermemeli
    failover.cancelByUser();
    expect(failover.isCountdownActive, isFalse);
    expect(failover.isDismissedForCurrentSession, isTrue);
    expect(
      failover.recordStallOrError(
        currentItem: hevcItem,
        alternatives: altsFromHevc,
        immediateHttpError: true,
      ),
      isFalse,
    );

    // Manuel kanal değişimi oturum kilidini sıfırlar; 5 dakikadan sonra kara liste süresi dolar
    failover.onManualChannelChanged();
    expect(failover.isDismissedForCurrentSession, isFalse);
    fakeNow = fakeNow.add(const Duration(minutes: 6));
    expect(failover.isBlacklisted(itemId: '106'), isFalse);
  });

  test(
      '49. Hızlı sessiz yeniden bağlanma (500->1200->2500ms), ExoPlayer liveOffsetMs / jumpToLiveEdge ve Canlıya Atla eşiği doğru çalışır',
      () async {
    TestWidgetsFlutterBinding.ensureInitialized();

    // 1) Varsayılan hızlı sessiz yeniden bağlanma aralıkları: 500ms -> 1200ms -> 2500ms
    expect(
      PlaybackWatchdog.defaultFastLiveRetryDelays,
      const <Duration>[
        Duration(milliseconds: 500),
        Duration(milliseconds: 1200),
        Duration(milliseconds: 2500),
      ],
    );

    // 2) Canlıya Atla görünürlük eşiği (> 12 sn gecikme VEYA >= 2 yeniden bağlanma)
    expect(
      PlaybackWatchdog.shouldShowJumpToLiveEdge(
        isLive: true,
        liveOffset: const Duration(seconds: 8),
        accumulatedStallLag: const Duration(seconds: 5),
        consecutiveReconnects: 1,
      ),
      isFalse,
    );
    expect(
      PlaybackWatchdog.shouldShowJumpToLiveEdge(
        isLive: true,
        liveOffset: const Duration(seconds: 13),
        accumulatedStallLag: Duration.zero,
        consecutiveReconnects: 0,
      ),
      isTrue,
    );
    expect(
      PlaybackWatchdog.shouldShowJumpToLiveEdge(
        isLive: true,
        liveOffset: Duration.zero,
        accumulatedStallLag: Duration.zero,
        consecutiveReconnects: 2,
      ),
      isTrue,
    );
    expect(
      PlaybackWatchdog.shouldShowJumpToLiveEdge(
        isLive: false,
        liveOffset: const Duration(seconds: 30),
        accumulatedStallLag: const Duration(seconds: 30),
        consecutiveReconnects: 5,
      ),
      isFalse,
    );

    // 3) Akış zaten başlamışken kopma olduğunda format değiştirmeden önce mevcut URL 3 kez sessizce tazelenir
    final refreshedUrls = <String>[];
    var exhausted = false;
    final watchdog = PlaybackWatchdog(
      stallThreshold: const Duration(milliseconds: 80),
      pollInterval: const Duration(milliseconds: 20),
      retryDelays: const <Duration>[
        Duration(milliseconds: 20),
        Duration(milliseconds: 30),
        Duration(milliseconds: 40),
      ],
      onReconnectUrl: (url) async {
        refreshedUrls.add(url);
      },
      onExhausted: () {
        exhausted = true;
      },
    );
    addTearDown(watchdog.dispose);

    const liveUrl = 'http://panel.example.com/live/u/p/777.ts';
    watchdog.startMonitoring(
      activeUrl: liveUrl,
      isLive: true,
      initialTriedTsFallback: true,
    );
    watchdog.onPositionChanged(const Duration(seconds: 5));
    watchdog.onStreamError('network drop');

    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (!exhausted && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    expect(refreshedUrls, [liveUrl, liveUrl, liveUrl]);
    expect(watchdog.consecutiveReconnects, 3);
    expect(exhausted, isTrue);

    watchdog.resetConsecutiveReconnects();
    expect(watchdog.consecutiveReconnects, 0);

    // 4) AndroidExoPlayerController liveOffsetMs akışı ve jumpToLiveEdge komutu
    final invokedMethods = <String>[];
    const testChannel = MethodChannel('auratv/exoplayer_v143_test');
    const testEvents = EventChannel('auratv/exoplayer_events_v143_test');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(testChannel, (call) async {
      invokedMethods.add(call.method);
      if (call.method == 'create') return <String, dynamic>{'textureId': 11};
      return null;
    });
    messenger.setMockStreamHandler(
      testEvents,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );

    final exo = AndroidExoPlayerController(
      methodChannel: testChannel,
      eventChannel: testEvents,
    );
    try {
      await exo.initialize(isLive: true);
      final observedOffsets = <Duration>[];
      final sub = exo.liveOffsetStream.listen(observedOffsets.add);
      exo.handleEventForTest(<String, dynamic>{
        'type': 'position',
        'positionMs': 18000,
        'durationMs': 0,
        'liveOffsetMs': 14500,
        'playing': true,
        'buffering': false,
      });
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(exo.liveOffset, const Duration(milliseconds: 14500));
      expect(observedOffsets, contains(const Duration(milliseconds: 14500)));

      await exo.jumpToLiveEdge();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(invokedMethods, contains('jumpToLiveEdge'));
      expect(exo.liveOffset, Duration.zero);
      await sub.cancel();
    } finally {
      await exo.disposeController();
      messenger.setMockMethodCallHandler(testChannel, null);
      messenger.setMockStreamHandler(testEvents, null);
    }
  });

  test(
      '50. Stremio Addon Hub stremio:// -> https:// normalizasyonu, manifest yetenek rozetleri, öncelik sırası ve şifreli eşitleme paketini doğrular',
      () async {
    expect(
      StremioAddonClient.normalizeManifestUrl(
        'stremio://v3-cinemeta.strem.io/manifest.json',
      ),
      'https://v3-cinemeta.strem.io/manifest.json',
    );
    expect(
      StremioAddonClient.normalizeManifestUrl(
        'stremio://custom-addon.example.com/cfg123?lang=tr',
      ),
      'https://custom-addon.example.com/cfg123/manifest.json?lang=tr',
    );

    final parsed = StremioAddonClient.parseManifestResponse(
      <String, dynamic>{
        'id': 'org.auratv.allinone',
        'name': 'Aura All-in-One',
        'version': '2.4.1',
        'description': 'Birleşik katalog, akış ve altyazı eklentisi',
        'types': ['movie', 'series'],
        'resources': [
          'catalog',
          {'name': 'meta', 'types': ['movie', 'series']},
          {'name': 'stream', 'types': ['movie', 'series']},
          'subtitles',
        ],
        'catalogs': [
          {'type': 'movie', 'id': 'top', 'name': 'Popüler'},
        ],
      },
      manifestUrl: 'https://addon.example.com/manifest.json',
    );
    expect(parsed.version, '2.4.1');
    expect(parsed.description, 'Birleşik katalog, akış ve altyazı eklentisi');
    expect(
      StremioAddonHubService.extractCapabilityBadges(parsed),
      ['Katalog', 'Akış', 'Altyazı', 'Meta'],
    );

    // Resmi hazır eklentiler (Cinemeta & OpenSubtitles v3)
    expect(
      StremioAddonHubService.officialPresets.map((p) => p.id).toList(),
      [
        StremioAddonHubService.cinemetaId,
        StremioAddonHubService.openSubtitlesV3Id,
      ],
    );

    // Öncelik sırası yukarı/aşağı taşıma
    final initialOrder = <StremioAddonConfig>[
      StremioAddonHubService.builtInCinemetaConfig,
      StremioAddonHubService.builtInOpenSubtitlesV3Config,
      parsed,
    ];
    final movedUp = StremioAddonHubService.reorderAddon(
      initialOrder,
      parsed.id,
      -1,
    );
    expect(movedUp.map((a) => a.id).toList(), [
      StremioAddonHubService.cinemetaId,
      parsed.id,
      StremioAddonHubService.openSubtitlesV3Id,
    ]);

    // Şifreli LAN / Bulut eşitleme payload'ında eklenti listesi ve sırasının taşınması
    final dirA = Directory('${tempDir.path}${Platform.pathSeparator}sync_a');
    final dirB = Directory('${tempDir.path}${Platform.pathSeparator}sync_b');
    await dirA.create(recursive: true);
    await dirB.create(recursive: true);
    final vaultA = SecureVault(supportDirectory: dirA);
    final vaultB = SecureVault(supportDirectory: dirB);
    await vaultA.writeJsonMap('stremio_addons_v1.json', {
      'addons': movedUp.map((a) => a.toJson()).toList(),
    });

    final syncA = SyncAndProfileService(vault: vaultA);
    final syncB = SyncAndProfileService(vault: vaultB);
    await syncA.initialize();
    await syncB.initialize();

    final sealed = await syncA.exportSyncBundle(
      encryptionPassphrase: 'ev-grup-sifresi',
    );
    await syncB.mergeSyncBundle(
      sealed,
      encryptionPassphrase: 'ev-grup-sifresi',
    );

    final syncedAddonsMap = await vaultB.readJsonMap('stremio_addons_v1.json');
    final syncedRaw = syncedAddonsMap['addons'] as List;
    final syncedIds = syncedRaw
        .whereType<Map>()
        .map((m) => m['id']?.toString() ?? '')
        .toList();
    expect(syncedIds, [
      StremioAddonHubService.cinemetaId,
      parsed.id,
      StremioAddonHubService.openSubtitlesV3Id,
    ]);
  });

  test(
      '51. UnifiedVodSourceService farklı klasör/ön ekli IPTV VOD kopyalarını normalize başlık ve yıl/IMDb ile tek yerde birleştirir',
      () {
    expect(
      UnifiedVodSourceService.normalizeDuplicateTitle(
        'TR | 4K | Dune: Part Two (2024) HEVC (Dublaj)',
      ),
      'dune part two',
    );
    expect(
      UnifiedVodSourceService.normalizeDuplicateTitle(
        'EN | FHD | Dune Part Two [2024] (Altyazılı)',
      ),
      'dune part two',
    );
    expect(
      UnifiedVodSourceService.normalizeDuplicateTitle(
        'NF | Breaking Bad (TR Dublaj) 1080p',
      ),
      'breaking bad',
    );

    const catalogTarget = MediaItem(
      id: 'stremio::com.linvo.cinemeta|movie|tt15239678',
      title: 'Dune: Part Two',
      kind: MediaKind.movie,
      categoryId: 'stremio_cinemeta',
      year: '2024',
    );

    const iptvMovies = <MediaItem>[
      MediaItem(
        id: 'm_4k_dub',
        title: 'TR | 4K | Dune: Part Two (2024) HEVC (Dublaj)',
        kind: MediaKind.movie,
        categoryId: 'c1',
        categoryName: 'TR: 4K FİLMLER',
        directStreamUrl: 'http://panel.example.com/movie/u/p/1001.mkv',
      ),
      MediaItem(
        id: 'm_fhd_sub',
        title: 'EN | FHD | Dune Part Two (Altyazılı)',
        kind: MediaKind.movie,
        categoryId: 'c2',
        categoryName: 'TR: ALTYAZILI FİLMLER',
        directStreamUrl: 'http://panel.example.com/movie/u/p/1002.mkv',
      ),
      MediaItem(
        id: 'm_old_1984',
        title: 'TR | Dune (1984) FHD Dublaj',
        kind: MediaKind.movie,
        categoryId: 'c3',
        categoryName: 'TR: KLASİKLER',
        directStreamUrl: 'http://panel.example.com/movie/u/p/1003.mkv',
      ),
    ];

    final duplicates = UnifiedVodSourceService.findIptvDuplicates(
      target: catalogTarget,
      iptvCatalog: iptvMovies,
    );
    expect(duplicates.map((m) => m.id).toList(), ['m_4k_dub', 'm_fhd_sub']);
  });

  test(
      '52. Çoklu kaynak toplama paralel çalışır, yavaş eklentiyi zaman aşımıyla atlar, zengin rozetleri ayrıştırır ve 1080p/HEVC + TR kaynakları öne sıralar',
      () async {
    final prevHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    HttpServer? fastAddonServer;
    HttpServer? slowAddonServer;

    try {
      String? requestedStreamPath;
      fastAddonServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      fastAddonServer.listen((req) async {
        requestedStreamPath = Uri.decodeFull(req.uri.path);
        if (req.uri.path.contains('/catalog/series/top/search=')) {
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'metas': [
                {
                  'id': 'tt0903747',
                  'type': 'series',
                  'name': 'Breaking Bad',
                  'releaseInfo': '2008-2013',
                },
              ],
            }),
          );
          await req.response.close();
          return;
        }
        if (req.uri.path.contains('/stream/series/')) {
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode({
              'streams': [
                {
                  'name': '4K HDR English',
                  'title': 'Breaking.Bad.S01E02.2160p.WEB-DL.HDR.mkv',
                  'url': 'http://cdn.example.com/bb_s01e02_4k.mkv',
                },
                {
                  'name': '1080p HEVC TR Altyazılı',
                  'title': 'Breaking.Bad.S01E02.1080p.HEVC.TR.Sub.mkv',
                  'url': 'http://cdn.example.com/bb_s01e02_1080p_hevc_tr.mkv',
                },
              ],
            }),
          );
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      // Yavaş/asılı kalan eklenti (timeout ile ekranı dondurmadan atlanmalı)
      slowAddonServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      slowAddonServer.listen((req) async {
        await Future<void>.delayed(const Duration(seconds: 3));
        try {
          req.response.statusCode = 504;
          await req.response.close();
        } catch (_) {}
      });

      final fastBase =
          'http://${fastAddonServer.address.address}:${fastAddonServer.port}';
      final slowBase =
          'http://${slowAddonServer.address.address}:${slowAddonServer.port}';

      final addons = <StremioAddonConfig>[
        StremioAddonConfig(
          id: 'test.catalog.imdb',
          name: 'Local Cinemeta',
          manifestUrl: '$fastBase/manifest.json',
          enabled: true,
          supportedTypes: const ['series', 'movie'],
          supportedResources: const ['catalog', 'meta'],
          catalogs: const [
            StremioCatalogRef(
              type: 'series',
              id: 'top',
              name: 'Top',
              supportsSearch: true,
            ),
          ],
        ),
        StremioAddonConfig(
          id: 'test.fast.streams',
          name: 'Hızlı Eklenti',
          manifestUrl: '$fastBase/manifest.json',
          enabled: true,
          supportedTypes: const ['series'],
          supportedResources: const ['stream'],
        ),
        StremioAddonConfig(
          id: 'test.slow.streams',
          name: 'Yavaş Eklenti',
          manifestUrl: '$slowBase/manifest.json',
          enabled: true,
          supportedTypes: const ['series'],
          supportedResources: const ['stream'],
        ),
      ];

      const iptvSeriesDub = MediaItem(
        id: 'srv_bb_dub',
        title: 'TR | FHD | Breaking Bad (2008) HEVC (Dublaj)',
        kind: MediaKind.series,
        categoryId: 's1',
        categoryName: 'TR: DUBLAJ DİZİLER',
      );
      const iptvSeries4k = MediaItem(
        id: 'srv_bb_4k',
        title: 'EN | 4K | Breaking Bad (Orijinal)',
        kind: MediaKind.series,
        categoryId: 's2',
        categoryName: 'EN: 4K SERIES',
      );
      const epTarget = EpisodeItem(
        id: 'ep_1_2',
        seasonNumber: 1,
        episodeNumber: 2,
        title: '2. Bölüm',
        directUrl: 'http://panel.example.com/series/u/p/bb_dub_s1e2.mkv',
        containerExtension: 'mkv',
      );

      final client = StremioAddonClient();
      final hub = StremioAddonHubService(
        client: client,
        perRequestTimeout: const Duration(milliseconds: 350),
      );

      final sw = Stopwatch()..start();
      final result = await UnifiedVodSourceService.collectUnifiedSources(
        item: iptvSeriesDub,
        episode: epTarget,
        iptvMovies: const [],
        iptvSeries: const [iptvSeriesDub, iptvSeries4k],
        addons: addons,
        stremioClient: client,
        addonHub: hub,
        resolveIptvMovieDetail: (m) async => m,
        resolveIptvSeriesDetail: (s) async {
          final url = s.id == 'srv_bb_dub'
              ? 'http://panel.example.com/series/u/p/bb_dub_s1e2.mkv'
              : 'http://panel.example.com/series/u/p/bb_4k_s1e2.mkv';
          return SeriesDetails(
            series: s,
            seasons: {
              1: [
                EpisodeItem(
                  id: '${s.id}_1_2',
                  seasonNumber: 1,
                  episodeNumber: 2,
                  title: '2. Bölüm',
                  directUrl: url,
                  containerExtension: 'mkv',
                ),
              ],
            },
          );
        },
        buildTorrServerVariants: (_) async => (
          variants: const <DownloadQualityOption>[],
          headers: const <String, String>{},
        ),
        perAddonTimeout: const Duration(milliseconds: 350),
      );
      sw.stop();

      // Yavaş eklenti 3 sn beklese de 350 ms timeout ile kesilmeli, IMDb tt0903747:1:2 çözülmeli
      expect(sw.elapsedMilliseconds, lessThan(2200));
      expect(result.resolvedImdbId, 'tt0903747');
      expect(requestedStreamPath, contains('tt0903747:1:2.json'));
      expect(result.mergedIptvCopyCount, 2);
      expect(result.sources.length, 4);

      // Varsayılan akıllı sıralama: 1. sırada IPTV 1080p HEVC TR Dublaj, 2. sırada Eklenti 1080p HEVC TR Altyazı!
      final first = result.sources[0];
      expect(first.providerName, 'IPTV');
      expect(first.videoBadges, containsAll(['1080p', 'HEVC']));
      expect(first.languageBadges, contains('TR Dublaj'));

      final second = result.sources[1];
      expect(second.providerName, 'Hızlı Eklenti');
      expect(second.videoBadges, containsAll(['1080p', 'HEVC']));
      expect(second.languageBadges, contains('TR Altyazı'));

      // Hızlı filtre çipleri doğrulaması
      expect(
        UnifiedVodSourceService.filterSources(
          result.sources,
          UnifiedSourceFilter.fhdOrHevc,
        ).length,
        2,
      );
      expect(
        UnifiedVodSourceService.filterSources(
          result.sources,
          UnifiedSourceFilter.turkish,
        ).length,
        2,
      );
      expect(
        UnifiedVodSourceService.filterSources(
          result.sources,
          UnifiedSourceFilter.iptv,
        ).length,
        2,
      );
      expect(
        UnifiedVodSourceService.filterSources(
          result.sources,
          UnifiedSourceFilter.addons,
        ).length,
        2,
      );
    } finally {
      await fastAddonServer?.close(force: true);
      await slowAddonServer?.close(force: true);
      HttpOverrides.global = prevHttpOverrides;
    }
  });
}
