import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../services/voice_search_service.dart';
import '../theme/aura_theme.dart';

/// Android dokunmatik, Google TV D-Pad ve Windows fare/klavye uyumlu,
/// yerel sesli yazma (`Icons.mic_rounded`) butonlu yeniden kullanılabilir arama kutusu.
///
/// Windows `Win + H` sesli dikte akışı Enter tuşu göndermediği için, metin
/// değişimi durduktan [autoSubmitDebounce] (varsayılan 650 ms) sonra
/// composing kapanmışsa sondaki dikte noktalamasını temizleyip aramayı
/// otomatik olarak tetikler.
class AuraSearchField extends StatefulWidget {
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final String hintText;
  final String voicePrompt;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onCleared;
  final bool dense;
  final Duration autoSubmitDebounce;
  final VoiceSearchService voiceService;

  const AuraSearchField({
    super.key,
    this.controller,
    this.focusNode,
    required this.hintText,
    this.voicePrompt = 'Film, dizi veya kanal arayın...',
    this.onChanged,
    this.onSubmitted,
    this.onCleared,
    this.dense = false,
    this.autoSubmitDebounce = const Duration(milliseconds: 650),
    this.voiceService = VoiceSearchService.instance,
  });

  @override
  State<AuraSearchField> createState() => _AuraSearchFieldState();
}

class _AuraSearchFieldState extends State<AuraSearchField> {
  TextEditingController? _internalController;
  FocusNode? _internalFocusNode;
  Timer? _autoSubmitTimer;

  bool _listening = false;
  bool _dictationSessionActive = false;
  bool _updatingInternally = false;
  int _composingWaitRetries = 0;
  String _lastObservedText = '';
  String _lastSubmittedText = '';

  TextEditingController get _ctrl =>
      widget.controller ?? (_internalController ??= TextEditingController());
  FocusNode get _focusNode =>
      widget.focusNode ?? (_internalFocusNode ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _lastObservedText = _ctrl.text;
    _ctrl.addListener(_onControllerChanged);
  }

  @override
  void didUpdateWidget(covariant AuraSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      (oldWidget.controller ?? _internalController)
          ?.removeListener(_onControllerChanged);
      _lastObservedText = _ctrl.text;
      _ctrl.addListener(_onControllerChanged);
    }
  }

  @override
  void dispose() {
    _autoSubmitTimer?.cancel();
    _ctrl.removeListener(_onControllerChanged);
    _internalController?.dispose();
    _internalFocusNode?.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
    if (_updatingInternally) return;

    final currentText = _ctrl.text;
    if (currentText == _lastObservedText) return;
    _lastObservedText = currentText;

    _autoSubmitTimer?.cancel();
    _composingWaitRetries = 0;

    if (currentText.trim().isEmpty) {
      _lastSubmittedText = '';
      return;
    }

    if (_dictationSessionActive || widget.onSubmitted != null) {
      _autoSubmitTimer = Timer(
        widget.autoSubmitDebounce,
        _commitDebouncedSearch,
      );
    }
  }

  void _commitDebouncedSearch() {
    if (!mounted) return;
    final value = _ctrl.value;
    if (!value.composing.isCollapsed && _composingWaitRetries < 4) {
      _composingWaitRetries++;
      _autoSubmitTimer = Timer(
        const Duration(milliseconds: 200),
        _commitDebouncedSearch,
      );
      return;
    }

    final raw = value.text;
    final cleaned = VoiceSearchService.sanitizeDictatedQuery(raw);
    if (cleaned.isEmpty) return;

    // Sesli dikte aktifse metin kutusundaki sondaki noktalama/boşluğu da görsel olarak temizle
    if (_dictationSessionActive && cleaned != raw) {
      _setTextProgrammatically(cleaned);
      widget.onChanged?.call(cleaned);
    } else if (cleaned != raw.trim()) {
      widget.onChanged?.call(cleaned);
    }

    if (cleaned != _lastSubmittedText) {
      _lastSubmittedText = cleaned;
      widget.onSubmitted?.call(cleaned);
    }
  }

  void _setTextProgrammatically(String text) {
    _updatingInternally = true;
    try {
      _ctrl.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      _lastObservedText = text;
    } finally {
      _updatingInternally = false;
    }
  }

  void _handleManualSubmit(String raw) {
    _autoSubmitTimer?.cancel();
    final cleaned = VoiceSearchService.sanitizeDictatedQuery(raw);
    if (_dictationSessionActive && cleaned != raw) {
      _setTextProgrammatically(cleaned);
      widget.onChanged?.call(cleaned);
    }
    _lastSubmittedText = cleaned;
    widget.onSubmitted?.call(cleaned);
  }

  Future<void> _triggerVoiceSearch() async {
    if (_listening) return;
    _focusNode.requestFocus();
    setState(() => _listening = true);
    try {
      final result = await widget.voiceService.startVoiceSearch(
        prompt: widget.voicePrompt,
      );
      if (!mounted) return;
      if (result.hasText) {
        _autoSubmitTimer?.cancel();
        _dictationSessionActive = false;
        final recognized = VoiceSearchService.sanitizeDictatedQuery(
          result.text!,
        );
        if (recognized.isEmpty) return;
        _setTextProgrammatically(recognized);
        _lastSubmittedText = recognized;
        widget.onChanged?.call(recognized);
        widget.onSubmitted?.call(recognized);
      } else if (result.status == VoiceSearchStatus.windowsDictationTriggered) {
        _dictationSessionActive = true;
        _focusNode.requestFocus();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 2),
            content: Text(
              result.message ?? VoiceSearchService.windowsHintMessage,
            ),
          ),
        );
      } else if (result.status == VoiceSearchStatus.unavailable &&
          result.message != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 3),
            content: Text(result.message!),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _listening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasText = _ctrl.text.isNotEmpty;
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: _ctrl,
            focusNode: _focusNode,
            textInputAction: TextInputAction.search,
            onChanged: (raw) {
              final forwarded = _dictationSessionActive
                  ? VoiceSearchService.sanitizeDictatedQuery(raw)
                  : raw;
              widget.onChanged?.call(forwarded);
            },
            onSubmitted: _handleManualSubmit,
            decoration: InputDecoration(
              hintText: widget.hintText,
              isDense: widget.dense,
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: hasText
                  ? IconButton(
                      tooltip: 'Temizle',
                      onPressed: () {
                        _autoSubmitTimer?.cancel();
                        _dictationSessionActive = false;
                        _lastSubmittedText = '';
                        _setTextProgrammatically('');
                        widget.onChanged?.call('');
                        widget.onCleared?.call();
                      },
                      icon: const Icon(Icons.clear_rounded, size: 18),
                    )
                  : null,
            ),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          height: widget.dense ? 42 : 48,
          width: widget.dense ? 42 : 48,
          child: IconButton.filledTonal(
            tooltip: 'Sesli Arama',
            onPressed: _listening ? null : _triggerVoiceSearch,
            style: IconButton.styleFrom(
              backgroundColor: _listening
                  ? AuraColors.accentCyan.withValues(alpha: 0.25)
                  : AuraColors.bgElevated,
              foregroundColor:
                  _listening ? AuraColors.accentCyan : AuraColors.textPrimary,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(
                  color: _listening
                      ? AuraColors.accentCyan
                      : AuraColors.accent.withValues(alpha: 0.25),
                ),
              ),
            ),
            icon: _listening
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.mic_rounded, size: 20),
          ),
        ),
      ],
    );
  }
}
