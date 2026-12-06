import 'package:material_ui/material_ui.dart';

import '../../models/media_models.dart';
import '../../services/stremio_addon_client.dart';
import '../../services/stremio_addon_hub_service.dart';
import '../../state/app_controller.dart';
import '../theme/aura_theme.dart';
import '../widgets/aura_search_field.dart';

/// Ayarlar → "Eklentiler & Bulut" sekmesindeki tam özellikli Stremio Protokolü Eklenti Merkezi (Addon Hub).
class StremioAddonsSettingsCard extends StatefulWidget {
  final AppController controller;

  const StremioAddonsSettingsCard({
    super.key,
    required this.controller,
  });

  @override
  State<StremioAddonsSettingsCard> createState() =>
      _StremioAddonsSettingsCardState();
}

class _StremioAddonsSettingsCardState extends State<StremioAddonsSettingsCard> {
  final _manifestUrlCtrl = TextEditingController();
  bool _addingCustom = false;
  String? _customError;

  @override
  void dispose() {
    _manifestUrlCtrl.dispose();
    super.dispose();
  }

  Future<void> _validateAndAddCustom() async {
    final cleanedUrl =
        StremioAddonClient.sanitizeManifestInput(_manifestUrlCtrl.text);
    if (cleanedUrl != _manifestUrlCtrl.text.trim()) {
      _manifestUrlCtrl.text = cleanedUrl;
    }
    if (cleanedUrl.isEmpty) {
      setState(
        () => _customError =
            'Lütfen geçerli bir https:// veya stremio:// manifest.json adresi girin.',
      );
      return;
    }
    setState(() {
      _addingCustom = true;
      _customError = null;
    });

    try {
      final validated =
          await widget.controller.validateStremioManifest(cleanedUrl);
      await widget.controller.saveValidatedStremioAddon(validated);
      if (!mounted) return;
      _manifestUrlCtrl.clear();
      final caps = StremioAddonHubService.extractCapabilityBadges(validated);
      setState(() => _addingCustom = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '"${validated.name}"${validated.version != null ? ' (v${validated.version})' : ''} eklendi${caps.isNotEmpty ? ' • ${caps.join(', ')}' : ''}.',
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _addingCustom = false;
          _customError = 'Manifest doğrulanamadı: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    return ListenableBuilder(
      listenable: ctrl,
      builder: (context, _) {
        final addons = ctrl.stremioAddons;
        final activeCount = addons.where((a) => a.enabled).length;

        return Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.extension_rounded,
                          color: AuraColors.accentCyan,
                        ),
                        SizedBox(width: 10),
                        Flexible(
                          child: Text(
                            'Stremio Eklenti Merkezi (Addon Hub)',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ),
                    Chip(
                      label: Text(
                        ctrl.torrServerConfig.enabled
                            ? '$activeCount / ${addons.length} Aktif • TorrServer'
                            : '$activeCount / ${addons.length} Aktif',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                const Text(
                  'Resmi katalog/altyazı eklentilerini tek tıkla açabilir veya özel manifest.json (https:// ya da stremio://) ekleyebilirsiniz; LAN ve Bulut eşitlemesiyle taşınır.',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: AuraColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 10),

                // 1) Hazır Resmi Eklenti Kartları (Tek Tıkla Aç / Kapat)
                const Text(
                  'Hazır Resmi Eklenti Kartları (Tek Tıkla Aç / Kapat)',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AuraColors.accentCyan,
                  ),
                ),
                const SizedBox(height: 6),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final twoCols = constraints.maxWidth >= 680;
                    if (!twoCols) {
                      return Column(
                        children: [
                          for (final preset
                              in StremioAddonHubService.officialPresets)
                            _OfficialPresetAddonCard(
                              key: ValueKey('official_preset_${preset.id}'),
                              preset: preset,
                              installed:
                                  addons.where(preset.matchesAddon).firstOrNull,
                              onToggle: (v) =>
                                  ctrl.toggleOfficialStremioPreset(preset, v),
                            ),
                        ],
                      );
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (var i = 0;
                            i < StremioAddonHubService.officialPresets.length;
                            i++) ...[
                          if (i > 0) const SizedBox(width: 10),
                          Expanded(
                            child: _OfficialPresetAddonCard(
                              key: ValueKey(
                                'official_preset_${StremioAddonHubService.officialPresets[i].id}',
                              ),
                              preset:
                                  StremioAddonHubService.officialPresets[i],
                              installed: addons
                                  .where(
                                    StremioAddonHubService
                                        .officialPresets[i].matchesAddon,
                                  )
                                  .firstOrNull,
                              onToggle: (v) => ctrl.toggleOfficialStremioPreset(
                                StremioAddonHubService.officialPresets[i],
                                v,
                              ),
                            ),
                          ),
                        ],
                      ],
                    );
                  },
                ),

                const SizedBox(height: 8),
                // 2) Özel Eklenti Ekleme (AuraTvFormField — Google TV D-Pad uyumlu)
                LayoutBuilder(
                  builder: (context, constraints) {
                    final inlineRow = constraints.maxWidth >= 680;
                    final field = AuraTvFormField(
                      controller: _manifestUrlCtrl,
                      isDense: true,
                      labelText: 'Özel Stremio Eklentisi (manifest.json)',
                      hintText:
                          'https://.../manifest.json veya stremio://.../manifest.json',
                      errorText: _customError,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) {
                        if (!_addingCustom) _validateAndAddCustom();
                      },
                    );
                    final addBtn = FilledButton.icon(
                      key: const ValueKey('addon_hub_validate_add_btn'),
                      onPressed: _addingCustom ? null : _validateAndAddCustom,
                      icon: _addingCustom
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.verified_rounded, size: 18),
                      label: Text(
                        _addingCustom ? 'Doğrulanıyor...' : 'Doğrula ve Ekle',
                      ),
                    );
                    final manageBtn = OutlinedButton.icon(
                      onPressed: () => showStremioAddonsSheet(
                        context: context,
                        controller: ctrl,
                      ),
                      icon: const Icon(Icons.memory_rounded, size: 18),
                      label: const Text('TorrServer & Yönetim'),
                    );
                    if (inlineRow) {
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: field),
                          const SizedBox(width: 10),
                          addBtn,
                          const SizedBox(width: 8),
                          manageBtn,
                        ],
                      );
                    }
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        field,
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 10,
                          runSpacing: 8,
                          children: [addBtn, manageBtn],
                        ),
                      ],
                    );
                  },
                ),
                if (activeCount > 0) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: ctrl.isLoadingStremio
                        ? null
                        : () => ctrl.refreshStremioCatalogs(forceRefresh: true),
                    icon: ctrl.isLoadingStremio
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Katalogları Yenile'),
                  ),
                ],

                if (addons.isNotEmpty) ...[
                  const Divider(height: 24),
                  const Text(
                    'Kurulu Eklentiler & Öncelik Sırası',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (var i = 0; i < addons.length; i++)
                    _StremioAddonRow(
                      key: ValueKey('installed_addon_${addons[i].id}'),
                      addon: addons[i],
                      index: i,
                      totalCount: addons.length,
                      controller: ctrl,
                    ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _OfficialPresetAddonCard extends StatelessWidget {
  final OfficialStremioAddonPreset preset;
  final StremioAddonConfig? installed;
  final ValueChanged<bool> onToggle;

  const _OfficialPresetAddonCard({
    super.key,
    required this.preset,
    required this.installed,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    final isEnabled = installed != null && installed!.enabled;
    final effectiveCfg = installed ?? preset.fallbackConfig;
    final badges = StremioAddonHubService.extractCapabilityBadges(effectiveCfg);

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AuraColors.bgElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: isEnabled
              ? AuraColors.accentCyan.withValues(alpha: 0.55)
              : Colors.white12,
        ),
      ),
      child: Row(
        children: [
          Icon(
            preset.id == StremioAddonHubService.cinemetaId
                ? Icons.local_movies_rounded
                : Icons.subtitles_rounded,
            color: isEnabled ? AuraColors.accentCyan : AuraColors.textSecondary,
            size: 24,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      preset.title,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 14.5,
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: AuraColors.success.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: const Text(
                        'Resmi',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: AuraColors.success,
                        ),
                      ),
                    ),
                    for (final b in badges) _AddonCapabilityBadge(label: b),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  preset.subtitle,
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
          const SizedBox(width: 8),
          Switch.adaptive(
            value: isEnabled,
            onChanged: onToggle,
          ),
        ],
      ),
    );
  }
}

