import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../models/media_models.dart';
import '../storage/secure_vault.dart';
import 'hls_offline_downloader.dart';
import 'playback_watchdog.dart';

typedef BatchDownloadRequest = ({
  String id,
  String title,
  String? subtitle,
  String? posterUrl,
  String sourceUrl,
  String extension,
  int? expectedBytes,
});

/// Çevrimdışı izleme için disk kotalı, "İzle & Sil" destekli, FFmpeg'siz HLS (`.m3u8`)
/// ve kesin sıralı (FIFO, aynı anda en fazla 1 aktif indirme) arka plan yöneticisi.
class DownloadManager extends ChangeNotifier {
  static const _kDownloadsFile = 'downloads_v1.json';

  final SecureVault _vault;
  final Dio _dio;
  final HlsOfflineDownloader _hlsDownloader;
  final Duration queueCooldown;
  final Future<int?> Function(String url, Map<String, String> headers)?
      remoteSizeProber;
  double Function(DownloadTaskItem task)? watchRatioLookup;

  final Map<String, CancelToken> _activeTokens = {};
  final Map<String, Map<String, String>> _headersByTaskId = {};
  final List<DownloadTaskItem> _tasks = [];

  DownloadStoragePolicy _policy = const DownloadStoragePolicy();
  int _usedBytes = 0;
  String? _lastQuotaError;
  bool _processingQueue = false;
  bool _disposed = false;

