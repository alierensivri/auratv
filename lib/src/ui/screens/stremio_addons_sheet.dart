import 'package:material_ui/material_ui.dart';

import '../../models/media_models.dart';
import '../../services/stremio_addon_client.dart';
import '../../state/app_controller.dart';
import '../theme/aura_theme.dart';
import '../widgets/aura_search_field.dart';

/// Ayarlar ekranı içine gömülen kompakt "Stremio Eklentileri" yönetim kartı.
class StremioAddonsSettingsCard extends StatelessWidget {
  final AppController controller;

  const StremioAddonsSettingsCard({
    super.key,
    required this.controller,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final addons = controller.stremioAddons;
        final activeCount = addons.where((a) => a.enabled).length;

        return Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.extension_rounded,
                      color: AuraColors.accentCyan,
                    ),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'Stremio Eklentileri (HTTP VOD Kaynakları)',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Chip(
                      label: Text(
                        controller.torrServerConfig.enabled
                            ? '$activeCount / ${addons.length} Aktif • TorrServer'
                            : '$activeCount / ${addons.length} Aktif',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                const Text(
                  'Stremio manifest.json eklentilerini ekleyerek Film ve Dizi sekmelerinde yerel disk gerektirmeden katalogları gezebilirsiniz. Eşleşen içerikler mevcut IPTV VOD aboneliğinizden tek tıkla açılır; dilerseniz ücretsiz TorrServer RAM köprüsünü etkinleştirebilirsiniz.',
                  style: TextStyle(
                    fontSize: 13,
                    color: AuraColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                if (addons.isNotEmpty) ...[
                  for (final addon in addons)
                    _StremioAddonRow(
                      addon: addon,
                      controller: controller,
                    ),
                  const SizedBox(height: 8),
                ],
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: () => showStremioAddonsSheet(
                        context: context,
                        controller: controller,
                      ),
                      icon: const Icon(Icons.add_circle_outline_rounded,
                          size: 18),
                      label: const Text('Stremio Eklentilerini Yönet / Ekle'),
                    ),
                    if (activeCount > 0)
                      OutlinedButton.icon(
                        onPressed: controller.isLoadingStremio
                            ? null
                            : controller.refreshStremioCatalogs,
                        icon: controller.isLoadingStremio
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.refresh_rounded, size: 18),
                        label: const Text('Katalogları Yenile'),
                      ),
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

class _StremioAddonRow extends StatelessWidget {
  final StremioAddonConfig addon;
  final AppController controller;

  const _StremioAddonRow({
    required this.addon,
    required this.controller,
  });

  @override
  Widget build(BuildContext context) {
    final badges = <String>[
      if (addon.supportedTypes.isNotEmpty) addon.supportedTypes.join(', '),
      if (addon.supportedResources.isNotEmpty)
        addon.supportedResources.join(' • '),
    ].join(' | ');

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AuraColors.bgElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: addon.enabled
              ? AuraColors.accentCyan.withValues(alpha: 0.35)
              : Colors.white10,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  addon.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                  ),
                ),
                if (badges.isNotEmpty)
                  Text(
                    badges,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AuraColors.textSecondary,
                    ),
                  ),
              ],
            ),
          ),
          Switch.adaptive(
            value: addon.enabled,
            onChanged: (v) => controller.toggleStremioAddon(addon.id, v),
          ),
          IconButton(
            tooltip: 'Eklentiyi Sil',
            onPressed: () => controller.removeStremioAddon(addon.id),
            icon: const Icon(
              Icons.delete_outline_rounded,
              color: AuraColors.danger,
            ),
          ),
        ],
      ),
    );
  }
}

/// D-Pad, dokunmatik ve masaüstü uyumlu Stremio Eklentileri yönetim sayfası / alt menüsü.
Future<void> showStremioAddonsSheet({
  required BuildContext context,
  required AppController controller,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    backgroundColor: AuraColors.bgSurface,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) => _StremioAddonsSheetBody(controller: controller),
  );
}

class _StremioAddonsSheetBody extends StatefulWidget {
  final AppController controller;

  const _StremioAddonsSheetBody({required this.controller});

  @override
  State<_StremioAddonsSheetBody> createState() =>
      _StremioAddonsSheetBodyState();
}

