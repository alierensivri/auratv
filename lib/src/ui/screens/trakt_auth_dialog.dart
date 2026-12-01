import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/trakt_sync_service.dart';
import '../../state/app_controller.dart';
import '../theme/aura_theme.dart';

/// Ayarlar ekranı içine gömülen "Trakt.tv Eşitleme ve Sıradaki Bölüm" kartı.
class TraktSettingsCard extends StatefulWidget {
  final AppController controller;

  const TraktSettingsCard({
    super.key,
    required this.controller,
  });

  @override
  State<TraktSettingsCard> createState() => _TraktSettingsCardState();
}

class _TraktSettingsCardState extends State<TraktSettingsCard> {
  late final TextEditingController _clientIdCtrl;
  late final TextEditingController _clientSecretCtrl;
  bool _obscureSecret = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _clientIdCtrl = TextEditingController(
      text: widget.controller.trakt.clientId,
    );
    _clientSecretCtrl = TextEditingController(
      text: widget.controller.trakt.clientSecret,
    );
  }

  @override
  void dispose() {
    _clientIdCtrl.dispose();
    _clientSecretCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveCreds() async {
    final cid = _clientIdCtrl.text.trim();
    final sec = _clientSecretCtrl.text.trim();
    if (cid.isEmpty || sec.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Lütfen hem Client ID hem de Client Secret girin.'),
        ),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.controller.trakt.saveCredentials(
        clientId: cid,
        clientSecret: sec,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Trakt anahtarları güvenli kasaya kaydedildi.'),
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller.trakt,
      builder: (context, _) {
        final trakt = widget.controller.trakt;
        final synced = trakt.lastSyncedAt;

        return Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.sync_rounded,
                      color: AuraColors.accentCyan,
                    ),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Text(
                        'Trakt.tv Eşitleme (Device Code & Sıradaki Bölüm)',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: (trakt.isConnected
                                ? AuraColors.success
                                : AuraColors.textSecondary)
                            .withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: (trakt.isConnected
                                  ? AuraColors.success
                                  : AuraColors.textSecondary)
                              .withValues(alpha: 0.45),
                        ),
                      ),
                      child: Text(
                        trakt.isConnected ? 'Bağlı' : 'Bağlı Değil',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: trakt.isConnected
                              ? AuraColors.success
                              : AuraColors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                const Text(
                  'Kendi Trakt.tv uygulamanızın Client ID ve Client Secret bilgilerini girerek OAuth Device Code ile bağlanın. Tüm anahtarlar ve token\'lar yalnızca cihaz içi şifreli kasada saklanır.',
                  style: TextStyle(
                    fontSize: 12,
                    color: AuraColors.textSecondary,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _clientIdCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Trakt Client ID',
                    hintText: 'trakt.tv/oauth/applications üzerinden alınır',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _clientSecretCtrl,
                  obscureText: _obscureSecret,
                  decoration: InputDecoration(
                    labelText: 'Trakt Client Secret',
                    isDense: true,
                    suffixIcon: IconButton(
                      onPressed: () =>
                          setState(() => _obscureSecret = !_obscureSecret),
                      icon: Icon(
                        _obscureSecret
                            ? Icons.visibility_rounded
                            : Icons.visibility_off_rounded,
                        size: 18,
                      ),
                    ),
                  ),
                ),
                if (trakt.isConnected) ...[
                  const SizedBox(height: 10),
                  Text(
                    'Sıradaki bölüm sayısı: ${trakt.upNextItems.length}'
                    '${synced != null ? ' • Son eşitleme: ${synced.hour.toString().padLeft(2, '0')}:${synced.minute.toString().padLeft(2, '0')}' : ''}',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AuraColors.textSecondary,
                    ),
                  ),
                ],
                if (trakt.lastError != null && trakt.lastError!.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    trakt.lastError!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AuraColors.danger,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: _saving ? null : _saveCreds,
                      icon: const Icon(Icons.save_rounded, size: 18),
                      label: const Text('Anahtarları Kaydet'),
                    ),
                    FilledButton.icon(
                      onPressed: () async {
                        if (_clientIdCtrl.text.trim().isNotEmpty &&
                            _clientSecretCtrl.text.trim().isNotEmpty) {
                          await widget.controller.trakt.saveCredentials(
                            clientId: _clientIdCtrl.text.trim(),
                            clientSecret: _clientSecretCtrl.text.trim(),
                          );
                        }
                        if (!context.mounted) return;
                        await showTraktDeviceAuthDialog(
                          context: context,
                          controller: widget.controller,
                        );
                      },
                      icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                      label: Text(
                        trakt.isConnected
                            ? 'Yeniden Bağlan'
                            : 'Trakt ile Bağlan (Kod ile)',
                      ),
                    ),
                    if (trakt.isConnected) ...[
                      OutlinedButton.icon(
                        onPressed: trakt.isSyncing
                            ? null
                            : () async {
                                final items =
                                    await widget.controller.trakt.syncUpNext();
                                if (!context.mounted) return;
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      'Trakt eşitlendi: ${items.length} sıradaki bölüm bulundu.',
                                    ),
                                  ),
                                );
                              },
                        icon: trakt.isSyncing
                            ? const SizedBox(
                                width: 15,
                                height: 15,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.refresh_rounded, size: 18),
                        label: const Text('Şimdi Eşitle'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () async {
                          await widget.controller.trakt.disconnect();
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Trakt bağlantısı kesildi.'),
                            ),
                          );
                        },
                        icon: const Icon(
                          Icons.link_off_rounded,
                          size: 18,
                          color: AuraColors.danger,
                        ),
                        label: const Text('Bağlantıyı Kes'),
                      ),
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

