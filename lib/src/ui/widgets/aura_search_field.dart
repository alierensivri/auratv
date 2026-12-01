import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/voice_search_service.dart';
import '../theme/aura_theme.dart';

/// Google TV / Android TV'de klavye kapalıyken (`viewInsets.bottom == 0`)
/// tek satırlık `TextField` içinden yukarı/aşağı yön tuşlarıyla çıkılmasını
/// sağlayan hafif odak koruyucu. Klavye açıkken tüm tuşları IME'ye bırakır.
class DpadTextFieldEscape extends StatelessWidget {
  final Widget child;

  const DpadTextFieldEscape({
    super.key,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        if (MediaQuery.viewInsetsOf(context).bottom > 0) {
          return KeyEventResult.ignored;
        }
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.arrowUp) {
          FocusScope.of(context).focusInDirection(TraversalDirection.up);
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.arrowDown) {
          FocusScope.of(context).focusInDirection(TraversalDirection.down);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: child,
    );
  }
}

/// Android dokunmatik, Google TV D-Pad ve Windows fare/klavye uyumlu,
/// yerel sesli yazma (`Icons.mic_rounded`) ve temizle butonlu arama kutusu.
///
/// - **Google TV / Android TV (İki Aşamalı Odak):** D-Pad yön tuşları dış
///   arama kapsayıcısında gezer; içteki `TextField` varsayılan olarak odak
///   almaz, böylece ekran klavyesi istemsiz açılmaz ve odak tuzağı oluşmaz.
///   Kullanıcı OK / Select / Enter ile yazma moduna girer, Back / Escape veya
///   Ara tuşuyla dış kapsayıcıya geri döner. Temizle ve Mikrofon butonları
///   `TextField` dışında bağımsız kardeş odak düğümleri olarak yer alır.
/// - **Dokunmatik / Windows Fare:** Tek tıkla doğrudan yazma moduna geçer.
/// - **Windows `Win + H` Dikte:** Enter gelmese bile metin durduktan
///   [autoSubmitDebounce] (650 ms) sonra sondaki noktalamayı temizleyip
///   aramayı otomatik tetikler.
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

  /// Testler veya özel ekranlar için iki aşamalı TV odak davranışını açıkça zorlar.
  /// `null` ise Android geniş ekran (Google TV / Android TV Box) otomatik algılanır.
  final bool? tvTwoStageFocus;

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
    this.tvTwoStageFocus,
  });

  @override
  State<AuraSearchField> createState() => _AuraSearchFieldState();
}

class _AuraSearchFieldState extends State<AuraSearchField> {
  TextEditingController? _internalController;
  FocusNode? _internalTextFocusNode;
  late final FocusNode _boxFocusNode;
  late final FocusNode _clearFocusNode;
  late final FocusNode _micFocusNode;
  Timer? _autoSubmitTimer;

  bool _listening = false;
  bool _dictationSessionActive = false;
  bool _updatingInternally = false;
  bool _isEditing = false;
  bool _textWasFocused = false;
  bool _boxFocused = false;
  bool _clearFocused = false;
  bool _micFocused = false;
  bool _useTwoStage = false;
  int _composingWaitRetries = 0;
  String _lastObservedText = '';
  String _lastSubmittedText = '';

  TextEditingController get _ctrl =>
      widget.controller ?? (_internalController ??= TextEditingController());
  FocusNode get _textFocusNode =>
      widget.focusNode ?? (_internalTextFocusNode ??= FocusNode());

  bool _resolveTwoStageMode(BuildContext context) {
    if (widget.tvTwoStageFocus != null) return widget.tvTwoStageFocus!;
    return !kIsWeb &&
        Platform.isAndroid &&
        MediaQuery.sizeOf(context).width >= 600;
  }