class _StremioAddonsSheetBodyState extends State<_StremioAddonsSheetBody> {
  final _urlCtrl = TextEditingController();
  final _torrUrlCtrl = TextEditingController();
  final _torrUserCtrl = TextEditingController();
  final _torrPassCtrl = TextEditingController();
  bool _torrEnabled = false;
  bool _torrTesting = false;
  bool _torrSaving = false;
  String? _torrStatusMsg;
  bool _torrStatusOk = false;

  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final cfg = widget.controller.torrServerConfig;
    _torrEnabled = cfg.enabled;
    _torrUrlCtrl.text = cfg.baseUrl;
    _torrUserCtrl.text = cfg.username;
    widget.controller.loadTorrServerPassword().then((pass) {
      if (mounted && pass != null) {
        _torrPassCtrl.text = pass;
      }
    });
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _torrUrlCtrl.dispose();
    _torrUserCtrl.dispose();
    _torrPassCtrl.dispose();
    super.dispose();
  }

  TorrServerConfig _buildTorrDraft() {
    return TorrServerConfig(
      enabled: _torrEnabled,
      baseUrl: _torrUrlCtrl.text.trim().isEmpty
          ? TorrServerConfig.defaultBaseUrl
          : _torrUrlCtrl.text.trim(),
      username: _torrUserCtrl.text.trim(),
    );
  }

  Future<void> _testTorrServer() async {
    setState(() {
      _torrTesting = true;
      _torrStatusMsg = null;
    });
    try {
      final version = await widget.controller.testTorrServerConnection(
        config: _buildTorrDraft(),
        password: _torrPassCtrl.text,
      );
      if (!mounted) return;
      setState(() {
        _torrTesting = false;
        _torrStatusOk = true;
        _torrStatusMsg = 'Bağlantı başarılı! Sunucu sürümü: $version';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _torrTesting = false;
        _torrStatusOk = false;
        _torrStatusMsg = 'TorrServer bağlantısı başarısız: $e';
      });
    }
  }

  Future<void> _saveTorrServer() async {
    setState(() {
      _torrSaving = true;
      _torrStatusMsg = null;
    });
    try {
      await widget.controller.saveTorrServerConfig(
        _buildTorrDraft(),
        password: _torrPassCtrl.text,
      );
      if (!mounted) return;
      setState(() {
        _torrSaving = false;
        _torrStatusOk = true;
        _torrStatusMsg = _torrEnabled
            ? 'TorrServer RAM köprüsü kaydedildi ve etkinleştirildi.'
            : 'TorrServer RAM köprüsü ayarları kaydedildi (pasif).';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _torrSaving = false;
        _torrStatusOk = false;
        _torrStatusMsg = 'Kaydetme hatası: $e';
      });
    }
  }

  Future<void> _addAddon() async {
    final cleanedUrl = StremioAddonClient.sanitizeManifestInput(_urlCtrl.text);
    if (cleanedUrl != _urlCtrl.text.trim()) {
      _urlCtrl.text = cleanedUrl;
    }
    if (cleanedUrl.isEmpty) {
      setState(() => _error = 'Lütfen geçerli bir manifest.json URL\'si girin.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });

    // 1. Aşama: Yalnızca manifest.json ağ doğrulaması
    final StremioAddonConfig validated;
    try {
      validated = await widget.controller.validateStremioManifest(cleanedUrl);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Manifest doğrulanamadı: $e';
        });
      }
      return;
    }

    // 2. Aşama: Doğrulanan eklentiyi yerel diske kaydetme (hata mesajı manifestten ayrıdır)
    try {
      await widget.controller.saveValidatedStremioAddon(validated);
      if (!mounted) return;
      _urlCtrl.clear();
      setState(() => _busy = false);
      final memNote = widget.controller.vault.isUsingMemoryFallback
          ? ' (Web/geçici bellek modunda)'
          : '';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '"${validated.name}" eklentisi eklendi (${validated.catalogs.length} katalog)$memNote.',
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error =
              'Manifest doğrulandı ("${validated.name}"), ancak yerel kayıt başarısız oldu: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final addons = widget.controller.stremioAddons;
        return SafeArea(
          child: FocusTraversalGroup(
            child: Padding(
              padding: EdgeInsets.fromLTRB(20, 16, 20, 20 + bottomInset),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.82,
                ),
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          const Icon(
                            Icons.extension_rounded,
                            color: AuraColors.accentCyan,
                          ),
                          const SizedBox(width: 10),
                          const Expanded(
                            child: Text(
                              'Stremio Eklentileri',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Kapat',
                            onPressed: () => Navigator.of(context).pop(),
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'Eklenti manifest.json URL\'sini yapıştırın. Cinemeta katalog öğeleri mevcut IPTV VOD aboneliğinizle otomatik eşleşir; doğrudan HTTP veya opsiyonel TorrServer RAM köprüsü ile 0 GB disk kullanarak oynatılabilir.',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: AuraColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 12),
                      DpadTextFieldEscape(
                        child: TextField(
                          controller: _urlCtrl,
                          decoration: InputDecoration(
                            labelText: 'Stremio manifest.json URL',
                            hintText: 'https://ornek-eklenti.com/manifest.json',
                            errorText: _error,
                          ),
                          onSubmitted: (_) => _busy ? null : _addAddon(),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            onPressed: _busy ? null : _addAddon,
                            icon: _busy
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.verified_rounded, size: 18),
                            label: Text(
                              _busy
                                  ? 'Doğrulanıyor...'
                                  : 'Manifest Doğrula ve Ekle',
                            ),
                          ),
                          if (addons.isNotEmpty)
                            OutlinedButton.icon(
                              onPressed: widget.controller.isLoadingStremio
                                  ? null
                                  : widget.controller.refreshStremioCatalogs,
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: const Text('Tüm Katalogları Yenile'),
                            ),
                        ],
                      ),
                      const Divider(height: 24),
                      if (addons.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 14),
                          child: Text(
                            'Henüz eklenmiş bir Stremio eklentisi yok.',
                            style: TextStyle(color: AuraColors.textSecondary),
                          ),
                        )
                      else
                        for (final addon in addons)
                          _StremioAddonRow(
                            addon: addon,
                            controller: widget.controller,
                          ),
                      const Divider(height: 28),
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: AuraColors.bgElevated,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: _torrEnabled
                                ? AuraColors.accentCyan.withValues(alpha: 0.55)
                                : Colors.white12,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const Icon(
                                  Icons.memory_rounded,
                                  color: AuraColors.accentCyan,
                                  size: 20,
                                ),
                                const SizedBox(width: 8),
                                const Expanded(
                                  child: Text(
                                    'TorrServer RAM Akış Köprüsü (Ücretsiz / 0 GB Disk)',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            const Text(
                              'Yerel ağda veya bu cihazda çalışan TorrServer üzerinden Stremio infoHash kayıtlarını diske yazmadan RAM tamponuyla doğrudan HTTP akışı olarak oynatır.',
                              style: TextStyle(
                                fontSize: 12,
                                color: AuraColors.textSecondary,
                              ),
                            ),
                            SwitchListTile.adaptive(
                              contentPadding: EdgeInsets.zero,
                              title: const Text(
                                'TorrServer RAM Köprüsü Aktif',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              value: _torrEnabled,
                              onChanged: (v) async {
                                setState(() => _torrEnabled = v);
                                await _saveTorrServer();
                              },
                            ),
                            DpadTextFieldEscape(
                              child: TextField(
                                controller: _torrUrlCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'TorrServer Sunucu URL',
                                  hintText: TorrServerConfig.defaultBaseUrl,
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: DpadTextFieldEscape(
                                    child: TextField(
                                      controller: _torrUserCtrl,
                                      decoration: const InputDecoration(
                                        labelText: 'Kullanıcı Adı (Opsiyonel)',
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: DpadTextFieldEscape(
                                    child: TextField(
                                      controller: _torrPassCtrl,
                                      obscureText: true,
                                      decoration: const InputDecoration(
                                        labelText: 'Şifre (Opsiyonel)',
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            if (_torrStatusMsg != null) ...[
                              const SizedBox(height: 8),
                              Text(
                                _torrStatusMsg!,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: _torrStatusOk
                                      ? AuraColors.success
                                      : AuraColors.danger,
                                ),
                              ),
                            ],
                            const SizedBox(height: 10),
                            Wrap(
                              spacing: 10,
                              runSpacing: 8,
                              children: [
                                OutlinedButton.icon(
                                  onPressed: (_torrTesting || _torrSaving)
                                      ? null
                                      : _testTorrServer,
                                  icon: _torrTesting
                                      ? const SizedBox(
                                          width: 15,
                                          height: 15,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Icon(
                                          Icons.network_check_rounded,
                                          size: 18,
                                        ),
                                  label: Text(
                                    _torrTesting
                                        ? 'Test Ediliyor...'
                                        : 'Bağlantıyı Test Et',
                                  ),
                                ),
                                FilledButton.tonalIcon(
                                  onPressed: (_torrTesting || _torrSaving)
                                      ? null
                                      : _saveTorrServer,
                                  icon: const Icon(Icons.save_rounded, size: 18),
                                  label: Text(
                                    _torrSaving
                                        ? 'Kaydediliyor...'
                                        : 'Köprüyü Kaydet',
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
