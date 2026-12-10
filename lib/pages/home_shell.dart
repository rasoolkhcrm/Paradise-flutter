// Home shell (old R-201, R-205): bottom navigation with FIVE tabs
// — Home / Assets / Files / Obligations / More. Property files
// live ONLY in the Files tab (old R-205). The bank accounts page
// stays reachable from the Assets tab. The active tab's label is
// highlighted as well as its icon (old R-212).
library;

import 'package:flutter/material.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/pages/assets_page.dart';
import 'package:paradise/pages/bank_accounts_page.dart';
import 'package:paradise/pages/dashboard_page.dart';
import 'package:paradise/pages/more_page.dart';
import 'package:paradise/pages/obligations_page.dart';
import 'package:paradise/pages/properties_page.dart';
import 'package:paradise/sync/persistent_outbox.dart';
import 'package:paradise/sync/sync_scheduler.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;

  /// The one shared Phase 5 store. Every local Phase 5 write flows
  /// through it, and the sync hook (R-017, D-029) enqueues each
  /// change into the shared durable outbox and notifies the upload
  /// scheduler, so the change uploads automatically when online
  /// and waits in the queue when offline.
  late final Phase5Store _store = Phase5Store(
    JsonStore(),
    onSyncEnqueue: (entry) {
      PersistentOutbox.instance.upsert(entry);
      SyncUploadScheduler.instanceOrNull?.notifyLocalChange();
    },
  );

  void _openBankAccounts() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => BankAccountsPage(phase5Store: _store)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      DashboardPage(
        store: _store,
        onOpenTab: (tab) => setState(() => _index = tab),
        onOpenBankAccounts: _openBankAccounts,
      ),
      AssetsPage(store: _store),
      PropertiesPage(store: _store),
      ObligationsPage(store: _store),
      MorePage(store: _store),
    ];
    return Scaffold(
      body: IndexedStack(index: _index, children: pages),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _index,
        type: BottomNavigationBarType.fixed,
        onTap: (index) => setState(() => _index = index),
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.home_outlined),
            activeIcon: Icon(Icons.home),
            label: 'خانه',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.account_balance_wallet_outlined),
            activeIcon: Icon(Icons.account_balance_wallet),
            label: 'دارایی‌ها',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.folder_outlined),
            activeIcon: Icon(Icons.folder),
            label: 'فایل‌ها',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.receipt_long_outlined),
            activeIcon: Icon(Icons.receipt_long),
            label: 'تعهدات',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.more_horiz),
            activeIcon: Icon(Icons.more_horiz),
            label: 'بیشتر',
          ),
        ],
      ),
    );
  }
}
