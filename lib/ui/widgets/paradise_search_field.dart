import 'package:flutter/material.dart';

import 'package:paradise/ui/paradise_tokens.dart';
import 'package:paradise/ui/widgets/paradise_text_field.dart';

// Paradise search field: a text field with a search icon and a
// clear button. The clear button only appears while there is
// text, and it carries a semantic label.

/// A search field with a clear action.
class ParadiseSearchField extends StatefulWidget {
  const ParadiseSearchField({
    super.key,
    required this.controller,
    this.hint,
    this.onChanged,
    this.onSubmitted,
    this.semanticLabel,
  });

  final TextEditingController controller;
  final String? hint;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final String? semanticLabel;

  @override
  State<ParadiseSearchField> createState() => _ParadiseSearchFieldState();
}

class _ParadiseSearchFieldState extends State<ParadiseSearchField> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onTextChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChanged);
    super.dispose();
  }

  void _onTextChanged() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final hasText = widget.controller.text.isNotEmpty;
    return ParadiseTextField(
      controller: widget.controller,
      hint: widget.hint ?? 'جستجو',
      prefixIcon: Icons.search_outlined,
      suffixIcon: hasText
          ? IconButton(
              icon: const Icon(
                Icons.clear,
                size: ParadiseIconSizes.md,
              ),
              tooltip: 'پاک کردن جستجو',
              onPressed: () {
                widget.controller.clear();
                widget.onChanged?.call('');
              },
            )
          : null,
      onChanged: widget.onChanged,
      onSubmitted: widget.onSubmitted,
      textInputAction: TextInputAction.search,
      semanticLabel: widget.semanticLabel ?? widget.hint ?? 'جستجو',
    );
  }
}
