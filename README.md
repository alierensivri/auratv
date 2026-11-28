# AuraTV — Güvenli, Sıfır Telemetrili Çoklu Cihaz Medya Merkezi

**AuraTV**, **Windows PC**, **Android Telefon** ve **Google TV (Android TV Box)** için tek kod tabanıyla (`Flutter 3.50 + media_kit / libmpv`) geliştirilmiş, **%100 şeffaf ve arka kapısız** kişisel medya merkezidir.

## Güvenlik Garantileri
- **Exit-Node / Proxy / Tünel Yok:** Arka planda hiçbir WebSocket, TCP tüneli veya vekil sunucu çalıştırmaz.
- **Gizli Tarayıcı (`WebView`) Yok:** Tüm akışlar doğrudan yerel `libmpv` video motorunda oynatılır.
- **Başlangıç Kaydı (`CurrentVersion\Run`) Yok:** Bilgisayar açılışında gizlice başlamaz; pencereyi kapattığınız anda süreç tamamen sonlanır.
- **Donanım Destekli Şifreli Kasa:** Xtream Codes parolanız ve isteğe bağlı API anahtarlarınız Windows'ta **DPAPI**, Android/Google TV'de **Keystore** ile cihazınızda şifrelenir.

## Özellikler
1. **Tam Xtream Codes & M3U Desteği:** Canlı TV (EPG yayın akışlı), Filmler (VOD) ve Diziler (sezon/bölüm seçicili).
2. **Çevrimdışı İndirme Yöneticisi:** VOD filmleri, dizi bölümlerini ve yasal açık arşiv (`archive.org`) içeriklerini arka planda cihaza indirip internetsiz izleme.
3. **Gelişmiş MPV Oynatıcı:** Dublaj/orijinal ses izi değiştirme, gömülü ve harici (`.srt`/`.vtt`) altyazı seçimi, `OpenSubtitles` çevrimiçi altyazı arama, `-5.0s`..`+5.0s` canlı altyazı senkron kaydırma ve `0.5x`..`2.0x` hız ayarı.
4. **Google TV Kumandası (D-Pad) & Çoklu Cihaz Eşitleme:**
   - **Ev İçi Wi-Fi 6 Haneli PIN Eşleştirme:** PC veya telefonda girdiğiniz IPTV hesabını, izleme geçmişini ve favorileri tek tuşla ev Wi-Fi ağı üzerinden Google TV kutusuna şifreli aktarma.
   - **Kişisel Bulut Eşitleme:** Kendi Firebase Realtime DB / REST adresinizle uçtan uca `HMAC-SHA256` şifreli *"Kaldığın Yerden Devam Et"* senkronizasyonu.
   - **Profiller & PIN Kilidi:** Salted SHA-256 PIN korumalı profiller ve `+18` kategori gizleme filtresi.

## Derleme Komutları

### Kod Analizi ve Testler
```powershell
flutter analyze
flutter test
```

### Windows `.exe` ve Android / Google TV `.apk` Üretimi
- **Bulutta Otomatik Derleme (Önerilen — Disk Alanı Harcamaz):** Projeyi özel (private) bir GitHub deposuna yüklediğinizde `.github/workflows/build_all_platforms.yml` iş akışı hem **Windows x64 `.exe`** paketini hem de **Android Telefon + Google TV `.apk`** dosyasını otomatik derler.
- **Yerel Derleme:**
  - Windows için Visual Studio C++ Masaüstü iş yükü kuruluysa: `flutter build windows --release`
  - Android & Google TV için Android SDK kuruluysa: `flutter build apk --release`
