import 'package:flutter/material.dart';

import 'package:paradise/ui/widgets/paradise_dialog.dart';

// Dirty-form protection (audit F-20): a form dialog/sheet with
// unsaved changes must not vanish on back, barrier tap, drag,
// or its own cancel button without asking. Form surfaces are
// opened non-dismissible (barrierDismissible/isDismissible
// false, drag off) so the only exits are save, cancel, and the
// system back — and this guard intercepts back and cancel
// while the form is dirty, asking in Persian before anything
// is discarded. Picker/filter/detail surfaces carry no form
// data and stay dismissible without the guard.

/// Asks before discarding unsaved changes. Returns true when
/// the owner chose to discard (or there was nothing to lose).
Future<bool> confirmDiscardChanges(
  BuildContext context, {
  required bool dirty,
}) async {
  if (!dirty) return true;
  final discard = await showParadiseConfirmDialog(
    context: context,
    title: 'تغییرات ذخیره نشده است',
    message: 'تغییراتی که داده‌اید هنوز ذخیره نشده است. دور انداخته شود؟',
    confirmLabel: 'دور انداختن',
    cancelLabel: 'ادامهٔ ویرایش',
    destructive: true,
  );
  return discard == true;
}

/// Cancel-button exit for a guarded form: pops with [result]
/// immediately when clean, asks first when [dirty].
Future<void> popGuardedForm<T>(
  BuildContext context, {
  required bool dirty,
  T? result,
}) async {
  if (await confirmDiscardChanges(context, dirty: dirty)) {
    if (context.mounted) Navigator.of(context).pop(result);
  }
}

/// Wraps a form dialog/sheet body. Dirty when any registered
/// [controllers] text differs from its initial text, or when
/// [extraDirty] (chips, toggles, dates, kind pickers the
/// parent tracks) reports true. While dirty, system back asks
/// before discarding instead of popping silently.
class ParadiseDirtyGuard extends StatefulWidget {
  const ParadiseDirtyGuard({
    super.key,
    required this.child,
    this.controllers = const [],
    this.extraDirty,
    this.resultOnDiscard,
  });

  final Widget child;
  final List<TextEditingController> controllers;

  /// Parent-tracked non-text changes; evaluated on every build,
  /// so the parent's setState keeps it current.
  final bool Function()? extraDirty;

  /// Result popped when the owner confirms discarding.
  final Object? resultOnDiscard;

  @override
  State<ParadiseDirtyGuard> createState() => _ParadiseDirtyGuardState();
}

class _ParadiseDirtyGuardState extends State<ParadiseDirtyGuard> {
  late final List<String> _initialTexts;
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    _initialTexts = [for (final c in widget.controllers) c.text];
    for (final c in widget.controllers) {
      c.addListener(_onChanged);
    }
  }

  @override
  void dispose() {
    for (final c in widget.controllers) {
      c.removeListener(_onChanged);
    }
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  bool get _dirty {
    for (var i = 0; i < widget.controllers.length; i++) {
      if (widget.controllers[i].text != _initialTexts[i]) return true;
    }
    return widget.extraDirty?.call() ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final dirty = _dirty;
    return PopScope(
      canPop: !dirty,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop || _asking) return;
        _asking = true;
        final discard = await confirmDiscardChanges(context, dirty: true);
        _asking = false;
        if (discard && context.mounted) {
          Navigator.of(context).pop(widget.resultOnDiscard);
        }
      },
      child: widget.child,
    );
  }
}
