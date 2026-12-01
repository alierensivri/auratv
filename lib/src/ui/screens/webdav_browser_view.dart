import 'package:material_ui/material_ui.dart';

import '../../models/media_models.dart';
import '../../services/webdav_client.dart';
import '../../state/app_controller.dart';
import '../player/aura_player_screen.dart';
import '../theme/aura_theme.dart';

/// Ayarlar ekranı içine gömülen "WebDAV Bulut Kaynakları" yönetim bölümü.
class WebDavSettingsSection extends StatefulWidget {
  final AppController controller;

  const WebDavSettingsSection({
    super.key,
    required this.controller,
  });

  @override
  State<WebDavSettingsSection> createState() => _WebDavSettingsSectionState();
}

class _WebDavSettingsSectionState extends State<WebDavSettingsSection> {
  String? _testingAccountId;

  Future<void> _testAccount(WebDavAccount acc) async {
    setState(() => _testingAccountId = acc.id);
    try {
      final secret = await widget.controller.loadWebDavSecret(acc.id);
      final ok = await widget.controller.testWebDavAccount(
        acc,
        secret: secret,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? '"${acc.name}" WebDAV bağlantısı başarılı!'
                : '"${acc.name}" sunucusu yanıt vermedi.',
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('WebDAV bağlantı hatası: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _testingAccountId = null);
    }
  }

  Future<void> _openAddAccountDialog() async {
    final nameCtrl = TextEditingController();
    final urlCtrl = TextEditingController();
    final rootCtrl = TextEditingController(text: '/');
    final userCtrl = TextEditingController();
    final secretCtrl = TextEditingController();
    var useBearer = false;
    var testing = false;
    var saving = false;
    String? feedback;
    var feedbackOk = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          WebDavAccount buildDraft() => WebDavAccount(
                id: 'wd_${DateTime.now().millisecondsSinceEpoch}',
                name: nameCtrl.text.trim().isEmpty
                    ? 'WebDAV Bulut'
                    : nameCtrl.text.trim(),
                baseUrl: urlCtrl.text.trim(),
                username: useBearer ? '' : userCtrl.text.trim(),
                rootPath: rootCtrl.text.trim().isEmpty
                    ? '/'
                    : rootCtrl.text.trim(),
                enabled: true,
                useBearerAuth: useBearer,
              );

          return AlertDialog(
            backgroundColor: AuraColors.bgSurface,
            title: const Text('WebDAV Bulut Kaynağı Ekle'),
            content: SizedBox(
              width: 460,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Nextcloud, OwnCloud, Synology, rclone, Koofr veya herhangi bir WebDAV sunucusundaki videoları cihazınıza indirmeden doğrudan akış olarak izleyin. Parola/token yalnızca şifreli kasada (flutter_secure_storage) tutulur.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AuraColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: nameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Hesap Adı (ör. Ev NAS / Nextcloud)',
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: urlCtrl,
                      decoration: const InputDecoration(
                        labelText: 'WebDAV Sunucu URL',
                        hintText: 'https://bulut.ornek.com/remote.php/dav/files/kullanici',
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: rootCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Kök Klasör Yolu',
                        hintText: '/ veya /Filmler',
                      ),
                    ),
                    const SizedBox(height: 10),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text(
                        'Bearer Token Kimlik Doğrulaması Kullan',
                        style: TextStyle(fontSize: 13.5),
                      ),
                      value: useBearer,
                      onChanged: (v) => setDlg(() => useBearer = v),
                    ),
                    if (!useBearer) ...[
                      TextField(
                        controller: userCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Kullanıcı Adı (Basic Auth)',
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                    TextField(
                      controller: secretCtrl,
                      obscureText: true,
                      decoration: InputDecoration(
                        labelText: useBearer ? 'Bearer Token' : 'Parola',
                      ),
                    ),
                    if (feedback != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        feedback!,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: feedbackOk
                              ? AuraColors.success
                              : AuraColors.danger,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('İptal'),
              ),
              OutlinedButton.icon(
                onPressed: (testing || saving)
                    ? null
                    : () async {
                        if (urlCtrl.text.trim().isEmpty) {
                          setDlg(() {
                            feedback = 'Lütfen sunucu URL\'sini girin.';
                            feedbackOk = false;
                          });
                          return;
                        }
                        setDlg(() {
                          testing = true;
                          feedback = null;
                        });
                        try {
                          final ok = await widget.controller.testWebDavAccount(
                            buildDraft(),
                            secret: secretCtrl.text,
                          );
                          if (!ctx.mounted) return;
                          setDlg(() {
                            testing = false;
                            feedbackOk = ok;
                            feedback = ok
                                ? 'Bağlantı doğrulandı (PROPFIND 207/200 OK).'
                                : 'Sunucu beklenen WebDAV yanıtını döndürmedi.';
                          });
                        } catch (e) {
                          if (!ctx.mounted) return;
                          setDlg(() {
                            testing = false;
                            feedbackOk = false;
                            feedback = 'Bağlantı başarısız: $e';
                          });
                        }
                      },
                icon: testing
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.network_check_rounded, size: 18),
                label: Text(testing ? 'Test Ediliyor...' : 'Bağlantıyı Test Et'),
              ),
              FilledButton.icon(
                onPressed: (testing || saving)
                    ? null
                    : () async {
                        if (urlCtrl.text.trim().isEmpty) {
                          setDlg(() {
                            feedback = 'Lütfen sunucu URL\'sini girin.';
                            feedbackOk = false;
                          });
                          return;
                        }
                        setDlg(() => saving = true);
                        await widget.controller.addOrUpdateWebDavAccount(
                          buildDraft(),
                          secret: secretCtrl.text,
                        );
                        if (ctx.mounted) Navigator.of(ctx).pop();
                      },
                icon: const Icon(Icons.save_rounded, size: 18),
                label: Text(saving ? 'Kaydediliyor...' : 'Kaydet'),
              ),
            ],
          );
        },
      ),
    );

    nameCtrl.dispose();
    urlCtrl.dispose();
    rootCtrl.dispose();
    userCtrl.dispose();
    secretCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final accounts = widget.controller.webDavAccounts;
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.cloud_queue_rounded,
                      color: AuraColors.accentCyan,
                    ),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'WebDAV Bulut Kaynakları (Doğrudan Akış)',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Chip(label: Text('${accounts.length} Hesap')),
                  ],
                ),
                const SizedBox(height: 6),
                const Text(
                  'Kendi bulut veya ev NAS klasörlerinizdeki .mkv/.mp4/.m3u8 videolarını yerel depolama doldurmadan doğrudan HTTP Range akışıyla oynatın.',
                  style: TextStyle(
                    fontSize: 13,
                    color: AuraColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),
                for (final acc in accounts)
                  Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: AuraColors.bgElevated,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: acc.enabled
                            ? AuraColors.accentCyan.withValues(alpha: 0.35)
                            : Colors.white10,
                      ),
                    ),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 320),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                acc.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14,
                                ),
                              ),
                              Text(
                                '${acc.baseUrl} (${acc.normalizedRootPath})',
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
                        Wrap(
                          spacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            FilledButton.tonalIcon(
                              onPressed: () {
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => WebDavBrowserScreen(
                                      controller: widget.controller,
                                      initialAccountId: acc.id,
                                    ),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.folder_open_rounded,
                                  size: 16),
                              label: const Text('Göz At'),
                            ),
                            OutlinedButton(
                              onPressed: _testingAccountId == acc.id
                                  ? null
                                  : () => _testAccount(acc),
                              child: Text(
                                _testingAccountId == acc.id
                                    ? 'Test...'
                                    : 'Test Et',
                              ),
                            ),
                            Switch.adaptive(
                              value: acc.enabled,
                              onChanged: (v) => widget.controller
                                  .toggleWebDavAccount(acc.id, v),
                            ),
                            IconButton(
                              tooltip: 'Hesabı Sil',
                              onPressed: () => widget.controller
                                  .removeWebDavAccount(acc.id),
                              icon: const Icon(
                                Icons.delete_outline_rounded,
                                color: AuraColors.danger,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: _openAddAccountDialog,
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('WebDAV Hesabı Ekle'),
                    ),
                    if (accounts.any((a) => a.enabled))
                      OutlinedButton.icon(
                        onPressed: () {
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => WebDavBrowserScreen(
                                controller: widget.controller,
                              ),
                            ),
                          );
                        },
                        icon: const Icon(Icons.folder_special_rounded,
                            size: 18),
                        label: const Text('Bulut Gezginini Aç'),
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

/// D-Pad (Google TV), Windows fare/klavye ve dokunmatik uyumlu, breadcrumb'lı
/// WebDAV bulut klasör gezgini ("Oynat" + "Geçici İndir" + isteğe bağlı TMDB eşleştirme).
class WebDavBrowserScreen extends StatefulWidget {
  final AppController controller;
  final String? initialAccountId;

  const WebDavBrowserScreen({
    super.key,
    required this.controller,
    this.initialAccountId,
  });

  @override
  State<WebDavBrowserScreen> createState() => _WebDavBrowserScreenState();
}

class _WebDavBrowserScreenState extends State<WebDavBrowserScreen> {
  String? _selectedAccountId;
  String _currentPath = '/';
  bool _loading = false;
  bool _matchingTmdb = false;
  String? _error;
  List<WebDavEntry> _entries = const [];
  final Map<String, MediaItem> _tmdbEnrichedByHref = {};
  final Map<String, WebDavEntry> _chosenSubByVideoHref = {};

  WebDavAccount? get _activeAccount {
    final enabled =
        widget.controller.webDavAccounts.where((a) => a.enabled).toList();
    final pool =
        enabled.isNotEmpty ? enabled : widget.controller.webDavAccounts;
    if (pool.isEmpty) return null;
    if (_selectedAccountId != null) {
      final found = pool.where((a) => a.id == _selectedAccountId).firstOrNull;
      if (found != null) return found;
    }
    return pool.first;
  }

  @override
  void initState() {
    super.initState();
    _selectedAccountId = widget.initialAccountId;
    final acc = _activeAccount;
    if (acc != null) {
      _selectedAccountId = acc.id;
      _currentPath = acc.normalizedRootPath;
      _loadDirectory();
    }
  }

  bool get _canGoUp {
    final acc = _activeAccount;
    if (acc == null) return false;
    return WebDavClient.normalizePath(_currentPath) !=
        WebDavClient.normalizePath(acc.normalizedRootPath);
  }

  void _navigateUp() {
    final acc = _activeAccount;
    if (acc == null || !_canGoUp) return;
    final norm = WebDavClient.normalizePath(_currentPath);
    final idx = norm.lastIndexOf('/');
    final parent = idx <= 0 ? '/' : norm.substring(0, idx);
    final root = WebDavClient.normalizePath(acc.normalizedRootPath);
    final next = parent.length < root.length ? root : parent;
    setState(() => _currentPath = next);
    _loadDirectory();
  }

  Future<void> _loadDirectory() async {
    final acc = _activeAccount;
    if (acc == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final secret = await widget.controller.loadWebDavSecret(acc.id);
      final list = await widget.controller.webDavClient.listDirectory(
        account: acc,
        secret: secret,
        path: _currentPath,
      );
      if (!mounted) return;
      setState(() {
        _entries = list;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Klasör listelenemedi: $e';
          _loading = false;
        });
      }
    }
  }

  Future<void> _enrichCurrentFolderWithTmdb() async {
    final videos = _entries.where((e) => e.isVideo).toList();
    if (videos.isEmpty) return;
    setState(() => _matchingTmdb = true);
    try {
      for (final v in videos) {
        if (!mounted) break;
        final parsed = WebDavClient.parseReleaseFileName(v.name);
        final isSeries = parsed.season != null && parsed.episode != null;
        final stub = MediaItem(
          id: 'webdav_${v.href.hashCode}',
          title: parsed.title,
          kind: isSeries ? MediaKind.series : MediaKind.movie,
          categoryId: 'webdav',
          year: parsed.year,
        );
        final enriched =
            await widget.controller.metadataService.enrichWithTmdb(stub);
        if (mounted) {
          setState(() => _tmdbEnrichedByHref[v.href] = enriched);
        }
      }
    } finally {
      if (mounted) setState(() => _matchingTmdb = false);
    }
  }

  Future<void> _playVideo(WebDavEntry video) async {
    final acc = _activeAccount;
    if (acc == null) return;
    final secret = await widget.controller.loadWebDavSecret(acc.id);
    final authHeaders = WebDavClient.buildAuthHeaders(
      username: acc.username,
      secret: secret,
      useBearerAuth: acc.useBearerAuth,
    );
    final streamUrl = WebDavClient.resolveEntryUrl(acc, video);

    // Eşleşen veya kullanıcının seçtiği küçük altyazıyı geçici klasöre indir
    final chosenSub = _chosenSubByVideoHref[video.href] ??
        WebDavClient.findMatchingSubtitleEntry(video, _entries);
    String? tempSubPath;
    if (chosenSub != null) {
      try {
        tempSubPath = await widget.controller.webDavClient.downloadSubtitleToTemp(
          account: acc,
          secret: secret,
          subtitleEntry: chosenSub,
        );
      } catch (_) {}
    }

    final tmdbInfo = _tmdbEnrichedByHref[video.href];
    final parsed = WebDavClient.parseReleaseFileName(video.name);
    final item = MediaItem(
      id: 'webdav_${acc.id}_${video.href.hashCode}',
      title: tmdbInfo?.title ?? parsed.title,
      kind: MediaKind.movie,
      categoryId: 'webdav_${acc.id}',
      categoryName: acc.name,
      posterUrl: tmdbInfo?.posterUrl,
      backdropUrl: tmdbInfo?.backdropUrl,
      overview: tmdbInfo?.overview,
      year: tmdbInfo?.year ?? parsed.year,
      rating: tmdbInfo?.rating,
      containerExtension: video.extension,
      directStreamUrl: streamUrl,
      sizeBytes: video.sizeBytes,
      httpHeaders: authHeaders.isEmpty ? null : authHeaders,
    );

    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AuraPlayerScreen(
          controller: widget.controller,
          item: item,
          streamUrl: streamUrl,
          initialTempSubtitlePath: tempSubPath,
        ),
      ),
    );
  }

  Future<void> _downloadTempCopy(WebDavEntry video) async {
    final acc = _activeAccount;
    if (acc == null) return;
    final secret = await widget.controller.loadWebDavSecret(acc.id);
    final authHeaders = WebDavClient.buildAuthHeaders(
      username: acc.username,
      secret: secret,
      useBearerAuth: acc.useBearerAuth,
    );
    final streamUrl = WebDavClient.resolveEntryUrl(acc, video);
    final parsed = WebDavClient.parseReleaseFileName(video.name);

    final added = await widget.controller.downloads.enqueueDownload(
      id: 'webdav_${acc.id}_${video.href.hashCode}',
      title: parsed.title,
      subtitle: '${acc.name} (WebDAV)',
      posterUrl: _tmdbEnrichedByHref[video.href]?.posterUrl,
      sourceUrl: streamUrl,
      extension: video.extension.isEmpty ? 'mp4' : video.extension,
      expectedBytes: video.sizeBytes,
      httpHeaders: authHeaders.isEmpty ? null : authHeaders,
    );
    if (mounted) {
      final quotaErr = widget.controller.downloads.lastQuotaError;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            (added == 0 && quotaErr != null)
                ? quotaErr
                : '"${parsed.title}" geçici çevrimdışı indirme kuyruğuna eklendi.',
          ),
        ),
      );
    }
  }

  Future<void> _pickFolderSubtitleForVideo(WebDavEntry video) async {
    final subs = _entries.where((e) => e.isSubtitle).toList();
    if (subs.isEmpty) return;
    final selected = await showDialog<WebDavEntry>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AuraColors.bgSurface,
        title: const Text('Klasörden Altyazı Seç'),
        content: SizedBox(
          width: 420,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: subs.length,
            itemBuilder: (_, idx) {
              final s = subs[idx];
              return ListTile(
                leading: const Icon(
                  Icons.subtitles_rounded,
                  color: AuraColors.accentCyan,
                ),
                title: Text(s.name),
                onTap: () => Navigator.of(ctx).pop(s),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Kapat'),
          ),
        ],
      ),
    );
    if (selected != null && mounted) {
      setState(() => _chosenSubByVideoHref[video.href] = selected);
    }
  }

  List<({String label, String path})> _buildBreadcrumbs(WebDavAccount acc) {
    final root = WebDavClient.normalizePath(acc.normalizedRootPath);
    final cur = WebDavClient.normalizePath(_currentPath);
    final crumbs = <({String label, String path})>[
      (label: acc.name, path: root),
    ];
    if (cur == root) return crumbs;
    final relative = cur.startsWith(root)
        ? cur.substring(root == '/' ? 1 : root.length + 1)
        : cur.substring(1);
    final parts = relative.split('/').where((p) => p.isNotEmpty).toList();
    var accPath = root == '/' ? '' : root;
    for (final p in parts) {
      accPath = '$accPath/$p';
      crumbs.add((label: p, path: accPath));
    }
    return crumbs;
  }

  @override
  Widget build(BuildContext context) {
    final acc = _activeAccount;
    final accounts = widget.controller.webDavAccounts;
    final folderSubs = _entries.where((e) => e.isSubtitle).toList();
    final isCompact = MediaQuery.sizeOf(context).width < 600;

    return PopScope(
      canPop: !_canGoUp,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _canGoUp) {
          _navigateUp();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: AuraColors.bgSurface,
          title: Text(acc != null ? 'WebDAV • ${acc.name}' : 'WebDAV Bulut'),
          actions: [
            if (acc != null) ...[
              IconButton(
                tooltip: 'TMDB Afiş & Özet Eşleştir',
                onPressed: _matchingTmdb ? null : _enrichCurrentFolderWithTmdb,
                icon: _matchingTmdb
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_awesome_rounded),
              ),
              IconButton(
                tooltip: 'Klasörü Yenile',
                onPressed: _loading ? null : _loadDirectory,
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ],
        ),
        body: acc == null
            ? const Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    'Henüz tanımlı bir WebDAV bulut hesabı yok. Ayarlar ekranından hesap ekleyebilirsiniz.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AuraColors.textSecondary),
                  ),
                ),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Hesap seçici + Breadcrumb çubuğu
                  Container(
                    width: double.infinity,
                    color: AuraColors.bgSurface,
                    padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (accounts.length > 1)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              children: accounts.map((a) {
                                return ChoiceChip(
                                  label: Text(a.name),
                                  selected: a.id == acc.id,
                                  onSelected: (_) {
                                    setState(() {
                                      _selectedAccountId = a.id;
                                      _currentPath = a.normalizedRootPath;
                                    });
                                    _loadDirectory();
                                  },
                                );
                              }).toList(),
                            ),
                          ),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              if (_canGoUp)
                                Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: FilledButton.tonalIcon(
                                    onPressed: _navigateUp,
                                    icon: const Icon(
                                      Icons.arrow_upward_rounded,
                                      size: 16,
                                    ),
                                    label: const Text('Üst Klasör'),
                                  ),
                                ),
                              ..._buildBreadcrumbs(acc).expand((crumb) {
                                final isLast = crumb.path ==
                                    WebDavClient.normalizePath(_currentPath);
                                return [
                                  ActionChip(
                                    label: Text(
                                      crumb.label,
                                      style: TextStyle(
                                        fontWeight: isLast
                                            ? FontWeight.w800
                                            : FontWeight.w500,
                                      ),
                                    ),
                                    onPressed: isLast
                                        ? null
                                        : () {
                                            setState(
                                              () => _currentPath = crumb.path,
                                            );
                                            _loadDirectory();
                                          },
                                  ),
                                  if (!isLast)
                                    const Padding(
                                      padding:
                                          EdgeInsets.symmetric(horizontal: 2),
                                      child: Icon(
                                        Icons.chevron_right_rounded,
                                        size: 18,
                                        color: AuraColors.textSecondary,
                                      ),
                                    ),
                                ];
                              }),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1, color: Colors.white10),
                  Expanded(
                    child: _loading
                        ? const Center(child: CircularProgressIndicator())
                        : _error != null
                            ? Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(20),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        _error!,
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(
                                          color: AuraColors.danger,
                                        ),
                                      ),
                                      const SizedBox(height: 12),
                                      FilledButton.tonalIcon(
                                        onPressed: _loadDirectory,
                                        icon: const Icon(Icons.refresh_rounded),
                                        label: const Text('Tekrar Dene'),
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            : _entries.isEmpty
                                ? const Center(
                                    child: Text(
                                      'Bu klasör boş.',
                                      style: TextStyle(
                                        color: AuraColors.textSecondary,
                                      ),
                                    ),
                                  )
                                : ListView.builder(
                                    padding: EdgeInsets.all(isCompact ? 12 : 18),
                                    itemCount: _entries.length,
                                    itemBuilder: (context, idx) {
                                      final entry = _entries[idx];
                                      if (entry.isDirectory) {
                                        return Card(
                                          margin:
                                              const EdgeInsets.only(bottom: 8),
                                          child: ListTile(
                                            autofocus: idx == 0,
                                            leading: const Icon(
                                              Icons.folder_rounded,
                                              color: AuraColors.warning,
                                              size: 30,
                                            ),
                                            title: Text(
                                              entry.name,
                                              style: const TextStyle(
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                            trailing: const Icon(
                                              Icons.chevron_right_rounded,
                                            ),
                                            onTap: () {
                                              final nextPath =
                                                  WebDavClient.normalizePath(
                                                '$_currentPath/${entry.name}',
                                              );
                                              setState(
                                                () => _currentPath = nextPath,
                                              );
                                              _loadDirectory();
                                            },
                                          ),
                                        );
                                      }

                                      if (entry.isVideo) {
                                        final parsed = WebDavClient
                                            .parseReleaseFileName(entry.name);
                                        final tmdb =
                                            _tmdbEnrichedByHref[entry.href];
                                        final matchedSub =
                                            _chosenSubByVideoHref[entry.href] ??
                                                WebDavClient
                                                    .findMatchingSubtitleEntry(
                                                  entry,
                                                  _entries,
                                                );
                                        final metaLine = [
                                          entry.extension.toUpperCase(),
                                          if (entry.sizeBytes != null &&
                                              entry.sizeBytes! > 0)
                                            DownloadQualityOption
                                                .formatByteSize(
                                              entry.sizeBytes,
                                            ),
                                          if (parsed.year != null) parsed.year!,
                                          if (parsed.season != null &&
                                              parsed.episode != null)
                                            'S${parsed.season}B${parsed.episode}',
                                          if (matchedSub != null)
                                            'Altyazı: ${matchedSub.name}',
                                        ].join(' • ');

                                        final buttons = Wrap(
                                          spacing: 8,
                                          runSpacing: 6,
                                          children: [
                                            if (folderSubs.isNotEmpty)
                                              OutlinedButton.icon(
                                                onPressed: () =>
                                                    _pickFolderSubtitleForVideo(
                                                  entry,
                                                ),
                                                icon: const Icon(
                                                  Icons.subtitles_rounded,
                                                  size: 16,
                                                ),
                                                label: const Text('Altyazı'),
                                              ),
                                            OutlinedButton.icon(
                                              onPressed: () =>
                                                  _downloadTempCopy(entry),
                                              icon: const Icon(
                                                Icons.download_rounded,
                                                size: 16,
                                              ),
                                              label: const Text('Geçici İndir'),
                                            ),
                                            FilledButton.icon(
                                              autofocus: idx == 0,
                                              onPressed: () =>
                                                  _playVideo(entry),
                                              icon: const Icon(
                                                Icons.play_arrow_rounded,
                                                size: 18,
                                              ),
                                              label: const Text('Oynat'),
                                            ),
                                          ],
                                        );

                                        return Card(
                                          margin:
                                              const EdgeInsets.only(bottom: 10),
                                          child: Padding(
                                            padding: const EdgeInsets.all(12),
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Row(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment.start,
                                                  children: [
                                                    if (tmdb?.posterUrl != null)
                                                      ClipRRect(
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(8),
                                                        child: Image.network(
                                                          tmdb!.posterUrl!,
                                                          width: 48,
                                                          height: 68,
                                                          fit: BoxFit.cover,
                                                          cacheWidth: 120,
                                                          errorBuilder:
                                                              (_, _, _) =>
                                                                  const Icon(
                                                            Icons
                                                                .movie_rounded,
                                                            size: 32,
                                                            color: AuraColors
                                                                .accentCyan,
                                                          ),
                                                        ),
                                                      )
                                                    else
                                                      const Icon(
                                                        Icons.movie_rounded,
                                                        size: 32,
                                                        color: AuraColors
                                                            .accentCyan,
                                                      ),
                                                    const SizedBox(width: 12),
                                                    Expanded(
                                                      child: Column(
                                                        crossAxisAlignment:
                                                            CrossAxisAlignment
                                                                .start,
                                                        children: [
                                                          Text(
                                                            tmdb?.title ??
                                                                parsed.title,
                                                            style:
                                                                const TextStyle(
                                                              fontWeight:
                                                                  FontWeight
                                                                      .w800,
                                                              fontSize: 15,
                                                            ),
                                                          ),
                                                          const SizedBox(
                                                              height: 2),
                                                          Text(
                                                            entry.name,
                                                            maxLines: 1,
                                                            overflow:
                                                                TextOverflow
                                                                    .ellipsis,
                                                            style:
                                                                const TextStyle(
                                                              fontSize: 11.5,
                                                              color: AuraColors
                                                                  .textSecondary,
                                                            ),
                                                          ),
                                                          const SizedBox(
                                                              height: 3),
                                                          Text(
                                                            metaLine,
                                                            style:
                                                                const TextStyle(
                                                              fontSize: 12,
                                                              color: AuraColors
                                                                  .accentCyan,
                                                            ),
                                                          ),
                                                          if (tmdb?.overview !=
                                                                  null &&
                                                              tmdb!.overview!
                                                                  .isNotEmpty)
                                                            Padding(
                                                              padding:
                                                                  const EdgeInsets
                                                                      .only(
                                                                top: 4,
                                                              ),
                                                              child: Text(
                                                                tmdb.overview!,
                                                                maxLines: 2,
                                                                overflow:
                                                                    TextOverflow
                                                                        .ellipsis,
                                                                style:
                                                                    const TextStyle(
                                                                  fontSize: 12,
                                                                  color: AuraColors
                                                                      .textSecondary,
                                                                ),
                                                              ),
                                                            ),
                                                        ],
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                                const SizedBox(height: 10),
                                                Align(
                                                  alignment:
                                                      Alignment.centerRight,
                                                  child: buttons,
                                                ),
                                              ],
                                            ),
                                          ),
                                        );
                                      }

                                      // Diğer dosyalar (ör. altyazılar)
                                      return Card(
                                        margin:
                                            const EdgeInsets.only(bottom: 6),
                                        child: ListTile(
                                          dense: true,
                                          leading: Icon(
                                            entry.isSubtitle
                                                ? Icons.subtitles_outlined
                                                : Icons
                                                    .insert_drive_file_outlined,
                                            color: AuraColors.textSecondary,
                                          ),
                                          title: Text(
                                            entry.name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          subtitle: entry.sizeBytes != null
                                              ? Text(
                                                  DownloadQualityOption
                                                      .formatByteSize(
                                                    entry.sizeBytes,
                                                  ),
                                                )
                                              : null,
                                        ),
                                      );
                                    },
                                  ),
                  ),
                ],
              ),
      ),
    );
  }
}
