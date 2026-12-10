// Discovered bank accounts review page (R-246, D-046).
//
// Confirm-first discovery: the inbox scan only DETECTS candidate
// accounts from bank SMS bodies. Nothing is created automatically.
// This page shows the candidates to the owner, who picks which
// ones to add. Only the accounts he picks are created, with their
// stored transactions applied then; accounts he does not pick are
// never created and their transactions are never booked.
//
// Candidates the owner skips stay remembered under "discovered,
// not added", so a later re-scan never re-creates them silently
// and never nags him — he can add one later from that section.
//
// Numbers are masked (old R-070/R-071): only the last four digits
// show, grouped as in the rest of the app. No full account or card
// number is ever displayed here. Balances are Toman, truncated
// toward zero, like everywhere else.
library;

import 'package:flutter/material.dart';

import 'package:paradise/accounting/ledger_store.dart';
import 'package:paradise/accounting/shared_preferences_store.dart';
import 'package:paradise/sms/account_discovery.dart';
import 'package:paradise/sms/bank_detector.dart' hide isFaLocale;
import 'package:paradise/sms/sms_models.dart';
import 'package:paradise/sms/sms_parser.dart';
import 'package:paradise/ui/paradise_ui.dart';

/// Review list of discovered bank accounts. The owner confirms
/// which ones become real accounts.
class AccountDiscoveryPage extends StatefulWidget {
  const AccountDiscoveryPage({
    super.key,
    this.locale = 'fa',
    this.ledger,
    this.discovery,
  });

  final String locale;

  /// Injectable for tests; production uses the shared JsonStore.
  final LedgerStore? ledger;

  /// Injectable for tests; production uses SharedPreferences.
  final AccountDiscoveryStore? discovery;

  @override
  State<AccountDiscoveryPage> createState() => _AccountDiscoveryPageState();
}

class _AccountDiscoveryPageState extends State<AccountDiscoveryPage> {
  late final LedgerStore _ledger =
      widget.ledger ?? LedgerStore(backend: JsonStore());
  late final AccountDiscoveryStore _discovery =
      widget.discovery ?? AccountDiscoveryStore();

  List<DiscoveredAccount> _candidates = [];
  bool _loading = true;
  bool _working = false;
  String? _error;