  @override
  void initState() {
    super.initState();
    _boxFocusNode = FocusNode(debugLabel: 'AuraSearchBox');
    _clearFocusNode = FocusNode(debugLabel: 'AuraSearchClear');
    _micFocusNode = FocusNode(debugLabel: 'AuraSearchMic');

    _lastObservedText = _ctrl.text;
    _ctrl.addListener(_onControllerChanged);
    _textFocusNode.addListener(_onTextFocusChanged);
    _boxFocusNode.addListener(_onBoxFocusChanged);
    _clearFocusNode.addListener(_onClearFocusChanged);
    _micFocusNode.addListener(_onMicFocusChanged);

    if (widget.tvTwoStageFocus == true) {
      _useTwoStage = true;
      _textFocusNode.canRequestFocus = false;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextTwoStage = _resolveTwoStageMode(context);
    if (nextTwoStage != _useTwoStage) {
      _useTwoStage = nextTwoStage;
      if (_useTwoStage && !_isEditing) {
        _textFocusNode.canRequestFocus = false;
      } else {
        _textFocusNode.canRequestFocus = true;
      }
    }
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
    if (oldWidget.focusNode != widget.focusNode) {
      (oldWidget.focusNode ?? _internalTextFocusNode)
          ?.removeListener(_onTextFocusChanged);
      _textFocusNode.addListener(_onTextFocusChanged);
    }
    final nextTwoStage = _resolveTwoStageMode(context);
    if (nextTwoStage != _useTwoStage) {
      _useTwoStage = nextTwoStage;
      _textFocusNode.canRequestFocus = !_useTwoStage || _isEditing;
    }
  }

  @override
  void dispose() {
    _autoSubmitTimer?.cancel();
    _ctrl.removeListener(_onControllerChanged);
    _textFocusNode.removeListener(_onTextFocusChanged);
    _boxFocusNode.removeListener(_onBoxFocusChanged);
    _clearFocusNode.removeListener(_onClearFocusChanged);
    _micFocusNode.removeListener(_onMicFocusChanged);
    _internalController?.dispose();
    _internalTextFocusNode?.dispose();
    _boxFocusNode.dispose();
    _clearFocusNode.dispose();
    _micFocusNode.dispose();
    super.dispose();
  }

  void _onBoxFocusChanged() {
    if (mounted && _boxFocused != _boxFocusNode.hasFocus) {
      setState(() => _boxFocused = _boxFocusNode.hasFocus);
    }
  }

  void _onClearFocusChanged() {
    if (mounted && _clearFocused != _clearFocusNode.hasFocus) {
      setState(() => _clearFocused = _clearFocusNode.hasFocus);
    }
  }

  void _onMicFocusChanged() {
    if (mounted && _micFocused != _micFocusNode.hasFocus) {
      setState(() => _micFocused = _micFocusNode.hasFocus);
    }
  }

  void _onTextFocusChanged() {
    final hasFocus = _textFocusNode.hasFocus;
    if (_textWasFocused && !hasFocus && _useTwoStage && _isEditing) {
      if (mounted) {
        setState(() {
          _isEditing = false;
          _textFocusNode.canRequestFocus = false;
        });
      }
    }
    _textWasFocused = hasFocus;
  }

  void _enterEditMode() {
    if (_useTwoStage) {
      if (!_isEditing) {
        setState(() {
          _isEditing = true;
          _textFocusNode.canRequestFocus = true;
        });
      } else {
        _textFocusNode.canRequestFocus = true;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_isEditing) return;
        _textFocusNode.requestFocus();
      });
    } else {
      _textFocusNode.canRequestFocus = true;
      _textFocusNode.requestFocus();
    }
  }

  void _exitEditMode({required bool restoreBoxFocus}) {
    if (!_useTwoStage) {
      if (_textFocusNode.hasFocus) _textFocusNode.unfocus();
      return;
    }
    if (_textFocusNode.hasFocus) {
      _textFocusNode.unfocus();
    }
    if (_isEditing) {
      setState(() {
        _isEditing = false;
        _textFocusNode.canRequestFocus = false;
      });
    } else {
      _textFocusNode.canRequestFocus = false;
    }
    if (restoreBoxFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _isEditing) return;
        _boxFocusNode.requestFocus();
      });
    }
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
    if (_useTwoStage && _isEditing) {
      _exitEditMode(restoreBoxFocus: true);
    }
  }

  void _handleClear() {
    _autoSubmitTimer?.cancel();
    _dictationSessionActive = false;
    _lastSubmittedText = '';
    _setTextProgrammatically('');
    widget.onChanged?.call('');
    widget.onCleared?.call();
    if (_useTwoStage) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _boxFocusNode.requestFocus();
      });
    }
  }

  Future<void> _triggerVoiceSearch() async {
    if (_listening) return;
    // Windows'ta Win + H diktesi için metin kutusu odaklı olmalı;
    // Android / Google TV'de sistem sesli arama penceresi açılacağı için klavyeyi açma!
    if (!kIsWeb && Platform.isWindows && !_useTwoStage) {
      _textFocusNode.requestFocus();
    }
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
        _textFocusNode.canRequestFocus = true;
        _textFocusNode.requestFocus();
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

  KeyEventResult _handleBoxKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (!_useTwoStage || _isEditing) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.gameButtonA ||
        key == LogicalKeyboardKey.space) {
      _enterEditMode();
      return KeyEventResult.handled;
    }
    // Yön tuşları (arrowUp/Down/Left/Right) Flutter odak gezicisine bırakılır;
    // sağ ok doğrudan kardeş Temizle / Mikrofon butonuna geçer.
    return KeyEventResult.ignored;
  }

  KeyEventResult _handleTextFieldKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;

    // Ekran klavyesi (IME) açıkken yön tuşları ve OK/Select kesinlikle yutulmaz.
    if (keyboardOpen) {
      if (_useTwoStage &&
          _isEditing &&
          (key == LogicalKeyboardKey.escape ||
              key == LogicalKeyboardKey.goBack)) {
        _exitEditMode(restoreBoxFocus: true);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (_useTwoStage &&
        _isEditing &&
        (key == LogicalKeyboardKey.escape ||
            key == LogicalKeyboardKey.goBack)) {
      _exitEditMode(restoreBoxFocus: true);
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowUp) {
      final moved =
          FocusScope.of(context).focusInDirection(TraversalDirection.up);
      if (!moved && _useTwoStage && _isEditing) {
        _exitEditMode(restoreBoxFocus: true);
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowDown) {
      final moved =
          FocusScope.of(context).focusInDirection(TraversalDirection.down);
      if (!moved && _useTwoStage && _isEditing) {
        _exitEditMode(restoreBoxFocus: true);
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.arrowRight) {
      final sel = _ctrl.selection;
      final atEnd = !sel.isValid ||
          (sel.isCollapsed && sel.baseOffset >= _ctrl.text.length);
      if (atEnd) {
        if (_ctrl.text.isNotEmpty) {
          _clearFocusNode.requestFocus();
        } else {
          _micFocusNode.requestFocus();
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.arrowLeft) {
      final sel = _ctrl.selection;
      final atStart =
          !sel.isValid || (sel.isCollapsed && sel.baseOffset <= 0);
      if (atStart) {
        final moved =
            FocusScope.of(context).focusInDirection(TraversalDirection.left);
        if (!moved && _useTwoStage && _isEditing) {
          _exitEditMode(restoreBoxFocus: true);
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final hasText = _ctrl.text.isNotEmpty;
    final btnSize = widget.dense ? 42.0 : 48.0;
    final boxCanFocus = _useTwoStage && !_isEditing;

    return Row(
      children: [
        Expanded(
          child: Focus(
            focusNode: _boxFocusNode,
            canRequestFocus: boxCanFocus,
            onKeyEvent: _handleBoxKeyEvent,
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _enterEditMode,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: _boxFocused && boxCanFocus
                      ? Border.all(color: AuraColors.accentCyan, width: 2)
                      : null,
                ),
                child: Focus(
                  canRequestFocus: false,
                  onKeyEvent: _handleTextFieldKeyEvent,
                  child: IgnorePointer(
                    ignoring: boxCanFocus,
                    child: TextField(
                      controller: _ctrl,
                      focusNode: _textFocusNode,
                      canRequestFocus: !boxCanFocus,
                      readOnly: boxCanFocus,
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
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (hasText) ...[
          const SizedBox(width: 6),
          SizedBox(
            height: btnSize,
            width: btnSize,
            child: IconButton.filledTonal(
              focusNode: _clearFocusNode,
              tooltip: 'Temizle',
              onPressed: _handleClear,
              style: IconButton.styleFrom(
                backgroundColor: AuraColors.bgElevated,
                foregroundColor: _clearFocused
                    ? AuraColors.accentCyan
                    : AuraColors.textSecondary,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(
                    color: _clearFocused
                        ? AuraColors.accentCyan
                        : AuraColors.accent.withValues(alpha: 0.25),
                    width: _clearFocused ? 2 : 1,
                  ),
                ),
              ),
              icon: const Icon(Icons.clear_rounded, size: 19),
            ),
          ),
        ],
        const SizedBox(width: 8),
        SizedBox(
          height: btnSize,
          width: btnSize,
          child: IconButton.filledTonal(
            focusNode: _micFocusNode,
            tooltip: 'Sesli Arama',
            onPressed: _listening ? null : _triggerVoiceSearch,
            style: IconButton.styleFrom(
              backgroundColor: _listening
                  ? AuraColors.accentCyan.withValues(alpha: 0.25)
                  : AuraColors.bgElevated,
              foregroundColor: (_listening || _micFocused)
                  ? AuraColors.accentCyan
                  : AuraColors.textPrimary,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(
                  color: (_listening || _micFocused)
                      ? AuraColors.accentCyan
                      : AuraColors.accent.withValues(alpha: 0.25),
                  width: _micFocused ? 2 : 1,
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
