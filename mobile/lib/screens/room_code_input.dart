import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../design/denge_theme.dart';
import '../network/protocol.dart';

/// Altı karakterli oda kodu girişi (Aşama 4.1): her karakter ayrı bir
/// hücrede görünür (3 + 3 gruplu). Girdiyi görünmez bir [TextField] alır;
/// böylece klavye, yapıştırma ve erişilebilirlik (etiket, değer) standart
/// metin alanıyla aynıdır. Yalnızca harf ve rakam kabul edilir, küçük harfler
/// büyütülür.
class RoomCodeInput extends StatefulWidget {
  const RoomCodeInput({
    super.key,
    required this.controller,
    this.fieldKey,
    this.enabled = true,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final Key? fieldKey;
  final bool enabled;
  final ValueChanged<String>? onSubmitted;

  @override
  State<RoomCodeInput> createState() => _RoomCodeInputState();
}

class _RoomCodeInputState extends State<RoomCodeInput> {
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
    _focus.addListener(_changed);
  }

  @override
  void didUpdateWidget(covariant RoomCodeInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _focus.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final code = widget.controller.text;
    final focused = _focus.hasFocus && widget.enabled;
    final cells = <Widget>[];
    for (var i = 0; i < kRoomCodeLength; i++) {
      if (i > 0) cells.add(SizedBox(width: i == kRoomCodeLength ~/ 2 ? DengeSpacing.md : DengeSpacing.xs - 2));
      cells.add(Expanded(
        child: _Cell(
          char: i < code.length ? code[i] : null,
          active: focused && (i == code.length || (i == kRoomCodeLength - 1 && code.length == kRoomCodeLength)),
          enabled: widget.enabled,
        ),
      ));
    }
    return SizedBox(
      height: 58,
      child: Stack(
        children: [
          Positioned.fill(child: ExcludeSemantics(child: Row(children: cells))),
          Positioned.fill(
            child: Opacity(
              opacity: 0,
              alwaysIncludeSemantics: true,
              child: TextField(
                key: widget.fieldKey,
                controller: widget.controller,
                focusNode: _focus,
                enabled: widget.enabled,
                showCursor: false,
                autocorrect: false,
                enableSuggestions: false,
                textCapitalization: TextCapitalization.characters,
                keyboardType: TextInputType.visiblePassword,
                textInputAction: TextInputAction.go,
                maxLength: kRoomCodeLength,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp('[A-Za-z0-9]')),
                  const _UpperCaseFormatter(),
                  LengthLimitingTextInputFormatter(kRoomCodeLength),
                ],
                decoration: const InputDecoration(
                  labelText: 'Oda kodu (6 karakter)',
                  border: InputBorder.none,
                  counterText: '',
                ),
                onSubmitted: widget.onSubmitted,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Cell extends StatelessWidget {
  const _Cell({required this.char, required this.active, required this.enabled});

  final String? char;
  final bool active;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final filled = char != null;
    final border = active
        ? DengeColors.textPrimary
        : filled
            ? DengeColors.outline
            : DengeColors.outlineSoft;
    return Container(
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: enabled ? DengeColors.surfaceLow : DengeColors.surfaceLowest,
        borderRadius: BorderRadius.circular(DengeRadii.sm),
        border: Border.all(color: border, width: active ? 2 : 1),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            char ?? '–',
            textScaler: TextScaler.noScaling,
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w800,
              color: filled
                  ? (enabled ? DengeColors.textPrimary : DengeColors.textMuted)
                  : DengeColors.outline,
            ),
          ),
        ),
      ),
    );
  }
}

class _UpperCaseFormatter extends TextInputFormatter {
  const _UpperCaseFormatter();

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) =>
      newValue.copyWith(text: newValue.text.toUpperCase());
}
