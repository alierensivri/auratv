import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum VoiceSearchStatus {
  recognized,
  cancelled,
  windowsDictationTriggered,
  unavailable,
}

class VoiceSearchResult {
  final VoiceSearchStatus status;
  final String? text;
  final String? message;

  const VoiceSearchResult({
    required this.status,
    this.text,
    this.message,
  });

  bool get hasText =>
      status == VoiceSearchStatus.recognized &&
      text != null &&
      text!.trim().isNotEmpty;
}

/// Ek pub paketi olmadan platforma özgü sesli arama / dikte tetikleyici.
///
/// - Android / Google TV: `com.auratv.app/voice_search` `MethodChannel` üzerinden
///   sistem `RecognizerIntent.ACTION_RECOGNIZE_SPEECH` penceresini açar.
/// - Windows x64: odaklanan metin kutusu için yerel Windows Sesle Yazma
///   kısayolunu (`Win + H`) hafif PowerShell `user32.dll` çağrısıyla tetikler;
///   tetiklenemezse kullanıcıya `Win + H` ipucu döndürür.
class VoiceSearchService {
  static const String channelName = 'com.auratv.app/voice_search';
  static const String windowsHintMessage =
      'Sesli yazmak için Win + H tuşlarına basabilirsiniz.';

  /// Sesli dikte (özellikle Windows `Win + H` ve Android konuşma tanıma)
  /// sonrası metnin sonuna otomatik eklenen noktalama işaretlerini
  /// (`.`, `,`, `?`, `!`, `;`, `:`, `…`) ve fazla boşlukları temizler.
  static String sanitizeDictatedQuery(String raw) {
    var cleaned = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    cleaned = cleaned.replaceFirst(RegExp(r'[\s\.\,\?\!\;\:…]+$'), '').trim();
    return cleaned;
  }

  final MethodChannel _channel;
  final bool? _overrideIsAndroid;
  final bool? _overrideIsWindows;
  final Future<bool> Function()? _windowsDictationTrigger;

  const VoiceSearchService({
    MethodChannel? channel,
    this._overrideIsAndroid,
    this._overrideIsWindows,
    this._windowsDictationTrigger,
  }) : _channel = channel ?? const MethodChannel(channelName);

  static const VoiceSearchService instance = VoiceSearchService();

  bool get _isAndroid {
    if (_overrideIsAndroid != null) return _overrideIsAndroid;
    return !kIsWeb && Platform.isAndroid;
  }

  bool get _isWindows {
    if (_overrideIsWindows != null) return _overrideIsWindows;
    return !kIsWeb && Platform.isWindows;
  }

  /// Android `UiModeManager` (`UI_MODE_TYPE_TELEVISION`) veya `FEATURE_LEANBACK`
  /// üzerinden cihazın gerçek bir Android TV / Google TV olup olmadığını sorgular.
  Future<bool> detectAndroidTv() async {
    if (!_isAndroid) return false;
    try {
      final res = await _channel.invokeMethod<bool>('isAndroidTv');
      return res == true;
    } catch (_) {
      return false;
    }
  }

  Future<VoiceSearchResult> startVoiceSearch({
    String prompt = 'Film, dizi veya kanal arayın...',
    String language = 'tr-TR',
  }) async {
    if (_isAndroid) {
      try {
        final raw = await _channel.invokeMethod<String>(
          'startVoiceSearch',
          <String, dynamic>{
            'prompt': prompt,
            'language': language,
          },
        );
        final cleaned = sanitizeDictatedQuery(raw ?? '');
        if (cleaned.isEmpty) {
          return const VoiceSearchResult(status: VoiceSearchStatus.cancelled);
        }
        return VoiceSearchResult(
          status: VoiceSearchStatus.recognized,
          text: cleaned,
        );
      } on PlatformException catch (e) {
        return VoiceSearchResult(
          status: VoiceSearchStatus.unavailable,
          message: e.message?.trim().isNotEmpty == true
              ? e.message!.trim()
              : 'Bu cihazda ses tanıma servisi kullanılamıyor.',
        );
      } on MissingPluginException {
        return const VoiceSearchResult(
          status: VoiceSearchStatus.unavailable,
          message: 'Sesli arama kanalı bu platformda desteklenmiyor.',
        );
      } catch (_) {
        return const VoiceSearchResult(
          status: VoiceSearchStatus.unavailable,
          message: 'Sesli arama başlatılamadı.',
        );
      }
    }

    if (_isWindows) {
      final triggered = await (_windowsDictationTrigger ??
              _triggerWindowsWinH)();
      if (triggered) {
        return const VoiceSearchResult(
          status: VoiceSearchStatus.windowsDictationTriggered,
          message: 'Windows Sesle Yazma (Win + H) etkinleştirildi.',
        );
      }
      return const VoiceSearchResult(
        status: VoiceSearchStatus.unavailable,
        message: windowsHintMessage,
      );
    }

    return const VoiceSearchResult(
      status: VoiceSearchStatus.unavailable,
      message: 'Sesli arama bu platformda desteklenmiyor.',
    );
  }

  static Future<bool> _triggerWindowsWinH() async {
    const psScript = r'''
$sig = '[DllImport("user32.dll")] public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);'
$k = Add-Type -MemberDefinition $sig -Name 'AuraWinH' -Namespace 'AuraNative' -PassThru
$k::keybd_event(0x5B, 0, 0, [UIntPtr]::Zero)
$k::keybd_event(0x48, 0, 0, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 40
$k::keybd_event(0x48, 0, 2, [UIntPtr]::Zero)
$k::keybd_event(0x5B, 0, 2, [UIntPtr]::Zero)
''';
    try {
      final res = await Process.run(
        'powershell',
        ['-NoProfile', '-NonInteractive', '-Command', psScript],
        runInShell: false,
      ).timeout(const Duration(seconds: 4));
      return res.exitCode == 0;
    } catch (_) {
      return false;
    }
  }
}
