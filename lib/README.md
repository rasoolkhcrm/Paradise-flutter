# lib/ — origin note

The SMS engine and ledger in `sms/` and `accounting/`, the theme and
formatting in `ui/`, and the two pages in `pages/` were ported from
the Locket SMS Engine v0.15.0 into Paradise on 2026-12-09 (source:
`~/workspace/paradise-flutter-sms/paradise/`). The port kept the
parsing and ledger logic, renamed the native channel to
`paradise/android/sms`, switched money storage from Toman to Rial,
and rewrote the UI with Paradise components only.

Binding rules carried over from that port:

- Store money as integer Rial everywhere; display in Toman,
  truncating toward zero, never rounding (`ui/paradise_format.dart`).
- Detect the bank from the SMS body alone; the sender is never
  required (`sms/bank_detector.dart`).
- The `JsonStore` in `accounting/shared_preferences_store.dart` is
  the replaceable storage seam — Paradise's local store replaces it.

See the project README for the full story. The original port notes
live in the source directory, not here.