class _AddonCapabilityBadge extends StatelessWidget {
  final String label;

  const _AddonCapabilityBadge({required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: AuraColors.accent.withValues(alpha: 0.20),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: AuraColors.accentCyan.withValues(alpha: 0.38),
        ),
      ),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: Colors.white,
        ),
      ),
    );
  }
}

class _StremioAddonRow extends StatelessWidget {
  final StremioAddonConfig addon;
  final int index;
  final int totalCount;
  final AppController controller;

  const _StremioAddonRow({
    super.key,
    required this.addon,
    required this.index,
    required this.totalCount,
    required this.controller,
  });

  @override
  Widget build(BuildContext context) {
    final capBadges = StremioAddonHubService.extractCapabilityBadges(addon);
    final typeText = addon.supportedTypes.isNotEmpty
        ? addon.supportedTypes.join(', ')
        : '';

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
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
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      '#${index + 1} • ${addon.name}',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                    if (addon.version != null && addon.version!.isNotEmpty)
                      Text(
                        'v${addon.version}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AuraColors.accentCyan,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    for (final b in capBadges) _AddonCapabilityBadge(label: b),
                  ],
                ),
                if (addon.description != null &&
                    addon.description!.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    addon.description!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AuraColors.textSecondary,
                    ),
                  ),
                ] else if (typeText.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    'Türler: $typeText',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: AuraColors.textSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (totalCount > 1) ...[
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Önceliği Yukarı Taşı',
              onPressed: index == 0
                  ? null
                  : () => controller.reorderStremioAddon(addon.id, -1),
              icon: const Icon(Icons.keyboard_arrow_up_rounded, size: 22),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Önceliği Aşağı Taşı',
              onPressed: index >= totalCount - 1
                  ? null
                  : () => controller.reorderStremioAddon(addon.id, 1),
              icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 22),
            ),
          ],
          Switch.adaptive(
            value: addon.enabled,
            onChanged: (v) => controller.toggleStremioAddon(addon.id, v),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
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

/// D-Pad, dokunmatik ve masaüstü uyumlu Stremio Eklenti Merkezi & TorrServer Köprüsü alt menüsü.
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
      setState(
        () => _error = 'Lütfen geçerli bir manifest.json URL\'si girin.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });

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

    try {
      await widget.controller.saveValidatedStremioAddon(validated);
      if (!mounted) return;
      _urlCtrl.clear();
      setState(() => _busy = false);
      final caps = StremioAddonHubService.extractCapabilityBadges(validated);
      final memNote = widget.controller.vault.isUsingMemoryFallback
          ? ' (Web/geçici bellek modunda)'
          : '';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '"${validated.name}" eklendi (${caps.isNotEmpty ? caps.join(', ') : '${validated.catalogs.length} katalog'})$memNote.',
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
                  maxHeight: MediaQuery.sizeOf(context).height * 0.85,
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
                              'Stremio Eklenti Merkezi',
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
                      const SizedBox(height: 8),
                      for (final preset
                          in StremioAddonHubService.officialPresets)
                        _OfficialPresetAddonCard(
                          preset: preset,
                          installed:
                              addons.where(preset.matchesAddon).firstOrNull,
                          onToggle: (v) => widget.controller
                              .toggleOfficialStremioPreset(preset, v),
                        ),
                      const SizedBox(height: 10),
                      AuraTvFormField(
                        controller: _urlCtrl,
                        labelText: 'Özel Stremio manifest.json URL',
                        hintText:
                            'https://.../manifest.json veya stremio://.../manifest.json',
                        errorText: _error,
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) {
                          if (!_busy) _addAddon();
                        },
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
                              _busy ? 'Doğrulanıyor...' : 'Doğrula ve Ekle',
                            ),
                          ),
                          if (addons.isNotEmpty)
                            OutlinedButton.icon(
                              onPressed: widget.controller.isLoadingStremio
                                  ? null
                                  : () => widget.controller
                                      .refreshStremioCatalogs(
                                        forceRefresh: true,
                                      ),
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: const Text('Tüm Katalogları Yenile'),
                            ),
                        ],
                      ),
                      const Divider(height: 24),
                      if (addons.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 10),
                          child: Text(
                            'Henüz etkinleştirilmiş bir Stremio eklentisi yok.',
                            style: TextStyle(color: AuraColors.textSecondary),
                          ),
                        )
                      else
                        for (var i = 0; i < addons.length; i++)
                          _StremioAddonRow(
                            addon: addons[i],
                            index: i,
                            totalCount: addons.length,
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
                            const Row(
                              children: [
                                Icon(
                                  Icons.memory_rounded,
                                  color: AuraColors.accentCyan,
                                  size: 20,
                                ),
                                SizedBox(width: 8),
                                Expanded(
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
                            AuraTvFormField(
                              controller: _torrUrlCtrl,
                              labelText: 'TorrServer Sunucu URL',
                              hintText: TorrServerConfig.defaultBaseUrl,
                              textInputAction: TextInputAction.next,
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: AuraTvFormField(
                                    controller: _torrUserCtrl,
                                    labelText: 'Kullanıcı Adı (Opsiyonel)',
                                    textInputAction: TextInputAction.next,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: AuraTvFormField(
                                    controller: _torrPassCtrl,
                                    obscureText: true,
                                    labelText: 'Şifre (Opsiyonel)',
                                    textInputAction: TextInputAction.done,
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
                                  icon:
                                      const Icon(Icons.save_rounded, size: 18),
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
