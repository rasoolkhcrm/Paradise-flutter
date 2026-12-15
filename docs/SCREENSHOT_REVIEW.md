# Screenshot Review — Paradise-Flutter UI/UX, second pass

> **SUPERSEDED (2026-12-15, audit Low):** this 2026-12-10 review predates the R-332 redesign, Vazirmatn, unmasked bank numbers and several releases. Its open findings are historical; the current visual contract is docs/DESIGN_SYSTEM.md and the owner's phone screenshots.

Date: 2026-12-10. Reviewer: PØKI (Muse). Method: real rendered
pixels from the widget-test golden harness
(`test/screenshots_test.dart`, goldens in `test/goldens/`),
read screen by screen like a designer: alignment, spacing rhythm,
contrast, hierarchy, Persian truncation, money figures (Toman,
Persian digits), empty/loading/error states, touch targets, RTL
mirroring, dark-theme legibility. Every finding names its
screenshot file. Phone viewports (360x800, 412x915) are the
priority; 1280x800 is secondary.

Screens captured: 122 goldens — permission gate; PIN lock (setup,
unlock, 5-wrong-PIN lockout); dashboard (with data, empty); bank
accounts (with cards, empty); account history; Bank SMS review
(needs-review / recorded / rejected tabs); properties list, detail,
form; map picker; deals list, form, detail; obligations (cheques /
installments / debts tabs); accounting (transactions / reports
tabs); people; personal assets; settings; more; trash; home shell;
photo cleanup; share page; reason sheet over Bank SMS. Each in
light + dark at 360x800 and 412x915, plus 1280x800 light for
dashboard, bank accounts, properties, accounting, settings and the
home shell. The three tab specs that were light-only at 360
(obligations installments, obligations debts, accounting reports)
gained dark twins in the final run, bringing the total from 119
to 122. Seeded data is invented (fake names, numbers,
amounts), never the owner's real data.

## What the screenshots revealed that code review did NOT

Code review (docs/UI_AUDIT.md + docs/DESIGN_SYSTEM.md) checked
tokens, contrast ratios and component usage, but it could not see
layout. The screenshots found real layout failures no code reading
caught. All of these are fixed in this pass unless marked open.

### F-001 — Loading skeleton overflowed on a short phone (FIXED)
`properties_list_*` (and the run-1 log): the loading state
`ParadiseSkeletonList(itemCount: 6)` is 4 px taller than the
space the properties page gives it on 360x800, so the skeleton
itself threw a `RenderFlex overflowed by 4.0 pixels on the
bottom` while loading — a yellow/black overflow stripe flashing
on a real phone during every load. Root cause: a fixed-height
`Column` of 6 skeleton cards in a tight `Expanded`. Fix
(`lib/ui/widgets/paradise_skeleton.dart`): the rows now live in a
`SingleChildScrollView` with `NeverScrollableScrollPhysics`, so a
short screen cuts the last row off instead of overflowing.

### F-002 — Money rows overflowed on narrow phones (FIXED)
Realistic large amounts (billions of Toman) do not fit beside
their labels in a `Row`. Found by the harness as hard
`RenderFlex` overflow errors, all on 360x800:
- `deals_list_*`: "قیمت نهایی: ۵٬۴۰۰٬۰۰۰٬۰۰۰ تومان" and
  "کمیسیون: ۵۴٬۰۰۰٬۰۰۰ تومان از ۱۰۸٬۰۰۰٬۰۰۰ تومان" overflowed
  by 40–204 px (`lib/pages/deals_page.dart:363,385`).
- `deal_detail_*`: "تقسیم خودکار: ۵۴٬۰۰۰٬۰۰۰ تومان +
  ۵۴٬۰۰۰٬۰۰۰ تومان" overflowed by 126–178 px beside the 110 px
  label (`lib/pages/deals_page.dart:923`).
- `accounting_reports_*`: per-deal "دریافتی X از Y" overflowed
  by 80–91 px beside the 110 px file label
  (`lib/pages/accounting_page.dart:587`).
