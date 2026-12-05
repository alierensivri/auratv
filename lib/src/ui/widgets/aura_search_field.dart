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
  final bool? tvTwoStageFocus;

  /// Google TV / Android TV diyalog tabanlı arama modunu açıkça zorlar.
  /// `true` olduğunda ana ekranda satır içi `TextField` oluşturulmaz; arama çubuğu
  /// odaklanabilir bir buton olarak davranır ve OK/Select ile TV Arama Diyaloğu açar.
  /// `null` ise [AuraTvModeScope] üzerinden gerçek Android TV / kullanıcı ayarı okunur.
  final bool? tvMode;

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
    this.tvMode,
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
  bool _useTvDialog = false;
  bool _tvDialogOpen = false;
  int _composingWaitRetries = 0;
  String _lastObservedText = '';
  String _lastSubmittedText = '';

  TextEditingController get _ctrl =>
      widget.controller ?? (_internalController ??= TextEditingController());
  FocusNode get _textFocusNode =>
      widget.focusNode ?? (_internalTextFocusNode ??= FocusNode());

  bool _resolveTvDialogMode(BuildContext context) {
    if (widget.tvMode != null) return widget.tvMode!;
    if (widget.tvTwoStageFocus != null) return false;
    return AuraTvModeScope.isTvModeOf(context);
  }

  bool _resolveTwoStageMode(BuildContext context) {
    if (_resolveTvDialogMode(context)) return false;
    if (widget.tvTwoStageFocus != null) return widget.tvTwoStageFocus!;
    return false;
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

    if (widget.tvMode == true) {
      _useTvDialog = true;
      _textFocusNode.canRequestFocus = false;
    } else if (widget.tvTwoStageFocus == true) {
      _useTwoStage = true;
      _textFocusNode.canRequestFocus = false;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextTvDialog = _resolveTvDialogMode(context);
    final nextTwoStage = _resolveTwoStageMode(context);
    if (nextTvDialog != _useTvDialog || nextTwoStage != _useTwoStage) {
      _useTvDialog = nextTvDialog;
      _useTwoStage = nextTwoStage;
      if (_useTvDialog || (_useTwoStage && !_isEditing)) {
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
    final nextTvDialog = _resolveTvDialogMode(context);
    final nextTwoStage = _resolveTwoStageMode(context);
    if (nextTvDialog != _useTvDialog || nextTwoStage != _useTwoStage) {
      _useTvDialog = nextTvDialog;
      _useTwoStage = nextTwoStage;
      _textFocusNode.canRequestFocus =
          !_useTvDialog && (!_useTwoStage || _isEditing);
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
    final hasFocus = _boxFocusNode.hasFocus;
    if (mounted && _boxFocused != hasFocus) {
      setState(() => _boxFocused = hasFocus);
      if (hasFocus && _useTvDialog) {
        Scrollable.ensureVisible(
          context,
          alignment: 0.2,
          duration: const Duration(milliseconds: 120),
        );
      }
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
    if (_useTvDialog || _useTwoStage) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _boxFocusNode.requestFocus();
      });
    }
  }

  Future<void> _openTvSearchDialog() async {
    if (_tvDialogOpen || !mounted) return;
    _tvDialogOpen = true;
    final submitted = await showDialog<String>(
      context: context,
      barrierDismissible: true,
      builder: (dlgCtx) => _TvSearchDialog(
        initialQuery: _ctrl.text,
        hintText: widget.hintText,
        voicePrompt: widget.voicePrompt,
        voiceService: widget.voiceService,
      ),
    );
    _tvDialogOpen = false;
    if (!mounted) return;

    if (submitted != null) {
      _autoSubmitTimer?.cancel();
      _dictationSessionActive = false;
      final cleaned = VoiceSearchService.sanitizeDictatedQuery(submitted);
      _setTextProgrammatically(cleaned);
      _lastSubmittedText = cleaned;
      widget.onChanged?.call(cleaned);
      if (cleaned.isEmpty) {
        widget.onCleared?.call();
      } else {
        widget.onSubmitted?.call(cleaned);
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _boxFocusNode.requestFocus();
    });
  }

  Future<void> _triggerVoiceSearch() async {
    if (_listening) return;
    // Windows'ta Win + H diktesi için metin kutusu odaklı olmalı;
    // Android / Google TV'de sistem sesli arama penceresi açılacağı için klavyeyi açma!
    if (!kIsWeb && Platform.isWindows && !_useTwoStage && !_useTvDialog) {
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
    if (_useTvDialog) {
      final key = event.logicalKey;
      if (key == LogicalKeyboardKey.select ||
          key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter ||
          key == LogicalKeyboardKey.gameButtonA ||
          key == LogicalKeyboardKey.space) {
        unawaited(_openTvSearchDialog());
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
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
    final tvDialogMode = _resolveTvDialogMode(context);
    if (tvDialogMode != _useTvDialog) {
      _useTvDialog = tvDialogMode;
    }
    final hasText = _ctrl.text.isNotEmpty;
    final btnSize = widget.dense ? 42.0 : 48.0;
    final boxCanFocus = _useTvDialog || (_useTwoStage && !_isEditing);

    final Widget primarySearchSlot;
    if (_useTvDialog) {
      primarySearchSlot = Focus(
        focusNode: _boxFocusNode,
        onKeyEvent: _handleBoxKeyEvent,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: _openTvSearchDialog,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            height: btnSize,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: AuraColors.bgElevated,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _boxFocused
                    ? AuraColors.accentCyan
                    : Colors.white.withValues(alpha: 0.14),
                width: _boxFocused ? 2.5 : 1.0,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.search_rounded,
                  size: 20,
                  color: _boxFocused
                      ? AuraColors.accentCyan
                      : AuraColors.textSecondary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    hasText ? _ctrl.text : widget.hintText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: widget.dense ? 13.5 : 14.5,
                      fontWeight: hasText ? FontWeight.w600 : FontWeight.w400,
                      color: hasText
                          ? AuraColors.textPrimary
                          : AuraColors.textSecondary,
                    ),
                  ),
                ),
                if (_boxFocused) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AuraColors.accentCyan.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Text(
                      'OK',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        color: AuraColors.accentCyan,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    } else {
      primarySearchSlot = Focus(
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
                  ? Border.all(color: AuraColors.accentCyan, width: 2.5)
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
      );
    }

    return Row(
      children: [
        Expanded(child: primarySearchSlot),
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
                    width: _clearFocused ? 2.5 : 1,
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
                  width: _micFocused ? 2.5 : 1,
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

class _TvSearchDialog extends StatefulWidget {
  final String initialQuery;
  final String hintText;
  final String voicePrompt;
  final VoiceSearchService voiceService;

  const _TvSearchDialog({
    required this.initialQuery,
    required this.hintText,
    required this.voicePrompt,
    required this.voiceService,
  });

  @override
  State<_TvSearchDialog> createState() => _TvSearchDialogState();
}

class _TvSearchDialogState extends State<_TvSearchDialog> {
  late final TextEditingController _textCtrl;
  final FocusNode _inputFocus = FocusNode(debugLabel: 'TvSearchDialogInput');
  bool _listening = false;

  @override
  void initState() {
    super.initState();
    _textCtrl = TextEditingController(text: widget.initialQuery);
    _textCtrl.selection = TextSelection.collapsed(
      offset: _textCtrl.text.length,
    );
  }

  @override
  void dispose() {
    _inputFocus.dispose();
    _textCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.of(context).pop(_textCtrl.text);
  }

  Future<void> _startVoice() async {
    if (_listening) return;
    setState(() => _listening = true);
    try {
      final res = await widget.voiceService.startVoiceSearch(
        prompt: widget.voicePrompt,
      );
      if (!mounted) return;
      if (res.hasText) {
        Navigator.of(context).pop(res.text!);
      }
    } finally {
      if (mounted) setState(() => _listening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.escape ||
            key == LogicalKeyboardKey.goBack) {
          Navigator.of(context).pop();
          return KeyEventResult.handled;
        }
        // Ekran klavyesi açıkken veya kapalıyken D-Pad yön/OK tuşlarını yutma!
        return KeyEventResult.ignored;
      },
      child: AlertDialog(
        backgroundColor: AuraColors.bgSurface,
        title: Row(
          children: [
            const Icon(Icons.search_rounded, color: AuraColors.accentCyan),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                widget.hintText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DpadTextFieldEscape(
                child: TextField(
                  controller: _textCtrl,
                  focusNode: _inputFocus,
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _submit(),
                  decoration: InputDecoration(
                    hintText: widget.hintText,
                    prefixIcon: const Icon(Icons.keyboard_alt_outlined),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.end,
                children: [
                  OutlinedButton.icon(
                    onPressed: _listening ? null : _startVoice,
                    icon: const Icon(Icons.mic_rounded, size: 18),
                    label: Text(_listening ? 'Dinleniyor...' : 'Sesli Ara'),
                  ),
                  if (_textCtrl.text.isNotEmpty)
                    OutlinedButton.icon(
                      onPressed: () {
                        setState(() => _textCtrl.clear());
                        _inputFocus.requestFocus();
                      },
                      icon: const Icon(Icons.clear_rounded, size: 18),
                      label: const Text('Temizle'),
                    ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('İptal'),
                  ),
                  FilledButton.icon(
                    onPressed: _submit,
                    icon: const Icon(Icons.search_rounded, size: 18),
                    label: const Text('Ara'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
