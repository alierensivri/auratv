import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../models/media_models.dart';
import '../storage/secure_vault.dart';

typedef BatchDownloadRequest = ({
  String id,
  String title,
  String? subtitle,
  String? posterUrl,
  String sourceUrl,
  String extension,
  int? expectedBytes,
});

/// Çevrimdışı izleme için kesin sıralı (FIFO, aynı anda en fazla 1 aktif indirme) arka plan yöneticisi.
/// Dosyaları önce `.part` uzantısıyla indirir, tamamlandığında atomik olarak yeniden adlandırır.
class DownloadManager extends ChangeNotifier {
  static const _kDownloadsFile = 'downloads_v1.json';

  final SecureVault _vault;
  final Dio _dio;
  final Duration queueCooldown;
  final Map<String, CancelToken> _activeTokens = {};
  final Map<String, Map<String, String>> _headersByTaskId = {};
  final List<DownloadTaskItem> _tasks = [];

  bool _processingQueue = false;
  bool _disposed = false;

  DownloadManager({
    required this._vault,
    Dio? dio,
    this.queueCooldown = const Duration(milliseconds: 450),
  }) : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 20),
                receiveTimeout: const Duration(hours: 4),
                headers: const {
                  'User-Agent': 'AuraTV/1.0 (Offline Media Manager)',
                },
              ),
            );

  List<DownloadTaskItem> get tasks => List.unmodifiable(_tasks);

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
    notifyListeners();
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

      final safeTitle = _sanitizeFileName(req.title);
      final safeId = _sanitizeFileName(req.id);
      final cleanExt = req.extension.replaceAll('.', '').trim().isEmpty
          ? 'mp4'
          : req.extension.replaceAll('.', '').trim();
      final filePath =
          '${dlDir.path}${Platform.pathSeparator}${safeTitle}_$safeId.$cleanExt';

      final item = DownloadTaskItem(
        id: req.id,
        title: req.title,
        subtitle: req.subtitle,
        posterUrl: req.posterUrl,
        sourceUrl: req.sourceUrl,
        localFilePath: filePath,
        totalBytes: (req.expectedBytes != null && req.expectedBytes! > 0)
            ? req.expectedBytes!
            : 0,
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
    final cancelToken = CancelToken();
    _activeTokens[item.id] = cancelToken;
    _updateItem(
      item.id,
      (old) => old.copyWith(status: DownloadStatus.downloading),
      persist: false,
    );
    await _persist();

    final partPath = '${item.localFilePath}.part';
    var lastNotifyMs = 0;

    try {
      final extraHeaders = _headersByTaskId[item.id];
      await _dio.download(
        item.sourceUrl,
        partPath,
        cancelToken: cancelToken,
        deleteOnError: false,
        options: (extraHeaders != null && extraHeaders.isNotEmpty)
            ? Options(headers: extraHeaders)
            : null,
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
        ),
        persist: false,
      );
      await _persist();
    } on DioException catch (e) {
      _activeTokens.remove(item.id);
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
    } catch (e) {
      _activeTokens.remove(item.id);
      _updateItem(
        item.id,
        (old) => old.copyWith(
          status: DownloadStatus.failed,
          errorMessage: e.toString(),
        ),
        persist: false,
      );
      await _persist();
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
    final idx = _tasks.indexWhere((t) => t.id == id);
    if (idx >= 0) {
      final item = _tasks.removeAt(idx);
      for (final path in [item.localFilePath, '${item.localFilePath}.part']) {
        final f = File(path);
        if (await f.exists()) {
          try {
            await f.delete();
          } catch (_) {}
        }
      }
      await _persist();
      notifyListeners();
    }
  }

  void _updateItem(
    String id,
    DownloadTaskItem Function(DownloadTaskItem old) updater, {
    bool persist = true,
  }) {
    final idx = _tasks.indexWhere((t) => t.id == id);
    if (idx < 0) return;
    _tasks[idx] = updater(_tasks[idx]);
    if (persist) {
      _persist();
    }
    notifyListeners();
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