  DownloadManager({
    required this._vault,
    Dio? dio,
    HlsOfflineDownloader? hlsDownloader,
    this.queueCooldown = const Duration(milliseconds: 450),
    this.remoteSizeProber,
    this.watchRatioLookup,
  })  : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 20),
                receiveTimeout: const Duration(hours: 4),
              ),
            ),
        _hlsDownloader = hlsDownloader ?? HlsOfflineDownloader(dio: dio);

  List<DownloadTaskItem> get tasks => List.unmodifiable(_tasks);
  DownloadStoragePolicy get policy => _policy;
  int get usedBytes => _usedBytes;
  String? get lastQuotaError => _lastQuotaError;

  bool get hasActiveOrQueued => _tasks.any(
        (t) =>
            t.status == DownloadStatus.downloading ||
            t.status == DownloadStatus.queued,
      );

  /// Sırada bekleyen bir görevin kaçıncı sırada olduğunu (1, 2, 3...) döndürür.
  int? queuePositionFor(String id) {
    var pos = 0;
    for (final t in _tasks) {
      if (t.status == DownloadStatus.queued) {
        pos++;
        if (t.id == id) return pos;
      }
    }
    return null;
  }

  Future<void> initialize() async {
    final policyMap = await _vault.readJsonMap(DownloadStoragePolicy.kPolicyFile);
    _policy = policyMap.isEmpty
        ? const DownloadStoragePolicy()
        : DownloadStoragePolicy.fromJson(policyMap);

    final map = await _vault.readJsonMap(_kDownloadsFile);
    final rawList = map['items'];
    _tasks.clear();
    if (rawList is List) {
      for (final entry in rawList) {
        if (entry is Map) {
          var task =
              DownloadTaskItem.fromJson(Map<String, dynamic>.from(entry));
          if (task.status == DownloadStatus.completed &&
              !File(task.localFilePath).existsSync()) {
            continue;
          }
          // Önceki oturumdan yarım kalan aktif/sırada görevleri güvenli şekilde duraklatılmışa çek
          if (task.status == DownloadStatus.downloading ||
              task.status == DownloadStatus.queued) {
            task = task.copyWith(status: DownloadStatus.paused);
          }
          _tasks.add(task);
        }
      }
    }

    // Açılışta bekleyen "İzle & Sil" görevlerini ve sahipsiz eski `.part` artıklarını temizle
    await cleanupPendingWatchedDownloads(notify: false);
    await _cleanupOrphanedPartFiles();
    await calculateUsedBytes();
    notifyListeners();
  }

  Future<void> updatePolicy(DownloadStoragePolicy nextPolicy) async {
    _policy = nextPolicy;
    await _vault.writeJsonMap(
      DownloadStoragePolicy.kPolicyFile,
      nextPolicy.toJson(),
    );
    notifyListeners();
  }

  /// İndirme klasöründeki tüm video dosyaları, HLS görev klasörleri, yan altyazılar ve
  /// `.part` dosyalarının gerçek toplam bayt boyutunu hesaplar.
  Future<int> calculateUsedBytes() async {
    if (_vault.isUsingMemoryFallback) {
      _usedBytes = 0;
      return 0;
    }
    try {
      final dlDir = await _vault.getDownloadsDirectory();
      final countedPaths = <String>{};
      var total = 0;

      if (await dlDir.exists()) {
        await for (final entity in dlDir.list(recursive: true, followLinks: false)) {
          if (entity is File) {
            try {
              final p = entity.path;
              if (countedPaths.add(p)) {
                total += await entity.length();
              }
            } catch (_) {}
          }
        }
      }

      // İndirme klasörü dışında duran bağlı yan altyazılar varsa onları da ekle
      for (final t in _tasks) {
        for (final subPath in t.localSubtitlePaths) {
          if (countedPaths.add(subPath)) {
            final f = File(subPath);
            if (await f.exists()) {
              try {
                total += await f.length();
              } catch (_) {}
            }
          }
        }
      }

      _usedBytes = total;
      return total;
    } catch (_) {
      return _usedBytes;
    }
  }

  bool _isTaskWatched(DownloadTaskItem task) {
    if (task.pendingAutoDelete) return true;
    final ratio = watchRatioLookup?.call(task) ?? 0.0;
    return ratio >= _policy.watchedDeleteThreshold;
  }

  /// Yeni indirme için disk kotasını kontrol eder; dolduysa `autoEvictOldestWhenFull`
  /// politikasına göre en eski izlenmiş görevleri (video + HLS klasörü + yan altyazılar) siler.
  Future<({bool allowed, int evictedCount, String? message})>
      ensureQuotaForIncomingBytes(int incomingBytes) async {
    final maxBytes = _policy.maxQuotaBytes;
    if (maxBytes == null) {
      return (allowed: true, evictedCount: 0, message: null);
    }

    var currentUsed = await calculateUsedBytes();
    final safeIncoming = incomingBytes < 0 ? 0 : incomingBytes;
    if (currentUsed + safeIncoming <= maxBytes) {
      return (allowed: true, evictedCount: 0, message: null);
    }

    var evicted = 0;
    if (_policy.autoEvictOldestWhenFull) {
      final candidates = _tasks
          .where(
            (t) =>
                t.status == DownloadStatus.completed &&
                !_activeTokens.containsKey(t.id) &&
                _isTaskWatched(t),
          )
          .toList()
        ..sort((a, b) {
          final da = a.lastPlayedAt ?? a.completedAt ?? a.createdAt;
          final db = b.lastPlayedAt ?? b.completedAt ?? b.createdAt;
          return da.compareTo(db);
        });

      for (final oldTask in candidates) {
        await _deleteTaskAssetsAndRemove(oldTask.id);
        evicted++;
        currentUsed = await calculateUsedBytes();
        if (currentUsed + safeIncoming <= maxBytes) {
          await _persist();
          notifyListeners();
          return (allowed: true, evictedCount: evicted, message: null);
        }
      }
      if (evicted > 0) {
        await _persist();
        notifyListeners();
      }
    }

    final usedStr = DownloadQualityOption.formatByteSize(currentUsed);
    final limitStr = DownloadStoragePolicy.formatQuotaLabel(_policy.maxQuotaMb);
    final needStr = safeIncoming > 0
        ? ' • İndirilecek: ${DownloadQualityOption.formatByteSize(safeIncoming)}'
        : '';
    return (
      allowed: false,
      evictedCount: evicted,
      message:
          'Depolama kotası dolu ($usedStr / $limitStr$needStr). İndirme başlatılmadı; Ayarlar → Depolama Kotası bölümünden kotayı artırabilir veya izlenenleri temizleyebilirsiniz.',
    );
  }

  /// İndirilmiş ve diskte mevcut olan yerel dosya yolunu döndürür (çevrimdışı oynatma için).
  String? completedLocalPathFor(String id) {
    for (final t in _tasks) {
      if (t.id == id && t.status == DownloadStatus.completed) {
        if (File(t.localFilePath).existsSync()) {
          return t.localFilePath;
        }
      }
    }
    return null;
  }

  DownloadTaskItem? taskFor(String id) {
    for (final t in _tasks) {
      if (t.id == id) return t;
    }
    return null;
  }

  /// Yerel bir indirme oynatılırken ilerleme `watchedDeleteThreshold` değerini geçtiğinde
  /// dosyayı oynatma sırasında silmez (Windows dosya kilidi koruması); `pendingAutoDelete` işaretler.
  Future<void> markTaskPlayedProgress(String taskId, double ratio) async {
    final idx = _tasks.indexWhere((t) => t.id == taskId);
    if (idx < 0) return;
    final cur = _tasks[idx];
    if (cur.status != DownloadStatus.completed) return;

    final shouldMarkDelete =
        _policy.autoDeleteWatched && ratio >= _policy.watchedDeleteThreshold;
    final nextPending = cur.pendingAutoDelete || shouldMarkDelete;

    _tasks[idx] = cur.copyWith(
      lastPlayedAt: DateTime.now().toUtc(),
      pendingAutoDelete: nextPending,
    );
    await _persist();
    if (nextPending != cur.pendingAutoDelete) {
      notifyListeners();
    }
  }

  /// Oynatıcı kapandıktan (`await player.dispose()`) sonra veya uygulama açılışında
  /// `pendingAutoDelete == true` işaretli görevlerin dosyalarını, HLS klasörlerini ve
  /// yan altyazılarını güvenle siler.
  Future<int> cleanupPendingWatchedDownloads({bool notify = true}) async {
    final targetIds = _tasks
        .where(
          (t) => t.pendingAutoDelete && !_activeTokens.containsKey(t.id),
        )
        .map((t) => t.id)
        .toList();
    if (targetIds.isEmpty) return 0;

    var removed = 0;
    for (final id in targetIds) {
      if (await _deleteTaskAssetsAndRemove(id)) {
        removed++;
      }
    }
    if (removed > 0) {
      await _persist();
      await calculateUsedBytes();
      if (notify && !_disposed) notifyListeners();
    }
    return removed;
  }

  /// Tek tıkla "İzlenen İndirmeleri Şimdi Temizle": eşiği aşan veya işaretli tüm
  /// tamamlanmış indirmeleri anında temizler.
  Future<int> cleanupWatchedDownloadsNow() async {
    final targetIds = _tasks
        .where(
          (t) =>
              t.status == DownloadStatus.completed &&
              !_activeTokens.containsKey(t.id) &&
              _isTaskWatched(t),
        )
        .map((t) => t.id)
        .toList();
    if (targetIds.isEmpty) return 0;

    var removed = 0;
    for (final id in targetIds) {
      if (await _deleteTaskAssetsAndRemove(id)) {
        removed++;
      }
    }
    if (removed > 0) {
      await _persist();
      await calculateUsedBytes();
      if (!_disposed) notifyListeners();
    }
    return removed;
  }

  /// İndirme kaydına video klasörüne indirilen yan altyazıları ekler (birincil `localSubtitlePath` otomatik güncellenir).
  Future<void> attachLocalSubtitles(
    String taskId,
    List<String> subtitlePaths,
  ) async {
    final clean = subtitlePaths
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();
    if (clean.isEmpty) return;
    final idx = _tasks.indexWhere((t) => t.id == taskId);
    if (idx < 0) return;
    final cur = _tasks[idx];
    final combined = <String>[
      ...clean,
      for (final old in cur.localSubtitlePaths)
        if (!clean.contains(old)) old,
    ];
    _tasks[idx] = cur.copyWith(localSubtitlePaths: combined);
    await _persist();
    await calculateUsedBytes();
    notifyListeners();
  }

  Future<int> enqueueDownload({
    required String id,
    required String title,
    String? subtitle,
    String? posterUrl,
    required String sourceUrl,
    String extension = 'mp4',
    int? expectedBytes,
    Map<String, String>? httpHeaders,
  }) {
    if (httpHeaders != null && httpHeaders.isNotEmpty) {
      _headersByTaskId[id] = Map<String, String>.from(httpHeaders);
    }
    return enqueueBatchSequential([
      (
        id: id,
        title: title,
        subtitle: subtitle,
        posterUrl: posterUrl,
        sourceUrl: sourceUrl,
        extension: extension,
        expectedBytes: expectedBytes,
      ),
    ]);
  }

  /// Birden fazla bölümü veya tüm sezonu kesin FIFO sırasıyla kuyruğa ekler ve tek tek indirir.
  Future<int> enqueueBatchSequential(List<BatchDownloadRequest> batch) async {
    if (batch.isEmpty || _disposed) return 0;
    _lastQuotaError = null;
    final dlDir = await _vault.getDownloadsDirectory();
    var addedCount = 0;

    for (final req in batch) {
      final existingIdx = _tasks.indexWhere((t) => t.id == req.id);
      if (existingIdx >= 0) {
        final existing = _tasks[existingIdx];
        if (existing.status == DownloadStatus.downloading ||
            existing.status == DownloadStatus.queued ||
            (existing.status == DownloadStatus.completed &&
                File(existing.localFilePath).existsSync())) {
          continue;
        }
        _tasks.removeAt(existingIdx);
      }

      // Başlatmadan önce kota kontrolü (bilinmiyorsa uzak boyut / HLS tahmini yokla)
      var incomingBytes =
          (req.expectedBytes != null && req.expectedBytes! > 0)
              ? req.expectedBytes!
              : 0;
      if (incomingBytes <= 0 && _policy.maxQuotaBytes != null) {
        incomingBytes = await _probeIncomingSizeBytes(
              req.sourceUrl,
              _headersByTaskId[req.id],
            ) ??
            0;
      }

      final quotaCheck = await ensureQuotaForIncomingBytes(incomingBytes);
      if (!quotaCheck.allowed) {
        _lastQuotaError = quotaCheck.message;
        notifyListeners();
        break;
      }

      final safeTitle = _sanitizeFileName(req.title);
      final safeId = _sanitizeFileName(req.id);
      final isHls = HlsOfflineDownloader.isHlsUrl(req.sourceUrl) ||
          req.extension.replaceAll('.', '').trim().toLowerCase() == 'm3u8';

      final String filePath;
      if (isHls) {
        final taskDir =
            '${dlDir.path}${Platform.pathSeparator}${safeTitle}_${safeId}_hls';
        filePath = '$taskDir${Platform.pathSeparator}local.m3u8';
      } else {
        final cleanExt = req.extension.replaceAll('.', '').trim().isEmpty
            ? 'mp4'
            : req.extension.replaceAll('.', '').trim();
        filePath =
            '${dlDir.path}${Platform.pathSeparator}${safeTitle}_$safeId.$cleanExt';
      }

      final item = DownloadTaskItem(
        id: req.id,
        title: req.title,
        subtitle: req.subtitle,
        posterUrl: req.posterUrl,
        sourceUrl: req.sourceUrl,
        localFilePath: filePath,
        totalBytes: incomingBytes,
        status: DownloadStatus.queued,
        createdAt: DateTime.now().toUtc(),
      );

      _tasks.add(item);
      addedCount++;
    }

    if (addedCount > 0) {
      await _persist();
      notifyListeners();
      unawaited(_pumpQueue());
    }
    return addedCount;
  }

  Future<int?> _probeIncomingSizeBytes(
    String url,
    Map<String, String>? extraHeaders,
  ) async {
    final merged = PlaybackWatchdog.mergeHttpHeaders(itemHeaders: extraHeaders);
    if (HlsOfflineDownloader.isHlsUrl(url)) {
      final info = await _hlsDownloader.estimateHlsInfo(
        playlistUrl: url,
        httpHeaders: merged,
      );
      return info.estimatedBytes;
    }
    if (remoteSizeProber != null) {
      try {
        return await remoteSizeProber!(url, merged);
      } catch (_) {}
    }
    return null;
  }

  Future<void> _pumpQueue() async {
    if (_processingQueue || _disposed) return;
    _processingQueue = true;
    try {
      while (!_disposed) {
        if (_activeTokens.isNotEmpty) break;
        final nextIdx =
            _tasks.indexWhere((t) => t.status == DownloadStatus.queued);
        if (nextIdx < 0) break;

        final nextItem = _tasks[nextIdx];
        await _startDownloadInternal(nextItem);

        // Tek bağlantılı (max_connections: 1) IPTV panellerinde önceki soketin
        // tamamen kapanması için sıradaki bölüme geçmeden önce güvenli bekleme
        if (!_disposed &&
            queueCooldown > Duration.zero &&
            _tasks.any((t) => t.status == DownloadStatus.queued)) {
          await Future<void>.delayed(queueCooldown);
        }
      }
    } finally {
      _processingQueue = false;
    }
  }

  Future<void> _startDownloadInternal(DownloadTaskItem item) async {
    // Kuyruktan başlarken son bir kota kontrolü yap (paralel/toplu indirmelerde taşma önlemi)
    if (_policy.maxQuotaBytes != null) {
      final expected = item.totalBytes > 0
          ? item.totalBytes
          : (await _probeIncomingSizeBytes(
                  item.sourceUrl, _headersByTaskId[item.id]) ??
              0);
      final check = await ensureQuotaForIncomingBytes(expected);
      if (!check.allowed) {
        _lastQuotaError = check.message;
        _updateItem(
          item.id,
          (old) => old.copyWith(
            status: DownloadStatus.failed,
            errorMessage: check.message,
          ),
          persist: false,
        );
        await _persist();
        return;
      }
    }

    final cancelToken = CancelToken();
    _activeTokens[item.id] = cancelToken;
    _updateItem(
      item.id,
      (old) => old.copyWith(status: DownloadStatus.downloading),
      persist: false,
    );
    await _persist();

    final mergedHeaders = PlaybackWatchdog.mergeHttpHeaders(
      itemHeaders: _headersByTaskId[item.id],
    );
    var lastNotifyMs = 0;

    try {
      if (item.isHlsPackage || HlsOfflineDownloader.isHlsUrl(item.sourceUrl)) {
        final targetDir = File(item.localFilePath).parent;
        final res = await _hlsDownloader.downloadToFolder(
          playlistUrl: item.sourceUrl,
          targetDir: targetDir,
          httpHeaders: mergedHeaders,
          cancelToken: cancelToken,
          onProgress: (doneSegs, totalSegs, bytesSoFar) {
            final now = DateTime.now().millisecondsSinceEpoch;
            if (now - lastNotifyMs >= 200 || doneSegs >= totalSegs) {
              lastNotifyMs = now;
              _updateItem(
                item.id,
                (old) => old.copyWith(
                  status: DownloadStatus.downloading,
                  receivedBytes: doneSegs,
                  totalBytes: totalSegs,
                ),
                persist: false,
              );
            }
          },
        );

        _activeTokens.remove(item.id);
        _updateItem(
          item.id,
          (old) => old.copyWith(
            localFilePath: res.localPlaylistPath,
            status: DownloadStatus.completed,
            receivedBytes: res.totalBytes,
            totalBytes: res.totalBytes,
            completedAt: DateTime.now().toUtc(),
          ),
          persist: false,
        );
        await _persist();
        await calculateUsedBytes();
        notifyListeners();
        return;
      }

      final partPath = '${item.localFilePath}.part';
      await _dio.download(
        item.sourceUrl,
        partPath,
        cancelToken: cancelToken,
        deleteOnError: false,
        options: Options(headers: mergedHeaders),
        onReceiveProgress: (received, total) {
          final now = DateTime.now().millisecondsSinceEpoch;
          if (now - lastNotifyMs >= 250 || (total > 0 && received >= total)) {
            lastNotifyMs = now;
            _updateItem(
              item.id,
              (old) => old.copyWith(
                status: DownloadStatus.downloading,
                receivedBytes: received,
                totalBytes: total > 0 ? total : old.totalBytes,
              ),
              persist: false,
            );
          }
        },
      );

      final partFile = File(partPath);
      final targetFile = File(item.localFilePath);
      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await partFile.rename(item.localFilePath);
      final finalLen = await File(item.localFilePath).length();

      _activeTokens.remove(item.id);
      _updateItem(
        item.id,
        (old) => old.copyWith(
          status: DownloadStatus.completed,
          receivedBytes: finalLen,
          totalBytes: finalLen,
          completedAt: DateTime.now().toUtc(),
        ),
        persist: false,
      );
      await _persist();
      if (_disposed) return;
      await calculateUsedBytes();
      notifyListeners();
    } on DioException catch (e) {
      _activeTokens.remove(item.id);
      if (_disposed) return;
      if (CancelToken.isCancel(e)) {
        _updateItem(
          item.id,
          (old) => old.copyWith(status: DownloadStatus.paused),
          persist: false,
        );
      } else {
        _updateItem(
          item.id,
          (old) => old.copyWith(
            status: DownloadStatus.failed,
            errorMessage: e.message ?? 'İndirme sırasında ağ hatası oluştu.',
          ),
          persist: false,
        );
      }
      await _persist();
      await calculateUsedBytes();
    } catch (e) {
      _activeTokens.remove(item.id);
      if (_disposed) return;
      _updateItem(
        item.id,
        (old) => old.copyWith(
          status: DownloadStatus.failed,
          errorMessage: e.toString(),
        ),
        persist: false,
      );
      await _persist();
      await calculateUsedBytes();
    }
  }

  Future<void> pauseOrCancel(String id) async {
    final token = _activeTokens.remove(id);
    if (token != null && !token.isCancelled) {
      token.cancel('Kullanıcı tarafından duraklatıldı');
    } else {
      _updateItem(id, (old) => old.copyWith(status: DownloadStatus.paused));
    }
  }

  Future<void> pauseAllActiveAndQueued() async {
    for (var i = 0; i < _tasks.length; i++) {
      if (_tasks[i].status == DownloadStatus.queued) {
        _tasks[i] = _tasks[i].copyWith(status: DownloadStatus.paused);
      }
    }
    final tokens = List<CancelToken>.from(_activeTokens.values);
    _activeTokens.clear();
    for (final tok in tokens) {
      if (!tok.isCancelled) {
        tok.cancel('Tüm kuyruk duraklatıldı');
      }
    }
    await _persist();
    notifyListeners();
  }

  Future<void> retryDownload(String id) async {
    final item = taskFor(id);
    if (item == null || _disposed) return;
    if (item.status == DownloadStatus.downloading ||
        item.status == DownloadStatus.queued) {
      return;
    }
    _updateItem(id, (old) => old.copyWith(status: DownloadStatus.queued));
    unawaited(_pumpQueue());
  }

  Future<void> resumeAllPaused() async {
    var changed = false;
    for (var i = 0; i < _tasks.length; i++) {
      if (_tasks[i].status == DownloadStatus.paused ||
          _tasks[i].status == DownloadStatus.failed) {
        _tasks[i] = _tasks[i].copyWith(status: DownloadStatus.queued);
        changed = true;
      }
    }
    if (changed) {
      await _persist();
      notifyListeners();
      unawaited(_pumpQueue());
    }
  }

  Future<void> deleteDownload(String id) async {
    final token = _activeTokens.remove(id);
    if (token != null && !token.isCancelled) {
      token.cancel('Silindi');
    }
    if (await _deleteTaskAssetsAndRemove(id)) {
      await _persist();
      if (_disposed) return;
      await calculateUsedBytes();
      notifyListeners();
    }
  }

  Future<bool> _deleteTaskAssetsAndRemove(String id) async {
    final idx = _tasks.indexWhere((t) => t.id == id);
    if (idx < 0) return false;
    final item = _tasks.removeAt(idx);
    _headersByTaskId.remove(id);

    if (item.isHlsPackage) {
      final hlsDir = File(item.localFilePath).parent;
      if (await hlsDir.exists()) {
        await _safeDeleteDir(hlsDir);
      }
    } else {
      for (final path in [item.localFilePath, '${item.localFilePath}.part']) {
        await _safeDeleteFile(File(path));
      }
    }

    for (final subPath in item.localSubtitlePaths) {
      await _safeDeleteFile(File(subPath));
    }
    if (item.localSubtitlePath != null) {
      await _safeDeleteFile(File(item.localSubtitlePath!));
    }
    return true;
  }

  Future<void> _cleanupOrphanedPartFiles() async {
    if (_vault.isUsingMemoryFallback) return;
    try {
      final dlDir = await _vault.getDownloadsDirectory();
      if (!await dlDir.exists()) return;
      final activePartPaths = <String>{
        for (final t in _tasks)
          if (t.status == DownloadStatus.paused ||
              t.status == DownloadStatus.queued ||
              t.status == DownloadStatus.downloading)
            '${t.localFilePath}.part',
      };
      await for (final entity in dlDir.list(recursive: true, followLinks: false)) {
        if (entity is File && entity.path.toLowerCase().endsWith('.part')) {
          if (!activePartPaths.contains(entity.path)) {
            await _safeDeleteFile(entity);
          }
        }
      }
    } catch (_) {}
  }

  static Future<void> _safeDeleteFile(File file) async {
    for (var attempt = 0; attempt < 4; attempt++) {
      if (!await file.exists()) return;
      try {
        await file.delete();
        return;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 60));
      }
    }
  }

  static Future<void> _safeDeleteDir(Directory dir) async {
    for (var attempt = 0; attempt < 4; attempt++) {
      if (!await dir.exists()) return;
      try {
        await dir.delete(recursive: true);
        return;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 60));
      }
    }
  }

  void _updateItem(
    String id,
    DownloadTaskItem Function(DownloadTaskItem old) updater, {
    bool persist = true,
  }) {
    if (_disposed) return;
    final idx = _tasks.indexWhere((t) => t.id == id);
    if (idx < 0) return;
    _tasks[idx] = updater(_tasks[idx]);
    if (persist) {
      _persist();
    }
    notifyListeners();
  }

  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  Future<void> _persist() async {
    if (_disposed) return;
    await _vault.writeJsonMap(_kDownloadsFile, {
      'items': _tasks.map((t) => t.toJson()).toList(),
    });
  }

  static String _sanitizeFileName(String input) {
    final cleaned = input
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
        .replaceAll(RegExp(r'\s+'), '_')
        .trim();
    if (cleaned.isEmpty) return 'video';
    return cleaned.length > 64 ? cleaned.substring(0, 64) : cleaned;
  }

  @override
  void dispose() {
    _disposed = true;
    for (final token in _activeTokens.values) {
      if (!token.isCancelled) {
        token.cancel('Uygulama kapatıldı');
      }
    }
    _activeTokens.clear();
    super.dispose();
  }
}