- `properties_list_*`: "اجاره ماهانه: ۳۰٬۰۰۰٬۰۰۰ تومان" was
  borderline in the same pattern
  (`lib/pages/properties_page.dart:346`).
- The deal-form live split row had the same shape
  (`lib/pages/deals_page.dart`, "تقسیم خودکار").
Fix: every one of these rows is now a `Wrap` instead of a `Row` —
identical on one line when it fits, the amount drops to its own
line when it does not. No amount is ever ellipsized or clipped:
money must stay fully readable. As a safety net, the shared
`ParadiseMoneyText`, `ParadiseBalanceText` and
`ParadiseCountUpMoney` now use `TextOverflow.ellipsis` instead of
the silent mid-digit clip a constrained width produced before
(`lib/ui/widgets/paradise_money_text.dart`,
`lib/ui/paradise_motion.dart`).

### F-003 — Deal-form property dropdown overflowed 324–376 px (FIXED)
`deal_form_*`: `DropdownButtonFormField` without `isExpanded`
sizes itself to its widest item, and a long property title
("زمین ۵۰۰ متری با سند تک‌برگ در اردبیل با چشم‌انداز کوهستان و
دسترسی آسفالت — ۴۸۲۹۱۴") made the button ~700 px wide on a
360 px phone. Fix (`lib/pages/deals_page.dart`): `isExpanded:
true` plus a `selectedItemBuilder` that shows the selected file as
a one-line ellipsis; the menu itself keeps the full titles.

### F-004 — Harness: no fonts loaded, everything rendered as tofu (FIXED, harness only)
`flutter test` renders every glyph with the Ahem test font unless
a font is loaded explicitly: the first goldens showed every
Persian word, Latin digit and Material icon as hollow/solid
boxes, and Ahem's 1-em-wide glyphs caused overflow errors that
do not exist with the real font (assets, obligations, settings
and home-shell 412 px failures in run 1 were all Ahem artifacts).
Fix (`test/flutter_test_config.dart`): the bundled Dastkhat
Regular + Bold and MaterialIcons are loaded with `FontLoader` in
`setUpAll` before any test pumps, so goldens render with the same
fonts as the real app. This is a test-only change; the app itself
was already correct.

### F-005 — Harness: screenshots were LTR, not RTL (FIXED, harness only)
`MaterialApp(locale: Locale('fa'))` without localization
delegates leaves the ambient `Directionality` LTR in tests
(verified: `Directionality.of` returned LTR), so the first
goldens showed the TabBar with the first tab on the left, the
search icon on the left, and LTR row order — none of which the
real app does. Fix (`test/screenshots_test.dart`): the harness
now passes the same `localizationsDelegates` and
`supportedLocales` as `lib/main.dart`.

### F-006 — Harness: the test view defaults to DPR 3.0 (FIXED, harness only)
Setting only `physicalSize` left the logical size at
120x267 (360/3.0), collapsing every layout into a narrow strip
(run 3: 108 failures, all artifacts). Fix: the harness pins
`devicePixelRatio = 1.0` and sets the physical size to the
logical size. Golden capture is 1x logical pixels regardless.

### F-007 — Harness: staggered rows stuck invisible at opacity 0 (FIXED, harness only)
`pumpAndSettle` stops as soon as no frame is scheduled, which can
be before a stagger `Timer` fires, so the permission-gate steps
2–4 (and any list rows rendered after an async load) stayed at
opacity 0 in the goldens — a big empty gap where content belongs.
Fix: the harness advances fake time with two extra 500 ms pumps
after settling, so every delayed entrance and count-up finishes
before capture.

### F-008 — PIN lockout error is truncated mid-sentence (FIXED)
`pin_lockout_light_360x800.png` (and dark): after 5 wrong PINs
the field error read "به دلیل تلاش‌های ناموفق، ورود قفل شد. ۳۰
ثانیه دیگر دو…" — cut mid-word at the left edge, so the owner
could not read the rest of the sentence. Cause:
`InputDecoration` `errorText` defaults to one line. Fix
(`lib/ui/widgets/paradise_text_field.dart`): the shared
`ParadiseTextField` now sets `errorMaxLines: 2`; the PIN fields
in `lib/auth/pin_lock.dart` use it, so they inherit the fix.
Verified in the regenerated goldens: the full sentence now
reads "به دلیل تلاش‌های ناموفق، ورود قفل شد. ۳۰ ثانیه دیگر
دوباره تلاش کنید." on two lines. (The warning tag below it —
"قفل تا ۳۰ ثانیه دیگر" — repeats the countdown; that is the
designed redundancy of the lockout state, left as is.)

