// Paradise — Flutter app entry point.
//
// Persian-first, offline-first real-estate management and accounting.
// Money rule (binding): amounts are stored as integer Rial
// everywhere (1 Toman = 10 Rial) and displayed in Toman, truncated
// toward zero, never rounded — see lib/ui/paradise_format.dart.
// Bank detection works from the SMS body alone; the sender is never
// required — see lib/sms/bank_detector.dart.

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'pages/bank_accounts_page.dart';
import 'permissions/permission_gate.dart';
import 'supabase/supabase_bootstrap.dart';
import 'ui/paradise_theme.dart';

void main() {
  runApp(const ParadiseApp());
}

/// Root widget: Persian locale first, RTL layout, Paradise theme
/// (dark emerald + antique gold on warm stone neutrals, R-207).
class ParadiseApp extends StatelessWidget {
  const ParadiseApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Paradise',
      locale: const Locale('fa'),
      supportedLocales: const [Locale('fa'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      // MaterialApp sets the ambient Directionality from the locale,
      // so the whole app lays out right-to-left for Persian.
      theme: paradiseLightTheme(),
      // TODO: add a dark theme once the dark R-207 tokens in
      // lib/ui/paradise_theme.dart are verified against the web app's
      // `.dark` block (see the note at the top of that file).
      //
      // Permission gate (R-021, D-008): the app must NOT start working
      // until the owner has granted ALL permissions. BankAccountsPage
      // — and its SMS scanning — is only mounted after the gate passes.
      // Supabase is initialized inside the gate (D-009), so no sync
      // ever starts before all permissions are granted.
      home: const PermissionGate(
        child: SupabaseBootstrap(child: BankAccountsPage()),
      ),
    );
  }
}
