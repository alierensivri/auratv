import 'dart:io';

import 'package:auratv/main.dart';
import 'package:auratv/src/models/media_models.dart';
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
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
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

  test('M3U ayrıştırıcı canlı kanalları ve VOD filmleri doğru ayırır', () {
    const sampleM3u = '''
#EXTM3U
#EXTINF:-1 tvg-id="trt1" tvg-logo="https://example.com/logo.png" group-title="Ulusal",TRT 1 HD
http://panel.example.com:8080/live/u/p/101.m3u8
#EXTINF:-1 group-title="Filmler",Örnek Film (2024)
http://panel.example.com:8080/movie/u/p/555.mp4
''';
    final items = XtreamAndCatalogClient.parseM3uContent(sampleM3u);
    expect(items.length, 2);
    expect(items[0].kind, MediaKind.live);
    expect(items[0].title, 'TRT 1 HD');
    expect(items[0].categoryName, 'Ulusal');
    expect(items[1].kind, MediaKind.movie);
    expect(items[1].directDownloadUrl, isNotNull);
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

    await ctrl1.setLiveLanguageFilter('DE');
    expect(ctrl1.liveLanguageFilter, 'DE');

    // Uygulama yeniden başlatıldığında seçilen dil kalıcı olarak yüklenmeli
    final ctrl2 = AppController(vault: vault1);
    await ctrl2.initialize();
    expect(ctrl2.liveLanguageFilter, 'DE');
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
    // Sol barda tüm sekme isimleri seçili olmasa bile sürekli görünür olmalı
    expect(find.text('Keşfet'), findsOneWidget);
    expect(find.text('Canlı TV'), findsOneWidget);
    expect(find.text('Filmler'), findsOneWidget);
    expect(find.text('Diziler'), findsOneWidget);
    expect(find.text('İndirilenler'), findsOneWidget);
  });
}
