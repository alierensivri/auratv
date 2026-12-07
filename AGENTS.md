# AuraTV Proje Kuralları
- package:flutter/material.dart KESİNLİKLE kullanma.
- Yeni pub veya Gradle paketi EKLEME (flutter analyze --no-pub ve flutter test --no-pub uyumlu kal).
- Android sabit imza (signingConfigs.release, auratv-release.jks, CI keystore secret adımları) yapısına dokunma; .jks veya key.properties dosyasını git'e ekleme.
- İstenmedikçe pubspec.yaml, .github/workflows/build_all_platforms.yml dosyalarını değiştirme ve git push yapma.
- Yerel ortamda Android SDK yoktur; Kotlin dosyalarını (MainActivity.kt, AuraExoPlayerBridge.kt) mevcut Media3/OkHttp API'leriyle tam uyumlu yaz.

## Dosya Haritası
- MainActivity.kt: auratv/wakelock (FLAG_KEEP_SCREEN_ON).
- AuraExoPlayerBridge.kt & android_exo_player.dart: Media3 ExoPlayer, adaptif canlı tampon, live edge catch-up, IPv4 DNS ve connection pool.
- playback_watchdog.dart: Sessiz yeniden bağlanma ve HEVC/FHD öncelikli auto-failover.
- aura_player_screen.dart: Oynatıcı HUD, VodHoldScrubController, AuraPrecisionSeekBar, tekil geri tuşu.
- lib/src/services/stremio_addon_hub_service.dart & stremio_addon_client.dart: Stremio eklenti merkezi (Cinemeta, OpenSubtitles v3, özel manifest).
- lib/src/services/unified_vod_source_service.dart & lib/src/ui/screens/unified_source_picker_sheet.dart: Akıllı IPTV kopya birleştirme ve birleşik kaynak seçici.
- lib/src/services/metadata_subtitle_service.dart: Meta ve dış altyazı servisi.
- lib/src/ui/screens/home_shell.dart & sync_and_settings_views.dart: Google TV kenar menü, ayarlar ve eşitleme.