### F-009 — Harness: the dashboard has no Scaffold of its own (FIXED, harness only)
`dashboard_*` in runs 1–5: the whole page rendered on a solid
BLACK background, section headers were near-black text on black,
and every unstyled `Text` (the needs-action rows) rendered as
red hollow squares with yellow underlines. A decisive experiment
pumped the same needs-action row with and without a Scaffold:
with one it renders perfectly, without one it renders as red
tofu. Root cause: `DashboardPage` returns a bare `ListView` /
`RefreshIndicator` — it is a tab, and in the real app it always
sits inside `HomeShell`'s Scaffold, which supplies the page
background and the inherited text style. The harness pumped it
bare, so there was no background and no `DefaultTextStyle` to
inherit. Fix (`test/screenshots_test.dart`): the dashboard specs
now pump `Scaffold(body: DashboardPage(...))`, exactly as the
real app does. No app change was needed — on a real device the
dashboard was never broken. This is the one screen in the
harness without its own Scaffold; every other pumped screen
returns a `Scaffold`.

### F-010 — Dashboard hero chips truncated the unit to "تو…" (FIXED)
`dashboard_data_light_360x800.png` (runs 1–5): the banks chip
showed "۱٬۹۳۴٬۵۶۷٬۸۹۰ تو…" — the "تومان" unit cut to "تو…" with
an ellipsis, because the half-width chip cannot hold a
13-digit amount plus the unit at 15 px. Fix
(`lib/pages/dashboard_page.dart`, `_heroChip`): the chips now
show the amount without the unit (`withUnit: false`). The hero
total directly above already shows تومان, so the currency is
established and the chips stay fully readable. Verified in the
regenerated goldens: "۱٬۹۳۴٬۵۶۷٬۸۹۰" and "۷۲۱٬۲۵۰٬۰۰۰"
(the assets chip, updated by the F-018 seed fix) fit
with room to spare.

### F-011 — Dashboard account card squeezed the bank name to one letter per line (FIXED)
`dashboard_data_light_360x800.png` (runs 1–5): the first account
card showed the bank name as "Tej / ara / t" — one or two
letters per line — because the card's `Row` put the name
(`Expanded`) beside the balance (`ParadiseBalanceText`, intrinsic
~180 px at 20 px for "۱٬۲۳۴٬۵۶۷٬۸۹۰ تومان"), and on a 360 px
phone the balance took the whole row and left the name ~28 px.
Fix (`lib/pages/dashboard_page.dart`): the balance now sits
under the name and masked number in the same `Expanded` column,
with the avatar and chevron centred beside it. The balance at
20 px fits the full column width (~212 px) and the name is never
starved. Verified in the regenerated goldens at 360x800 and
412x915, light and dark: "Tejarat / •••• ۳۳۳۳ /
۱٬۲۳۴٬۵۶۷٬۸۹۰ تومان" and "Melli / •••• ۴۴۵۵ /
۴۵۰٬۰۰۰٬۰۰۰ تومان" are all fully readable.

### F-012 — Property detail price truncated to "تو…" (FIXED)
`property_detail_light_360x800.png`: the "قیمت" row showed
"۵٬۴۰۰٬۰۰۰٬۰۰۰ تو…" — the money cut by an ellipsis, even
though the F-002 fix said money must never be ellipsized. The
detail page's `_moneyInfoRow` (`lib/pages/properties_page.dart`)
put a fixed 110 px label beside `ParadiseBalanceText`, which is
single-line with `TextOverflow.ellipsis`, so a realistic price
did not fit its ~186 px column. The overflow logs never caught
it because the ellipsis silently absorbed the overflow — only
the screenshot showed it. Fix: the row now uses a plain
wrapping `Text` with the same formatted string and the same
money style, so the number stays whole and the unit word wraps
below it if a future amount is even longer. Verified in the
regenerated goldens: "قیمت ۵٬۴۰۰٬۰۰۰٬۰۰۰ تومان" and "قیمت هر
متر ۴۵٬۰۰۰٬۰۰۰ تومان" both render in full.