/// Google TV, Android ve Windows için büyük kodlu Trakt OAuth Device Code diyaloğu.
Future<void> showTraktDeviceAuthDialog({
  required BuildContext context,
  required AppController controller,
}) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _TraktDeviceAuthDialog(controller: controller),
  );
}

class _TraktDeviceAuthDialog extends StatefulWidget {
  final AppController controller;

  const _TraktDeviceAuthDialog({required this.controller});

  @override
  State<_TraktDeviceAuthDialog> createState() => _TraktDeviceAuthDialogState();
}

class _TraktDeviceAuthDialogState extends State<_TraktDeviceAuthDialog> {
  TraktDeviceCodeSession? _session;
  Timer? _countdownTimer;
  Timer? _pollTimer;
  int _remainingSeconds = 0;
  int _currentIntervalSec = 5;
  bool _loading = true;
  bool _done = false;
  String? _error;
  String _statusLine = 'Trakt cihaz kodu isteniyor...';

  @override
  void initState() {
    super.initState();
    _startFlow();
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _startFlow() async {
    _countdownTimer?.cancel();
    _pollTimer?.cancel();
    setState(() {
      _loading = true;
      _done = false;
      _error = null;
      _statusLine = 'Trakt cihaz kodu isteniyor...';
    });

    try {
      final session = await widget.controller.trakt.requestDeviceCode();
      if (!mounted) return;
      setState(() {
        _session = session;
        _remainingSeconds = session.remainingSeconds;
        _currentIntervalSec =
            session.intervalSeconds < 3 ? 3 : session.intervalSeconds;
        _loading = false;
        _statusLine =
            'Tarayıcıdan kodu onayladığınızda otomatik olarak giriş yapılacak...';
      });

      _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || _session == null) return;
        final left = _session!.remainingSeconds;
        setState(() => _remainingSeconds = left);
        if (left <= 0) {
          _countdownTimer?.cancel();
          _pollTimer?.cancel();
          setState(() {
            _error = 'Cihaz kodunun süresi doldu. Yeni kod üretebilirsiniz.';
          });
        }
      });