  /// Keys of the pending candidates the owner selected.
  final Set<String> _selected = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final accounts = await _ledger.loadAccounts();
      // Candidates whose account now exists (created on another
      // device and synced in, for example) are dropped: their
      // messages route to that account now.
      await _discovery.removeForAccounts(accounts);
      final candidates = await _discovery.load();
      if (!mounted) {
        return;
      }
      setState(() {
        _candidates = candidates;
        _loading = false;
        _error = null;
        // A candidate that vanished (confirmed elsewhere) can no
        // longer be selected.
        _selected.retainWhere(
          (key) => candidates.any((c) => c.key == key),
        );
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'خطا در خواندن حساب‌های پیدا شده';
        });
      }
    }
  }

  List<DiscoveredAccount> get _pending => _candidates
      .where((c) => c.status == DiscoveryStatus.pending)
      .toList();
  List<DiscoveredAccount> get _skipped => _candidates
      .where((c) => c.status == DiscoveryStatus.skipped)
      .toList();

  /// Creates the account for one candidate and applies its stored
  /// messages, oldest first (R-246).
  ///
  /// The account is created from the OLDEST stored message's
  /// balance: the ledger skips any message older than the newest
  /// already-applied SMS, so creating from the newest message
  /// would silently drop every older transaction. Applied oldest
  /// first, each message's stated balance corrects the running
  /// balance through the ledger's bank-wins rule, and the newest
  /// message's stated balance is the final one. Historical
  /// messages (dated before the install moment, R-248) still book
  /// their transactions — they only skip the reason banner, which
  /// the ledger itself enforces.
  Future<void> _confirmCandidate(DiscoveredAccount candidate) async {
    setState(() {
      _working = true;
    });
    try {
      final messages = List.of(candidate.messages)
        ..sort((a, b) => a.dateMillis.compareTo(b.dateMillis));
      final openingBalance = _openingBalance(messages);
      final account = await _ledger.createAccountFromSender(
        sender: candidate.sender,
        bankName: candidate.bankName,
        clue: candidate.clue.isEmpty ? null : candidate.clue,
        cardNumber:
            candidate.cardNumber.isEmpty ? null : candidate.cardNumber,
        accountNumber: candidate.accountNumber.isEmpty
            ? null
            : candidate.accountNumber,
        openingBalance: openingBalance,
        smsDateMillis: messages.isEmpty
            ? candidate.lastSmsDateMillis
            : messages.first.dateMillis,
      );
      for (final message in messages) {
        try {
          final transaction = parseTransaction(message.body);
          final balance = parseBalance(message.body);
          await _ledger.applyBankSms(
            account: account,
            sender: message.sender,
            body: message.body,
            smsDateMillis: message.dateMillis,
            parsedAmount: transaction?.amount,
            statedBalance: balance,
          );
        } catch (_) {
          // One message that cannot be applied must not abort the
          // rest of this candidate's history.
          continue;
        }
      }
      await _recordDiscoveredSender(candidate.sender);
      await _discovery.remove(candidate.key);
      if (!mounted) {
        return;
      }
      setState(() {
        _selected.remove(candidate.key);
      });
      await _load();
      if (mounted) {
        showParadiseSnackBar(
          context,
          'حساب ${bankDisplayName(candidate.bankName, widget.locale)} اضافه شد.',
        );
      }
    } catch (_) {
      if (mounted) {
        showParadiseSnackBar(
          context,
          'افزودن حساب ناموفق بود؛ دوباره تلاش کنید.',
          isError: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _working = false;
        });
      }
    }
  }

  /// Opening balance for a confirm: the balance stated by the
  /// oldest balance-stating message, else 0 — the apply pass then
  /// corrects it from each later message.
  int _openingBalance(List<SmsRecord> messages) {
    for (final message in messages) {
      final balance = parseBalance(message.body);
      if (balance != null) {
        return balance;
      }
    }
    return 0;
  }

  /// Records a sender whose messages detected a bank, so the
  /// monitored-senders list reflects what the app discovered.
  /// Best-effort: a failed write only loses the cache entry.
  Future<void> _recordDiscoveredSender(String sender) async {
    if (sender.isEmpty) {
      return;
    }
    try {
      final monitored = await _ledger.loadMonitoredSenders();
      if (!monitored.contains(sender)) {
        await _ledger.saveMonitoredSenders([...monitored, sender]);
      }
    } catch (_) {
      // The cache write failed; discovery already happened.
    }
  }

  /// Marks one candidate skipped: remembered, listed under
  /// "discovered, not added", and never re-created silently.
  Future<void> _skipCandidate(DiscoveredAccount candidate) async {
    await _discovery.upsert(candidate.withStatus(DiscoveryStatus.skipped));
    setState(() {
      _selected.remove(candidate.key);
    });
    await _load();
  }

  /// Confirms every selected pending candidate, one by one.
  Future<void> _confirmSelected() async {
    final selected = _pending
        .where((c) => _selected.contains(c.key))
        .toList();
    for (final candidate in selected) {
      await _confirmCandidate(candidate);
    }
  }

  /// Masked account label: bank name + last four digits only
  /// (old R-070/R-071), exactly like the transaction rows.
  String _accountLabel(DiscoveredAccount candidate) {
    final name = bankDisplayName(candidate.bankName, widget.locale);
    final number = candidate.cardNumber.isNotEmpty
        ? candidate.cardNumber
        : candidate.accountNumber;
    final digits = toLatinDigits(number).replaceAll(RegExp(r'\D'), '');
    final last4 = digits.isEmpty
        ? ''
        : digits.length <= 4
            ? digits
            : digits.substring(digits.length - 4);
    final masked = last4.isEmpty
        ? ''
        : '•••• ${isFaLocale(widget.locale) ? toFaDigits(last4) : last4}';
    if (name.isEmpty) {
      return masked;
    }
    if (masked.isEmpty) {
      return name;
    }
    return '$name • $masked';
  }

  Widget _candidateCard(
    DiscoveredAccount candidate, {
    required bool selectable,
  }) {
    final palette = context.paradisePalette;
    final selected = _selected.contains(candidate.key);
    return ParadiseCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (selectable)
                Checkbox(
                  value: selected,
                  onChanged: _working
                      ? null
                      : (value) {
                          setState(() {
                            if (value == true) {
                              _selected.add(candidate.key);
                            } else {
                              _selected.remove(candidate.key);
                            }
                          });
                        },
                ),
              Expanded(
                child: Text(
                  _accountLabel(candidate),
                  style: ParadiseTypography.cardTitle(palette),
                ),
              ),
            ],
          ),
          const SizedBox(height: ParadiseSpacing.sm),
          Row(
            children: [
              if (candidate.lastBalanceRial != null)
                Expanded(
                  child: ParadiseBalanceText(
                    amountRial: candidate.lastBalanceRial!,
                  ),
                )
              else
                Expanded(
                  child: Text(
                    'مانده اعلام نشده است',
                    style: ParadiseTypography.caption(palette),
                  ),
                ),
            ],
          ),
          const SizedBox(height: ParadiseSpacing.xs),
          Text(
            '${toFaDigits('${candidate.messageCount}')} پیامک • آخرین پیامک ${formatJalaliDateMillis(candidate.lastSmsDateMillis)}',
            style: ParadiseTypography.caption(palette),
          ),
          const SizedBox(height: ParadiseSpacing.md),
          Row(
            children: [
              Expanded(
                child: ParadiseButton(
                  label: 'افزودن حساب',
                  icon: Icons.add,
                  loading: _working,
                  onPressed: _working
                      ? null
                      : () => _confirmCandidate(candidate),
                ),
              ),
              if (candidate.status == DiscoveryStatus.pending) ...[
                const SizedBox(width: ParadiseSpacing.sm),
                ParadiseTextButton(
                  label: 'نادیده گرفتن',
                  onPressed:
                      _working ? null : () => _skipCandidate(candidate),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: const ParadiseAppBar(title: 'حساب‌های پیدا شده'),
      body: _loading
          ? ListView(
              padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
              children: const [
                ParadiseSkeletonHero(),
                SizedBox(height: ParadiseSpacing.cardGap),
                ParadiseSkeletonList(itemCount: 3),
              ],
            )
          : ListView(
              padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
              children: [
                if (_error != null) ...[
                  ParadiseBanner(message: _error!),
                  const SizedBox(height: ParadiseSpacing.md),
                ],
                Text(
                  'این حساب‌ها از روی پیامک‌های بانکی گوشی پیدا شده‌اند. فقط حساب‌هایی که انتخاب می‌کنید اضافه می‌شوند؛ بقیه ساخته نمی‌شوند و تراکنش‌هایشان ثبت نمی‌شود.',
                  style: ParadiseTypography.body(context.paradisePalette),
                ),
                const SizedBox(height: ParadiseSpacing.lg),
                if (_pending.isEmpty && _skipped.isEmpty)
                  const ParadiseEmptyState(
                    icon: Icons.account_balance_outlined,
                    title: 'حساب جدیدی پیدا نشد',
                    message:
                        'پیامک بانکی جدیدی برای حسابی که هنوز اضافه نشده باشد پیدا نشد.',
                  )
                else ...[
                  if (_pending.isNotEmpty) ...[
                    const ParadiseSectionHeader(
                      title: 'حساب‌های پیدا شده',
                    ),
                    const SizedBox(height: ParadiseSpacing.sm),
                    Row(
                      children: [
                        Checkbox(
                          value: _selected.length == _pending.length &&
                              _pending.isNotEmpty,
                          tristate: _selected.isNotEmpty &&
                              _selected.length < _pending.length,
                          onChanged: _working
                              ? null
                              : (value) {
                                  setState(() {
                                    if (value == true) {
                                      _selected.addAll(
                                        _pending.map((c) => c.key),
                                      );
                                    } else {
                                      _selected.clear();
                                    }
                                  });
                                },
                        ),
                        Text(
                          'انتخاب همه (${toFaDigits('${_pending.length}')})',
                          style: ParadiseTypography.label(
                            context.paradisePalette,
                          ),
                        ),
                        const Spacer(),
                        if (_selected.isNotEmpty)
                          ParadiseButton(
                            label:
                                'افزودن انتخاب‌شده‌ها (${toFaDigits('${_selected.length}')})',
                            icon: Icons.check,
                            loading: _working,
                            onPressed:
                                _working ? null : _confirmSelected,
                          ),
                      ],
                    ),
                    const SizedBox(height: ParadiseSpacing.sm),
                    for (final candidate in _pending) ...[
                      _candidateCard(candidate, selectable: true),
                      const SizedBox(height: ParadiseSpacing.sm),
                    ],
                    const SizedBox(height: ParadiseSpacing.lg),
                  ],
                  if (_skipped.isNotEmpty) ...[
                    const ParadiseSectionHeader(
                      title: 'کشف‌شده، اضافه‌نشده',
                    ),
                    const SizedBox(height: ParadiseSpacing.sm),
                    Text(
                      'این حساب‌ها را نادیده گرفته‌اید؛ ساخته نمی‌شوند و پیامک‌هایشان ثبت نمی‌شود. هر وقت خواستید می‌توانید از اینجا اضافه‌شان کنید.',
                      style: ParadiseTypography.caption(
                        context.paradisePalette,
                      ),
                    ),
                    const SizedBox(height: ParadiseSpacing.sm),
                    for (final candidate in _skipped) ...[
                      _candidateCard(candidate, selectable: false),
                      const SizedBox(height: ParadiseSpacing.sm),
                    ],
                  ],
                ],
              ],
            ),
    );
  }
}