### F-013 — Deal-detail auto-split "+" stranded alone on a line (FIXED)
`deal_detail_light_360x800.png`: the "تقسیم خودکار" Wrap
rendered as "۵۴٬۰۰۰٬۰۰۰ تومان" / "+" / "۵۴٬۰۰۰٬۰۰۰ تومان"
— the plus sign alone on the middle line, because it was its
own `Wrap` child. Fix (`lib/pages/deals_page.dart`): the "+"
now travels inside a `Row(mainAxisSize: min)` with the second
half, so the wrap is "۵۴٬۰۰۰٬۰۰۰ تومان" /
"+ ۵۴٬۰۰۰٬۰۰۰ تومان". Fully readable either way; the new
layout reads as one expression.

### F-014 — Accounting journal titles wrapped letter by letter (FIXED)
`accounting_light_360x800.png`: the journal rows showed
"انتقا / ل / بین / حسا / ب‌ها" and "دریافت / کمیسی / ون /
معامله / ۴۸۲۹۱ / ۳" — the description squeezed into a ~48 px
column, wrapping mid-word. The row's `Row` put the title
(`Expanded`) beside a 20 px amount (~160 px) and a 48 px
delete button, leaving the title almost nothing. Fix
(`lib/pages/accounting_page.dart`, `_journalList`): the amount
now sits under the title and date in the same `Expanded`
column (the F-011 pattern), with the title capped at two
lines with an ellipsis. Verified in the regenerated goldens:
"انتقال بین حساب‌ها", "هزینهٔ آگهی" and "دریافت کمیسیون
معاملهٔ ۴۸۲۹۱۳" (wrapping cleanly at a word boundary) all
render in full, with the amount below at full size and the
correct direction colour.

### F-015 — Personal-asset rows wrapped the name letter by letter (FIXED)
`assets_light_360x800.png`: the asset rows showed "ط / لا / ی
/ ۱۸ / عی / ار" — the asset name squeezed into a ~30 px
column, wrapping mid-word. The row's `Row` put the name
(`Expanded`) beside a 20 px amount (~170 px) and two 48 px
icon buttons (edit + delete), leaving the name almost
nothing. Fix (`lib/pages/assets_page.dart`): the value now
sits under the name and detail lines in the same `Expanded`
column (the F-011/F-014 pattern), with the name capped at
two lines with an ellipsis and the edit/delete buttons
beside the column. Verified in the regenerated goldens.

### Not a finding: the "+" FAB's black border is a test artifact
`people_*` and `assets_*` show the round "+" FAB with a
thick black border. A bare `FloatingActionButton` pumped with
the stock Material theme (no Paradise code at all) renders
the identical border in a widget test with zero interaction,
so it is Flutter's test-environment focus rendering, not an
app flaw — a touch user on a real device never sees a focus
ring on the FAB. No app change.

