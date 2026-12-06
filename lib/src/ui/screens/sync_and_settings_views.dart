import 'package:material_ui/material_ui.dart';

import '../../models/media_models.dart';
import '../../state/app_controller.dart';
import '../theme/aura_theme.dart';
import '../widgets/aura_search_field.dart';
import 'lan_remote_sheet.dart';
import 'stremio_addons_sheet.dart';
import 'trakt_auth_dialog.dart';
import 'webdav_browser_view.dart';

class SyncAndProfilesView extends StatefulWidget {
  final AppController controller;

  const SyncAndProfilesView({super.key, required this.controller});

  @override
  State<SyncAndProfilesView> createState() => _SyncAndProfilesViewState();
}

class _SyncAndProfilesViewState extends State<SyncAndProfilesView> {
  final _lanHostCtrl = TextEditingController();
  final _lanPinCtrl = TextEditingController();

  late final TextEditingController _cloudUrlCtrl;
  late final TextEditingController _cloudKeyCtrl;
  late final TextEditingController _cloudTokenCtrl;
  bool _includeIptvInCloud = false;
  bool _includeIptvInLan = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final cfg = widget.controller.cloudSyncConfig;
    _cloudUrlCtrl = TextEditingController(text: cfg?.endpointUrl ?? '');
    _cloudKeyCtrl = TextEditingController(text: cfg?.syncGroupKey ?? '');
    _cloudTokenCtrl = TextEditingController(text: cfg?.authToken ?? '');
    _includeIptvInCloud = cfg?.includeIptvCredentials ?? false;
  }

  @override
  void dispose() {
    _lanHostCtrl.dispose();
    _lanPinCtrl.dispose();
    _cloudUrlCtrl.dispose();
    _cloudKeyCtrl.dispose();
    _cloudTokenCtrl.dispose();
    super.dispose();
  }

  Future<void> _promptSwitchProfile(UserProfile profile) async {
    String? pin;
    if (profile.hasPin) {
      final pinCtrl = TextEditingController();
      pin = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: AuraColors.bgSurface,
          title: Text('${profile.name} PIN Kilidi'),
          content: AuraTvFormField(
            controller: pinCtrl,
            obscureText: true,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            labelText: 'PIN Kodunu Girin',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('İptal'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(pinCtrl.text),
              child: const Text('Giriş'),
            ),
          ],
        ),
      );
      if (pin == null) return;
    }
    final ok = widget.controller.syncService
        .switchProfile(profile.id, enteredPin: pin);
    if (!mounted) return;
    if (ok) {
      widget.controller.notifyProfileChanged();
      setState(() {});
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('PIN kodu hatalı!')),
      );
    }
  }

  Future<void> _showAddProfileDialog() async {
    final nameCtrl = TextEditingController();
    final pinCtrl = TextEditingController();
    bool restrictAdult = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          backgroundColor: AuraColors.bgSurface,
          title: const Text('Yeni Profil Oluştur'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AuraTvFormField(
                controller: nameCtrl,
                labelText: 'Profil Adı',
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: 10),
              AuraTvFormField(
                controller: pinCtrl,
                obscureText: true,
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.done,
                labelText: 'İsteğe Bağlı PIN Kilidi',
              ),
              const SizedBox(height: 10),
              SwitchListTile(
                value: restrictAdult,
                onChanged: (v) => setDlg(() => restrictAdult = v),
                title: const Text('+18 / Yetişkin Kategorileri Gizle'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('İptal'),
            ),
            FilledButton(
              onPressed: () async {
                if (nameCtrl.text.trim().isEmpty) return;
                await widget.controller.syncService.addProfile(
                  name: nameCtrl.text,
                  avatarColorHex: '#00D2D3',
                  pin: pinCtrl.text,
                  restrictAdult: restrictAdult,
                );
                if (ctx.mounted) Navigator.of(ctx).pop();
                setState(() {});
              },
              child: const Text('Oluştur'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sync = widget.controller.syncService;
    final isCompact = MediaQuery.sizeOf(context).width < 600;
    return ListView(
      padding: EdgeInsets.all(isCompact ? 14 : 24),
      children: [
        Text(
          'Profiller ve Çoklu Cihaz Eşitleme',
          style: TextStyle(
            fontSize: isCompact ? 20 : 24,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          'PC, Android Telefon ve Google TV kutusu arasında kaldığınız yeri, favorilerinizi, Stremio eklentilerinizi ve dilerseniz IPTV hesabınızı üçüncü parti sunuculara vermeden eşitleyin.',
          style: TextStyle(color: AuraColors.textSecondary),
        ),
        const SizedBox(height: 22),

        // 1. Profiller
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text(
                      'Profiller',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: _showAddProfileDialog,
                      icon: const Icon(Icons.person_add_alt_1_rounded),
                      label: const Text('Profil Ekle'),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: sync.profiles.map((p) {
                    final active = p.id == sync.activeProfile.id;
                    return InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => _promptSwitchProfile(p),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: AuraColors.bgElevated,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: active
                                ? AuraColors.accentCyan
                                : Colors.transparent,
                            width: 2,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            CircleAvatar(
                              radius: 16,
                              backgroundColor:
                                  AuraTheme.parseHexColor(p.avatarColorHex),
                              child: Text(
                                p.name.characters.first.toUpperCase(),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              p.name,
                              style:
                                  const TextStyle(fontWeight: FontWeight.w600),
                            ),
                            if (p.hasPin) ...[
                              const SizedBox(width: 6),
                              const Icon(Icons.lock_rounded, size: 15),
                            ],
                          ],
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 18),

        // 2. Ev İçi Wi-Fi (Google TV Hızlı Eşleştirme)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.tv_rounded, color: AuraColors.accentCyan),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Ev İçi Wi-Fi ile Google TV / Telefon Hızlı Eşleştirme',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                const Text(
                  'TV kumandasıyla uzun IPTV adresleri yazmak yerine; bu cihazda geçici eşleştirme başlatın ve Google TV\'de görünen 6 haneli PIN kodunu girin. Yalnızca ev Wi-Fi ağınızda şifreli çalışır.',
                  style: TextStyle(color: AuraColors.textSecondary),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _includeIptvInLan,
                  onChanged: (v) => setState(() => _includeIptvInLan = v),
                  title: const Text('IPTV Hesap Bilgilerini de TV\'ye Aktar'),
                ),
                if (sync.isLanPairingActive)
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AuraColors.bgElevated,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Adres: ${sync.lanPairingAddress}',
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                '6 Haneli PIN: ${sync.lanPairingPin}',
                                style: const TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w800,
                                  color: AuraColors.accentCyan,
                                ),
                              ),
                            ],
                          ),
                        ),
                        OutlinedButton(
                          onPressed: () async {
                            await sync.stopLanPairingHost();
                            setState(() {});
                          },
                          child: const Text('Durdur'),
                        ),
                      ],
                    ),
                  )
                else
                  FilledButton.icon(
                    onPressed: () async {
                      await sync.startLanPairingHost(
                        includeCredentials: _includeIptvInLan,
                      );
                      setState(() {});
                    },
                    icon: const Icon(Icons.wifi_tethering_rounded),
                    label: const Text('Bu Cihazı Eşleştirmeye Aç (PIN Üret)'),
                  ),
                const Divider(height: 28),
                const Text(
                  'Başka Bir Cihazdan Veri Çek (Alıcı Cihaz / Google TV)',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: 240,
                      child: AuraTvFormField(
                        controller: _lanHostCtrl,
                        labelText: 'Cihaz IP:Port (ör. 192.168.1.25:54120)',
                        textInputAction: TextInputAction.next,
                      ),
                    ),
                    SizedBox(
                      width: 150,
                      child: AuraTvFormField(
                        controller: _lanPinCtrl,
                        keyboardType: TextInputType.number,
                        labelText: '6 Haneli PIN',
                        textInputAction: TextInputAction.done,
                      ),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: _busy
                          ? null
                          : () async {
                              setState(() => _busy = true);
                              try {
                                await widget.controller.pullFromLanAndReload(
                                  hostAndPort: _lanHostCtrl.text,
                                  pin: _lanPinCtrl.text,
                                );
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'Eşleştirme tamamlandı! Tüm veriler ve hesap aktarıldı.',
                                      ),
                                    ),
                                  );
                                }
                              } catch (e) {
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text('Hata: $e')),
                                  );
                                }
                              } finally {
                                if (mounted) setState(() => _busy = false);
                              }
                            },
                      icon: const Icon(Icons.sync_rounded),
                      label: const Text('Eşleştir ve Çek'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 18),

        // 3. Kişisel Bulut Eşitleme
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.cloud_sync_rounded, color: AuraColors.accent),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Uçtan Uca Şifreli Kişisel Bulut Eşitleme (İsteğe Bağlı)',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                const Text(
                  'Evin dışındayken de eşitleme yapmak isterseniz kendi ücretsiz Firebase Realtime Database adresinizi girin. Veriler cihazınızdan çıkmadan önce grup parolanızla (HMAC-SHA256) şifrelenir.',
                  style: TextStyle(color: AuraColors.textSecondary),
                ),
                const SizedBox(height: 12),
                AuraTvFormField(
                  controller: _cloudUrlCtrl,
                  labelText:
                      'Kişisel Firebase / REST URL (ör. https://projem-default-rtdb.firebaseio.com)',
                  textInputAction: TextInputAction.next,
                ),
                const SizedBox(height: 10),
                AuraTvFormField(
                  controller: _cloudKeyCtrl,
                  obscureText: true,
                  labelText: 'Gizli Grup Şifreleme Parolanız',
                  textInputAction: TextInputAction.next,
                ),
                const SizedBox(height: 10),
                AuraTvFormField(
                  controller: _cloudTokenCtrl,
                  obscureText: true,
                  labelText: 'İsteğe Bağlı Yetki Anahtarı (Bearer Token)',
                  textInputAction: TextInputAction.done,
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _includeIptvInCloud,
                  onChanged: (v) => setState(() => _includeIptvInCloud = v),
                  title:
                      const Text('IPTV Hesabını da Şifreli Pakete Dahil Et'),
                ),
                Row(
                  children: [
                    FilledButton.icon(
                      onPressed: _busy
                          ? null
                          : () async {
                              setState(() => _busy = true);
                              try {
                                final cfg = CloudSyncConfig(
                                  endpointUrl: _cloudUrlCtrl.text,
                                  syncGroupKey: _cloudKeyCtrl.text,
                                  authToken: _cloudTokenCtrl.text.isEmpty
                                      ? null
                                      : _cloudTokenCtrl.text,
                                  includeIptvCredentials: _includeIptvInCloud,
                                );
                                await widget.controller.saveCloudSync(
                                  cfg.isConfigured ? cfg : null,
                                );
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'Bulut eşitleme kaydedildi ve senkronize edildi.',
                                      ),
                                    ),
                                  );
                                }
                              } catch (e) {
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text('Eşitleme hatası: $e')),
                                  );
                                }
                              } finally {
                                if (mounted) setState(() => _busy = false);
                              }
                            },
                      icon: const Icon(Icons.save_rounded),
                      label: const Text('Kaydet ve Şimdi Eşitle'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class SettingsAndIptvView extends StatefulWidget {
  final AppController controller;

  const SettingsAndIptvView({super.key, required this.controller});

  @override
  State<SettingsAndIptvView> createState() => _SettingsAndIptvViewState();
}

class _SettingsAndIptvViewState extends State<SettingsAndIptvView> {
  final _nameCtrl = TextEditingController(text: 'IPTV Hesabım');
  final _serverCtrl = TextEditingController();
  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _m3uCtrl = TextEditingController();
  final _secondaryM3uCtrl = TextEditingController();
  final _tmdbCtrl = TextEditingController();
  final _openSubCtrl = TextEditingController();
  int _selectedSectionTab = 0; // 0: IPTV & Oynatıcı, 1: Eklentiler & Bulut, 2: Cihazlar & LAN
  bool _saving = false;
  bool _savingSecondary = false;

  @override
  void initState() {
    super.initState();
    final creds = widget.controller.credentials;
    if (creds != null) {
      _nameCtrl.text = creds.name;
      _serverCtrl.text = creds.serverUrl;
      _userCtrl.text = creds.username;
      _passCtrl.text = creds.password;
      _m3uCtrl.text = creds.m3uUrl ?? '';
    }
    _secondaryM3uCtrl.text = widget.controller.secondaryM3uUrl ?? '';
    _loadApiKeys();
  }

  Future<void> _loadApiKeys() async {
    final tmdb = await widget.controller.vault.loadTmdbApiKey();
    final osub = await widget.controller.vault.loadOpenSubtitlesApiKey();
    if (!mounted) return;
    setState(() {
      _tmdbCtrl.text = tmdb ?? '';
      _openSubCtrl.text = osub ?? '';
    });
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _serverCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    _m3uCtrl.dispose();
    _secondaryM3uCtrl.dispose();
    _tmdbCtrl.dispose();
    _openSubCtrl.dispose();
    super.dispose();
  }

  Widget _buildSectionTabsBar(bool isCompact) {
    const tabs = <({IconData icon, String label})>[
      (icon: Icons.live_tv_rounded, label: 'IPTV & Oynatıcı'),
      (icon: Icons.extension_rounded, label: 'Eklentiler & Bulut'),
      (icon: Icons.cast_connected_rounded, label: 'Cihazlar & LAN'),
    ];

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var i = 0; i < tabs.length; i++) ...[
            if (i > 0) const SizedBox(width: 10),
            _SettingsSectionTabButton(
              key: ValueKey('settings_tab_$i'),
              icon: tabs[i].icon,
              label: tabs[i].label,
              selected: _selectedSectionTab == i,
              compact: isCompact,
              onTap: () => setState(() => _selectedSectionTab = i),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _buildIptvAndPlayerSection({
    required XtreamAccountStatus? status,
    required bool isCompact,
  }) {
    return [
      // Güvenlik Şeffaflık Özeti
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AuraColors.success.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: AuraColors.success.withValues(alpha: 0.4),
          ),
        ),
        child: const Row(
          children: [
            Icon(Icons.verified_user_rounded,
                color: AuraColors.success, size: 30),
            SizedBox(width: 14),
            Expanded(
              child: Text(
                ' %100 Güvenli Mimari: Arka plan başlangıç kaydı (CurrentVersion\\Run) YOK • Gizli WebView YOK • Exit-Node / Proxy Tüneli YOK • Kapattığınız anda tamamen kapanır ve şifreleriniz cihazınızda donanım destekli (DPAPI/Keystore) şifreli tutulur.',
                style: TextStyle(fontSize: 13.5, height: 1.4),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 20),

      // Xtream Codes Hesap Kartı
      Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Text(
                    'Xtream Codes veya M3U Bağlantısı',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                  if (status != null)
                    Chip(
                      backgroundColor: status.isActive
                          ? AuraColors.success.withValues(alpha: 0.2)
                          : AuraColors.danger.withValues(alpha: 0.2),
                      label: Text(
                        'Durum: ${status.status} (${status.activeConnections}/${status.maxConnections} aktif)',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              AuraTvFormField(
                controller: _nameCtrl,
                labelText: 'Hesap Başlığı',
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: 10),
              AuraTvFormField(
                controller: _serverCtrl,
                labelText:
                    'Xtream Sunucu Adresi (ör. http://ornekpanel.com:8080)',
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: 10),
              if (isCompact) ...[
                AuraTvFormField(
                  controller: _userCtrl,
                  labelText: 'Kullanıcı Adı',
                  textInputAction: TextInputAction.next,
                ),
                const SizedBox(height: 10),
                AuraTvFormField(
                  controller: _passCtrl,
                  obscureText: true,
                  labelText: 'Şifre',
                  textInputAction: TextInputAction.next,
                ),
              ] else
                Row(
                  children: [
                    Expanded(
                      child: AuraTvFormField(
                        controller: _userCtrl,
                        labelText: 'Kullanıcı Adı',
                        textInputAction: TextInputAction.next,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: AuraTvFormField(
                        controller: _passCtrl,
                        obscureText: true,
                        labelText: 'Şifre',
                        textInputAction: TextInputAction.next,
                      ),
                    ),
                  ],
                ),
              const SizedBox(height: 12),
              AuraTvFormField(
                controller: _m3uCtrl,
                labelText:
                    'Veya Doğrudan M3U / M3U8 Linki (Xtream yerine kullanmak isterseniz)',
                textInputAction: TextInputAction.done,
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 12,
                children: [
                  FilledButton.icon(
                    onPressed: _saving
                        ? null
                        : () async {
                            final creds = XtreamCredentials.smartParse(
                              name: _nameCtrl.text,
                              serverUrl: _serverCtrl.text,
                              username: _userCtrl.text,
                              password: _passCtrl.text,
                              m3uUrl: _m3uCtrl.text,
                            );
                            _serverCtrl.text = creds.serverUrl;
                            _userCtrl.text = creds.username;
                            _passCtrl.text = creds.password;
                            _m3uCtrl.text = creds.m3uUrl ?? '';
                            if (!creds.isValid) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'Lütfen Xtream bilgilerini veya geçerli bir M3U adresini girin.',
                                  ),
                                ),
                              );
                              return;
                            }
                            setState(() => _saving = true);
                            try {
                              await widget.controller
                                  .saveAndConnectXtream(creds);
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                      'IPTV bağlantısı doğrulandı ve katalog yüklendi!',
                                    ),
                                  ),
                                );
                              }
                            } catch (e) {
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('$e')),
                                );
                              }
                            } finally {
                              if (mounted) setState(() => _saving = false);
                            }
                          },
                    icon: _saving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.link_rounded),
                    label: Text(_saving ? 'Bağlanıyor...' : 'Doğrula ve Bağlan'),
                  ),
                  if (widget.controller.hasIptvAccount)
                    OutlinedButton.icon(
                      onPressed: () async {
                        await widget.controller.disconnectXtream();
                        setState(() {});
                      },
                      icon: const Icon(Icons.delete_outline_rounded),
                      label: const Text('Hesabı Kaldır'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 18),

      // Çoklu Ekran (Google TV + Telefon Aynı Anda İzleme), Kumanda Modu, Düşük Donanım & Yedek Hat Kartı
      Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(
                    Icons.cast_connected_rounded,
                    color: AuraColors.accentCyan,
                  ),
                  SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Çoklu Ekran (Google TV + Telefon Aynı Anda İzleme)',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              const Text(
                'Google TV / Kumanda Modu (D-Pad Arayüzü)',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                'Durum: ${widget.controller.isTvMode ? 'TV Modu Aktif (Diyalog tabanlı arama + 2.5px kumanda odağı)' : 'Standart Masaüstü / Dokunmatik Mod'}${widget.controller.isDetectedAndroidTv ? ' • Android TV donanımı algılandı' : ''}',
                style: const TextStyle(
                  fontSize: 12.5,
                  color: AuraColors.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: TvNavigationMode.values.map((mode) {
                  final selected = widget.controller.tvNavigationMode == mode;
                  return ChoiceChip(
                    label: Text(mode.label),
                    selected: selected,
                    onSelected: (_) async {
                      await widget.controller.setTvNavigationMode(mode);
                      if (mounted) setState(() {});
                    },
                  );
                }).toList(),
              ),
              const Divider(height: 18),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: widget.controller.lowResourceMode,
                onChanged: (val) async {
                  await widget.controller.setLowResourceMode(val);
                  if (mounted) setState(() {});
                },
                title: const Text(
                  'Düşük Donanım / Maksimum Hız Modu (Yavaş Android Box & Telefonlar İçin)',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: const Text(
                  'RAM/GPU tüketen gölge efektlerini kapatır, afişleri küçülterek belleğe alır ve yerel önbellekle anında açılış + hızlı kanal geçişi sağlar.',
                ),
              ),
              const Divider(height: 18),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: widget.controller.lanRelay.relayEnabledPref,
                onChanged: (val) async {
                  await widget.controller.setLanRelayEnabled(val);
                  if (mounted) setState(() {});
                },
                title: const Text(
                  'Ev İçi Ortak Yayın Rölesi (Aynı Yayını Tek Hatla Çoklu Cihazda İzle)',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Açık olduğunda Google TV / PC sunucudan tek 1 bağlantı çeker ve aynı Wi-Fi ağındaki telefonunuza yayını kesintisiz paylaştırır.',
                ),
              ),
              const Divider(height: 22),
              const Text(
                'Farklı Bir Kanalı Aynı Anda İzlemek İçin 2. / Yedek M3U Listesi',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              const Text(
                'Ana IPTV paketiniz tek bağlantılıysa (1/1), Google TV açıkken telefondan TV\'yi kesmeden farklı kanal izlemek için buraya ikinci bir M3U linki ekleyebilir veya ücretsiz açık ulusal kanalları yükleyebilirsiniz.',
                style: TextStyle(
                  fontSize: 13,
                  color: AuraColors.textSecondary,
                ),
              ),
              const SizedBox(height: 12),
              AuraTvFormField(
                controller: _secondaryM3uCtrl,
                labelText:
                    'Yedek M3U Linki (Ana aboneliğinizden bağımsız çalışır)',
                textInputAction: TextInputAction.done,
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: _savingSecondary
                        ? null
                        : () async {
                            setState(() => _savingSecondary = true);
                            try {
                              await widget.controller.saveSecondaryM3u(
                                _secondaryM3uCtrl.text,
                              );
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                      'Yedek kanal listesi kaydedildi (Canlı TV > Yedek / Açık Kanallar klasörü).',
                                    ),
                                  ),
                                );
                              }
                            } finally {
                              if (mounted) {
                                setState(() => _savingSecondary = false);
                              }
                            }
                          },
                    icon: const Icon(Icons.save_rounded, size: 18),
                    label: Text(
                      _savingSecondary
                          ? 'Yükleniyor...'
                          : 'Yedek Listeyi Kaydet',
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: _savingSecondary
                        ? null
                        : () async {
                            _secondaryM3uCtrl.text =
                                AppController.kPublicTurkishFtaM3uUrl;
                            setState(() => _savingSecondary = true);
                            try {
                              await widget.controller.saveSecondaryM3u(
                                AppController.kPublicTurkishFtaM3uUrl,
                              );
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                      'Açık Türkiye kanalları yedek klasör olarak eklendi!',
                                    ),
                                  ),
                                );
                              }
                            } finally {
                              if (mounted) {
                                setState(() => _savingSecondary = false);
                              }
                            }
                          },
                    icon: const Icon(Icons.public_rounded, size: 18),
                    label: const Text(
                      'Açık Ulusal Kanalları (FTA) Yedek Olarak Yükle',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ];
  }

  List<Widget> _buildAddonsAndCloudSection() {
    return [
      StremioAddonsSettingsCard(controller: widget.controller),
      const SizedBox(height: 18),
      WebDavSettingsSection(controller: widget.controller),
      const SizedBox(height: 18),
      // İsteğe Bağlı TMDB & OpenSubtitles Anahtarları
      Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Zengin Afiş (TMDB) ve Çevrimiçi Altyazı (OpenSubtitles) Anahtarları',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              const Text(
                'İsteğe bağlıdır. Kendi ücretsiz API anahtarlarınızı girdiğinizde Türkçe özetler, yüksek çözünürlüklü afişler ve oynatıcı içi altyazı indirme etkinleşir.',
                style: TextStyle(color: AuraColors.textSecondary),
              ),
              const SizedBox(height: 12),
              AuraTvFormField(
                controller: _tmdbCtrl,
                obscureText: true,
                labelText: 'TMDB API Key (v3)',
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: 10),
              AuraTvFormField(
                controller: _openSubCtrl,
                obscureText: true,
                labelText: 'OpenSubtitles.com REST API Key',
                textInputAction: TextInputAction.done,
              ),
              const SizedBox(height: 14),
              FilledButton.tonalIcon(
                onPressed: () async {
                  await widget.controller.vault.saveTmdbApiKey(_tmdbCtrl.text);
                  await widget.controller.vault
                      .saveOpenSubtitlesApiKey(_openSubCtrl.text);
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content:
                            Text('API anahtarları şifreli kasaya kaydedildi.'),
                      ),
                    );
                  }
                },
                icon: const Icon(Icons.key_rounded),
                label: const Text('Anahtarları Kaydet'),
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 18),
      TraktSettingsCard(controller: widget.controller),
    ];
  }

  List<Widget> _buildDevicesAndLanSection() {
    return [
      LanRemoteSettingsCard(controller: widget.controller),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final status = widget.controller.accountStatus;
    final isCompact = MediaQuery.sizeOf(context).width < 600;

    final sectionChildren = switch (_selectedSectionTab) {
      1 => _buildAddonsAndCloudSection(),
      2 => _buildDevicesAndLanSection(),
      _ => _buildIptvAndPlayerSection(status: status, isCompact: isCompact),
    };

    return ListView(
      scrollCacheExtent: const ScrollCacheExtent.pixels(900),
      padding: EdgeInsets.all(isCompact ? 14 : 24),
      children: [
        Text(
          'Xtream Codes / M3U ve Güvenlik Ayarları',
          style: TextStyle(
            fontSize: isCompact ? 20 : 24,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 12),
        _buildSectionTabsBar(isCompact),
        const SizedBox(height: 18),
        ...sectionChildren,
      ],
    );
  }
}

class _SettingsSectionTabButton extends StatefulWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final bool compact;
  final VoidCallback onTap;

  const _SettingsSectionTabButton({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.compact,
    required this.onTap,
  });

  @override
  State<_SettingsSectionTabButton> createState() =>
      _SettingsSectionTabButtonState();
}

