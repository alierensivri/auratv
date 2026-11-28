import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../models/media_models.dart';
import '../storage/secure_vault.dart';

/// Çevrimdışı izleme için arka plan indirme yöneticisi.
/// Dosyaları önce `.part` uzantısıyla indirir, tamamlandığında atomik olarak yeniden adlandırır.
class DownloadManager extends ChangeNotifier {
  static const _kDownloadsFile = 'downloads_v1.json';

  final SecureVault _vault;
  final Dio _dio;
  final Map<String, CancelToken> _activeTokens = {};
  final List<DownloadTaskItem> _tasks = [];

  DownloadManager({required this._vault, Dio? dio})
      : _dio = dio ??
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

  Future<void> initialize() async {
    final map = await _vault.readJsonMap(_kDownloadsFile);
    final rawList = map['items'];
    _tasks.clear();
    if (rawList is List) {
      for (final entry in rawList) {
        if (entry is Map) {
          final task =
              DownloadTaskItem.fromJson(Map<String, dynamic>.from(entry));
          if (task.status == DownloadStatus.completed &&
              !File(task.localFilePath).existsSync()) {
            continue;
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

  Future<void> enqueueDownload({
    required String id,
    required String title,
    String? subtitle,
    String? posterUrl,
    required String sourceUrl,
    String extension = 'mp4',
  }) async {
    final existingIdx = _tasks.indexWhere((t) => t.id == id);
    if (existingIdx >= 0) {
      final existing = _tasks[existingIdx];
      if (existing.status == DownloadStatus.downloading ||
          existing.status == DownloadStatus.completed) {
        return;
      }
      _tasks.removeAt(existingIdx);
    }

    final dlDir = await _vault.getDownloadsDirectory();
    final safeTitle = _sanitizeFileName(title);
    final safeId = _sanitizeFileName(id);
    final cleanExt = extension.replaceAll('.', '').trim().isEmpty
        ? 'mp4'
        : extension.replaceAll('.', '').trim();
    final filePath =
        '${dlDir.path}${Platform.pathSeparator}${safeTitle}_$safeId.$cleanExt';

    final item = DownloadTaskItem(
      id: id,
      title: title,
      subtitle: subtitle,
      posterUrl: posterUrl,
      sourceUrl: sourceUrl,
      localFilePath: filePath,
      status: DownloadStatus.queued,
      createdAt: DateTime.now().toUtc(),
    );

    _tasks.insert(0, item);
    await _persist();
    notifyListeners();
    await _startDownloadInternal(item);
  }

  Future<void> _startDownloadInternal(DownloadTaskItem item) async {
    final cancelToken = CancelToken();
    _activeTokens[item.id] = cancelToken;
    _updateItem(item.id, (old) => old.copyWith(status: DownloadStatus.downloading));

    final partPath = '${item.localFilePath}.part';
    var lastNotifyMs = 0;

    try {
      await _dio.download(
        item.sourceUrl,
        partPath,
        cancelToken: cancelToken,
        deleteOnError: false,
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
      );
    } on DioException catch (e) {
      _activeTokens.remove(item.id);
      if (CancelToken.isCancel(e)) {
        _updateItem(
          item.id,
          (old) => old.copyWith(status: DownloadStatus.paused),
        );
      } else {
        _updateItem(
          item.id,
          (old) => old.copyWith(
            status: DownloadStatus.failed,
            errorMessage: e.message ?? 'İndirme sırasında ağ hatası oluştu.',
          ),
        );
      }
    } catch (e) {
      _activeTokens.remove(item.id);
      _updateItem(
        item.id,
        (old) => old.copyWith(
          status: DownloadStatus.failed,
          errorMessage: e.toString(),
        ),
      );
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

  Future<void> retryDownload(String id) async {
    final item = taskFor(id);
    if (item == null) return;
    await _startDownloadInternal(item);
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
    for (final token in _activeTokens.values) {
      if (!token.isCancelled) {
        token.cancel('Uygulama kapatıldı');
      }
    }
    _activeTokens.clear();
    super.dispose();
  }
}