### F-016 — Harness: photo-cleanup load never finishes in a widget test (harness limitation, documented)
`photo_cleanup_*`: the page scans its photos dir with
`Directory.list()`, and that stream never completes in a
widget test — verified by experiment: `loadProperties()` and
`Directory.exists()` both complete (the latter after a
`runAsync` real-time delay), but `list().toList()` stalls
forever, even for an empty dir and inside `runAsync` with
real delays, while `listSync()` works fine. It is a
test-environment limitation of async directory-listing
streams, not an app bug (on a real device `list()` works).
Consequences, all harness-only:
- The spec deletes the photos dir before pumping, so the page
  takes its empty path and the empty state is captured (green
  hero "عکس‌های اضافی / ۰ / روی گوشی ۰ عکس ذخیره شده است. /
  عکس اضافی نیست…" — clean).
- The orphan-list state (orphan rows with sizes + delete)
  cannot be rendered in this harness and is NOT claimed as
  reviewed. Its rows use the same card/row patterns as the
  reviewed screens, but that is not a substitute for seeing it.
- `_pumpScreen` now also does a `runAsync` real-time delay
  (300 ms) plus a final 500 ms fake-time pump: real I/O
  (e.g. `exists()`) needs real time, and a load that only
  finishes during that wait builds its staggered entrances
  after the earlier pumps, so they would otherwise be
  captured at opacity 0 (that is what the first blank
  photo-cleanup golden was). The loading skeleton itself was
  reviewed in an earlier run and is clean (F-001).

### F-017 — Harness: reason-sheet capture rendered the sheet black (FIXED, harness only)
`reason_sheet_*`: capturing the sheet via
`find.text('دلیل تراکنش')` grabbed only the sheet's inner
scroll boundary and rendered its surface as black, with the
title nearly unreadable — alarming, but false. The sheet's
background is painted by the `ParadiseSheet` Container as
`palette.surface` (`lib/ui/widgets/paradise_sheet.dart`), and
a bare-modal experiment confirmed a full-app capture shows
the real surface. Fix (`test/screenshots_test.dart`): the
spec now captures `find.byType(MaterialApp)`, which renders
the true sheet — light surface over the dimmed Bank SMS page
— in both themes. The red/white ribbon at the top-left of
these two goldens is Flutter's DEBUG banner, visible only
because these goldens capture the whole app; release builds
do not have it.

### F-018 — Harness seed: cash asset valued at ۰ تومان (FIXED, harness only)
`assets_light_412x915.png` (runs 15–16): the "پول نقد" row
showed a detail of "نقد • ۲۵٬۰۰۰٬۰۰۰ تومان" but a value of
"۰ تومان", and the summary hero (۶۹۶٬۲۵۰٬۰۰۰ تومان) excluded
the cash entirely. Root cause: the harness seed created the
cash asset without `purchasePriceRial`, so its value computed
to null → 0. The app itself is correct: the asset form stores
`purchasePriceRial: 10` for cash (one Toman = 10 Rial, so value
= amount × 10 Rial), and a cash asset entered on a real device
always carries it (`lib/pages/assets_page.dart:257`). Fix
(`test/screenshots_test.dart`): the seed now sets
`purchasePriceRial: 10` on the cash asset, matching what the
form stores. Verified in the regenerated goldens: the row now
reads "پول نقد / نقد • ۲۵٬۰۰۰٬۰۰۰ تومان / ۲۵٬۰۰۰٬۰۰۰ تومان",
the assets hero reads "۷۲۱٬۲۵۰٬۰۰۰ تومان" (696.25M + 25M),
and the dashboard hero total reads "۲٬۶۵۵٬۸۱۷٬۸۹۰ تومان"
(2,630.82M + 25M) — totals consistent across screens.

### Windows 1280x800 — observation, not a flaw
`dashboard_data_light_1280x800.png`,
`bank_accounts_data_light_1280x800.png`,
`properties_list_light_1280x800.png`,
`accounting_light_1280x800.png`,
`settings_light_1280x800.png`,
`home_shell_light_1280x800.png`: at 1280 px wide the app
renders the phone layout stretched full-width — hero, chips,
tiles, cards and buttons all span the window, with large empty
areas in the middle of wide rows (e.g. transaction rows with
the amount at the far left and the title at the far right).
Nothing overflows, truncates or collides; the bank-card pager
centres the active card with a peek of the next one, and the
bottom navigation spreads its five tabs across the full width.
It looks sparse on a wide window, but that is the phone-first
design doing what it was built to do; a centred max-width
column or a multi-column desktop layout would be a redesign,
not a screenshot-pass fix. Left as is for this pass (mobile
is the priority).

## Open findings (not yet fixed)

None. Every finding so far is fixed and verified in the
regenerated goldens.

## Per-screen notes

Screens are listed with the verdict after the fixes above and
after re-reading the regenerated goldens. "Clean" means no flaw
was visible in any captured variant (light/dark, both phone
sizes, Windows where captured). Every one of the 122 goldens
was read directly: all 360x800 light and dark, all 412x915
light and dark, and all six 1280x800 light shots.

### Dark-theme pass — clean, all screens
Every screen was read in dark at 360x800: permission gate, PIN
setup/unlock/lockout, dashboard data/empty, bank accounts
data/empty, account history, Bank SMS (all three tabs),
properties list/detail/form, map picker, deals list/form/detail,
obligations (cheques, installments, debts), accounting
(transactions, reports), people, assets, settings, more, trash,
home shell, photo cleanup, share, reason sheet. No dark-only
flaw appeared: surfaces, text, money figures, direction
colours (green in / red out / amber pending) and badges are all
legible on the dark background. The F-011/F-014/F-015 stacked
layouts and the F-013 "+" grouping were verified in dark as
well as light.

### 412x915 and 1280x800 — clean, all screens
At 412x915 (light and dark) every screen was read: the wider
viewport gives rows more room, so nothing new starves — the
deals commission fits on one line at this width (the F-002
Wrap behaving as designed), the account-history card number
fits on one line, and the dashboard-empty asset summary is
fully visible. At 1280x800 light the six captured screens
stretch the phone layout full-width with no overflow or
truncation (see the Windows observation above).

### Permission gate — clean
`permission_gate_{light,dark}_{360x800,412x915}.png`: gold shield,
centred title and body, progress bar at 3/4 with three granted
steps (green checks) and the current auto-start step highlighted
with its numbered disc and the manual-activation card below it.
Pinned "باز کردن تنظیمات" button thumb-reachable. (In the test
environment the permission-handler calls fail and are treated as
granted, so steps 2–3 show granted; on a real device they show
their real state — the layout is the same either way.)

### PIN lock — setup / unlock / lockout clean
`pin_setup_*`, `pin_unlock_*`: gold lock mark, centred title and
body, labelled fields, Persian-digit keypad (۱ at the right, ۰
centred on the last row, backspace at the right end), primary
button pinned at the bottom. Long empty stretch below the keypad
on a tall phone is just short content, not a flaw.
`pin_lockout_*`: keypad correctly hidden, button disabled and
greyed, field shows dots with a red border, warning tag present —
and the error now reads in full on two lines (F-008 fixed and
verified).

### Dashboard — clean
`dashboard_data_{light,dark}_{360x800,412x915}.png` and
`dashboard_data_light_1280x800.png`: stone (light) / near-black
(dark) background, green hero with the white total
"۲٬۶۵۵٬۸۱۷٬۸۹۰ تومان", chips with bare amounts (F-010), three
quick-action tiles, "نیاز به اقدام" card with four readable
warning rows and the "مشاهدهٔ تعهدات" link, account cards with
the name on one line and the balance below it (F-011). The
black-background / red-tofu rendering of earlier runs was a
harness artifact (F-009), not an app flaw.
`dashboard_empty_*`: hero "۰ تومان", chips "۰", quick actions,
empty state (bank icon, "هنوز حسابی از پیامک بانکی ساخته نشده
است." and the "اسکن پیامک" action), "آخرین تراکنش‌ها" empty
line, "خلاصهٔ دارایی‌ها" — at 412x915 the full summary is
visible ("ملک شخصی • ۰ مورد", "طلا و سکه و ارز • ۰ تومان",
"فایل‌های ملکی • ۰ فایل (۰ فعال)", "معامله‌ها • ۰ معامله
(۰ فعال)") with the TGJU note. No "نیاز به اقدام"
section when nothing is pending — correct.
Note: the 360x800 goldens capture the first viewport of this scrollable
page (hero through the first account cards); the lower sections
(latest transactions, asset summary) use the same card and info
row patterns covered on other screens, and are fully visible
in the 412x915 empty-state golden.

### Account history — clean
`account_history_*`: header card ("بانک تجارت", "•••• ۳۳۳۳",
"موجودی فعلی ۱٬۲۳۴٬۵۶۷٬۸۹۰ تومان"), "مشخصات حساب" card
(owner, card number wrapping cleanly over two lines, account
number, IBAN wrapping over two lines, copy icons), transaction
rows with signed green/red amounts ("+۵۰۰٬۰۰۰٬۰۰۰",
"−۱۲۵٬۰۰۰٬۰۰۰", "−۹٬۹۹۹٬۹۹۹" — the odd truncation-check
amount renders in full), Jalali dates with times, bank-balance
and reason lines.

### Bank SMS review — all three tabs clean
`bank_sms_*` (needs-review), `bank_sms_recorded_*`,
`bank_sms_rejected_*`: title, three tabs in RTL order with
counts (۲ / ۳ / ۱) and the active tab underlined in green,
date-group headers, in/out summary chips, transaction cards
with direction icons, signed amounts and status lines ("در
انتظار دلیل", "دلیل: حقوق / اجاره / خرید", "رد شده"). The
rejected tab has one item and a long empty stretch below it —
short content, not a flaw.

### Properties — list, detail, form clean
`properties_list_*`: title, search field, filter chips ("همه ✓",
"فروش", "اجاره") and the "جدیدترین" sort, three file cards
including the very long land title wrapping cleanly over four
lines, prices on their own lines (F-002 Wrap), status badges
("اجاره‌داده‌شده", "فعال"), "فایل جدید +" button pinned at the
bottom.
`property_detail_*`: app-bar actions (share, edit, delete),
city/province title, info rows (type, purpose, area, rooms)
and the money rows — the price now renders in full (F-012
fixed and verified), plus the customer-facing note card.
The app-bar title truncates a long file name with an ellipsis;
that is normal app-bar behaviour and the full title sits in
the card below.
`property_form_*`: "مشخصات پایه" and "مشخصات فیزیکی" sections,
dropdowns (نوع ملک: آپارتمان، فروش یا اجاره: فروش) and labelled
fields, all full-width and right-aligned. The form scrolls;
the golden captures the first viewport.

### Map picker — captured honestly
`map_picker_*`: title, the selected-location chip
("موقعیت انتخاب‌شده: ۳۸٫۱۵۰۰۰، ۴۸٫۰۷۰۰۰"), the red pin
centred on the map, "تأیید موقعیت" and "انصراف" buttons. The
map itself shows only the tile grid: tiles cannot be fetched
in the test environment (no network), so this is the honest
offline/failed-tile state, not a layout flaw. On a real device
with network the same layout shows real tiles.

### Deals — list, form, detail clean
`deals_list_*`: two horizontally scrolling filter rows ("همه
نوع‌ها ✓ / خرید / فروش / اجاره" and "همه وضعیت‌ها ✓ /
پیش‌نویس / فعال …") — the sliver of a chip at the left edge
of the second row is the scroll peek, intentional. Deal cards
with status badges, progress rings ("۱۰۰٪", "۵۰٪") and the
commission wrapping to its own line (F-002), "معامله جدید +"
pinned at the bottom.
`deal_form_*`: property dropdown with the long title as a
one-line ellipsis (F-003), type dropdown, money and name
fields, helper texts, "ثبت معامله" button.
`deal_detail_*`: price, total commission, auto-split (the "+"
now travels with the second half, F-013), received/remaining
with green/amber colours, buyer/seller names, receipts
section, "ثبت دریافت کمیسیون" and "مانده را به‌صورت چک / قسط
زمان‌بندی کن" actions, the disabled "تکمیل معامله و بایگانی
فایل" with its explanation, and the red "لغو معامله
(بازگرداندن فایل)" action.

### Obligations — all three tabs clean
`obligations_*` (cheques), `obligations_installments_*`,
`obligations_debts_*`: title, three tabs in RTL order, green
summary hero ("مانده کل سررسیدها ۶۹۰٬۰۰۰٬۰۰۰ تومان" with
"امروز ۰ / سررسیدگذشته ۱ / در راه ۴" chips), search field,
sort + filter, cards with status badges ("سررسیدگذشته",
"تسویه‌شده", "باز"), amounts, dates and owners, and the
"تسویه" / "برگشت خورد" / delete actions. The pinned action
button changes per tab ("چک جدید +", "قسط جدید +", "بدهی
جدید +"). Single-item tabs have a long empty stretch below
the card — short content, not a flaw.

### Accounting — transactions and reports clean
`accounting_*`: two tabs, journal rows now stacked (title,
date, amount — F-014 fixed and verified) with direction icons
and colours (unsigned transfer, red expense, green income)
and a delete action per row, "تراکنش جدید +" pinned.
`accounting_reports_*`: period dropdown ("ماه جاری"), month
title and description, commission report with per-deal rows
wrapping cleanly (F-002), cash-flow report below, "اکسل"
export links.

### People — clean
`people_*`: title, three person rows with avatar initials,
names, role + phone in Latin ("buyer • 09123456789"), edit /
delete actions, "+" FAB. The FAB's thick black border is a
widget-test focus artifact, not an app flaw (a bare FAB with
the stock Material theme renders the identical border in a
test with zero interaction).

### Personal assets — clean
`assets_*`: "حساب‌های بانکی" and "پیامک‌های بانکی" nav rows,
green summary hero ("مجموع دارایی‌های شخصی ۷۲۱٬۲۵۰٬۰۰۰
تومان" with the TGJU note), asset rows with the name, kind +
amount ("طلا • ۱۲٫۵ گرم") and value stacked (F-015 fixed
and verified: "طلای ۱۸ عیار", "سکهٔ بهار آزادی", "دلار
آمریکا" all fully readable), the cash row now showing its
real value ("پول نقد / نقد • ۲۵٬۰۰۰٬۰۰۰ تومان /
۲۵٬۰۰۰٬۰۰۰ تومان", F-018), edit / delete actions, "+"
FAB (same test-artifact border as people).

### Settings — clean
`settings_*`: "ظاهر" with three options ("هماهنگ با سیستم ✓"
selected, "روشن", "تیره"), "پیامک‌های بانکی" rows, "داده و
امنیت" ("نسخهٔ برنامه"), "پاک‌سازی عکس‌های اضافی" with its
description, "تغییر رمز عبور" with its 4–8 digit
explanation. All sections, labels and chevrons aligned.

### More — clean
`more_*`: five nav rows with icons, titles and subtitles
(اشخاص، معامله‌ها، حسابداری و گزارش‌ها، سطل زباله، تنظیمات),
chevrons on the left. Clean.

### Trash — clean
`trash_*`: one deleted file card with the long title
wrapping over three lines, deletion date, reason ("فایل
تکراری"), "بازیابی" button. Clean.

### Home shell — clean
`home_shell_*`: the dashboard inside the real shell with the
bottom navigation bar — "خانه" active (green), "دارایی‌ها",
"فایل‌ها", "تعهدات" with the red "۲" badge, "بیشتر". Labels
legible, active state clear.

### Photo cleanup — empty state clean; orphan-list state not capturable
`photo_cleanup_*`: the empty state renders (green hero with
"۰" and "عکس اضافی نیست؛ همهٔ عکس‌ها به یک فایل ملکی
وصل‌اند.") — clean. The loading skeleton was reviewed in an
earlier run and is clean (F-001). The orphan-list state
cannot be rendered in this harness (F-016) and is not
claimed as reviewed.

### Share page — captured honestly (offline error state)
`share_*`: title "اشتراک‌گذاری فایل" with the offline error
state — red error icon, "برای دیدن لینک‌ها اینترنت لازم
است." and a "تلاش دوباره" retry button. The test
environment has no network, so the share link cannot be
fetched; the error state itself is clean and correct. The
loaded share card (link + QR) could not be captured here.

### Reason sheet — clean in both themes
`reason_sheet_*`: the sheet over the dimmed Bank SMS page,
on its real surface (F-017): title "دلیل تراکنش", amount,
reason field, four reason chips, "اتصال" section with the
"متصل به چک / قسط / بدهی" link, "ثبت دلیل ✓" primary
button, red "رد کردن تراکنش" and "انصراف". All legible,
nothing truncated, in light and dark.
