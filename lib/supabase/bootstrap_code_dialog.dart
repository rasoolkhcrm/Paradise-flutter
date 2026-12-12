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

/// Shows the bootstrap-code dialog and returns the entered code
/// (trimmed, spaces removed), or null when the owner cancels.
/// Persian RTL, Vazirmatn font via the app theme.
Future<String?> showBootstrapCodeDialog(BuildContext context) async {
  final controller = TextEditingController();
  try {
    final code = await showDialog<String>(
      context: context,
      barrierDismissible: true,
      builder: (context) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Text('کد راه‌اندازی دستگاه'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'برای ثبت این دستگاه در سرور، کد یک‌بارمصرفی را که در پنل فضای ابری ساخته‌اید وارد کنید. این کد فقط یک بار استفاده می‌شود.',
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: controller,
                  autofocus: true,
                  textDirection: TextDirection.ltr,
                  textAlign: TextAlign.left,
                  inputFormatters: [
                    FilteringTextInputFormatter.deny(RegExp(r'\s')),
                  ],
                  decoration: const InputDecoration(
                    labelText: 'کد راه‌اندازی',
                    hintText: 'مثال: PARADISE-XXXX-XXXX',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('انصراف'),
              ),
              FilledButton(
                onPressed: () {
                  final entered = controller.text.trim();
                  Navigator.of(context).pop(
                    entered.isEmpty ? null : entered,
                  );
                },
                child: const Text('ثبت کد'),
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