class _SettingsSectionTabButtonState extends State<_SettingsSectionTabButton> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final active = widget.selected;
    final highlighted = _focused || _hovered;
    return FocusableActionDetector(
      onShowFocusHighlight: (v) {
        setState(() => _focused = v);
        if (v) {
          Scrollable.ensureVisible(
            context,
            alignment: 0.4,
            duration: const Duration(milliseconds: 120),
          );
        }
      },
      onShowHoverHighlight: (v) => setState(() => _hovered = v),
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onTap();
            return null;
          },
        ),
      },
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: EdgeInsets.symmetric(
            horizontal: widget.compact ? 12 : 16,
            vertical: widget.compact ? 9 : 11,
          ),
          decoration: BoxDecoration(
            color: active
                ? AuraColors.accent.withValues(alpha: 0.24)
                : (highlighted
                    ? AuraColors.bgElevated
                    : AuraColors.bgSurface),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: _focused
                  ? AuraColors.accentCyan
                  : (active
                      ? AuraColors.accentCyan.withValues(alpha: 0.72)
                      : Colors.white.withValues(alpha: 0.12)),
              width: _focused ? 2.5 : (active ? 1.6 : 1.0),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                widget.icon,
                size: widget.compact ? 17 : 19,
                color: active
                    ? AuraColors.accentCyan
                    : (highlighted ? Colors.white : AuraColors.textSecondary),
              ),
              const SizedBox(width: 8),
              Text(
                widget.label,
                style: TextStyle(
                  fontSize: widget.compact ? 13 : 14,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                  color: active ? Colors.white : AuraColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Ayarlar ve İndirilenler ekranlarında paylaşılan D-Pad/dokunmatik/fare uyumlu
/// disk kotası, kullanılan alan çubuğu ve "İzle & Sil" yönetim kartı.
class DownloadStorageQuotaCard extends StatelessWidget {
  final AppController controller;
  final bool compact;

  const DownloadStorageQuotaCard({
    super.key,
    required this.controller,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller.downloads,
      builder: (context, _) {
        final dlMgr = controller.downloads;
        final policy = dlMgr.policy;
        final used = dlMgr.usedBytes;
        final maxBytes = policy.maxQuotaBytes;
        final usedLabel = used > 0
            ? DownloadQualityOption.formatByteSize(used)
            : '0 MB';
        final limitLabel =
            DownloadStoragePolicy.formatQuotaLabel(policy.maxQuotaMb);
        final ratio = (maxBytes != null && maxBytes > 0)
            ? (used / maxBytes).clamp(0.0, 1.0)
            : 0.0;

        Future<void> runCleanNow() async {
          final removed = await controller.cleanupWatchedDownloadsNow();
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  removed > 0
                      ? '$removed izlenmiş indirme diskten temizlendi.'
                      : 'Temizlenecek izlenmiş indirme bulunamadı.',
                ),
              ),
            );
          }
        }

        return Card(
          margin: compact ? const EdgeInsets.only(top: 10) : EdgeInsets.zero,
          child: Padding(
            padding: EdgeInsets.all(compact ? 12 : 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.sd_storage_rounded,
                          color: AuraColors.accentCyan,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            compact
                                ? 'Depolama Kotası: $usedLabel / $limitLabel'
                                : 'Depolama Kotası ve İzle & Sil',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: compact ? 14 : 17.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (!compact)
                      Chip(label: Text('$usedLabel / $limitLabel')),
                  ],
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(
                    value: maxBytes != null ? ratio : 0.0,
                    minHeight: 7,
                    backgroundColor: Colors.white12,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      ratio >= 0.88 ? AuraColors.warning : AuraColors.accentCyan,
                    ),
                  ),
                ),
                if (!compact) ...[
                  const SizedBox(height: 12),
                  const Text(
                    'Maksimum Çevrimdışı İndirme Kotası',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: DownloadStoragePolicy.presetQuotasMb.map((mb) {
                      return ChoiceChip(
                        label: Text(DownloadStoragePolicy.formatQuotaLabel(mb)),
                        selected: policy.maxQuotaMb == mb,
                        onSelected: (_) => dlMgr.updatePolicy(
                          policy.copyWith(maxQuotaMb: mb),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 6),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    value: policy.autoDeleteWatched,
                    onChanged: (v) => dlMgr.updatePolicy(
                      policy.copyWith(autoDeleteWatched: v),
                    ),
                    title: const Text(
                      'İzlenince Otomatik Sil (İzle & Sil)',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      'Video %${(policy.watchedDeleteThreshold * 100).round()} izlendiğinde işaretlenir; oynatıcı kapandıktan sonra dosya kilidi olmadan güvenle silinir.',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AuraColors.textSecondary,
                      ),
                    ),
                  ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    value: policy.autoEvictOldestWhenFull,
                    onChanged: (v) => dlMgr.updatePolicy(
                      policy.copyWith(autoEvictOldestWhenFull: v),
                    ),
                    title: const Text(
                      'Dolunca En Eski İzleneni Temizle',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: const Text(
                      'Yeni indirme kotayı aşacaksa en eski izlenmiş görev (HLS klasörü ve yan altyazılarıyla) otomatik silinerek yer açılır.',
                      style: TextStyle(
                        fontSize: 12,
                        color: AuraColors.textSecondary,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    OutlinedButton.icon(
                      onPressed: runCleanNow,
                      icon: const Icon(Icons.cleaning_services_rounded,
                          size: 17),
                      label: const Text('İzlenen İndirmeleri Şimdi Temizle'),
                    ),
                    if (compact) ...[
                      FilterChip(
                        visualDensity: VisualDensity.compact,
                        label: const Text('İzle & Sil'),
                        selected: policy.autoDeleteWatched,
                        onSelected: (v) => dlMgr.updatePolicy(
                          policy.copyWith(autoDeleteWatched: v),
                        ),
                      ),
                      ...DownloadStoragePolicy.presetQuotasMb.map((mb) {
                        return ChoiceChip(
                          visualDensity: VisualDensity.compact,
                          label:
                              Text(DownloadStoragePolicy.formatQuotaLabel(mb)),
                          selected: policy.maxQuotaMb == mb,
                          onSelected: (_) => dlMgr.updatePolicy(
                            policy.copyWith(maxQuotaMb: mb),
                          ),
                        );
                      }),
                    ],
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
