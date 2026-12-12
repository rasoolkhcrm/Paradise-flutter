// One-time bootstrap-code dialog (F-04).
//
// The first registration of a device needs a one-time bootstrap
// code: the owner creates it with one INSERT in the Supabase
// Dashboard SQL editor and enters it here, once. The code is
// stored in secure storage (DeviceAuth.storeBootstrapCode) and
// sent with the first pin-register call; a registered device
// clears it. The dialog returns the entered code, or null when
// the owner cancels. It never validates the code itself — the
// server is the only judge of whether a code is valid, unused
// and unexpired.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:paradise/ui/paradise_ui.dart';

/// Shows the bootstrap-code dialog and returns the entered code
/// (trimmed, spaces removed), or null when the owner cancels.
/// Persian RTL, Vazirmatn font via the app theme.
Future<String?> showBootstrapCodeDialog(BuildContext context) async {
  final controller = TextEditingController();
  try {
    final code = await showParadiseDialog<String>(
      context: context,
      builder: (context) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: ParadiseDialog(
            title: 'کد راه‌اندازی دستگاه',
            icon: Icons.key_outlined,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'برای ثبت این دستگاه در سرور، کد یک‌بارمصرفی را که در پنل فضای ابری ساخته‌اید وارد کنید. این کد فقط یک بار استفاده می‌شود.',
                  style: ParadiseTypography.body(context.paradisePalette),
                ),
                const SizedBox(height: ParadiseSpacing.md),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: ParadiseTextField(
                    controller: controller,
                    label: 'کد راه‌اندازی',
                    hint: 'PARADISE-XXXX-XXXX',
                    inputFormatters: [
                      FilteringTextInputFormatter.deny(RegExp(r'\s')),
                    ],
                  ),
                ),
              ],
            ),
            actions: [
              ParadiseButton(
                label: 'انصراف',
                variant: ParadiseButtonVariant.secondary,
                onPressed: () => Navigator.of(context).pop(),
              ),
              ParadiseButton(
                label: 'ثبت کد',
                onPressed: () {
                  final entered = controller.text.trim();
                  Navigator.of(context).pop(
                    entered.isEmpty ? null : entered,
                  );
                },
              ),
            ],
          ),
        );
      },
    );
    return code;
  } finally {
    controller.dispose();
  }
}