      _scheduleNextPoll();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  void _scheduleNextPoll() {
    _pollTimer?.cancel();
    if (!mounted || _session == null || _done) return;
    _pollTimer = Timer(Duration(seconds: _currentIntervalSec), _pollOnce);
  }

  Future<void> _pollOnce() async {
    final session = _session;
    if (!mounted || session == null || _done) return;

    final res = await widget.controller.trakt.pollDeviceTokenOnce(session);
    if (!mounted) return;

    switch (res.outcome) {
      case TraktPollOutcome.authorized:
        _done = true;
        _countdownTimer?.cancel();
        _pollTimer?.cancel();
        setState(() {
          _statusLine = 'Trakt bağlandı! Sıradaki bölümler eşitleniyor...';
        });
        unawaited(widget.controller.trakt.syncUpNext());
        await Future<void>.delayed(const Duration(milliseconds: 700));
        if (mounted) Navigator.of(context).pop();
        return;
      case TraktPollOutcome.pending:
        _scheduleNextPoll();
        return;
      case TraktPollOutcome.slowDown:
        _currentIntervalSec = res.retryAfterSeconds != null
            ? res.retryAfterSeconds!.clamp(5, 30)
            : (_currentIntervalSec + 3).clamp(5, 30);
        setState(() {
          _statusLine =
              'Onay bekleniyor (sorgu aralığı $_currentIntervalSec sn)...';
        });
        _scheduleNextPoll();
        return;
      case TraktPollOutcome.expired:
      case TraktPollOutcome.denied:
      case TraktPollOutcome.failed:
        _countdownTimer?.cancel();
        _pollTimer?.cancel();
        setState(() {
          _error = res.message ?? 'Yetkilendirme tamamlanamadı.';
        });
        return;
    }
  }

  static String _fmtCountdown(int sec) {
    final m = (sec ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    return AlertDialog(
      backgroundColor: AuraColors.bgSurface,
      title: const Row(
        children: [
          Icon(Icons.tv_rounded, color: AuraColors.accentCyan),
          SizedBox(width: 10),
          Expanded(child: Text('Trakt.tv Cihaz Eşleştirme')),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (_loading) ...[
              const SizedBox(height: 16),
              const CircularProgressIndicator(),
              const SizedBox(height: 14),
              Text(_statusLine, textAlign: TextAlign.center),
            ] else if (_error != null) ...[
              const Icon(
                Icons.error_outline_rounded,
                size: 40,
                color: AuraColors.danger,
              ),
              const SizedBox(height: 10),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AuraColors.danger),
              ),
            ] else if (session != null) ...[
              const Text(
                'Telefonunuzdan veya bilgisayarınızdan şu adrese gidin:',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: AuraColors.textSecondary),
              ),
              const SizedBox(height: 8),
              SelectableText(
                session.verificationUrl,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: AuraColors.accentCyan,
                ),
              ),
              const SizedBox(height: 16),
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
                decoration: BoxDecoration(
                  color: AuraColors.bgElevated,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: AuraColors.accentCyan.withValues(alpha: 0.6),
                    width: 1.5,
                  ),
                ),
                child: Column(
                  children: [
                    SelectableText(
                      session.userCode,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 32,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 6,
                        color: AuraColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Kalan süre: ${_fmtCountdown(_remainingSeconds)}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AuraColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Text(
                _statusLine,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 12,
                  color: AuraColors.textSecondary,
                ),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: session.userCode));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Trakt aktivasyon kodu panoya kopyalandı.'),
                    ),
                  );
                },
                icon: const Icon(Icons.copy_rounded, size: 16),
                label: const Text('Kodu Kopyala'),
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (_error != null)
          FilledButton.tonal(
            onPressed: _startFlow,
            child: const Text('Yeni Kod Al'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Kapat'),
        ),
      ],
    );
  }
}
