// Supabase bootstrap — initializes Supabase AFTER the permission
// gate passes (R-021, D-009).
//
// This widget is mounted only as the child of PermissionGate, so it
// never runs before all four permissions are granted. It calls
// SupabaseService.initialize() once and then shows its child.
//
// Offline-first (R-019): if initialization fails — no internet, or
// no key configured — the app still opens and works fully offline.
// The outbox keeps queueing local changes for a later upload.

import 'package:flutter/material.dart';

import 'supabase_service.dart';

/// Initializes Supabase once, then shows [child].
class SupabaseBootstrap extends StatefulWidget {
  const SupabaseBootstrap({super.key, required this.child});

  /// The screen shown after bootstrap (online or offline).
  final Widget child;

  @override
  State<SupabaseBootstrap> createState() => _SupabaseBootstrapState();
}

class _SupabaseBootstrapState extends State<SupabaseBootstrap> {
  bool? _online;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final ok = await SupabaseService.instance.initialize();
    if (mounted) {
      setState(() => _online = ok);
    }
  }

  @override
  Widget build(BuildContext context) {
    final online = _online;
    if (online == null) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }
    // Online or offline, the child is shown: the app works fully
    // offline (R-019) and local changes queue in the sync outbox for
    // a later upload. Showing an offline banner is a follow-up; it
    // belongs in the page, not here, so this widget never wraps the
    // child in a second Scaffold.
    return widget.child;
  }
}
