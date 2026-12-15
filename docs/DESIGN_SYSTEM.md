# Paradise Design System

The authoritative design system for Paradise-Flutter (current
since the R-332 redesign; values below are read from
`lib/ui/paradise_theme.dart` / `paradise_tokens.dart`, which win
over this file if they ever disagree). One import covers it:
`package:paradise/ui/paradise_ui.dart`. Brand: ONE deep-green
accent (`#0C5A41`) for the primary action / active state only —
no large green blocks — on a cool near-white canvas, white
cards, hairline borders, minimal soft shadow. **There is no
blue anywhere** except the per-bank brand gradients.
Persian-only RTL (D-051/D-052), bundled **Vazirmatn** font
(Regular + Bold, offline), money in Rial stored and Toman
displayed truncated toward zero, Persian digits with the ٬
separator, unit after the amount. Full card/account/Sheba
numbers are shown **unmasked** everywhere in the app (owner
decision 2026-12-14, R-353); notifications and the public
share link show no numbers.

## Tokens

### Colours — `lib/ui/paradise_theme.dart`

`ParadiseColors` holds the theme-independent constants (brand,
hero gradient, bank gradients); `ParadisePalette` holds the
theme-dependent set. Widgets read the current palette through
`context.paradisePalette` — never hard-code a colour in a page.

| Token | Light | Dark | Use |
|---|---|---|---|
| background / surface / surfaceRaised | `#F4F6F5` / `#FFFFFF` / `#FFFFFF` | `#0C1713` / `#14211B` / `#1A2A22` | Canvas, cards, raised cards |
| surface2 / surface3 | `#E9EDEA` / `#D5DDD8` | `#1E2F27` / `#2A3D34` | Skeleton fill, drag handle |
| border / borderSoft / borderStrong | `#E2E8E4` / `#EDF1EE` / `#93A198` | `#24362D` / `#1C2C24` / `#7E9488` | Hairline, soft hairline, strong border |
| textHeading / text / textSecondary / textTertiary | `#17201C` / `#17201C` / `#5C6A62` / `#5A6960` | `#F2F7F4` / `#E6EEE9` / `#9DB8AA` / muted-on-dark | Headings, body, secondary, captions |
| primary / primaryHover / onPrimary / primarySoft | `#0C5A41` / `#117A57` / white / `#E4F0EA` | `#6FE3AE` / `#8FEBC0` / `#0D2319` / hero-from | Primary actions (the one accent) |
| brandDeep / brandGold | `#08452F` / `#B3A888` | same | Deep green, muted gold accent |
| hero gradient | dark green `#102A1F` → `#0D2319` family | same | Hero / rate cards, both themes |
| gold / goldSoft | `#8A5A00` / `#FDF3DD` | `#F0DFAE` / `#2A2415` | Highlights, brand moments only |
| success / danger / warning / info (+ soft, + on-) | `#0C7A4D` / `#B42318` / `#8A5A00` / `#0C5A41` | `#3ECF8E` / `#F0836F` / `#E8C87A` / `#6FE3AE` | Financial direction, FIXED |

Financial direction is fixed app-wide and no page may re-map
it: money in / received = success green, money out / owed /
overdue = danger red, pending = warning amber, info = deep teal
(never blue).

**Token change in this system (2026-12-10):** light `gold`
`#9A7B14` → `#7A5F0E`. The old value measured 3.82:1 on surface
and 3.26:1 on goldSoft — it failed WCAG AA for normal text.
The new value keeps the same antique-gold hue with a darker
value: 5.74:1 on surface, 4.91:1 on goldSoft, 5.35:1 on
background. Dark gold `#E2BA55` (9.58:1) is unchanged. No other
token changed: every other token already passed AA (see
"Contrast" below). The light gold was unused in `lib/` at the
time, so no screen changed colour.

Two more contrast fixes, both in shared widgets, not tokens:
bank-card secondary text (holder name, full unmasked number) is now
pure white instead of white 70% — white 70% measured 3.26–
3.96:1 on the gradient stops, pure white is 4.99:1 even on the
lightest stop (Saman). `ParadiseMoneyText` now derives its sign
and colour from the truncated Toman value: a sub-Toman negative
(e.g. −5 Rial) shows plain "۰" with no sign, matching
`formatToman`, instead of "−۰".

### Typography — `ParadiseTypography` (in `paradise_theme.dart`)

Vazirmatn (bundled Regular + Bold, D-101 — Dastkhat is gone),
no letter spacing, line heights per `docs/PERSIAN_RTL.md`
(body ~1.6). Real typography hierarchy; touch targets ≥44 dp
(48 dp controls); motion 200–300 ms ease-out.

| Style | Size | Weight | Line height | Use |
|---|---|---|---|---|
| display | 28 | 700 | 1.3 | Hero numbers, page titles |
| title | 20 | 700 | 1.4 | Section titles, app bar |
| heading | 18 | 700 | 1.4 | Page headings |
| cardTitle | 17 | 700 | 1.5 | Card titles, row titles |
| body | 15 | 400 | 1.6 | Body text |
| label | 13 | 600 | 1.5 | Labels, buttons, tags |
| caption | 12 | 400 | 1.5 | Captions, dates, subtitles |
| money | 20 | 800 | 1.3 | Signed transaction amounts |
| moneyLarge | 24 | 800 | 1.3 | Hero balances |

`balanceLarge` / `balanceSmall` are kept as aliases of
`moneyLarge` / `money` for existing code. Every style takes the
palette: `ParadiseTypography.body(context.paradisePalette)`.

### Spacing, radii, elevation, borders, icons — `lib/ui/paradise_tokens.dart`

- Spacing (`ParadiseSpacing`): `xs 4`, `sm 8`, `md 12`, `lg 16`, `xl 24`, `xxl 32`; `pagePadding 18`, `cardGap 12`, `section 24`.
- Radii (`ParadiseRadii`): card 16, control 12, hero 16, bank card 24, file card 20, sheet 24, inner 12, small 8, full 999.
  Use these, never literal numbers.
- Elevation (`ParadiseElevation`): `none`, `soft` (default card:
  one low emerald-tinted layer), `medium` (raised card), `strong`
  (dialogs/sheets), `hero` (gradient cards). Cards keep the
  hairline border; the shadow only lifts them so they stop
  looking flat on the canvas.
- Borders (`ParadiseBorders`): `hairline 1`, `strong 2`, plus
  `hairlineSide` / `strongSide` / `primarySide` helpers that take
  the colour from the palette.
- Icon sizes (`ParadiseIconSizes`): `sm 16`, `md 20`, `lg 24`,
  `xl 48` (empty-state artwork).
- Touch targets (`ParadiseTargets.min`): 48 dp. Every tappable
  control is at least 48 × 48.

### Motion — `ParadiseMotion` (in `paradise_tokens.dart`)

`instant 150 ms`, `fast 200 ms`, `standard 250 ms`,
`slow 400 ms`, `maxEntrance 500 ms`, `staggerStep 40 ms`;
curves `easeOut` (entrances), `easeInOut` (state changes),
`press` (press feedback). No animation in the app runs longer
than 500 ms. Every motion helper respects
`MediaQuery.disableAnimations`.

## Components — `lib/ui/widgets/`, one file per component

Import from `package:paradise/ui/widgets/paradise_widgets.dart`
(the barrel, kept for existing pages) or from
`package:paradise/ui/paradise_ui.dart` (everything).

| Widget | File | Constructor (key parameters) |
|---|---|---|
| `ParadiseButton` | paradise_button.dart | `ParadiseButton({label, onPressed, variant, icon, loading, fullWidth, semanticLabel})` — variants `primary` / `secondary` / `danger`; null `onPressed` disables; `loading` shows a spinner and ignores taps. `ParadiseTextButton({label, onPressed, danger})`. `ParadiseIconButton({icon, onPressed, tooltip, semanticLabel, color})` — 48 dp, labelled. No forward chevron exists in this design system any more (R-249): a tappable row needs no arrow mark. |
| `ParadiseCard` | paradise_card.dart | `ParadiseCard({child, padding, onTap, elevation})` — standard shell, soft shadow. `ParadiseGradientCard({child, colors, padding, onTap})` — gradient shell. `ParadiseHeroCard({child, padding, onTap})` — brand hero gradient. `ParadiseBankCard({account, locale, onTap, onRefresh})` — per-bank gradient, FULL unmasked card number (R-353). No letter badge (R-254): the bank NAME in text is the identifier. |
| `ParadiseSegmentedTabs` | paradise_segmented_tabs.dart | `ParadiseSegmentedTabs({tabs, selectedIndex, onChanged})`, `ParadiseSegmentedTab({label, icon})` — premium segmented pill control (R-252): soft track, sliding primary pill, 48 dp targets, press feedback, RTL-correct (first tab on the right), reduced-motion respected, Semantics selected state. Use it for top section switching instead of a plain text TabBar. |
| `ParadiseTextField` | paradise_text_field.dart | `ParadiseTextField({controller, label, hint, errorText, keyboardType, obscureText, readOnly, maxLines, prefixIcon, suffixIcon, onChanged, onSubmitted, normalizeDigits, inputFormatters, semanticLabel, enabled})` — 12 px radius (control), 2 dp primary focus border. `normalizeDigits` converts Persian/Arabic-Indic digits to Latin as typed (`ParadiseDigitInputFormatter`, `paradiseDigitsToLatin`). |
| `ParadiseSearchField` | paradise_search_field.dart | `ParadiseSearchField({controller, hint, onChanged, onSubmitted, semanticLabel})` — search icon + clear button (appears only with text). |
| `ParadiseChip` / `ParadiseTag` | paradise_chip.dart | `ParadiseChip({label, selected, onSelected, icon})` — selected = primary soft fill + 2 dp primary border + check icon (never colour alone). `ParadiseTag({label, role, icon})` — roles `primary` / `success` / `danger` / `warning` / `info` / `gold`, text on its soft fill. |
| `ParadiseSectionHeader` | paradise_section_header.dart | `ParadiseSectionHeader({title, subtitle, actionLabel, onAction})` — title + optional trailing text-button action. |
| `ParadiseIconTile` | paradise_icon_tile.dart | `ParadiseIconTile({icon, tone, size})` — 40 dp soft-tinted rounded square (corners = size/5, the nested-corner harmony) holding the leading icon; tones `primary` / `gold` / `success` / `warning` / `danger` / `info` / `neutral` map to the fixed palette pairs, so a tile can never drift off-token. The standard opening element for menu/list rows (Trigen visual structure): rows scan by tile colour and shape. Decorative — it sits inside the card that owns the tap target; no chevron ever follows (R-249). Scales: 32 dp for compact rows, 44/56 dp for headers, 72 dp for the property no-photo fallback (same silhouette as the photo thumbnail). |
| `ParadiseEmptyState` | paradise_empty_state.dart | `ParadiseEmptyState({icon, title, message, actionLabel, onAction})` — icon + one line + one action. |
| `ParadiseErrorState` | paradise_error_state.dart | `ParadiseErrorState({message, title, retryLabel, onRetry})` — danger icon + message + retry button. |
| `ParadiseSkeletonList` / `ParadiseSkeletonCard` / `ParadiseSkeletonHero` / `ParadiseSkeletonBox` | paradise_skeleton.dart | `ParadiseSkeletonList({itemCount})` (default 4 rows mirroring the transaction row), `ParadiseSkeletonCard()`, `ParadiseSkeletonHero()` (mirrors the hero card), `ParadiseSkeletonBox({width, height, borderRadius})`. Shimmer placeholders that mirror the real layout. |
| `ParadiseMoneyText` / `ParadiseBalanceText` | paradise_money_text.dart | `ParadiseMoneyText({amountRial, style, showSign, withUnit})` — signed, explicit +/−, direction colour. `ParadiseBalanceText({amountRial, style})` — unsigned with unit. Both use `formatToman` (Rial → Toman, truncated toward zero). |
| `ParadiseBadge` | paradise_badge.dart | `ParadiseBadge({count, dot, showZero, semanticLabel})` — hidden at 0, caps at "۹۹+". |
| `ParadiseAppBar` | paradise_app_bar.dart | `ParadiseAppBar({title, actions, leading, centerTitle, bottom})` — centred title, no elevation. |
| `ParadiseBottomNav` | paradise_bottom_nav.dart | `ParadiseBottomNav({items, currentIndex, onTap})` — exactly 5 `ParadiseBottomNavItem({label, icon, activeIcon, semanticLabel, badgeCount})`, 48 dp targets, labels always shown. |
| `ParadiseSheet` / `showParadiseSheet` | paradise_sheet.dart | `showParadiseSheet<T>({context, child, title, isDismissible, enableDrag})` — rounded top, drag handle, scrollable body. Motion contract (R-264): 250 ms in/out via `sheetAnimationStyle`, instant when `MediaQuery.disableAnimations`. |
| `ParadiseDialog` / `showParadiseDialog` / `showParadiseConfirmDialog` | paradise_dialog.dart | `showParadiseConfirmDialog({context, title, message, confirmLabel, cancelLabel, destructive})` returns `bool?`. `ParadiseDialog({title, content, actions, icon})` — 12 px radius (control). Motion contract (R-264): explicit `DialogRoute`, 150 ms fade, instant when `MediaQuery.disableAnimations`. |
| `showParadiseSnackBar` | paradise_snackbar.dart | `showParadiseSnackBar(context, message, {actionLabel, onAction, isError, duration})` — floating, 12 px radius (control), danger styling when `isError`. |
| `ParadiseTransactionRow` | paradise_transaction_row.dart | `ParadiseTransactionRow({doc, accountLabel, locale, onTap})` — direction icon, Jalali date, detail lines, signed amount; direction by icon + text, never colour alone. |
| `ParadiseStatChip` | paradise_stat_chip.dart | `ParadiseStatChip({label, value, icon, isMoney, danger, success})` — label + value pill, direction colour role. |
| `ParadiseBanner` / `ParadisePrimaryButton` | paradise_widgets.dart | Kept for existing pages. `ParadiseBanner({message, actionLabel, onAction, isWarning})`. `ParadisePrimaryButton({label, icon, onPressed})` now delegates to `ParadiseButton` (full width, primary). New code uses `ParadiseButton` directly. |

## Motion — `lib/ui/paradise_motion.dart`

- `paradiseAnimationsEnabled(context)` — false when
  `MediaQuery.disableAnimations` is set.
- `paradisePageRoute<T>(builder)` — standard page transition:
  fade + slide, RTL-aware (new page enters from the left in RTL,
  from the right in LTR), 250 ms. Use it for every `push`
  instead of a bare `MaterialPageRoute`.
- `ParadiseStaggeredEntrance({index, child})` — list entrance:
  fade + small rise, delayed `index × 40 ms`.
- `ParadisePressScale({child, onTap, scale})` — 0.97 press
  scale + light haptic on Android (guarded; any failure is
  ignored). Used inside `ParadiseCard` taps.
- `ParadiseCountUpMoney({amountRial, style, loading, withUnit})`
  — counts the displayed Toman value to the new amount over
  400 ms. Never animates while `loading` is true; shows the final
  value immediately when animations are disabled.
- `ParadiseShimmer({child})` — soft light sweep for skeletons;
  static when animations are disabled.
- `ParadiseAnimatedContainer({child, color, borderColor,
  borderRadius, padding, shadows, duration, onTap})` — theme-aware
  container whose colour/border/shadow animate on theme change
  instead of snapping.

## Rules for adding a new screen

1. Import `package:paradise/ui/paradise_ui.dart` (or the
   component file). Never import `material.dart` colours
   (`Colors.red`, `Colors.green`, `Colors.white70`) for UI
   meaning — use the palette.
2. Layout with `EdgeInsetsDirectional`, `AlignmentDirectional`,
   `TextAlign.start`, `CrossAxisAlignment.start`. Numbers, money,
   code and phone numbers go in `Directionality(ltr)`.
3. No forward chevron anywhere (R-249): a tappable row needs no
   arrow mark — do not use `ParadiseForwardChevron` or
   `Icons.chevron_*`. The framework back button is used for "back".
   Never mirror logos, checkmarks, clocks or numbers.
4. Text: use `ParadiseTypography`, never a literal `fontSize`.
   No letter spacing. Persian digits via `formatToman` /
   `toFaDigits`; inputs accept Persian digits and convert with
   `normalizeDigits: true` where the value is numeric.
5. Money: always `ParadiseMoneyText` / `ParadiseBalanceText` /
   `ParadiseCountUpMoney`. Never format money by hand, never
   round, never feed a display value back into a calculation.
6. Loading: a skeleton that mirrors the layout
   (`ParadiseSkeletonList` / `ParadiseSkeletonCard` /
   `ParadiseSkeletonHero`), never a bare
   `CircularProgressIndicator` as the whole screen. Errors get
   `ParadiseErrorState` with retry; empty lists get
   `ParadiseEmptyState` with one action.
7. Navigation: `paradisePageRoute` for pushes; dialogs via
   `showParadiseDialog` / `showParadiseConfirmDialog`; sheets
   via `showParadiseSheet`; messages via `showParadiseSnackBar`.
8. Touch targets ≥ 48 dp; every icon-only button gets a
   `tooltip` and a semantic label (`ParadiseIconButton` does
   this); every image/icon-only control gets a `Semantics` label.
9. Direction colours are fixed: in = success, out = danger,
   pending = warning. Do not invent a new meaning for a colour.
10. New component? Add one file under `lib/ui/widgets/`, export
    it from `paradise_widgets.dart`, add a widget test in
    `test/`, and document it in the table above.
11. Safe zone (R-242): use the contract in
    `lib/ui/paradise_safe_zone.dart`, never an ad-hoc SafeArea or
    padding — see "Safe zone" below.

## Safe zone (R-242)

One contract decides where content and tappables may sit, so a
button can never end up where it cannot be tapped — under the
notch, the status bar, the gesture bar, the bottom navigation
bar, or a floating action button (owner field report 2026-11-27).
The contract lives in `lib/ui/paradise_safe_zone.dart` (exported
from `lib/ui/paradise_ui.dart`):

| Piece | What it is |
|---|---|
| `ParadiseSafeZone.pagePadding` | Standard page padding: `ParadiseSpacing.pagePadding` (16 dp) on every side. Never invent another page padding. |
| `ParadiseSafeZone.pageInsets(context, {underBottomNav, underFab})` | Padding for a scrollable page body (ListView, SingleChildScrollView): the page padding PLUS whatever system inset is actually present at each edge. Use INSTEAD of a SafeArea around the list — never both, or the inset is counted twice. `underFab: true` adds `ParadiseSpacing.fabClearance` (88 dp) so the last item never slides under the FAB. |
| `ParadiseSafeZone.safeRect(context)` | The rect every tappable's centre must lie inside: the screen minus the status bar, notch, side insets and gesture bar. |
| `ParadiseSafeZone.bottomNavRect(context)` / `bottomNavClearance(context)` | The rect the 64 dp bottom navigation bar occupies (bar + gesture bar below it). No page content may be tapped through it; the bar's own tabs are the one exception. Tab content ends above the bar — the Scaffold lays the body out above it, never use `extendBody` to draw under it. |
| `ParadiseSafePage({child})` | Full-page wrapper for screens that own their Scaffold body and are not a scrollable list (permission gate, PIN lock): a SafeArea carrying the contract, so a button pinned at the foot of the page can never sit under the gesture bar. |
| `ParadiseSafeBottomBar({child})` | Pinned bottom action bar for a Scaffold's `bottomNavigationBar` slot (properties, deals, accounting: one full-width primary button). SafeArea with `top: false` + standard page padding. |

Rules:

1. System insets are never ignored. A page either wraps its
   content in `ParadiseSafePage` or gives its scrollable list
   `pageInsets` — never neither, never both.
2. No tappable element may sit under system UI: every button's
   centre must lie inside `safeRect` and outside the bottom
   navigation bar's rect. Touch targets stay ≥ 48 dp (rule 8
   above).
3. A Scaffold already removes the top inset when it has an
   AppBar and the bottom inset when it has a
   bottomNavigationBar, so `pageInsets` only ever adds what is
   actually there.

Enforcement: `test/safe_zone_scan_test.dart` renders the
permission gate, the PIN lock setup, the home shell's five tabs,
bank accounts and settings at 360x800 and 412x915 (light theme,
RTL fa locale, 24 dp status bar + 20 dp gesture bar injected
through MediaQuery), scrolls through each page's whole content,
and fails if any tappable's centre leaves the safe rect, is
covered by the bottom navigation bar, or any RenderFlex
overflows. The scan was verified to catch the bug class: with
the dashboard's old fixed 16 dp top padding and a 60 dp status
bar it fails on the dashboard bell button at (40, 40).

Migrated to the contract (2026-12-10): permission gate and PIN
lock (`ParadiseSafePage`); properties, deals and accounting
bottom bars (`ParadiseSafeBottomBar`); list paddings in
dashboard, bank accounts, assets (personal tab keeps
`underFab: true`), more, settings and properties
(`pageInsets`). Before the migration the dashboard's top row
started a fixed 16 dp from the screen top, so on a phone with
a tall status bar / notch the title and bell sat under it —
now the real system inset is added.

Still ad-hoc (not migrated — the helper is not a clean swap
there, migrate when the screen is next touched): the bottom
navigation bar itself (`lib/ui/widgets/paradise_bottom_nav.dart`,
its SafeArea IS the nav's inset handling), bottom sheets
(`lib/ui/widgets/paradise_sheet.dart`), and the map picker
(`lib/pages/map_picker_page.dart`, SafeArea around a full-screen
map with its own overlay controls).

## Contrast (measured, WCAG AA ≥ 4.5:1 normal text)

Computed from the token hex values with the WCAG relative-
luminance formula (script `/tmp/contrast.py`; the same ratios
are locked in `test/paradise_tokens_test.dart`).

| Pair | Light | Dark |
|---|---|---|
| Body on surface | 13.79:1 | 14.43:1 |
| Heading on surface | 16.63:1 | 16.02:1 |
| Secondary / tertiary on surface | 6.87 / 6.50:1 | 8.22 / 6.68:1 |
| Primary on surface; white on primary | 7.61 / 8.02:1 | 9.78 / 8.57:1 |
| Success / danger / warning / info on surface | 5.69 / 5.69 / 5.42 / 5.85:1 | 9.75 / 8.97 / 10.80 / 9.65:1 |
| Direction text on its soft fill | 4.72–4.83:1 | 7.86–8.99:1 |
| Gold on surface / on goldSoft | **5.74 / 4.91:1** (fixed, was 3.82 / 3.26:1) | 9.58 / 8.08:1 |
| White on every bank-gradient stop | 4.99–19.30:1 (lightest: Saman from-stop) | same (gradients are theme-independent) |
| White on hero gradient | 6.27 / 15.52:1 | same |
| Brand deep `#052A1E` on brand gold `#D9A93C` (avatar) | 7.14:1 | same |

The hairline border measures 1.22:1 — it is decorative only
(border, not text) and is fine. White on brand gold (2.17:1)
is never used for text. (The gold-circle avatar the old
contrast note mentioned here is gone — R-254 removed the
letter badge from every bank card, so no text sits on gold
anywhere any more.)

## UI-UX-Trigen rules (2026-12-11 redesign)

The 2026-12-11 redesign follows the UI-UX-Trigen skill
(github.com/001vcproject/UI-UX-Trigen) on top of the R-207 brand.
The skill's numbers that this system enforces:

| Rule | Value in Paradise |
|---|---|
| Motion duration | 150-300 ms (`ParadiseMotion.instant/fast/standard`); entrances never over 500 ms |
| Enter / exit easing | ease-out in (`easeOutCubic`), ease-in out for swaps (`easeInOutCubic`) |
| List stagger | 40 ms per item, capped at 8 steps so a long list still finishes inside 500 ms |
| Button press | scale to 0.97 with spring return + light haptic on Android (`ParadisePressScale`) |
| Animation engine | transform + opacity only; every helper honours `MediaQuery.disableAnimations` |
| Touch target | 48 dp minimum (`ParadiseTargets.min`); keypad keys 76 dp |
| Persian body text | 16 dp (`ParadiseTypography.body`, Trigen's "Persian reads one size smaller" rule) |
| Nested corners | inner = outer - edge gap: `ParadiseRadii.inner` (8) inside a 14 dp card |
| Feedback | a state change is never silent: snackbars pop in a check/error icon (`ParadisePopIn`, Trigen "pulse to confirm") |
| Icon state changes | crossfade + slight scale (bottom nav), never a hard swap |
| Persian copy | verb + specific object on buttons, ZWNJ correct, Persian digits, prices grouped with a تومان unit, no letter-spacing |

New in this pass: `ParadiseRadii.inner`, `ParadiseTypography.body`
16 dp, `ParadisePopIn`, snackbar feedback icons, and the bottom
nav's animated M3-style active pill (soft `primarySoft` behind the
icon, scale/fade 200 ms) with an `AnimatedSwitcher` glyph crossfade
and a pop-in badge.

## Before/after per screen

Template for the screen-redesign agents. One row per screen;
fill in only screens you actually changed, with the file and
what moved to the design system. Do not invent entries.

| Screen (file) | Before | After | Notes |
|---|---|---|---|
| Permission gate (`lib/permissions/permission_gate.dart`) | Bare `CircularProgressIndicator` while checking; plain `ListTile` steps with hard-coded `fontSize: 20` title; two `FilledButton`s at the end of a scrolling column | Skeleton (`ParadiseSkeletonCard` + `ParadiseSkeletonList`) while checking; gold-shield brand mark, `ParadiseTypography` title/body, emerald progress bar, one step at a time (granted = green check, current = numbered disc on a soft-emerald `ParadiseAnimatedContainer`, later = muted), staggered step entrances, `ParadiseButton` primary pinned at the bottom + secondary auto-start confirm | Same 4 steps in the same order, same Persian strings, same callbacks and persistence; no new strings. The pinned button keeps the primary action thumb-reachable on a short phone. |
| PIN lock (`lib/auth/pin_lock.dart`) | Bare spinner while checking; raw `TextField` with hard-coded `fontSize: 24` / `letterSpacing: 8`; error as red `Text` (`Colors.red`); lockout countdown as plain text; `FilledButton` with an inline spinner | Skeleton mirroring the PIN layout while checking; `ParadiseTextField` (obscure, numeric, `normalizeDigits`, 8-digit limit) with the error as its `errorText`; on-screen numeric keypad (64 dp keys, `ParadisePressScale`, types into the same controllers as the fields); lockout countdown as a warning `ParadiseTag`; gold lock brand mark; `ParadiseButton` with `loading`, pinned at the bottom | Same setup/unlock/lockout flow, same strings, same 5-attempt lockout; the keypad targets the last-edited field in setup. No test changes needed — the fields are still `TextField`s underneath. |
| Dashboard (`lib/pages/dashboard_page.dart`) | Bare `ParadiseSkeletonList` as the whole loading screen; hero built by hand (`Colors.white70` captions — failed AA — and `fontSize: 28/14` literals); red badge built by hand (`Colors.red`); three `OutlinedButton.icon` quick actions; hand-built activity rows; plain-text empty cards; `AlertDialog` + `FilledButton` for a new reminder; `MaterialPageRoute` | Loading mirrors the layout (`ParadiseSkeletonHero` + card + list); `ParadiseHeroCard` with `ParadiseCountUpMoney` (400 ms, never while loading) and pure-white captions; `ParadiseBadge` + `ParadiseIconButton` for the bell; three thumb-sized quick-action tiles (`ParadiseCard`, icon + label); accounts as staggered `ParadiseCard`s with `ParadiseBalanceText` (the chevron added here was removed again by R-249 — no arrow mark on tappable rows); recent activity as `ParadiseTransactionRow`s with the bank + last-4 label; `ParadiseEmptyState`s; reminder dialog via `showParadiseDialog` + `ParadiseDialog` + `ParadiseTextField`; `paradisePageRoute` | Same sections, strings, callbacks and data; hero chips now count up too (BalanceText forces the body text colour, so it cannot sit on the gradient — noted in code). The old activity rows showed no reason lines; the shared row adds the bank/reason lines, as on Bank Accounts. |
| Bank accounts (`lib/pages/bank_accounts_page.dart`) | Loading was only `ParadiseSkeletonList`; scan button was `ParadisePrimaryButton` with a separate `LinearProgressIndicator`; `AppBar` + raw `IconButton`s; `MaterialPageRoute`s; `ScaffoldMessenger` snackbar; pager dots with literal 200/300 ms durations | Loading mirrors the layout (`ParadiseSkeletonHero` + list); empty state carries the one action (`بررسی پیامک`, same label/callback — still exactly one on the page); scan button is a `ParadiseButton` whose `loading` spinner replaces the progress bar; `ParadiseAppBar` + `ParadiseIconButton`s; `paradisePageRoute`; `showParadiseSnackBar(isError: true)`; dot timings from `ParadiseMotion`; transaction rows staggered (delay capped at 8 steps) | Same pager, dots, banners, flows and strings. `ParadiseBankCard` lost its gold letter badge in R-254 (name is the identifier now) but keeps its gradient, full unmasked number (R-353), balance and last-update line. |
| Assets (`lib/pages/assets_page.dart`) | One long scroll (R-247): bank cards stacked vertically, then ALL transactions, then the personal-assets footer — no way to switch sections, and the cards had a gold circular letter badge | Two separate sections switched from the top (R-252, D-055): a pinned `ParadiseSegmentedTabs` pill control (sliding primary pill, icons + labels, RTL-correct, reduced-motion respected) with exactly two tabs — bank accounts / personal assets — and an `AnimatedSwitcher` between two separate scroll views (one scroll controller per tab, FAB only on the personal tab). The bank tab is a swipeable carousel (R-253, peek clause superseded by R-274): one `ParadiseBankCard` at a time in a `PageView` (viewportFraction 1.0, one full card, no peek of the next card — the peek sliced the next card's white bank name), windowed dots + a tappable "۱ از ۴" counter opening the full list, RTL swipe (first card on the right, drag-right advances), and the transactions below belong to the shown card. The gold letter badge is gone from every bank card (R-254): the bank NAME is the identifier, larger, with refresh on a soft white disc | Same per-bank gradients, full unmasked numbers (R-353), balance in Toman, last-update line, reason mechanism and cheque/installment links; same personal-assets content and empty state; the Obligations page's plain text TabBar was NOT copied or changed — only the idea (top switching) was taken and made better. |
| Account history (`lib/pages/account_history_page.dart`) | No loading state — the empty state flashed while history loaded; load error was a `ParadiseBanner` above the empty state; raw `showModalBottomSheet` + `TextField`s for editing; `ScaffoldMessenger` snackbars; raw `IconButton` copy buttons and edit button; balance via `Text(formatTomanWithUnit(...))` | Skeleton (hero + list) while loading; load error is a `ParadiseErrorState` with retry; edit sheet via `showParadiseSheet` with `ParadiseTextField`s (Persian digits normalised on number fields, LTR Sheba field); `showParadiseSnackBar`; `ParadiseIconButton`s; `ParadiseBalanceText` for the balance; header/details/rows staggered (delay capped) | Same history, details, edit fields, save logic and strings; the balance is still never editable. |
| Bank SMS review (`lib/pages/bank_sms_page.dart`) | Loading was a centred `ParadiseSkeletonList`; plain `AppBar` + `TabBar`; day header was a title + a single caption line (`ورودی X • خروجی Y`); rows unanimated | Loading mirrors the grouped list (card + rows); `ParadiseAppBar` with palette-coloured `TabBar`; day header uses `ParadiseTypography.heading` plus in/out `ParadiseStatChip`s (green in, red out, money style); rows staggered (delay capped) | Same 3 tabs, same counts, same Jalali-day grouping and per-day sums, same reason-sheet flow. The in/out words and values are unchanged, only laid out as chips. |
| Home shell (`lib/pages/home_shell.dart`) | Framework `BottomNavigationBar`, instant tab switches, no badge | `ParadiseBottomNav` (5 tabs, same order/labels), 250 ms fade on tab change over one persistent `IndexedStack` (tabs keep state), due-alert count badge on the Obligations tab | `lib/main.dart` needed no change — `HomeShell` was already wired. Badge reuses the dashboard's `dueAlertCandidates` count. |
| People — REMOVED (R-260, 2026-12-11) | `AppBar` + bare `ParadiseSkeletonList` in a `Center`, empty state with no action, raw `AlertDialog` form, bare `IconButton`s, FAB with no tooltip | The whole section was removed by owner order (R-260): `lib/pages/people_page.dart`, the Person model and the store/sync paths are deleted; deals and obligations keep buyer/seller/owner names as PLAIN TEXT. Old trashed person rows stay listed in the trash with an explanatory caption and purge after 30 days; the legacy `phase5_people` key is deleted only by the data wipe. The server table `public.people` was dropped (R-266). This row is kept so the removal is not silently forgotten. | Nothing — the section no longer exists. |
| Personal assets (`lib/pages/assets_page.dart`) | `AppBar`, bare skeleton, total as a plain `phase5InfoRow` in a card, raw `chevron_left` icons, raw `AlertDialog` form, raw `SnackBar`s, empty assets as a plain card text | `ParadiseAppBar` with labelled refresh action, hero/skeleton loading, `ParadiseHeroCard` total with `ParadiseCountUpMoney` (never animated while loading) + live-price source/time line, edit as a `showParadiseSheet` (quantity-change reason field now appears live as the amount is typed), `showParadiseSnackBar` errors, `ParadiseEmptyState` with a `دارایی جدید` action, staggered rows/cards (capped at 8), `ParadiseBalanceText` values, labelled edit/delete buttons, `paradisePageRoute` pushes | The quantity-change reason field previously only re-appeared when a dropdown changed; it now appears as soon as the amount differs. Same labels, same validation, same delete-reason flow. |
| Settings (`lib/pages/settings_page.dart`) | `AppBar`, `EdgeInsets.all(24)` + literal `SizedBox(24/16/8)`, `RadioListTile` theme rows, `FilledButton` with an inline spinner, raw `TextField` PIN fields with `TextStyle(fontSize: 20)`, plain `ListTile` photo-cleanup row, raw `MaterialPageRoute` | `ParadiseAppBar`, token spacing throughout, theme as three `ParadiseChip`s (system/light/dark), info rows grouped in `ParadiseCard`s, photo cleanup as a tappable card (no chevron — R-249), PIN fields styled with `ParadiseTypography.moneyLarge` + token radius (letter spacing kept — PINs are Latin digits only), `ParadiseButton` with `loading`, `paradisePageRoute` | PIN-change widget tests still pass unchanged (`FilledButton` finder still matches `ParadiseButton`). |
| More + Trash (`lib/pages/more_page.dart`) | `AppBar`, menu rows built by a helper with raw `chevron_left`, `MaterialPageRoute` pushes, trash restore as a raw `FilledButton` + raw `SnackBar`, empty trash as a bare column | `ParadiseAppBar`, staggered menu cards with `paradisePageRoute` (no chevron — R-249), trash restore as `ParadiseButton` with `showParadiseSnackBar` (error styling when restore fails), skeleton list while loading | Same five entries, same order, same trash behaviour. |
| Photo cleanup (`lib/pages/photo_cleanup_page.dart`) | `AppBar`, bare skeleton, summary as a plain card, orphan names as plain caption text, raw `AlertDialog` confirm, `ParadisePrimaryButton` delete | `ParadiseAppBar`, hero/skeleton loading, `ParadiseHeroCard` dry-run preview (orphan count as the primary number + total files + size), orphan file names as staggered cards (capped at 8), two-step confirm via `showParadiseConfirmDialog` (destructive), delete as a danger `ParadiseButton` with `loading` | Same dry-run-first flow, same result strings. |
| Reason sheet (`lib/pages/reason_sheet.dart`) | Raw `showModalBottomSheet` + `AlertDialog` pickers, raw `TextField`, `ActionChip`/`FilterChip`, `OutlinedButton`s, raw `SnackBar`s | `showParadiseSheet` (titled, drag handle, token radius), `ParadiseTextField` (200-char limit kept via formatter), top reasons + own-transfer as `ParadiseChip`s, link actions as secondary `ParadiseButton`s, save as primary `ParadiseButton`, reject/cancel as `ParadiseTextButton`s, pickers as `ParadiseDialog`s, `showParadiseSnackBar` errors | Same return contract, same link/reject logic. |
| Shared helpers (`lib/pages/phase5_helpers.dart`) | `phase5Field` raw `TextField` (8 px radius), `askDeleteReason` raw `AlertDialog`, `phase5InfoRow` fixed 110 px label, photo loading as a bare spinner, viewer as pure black/white | `phase5Field` delegates to `ParadiseTextField`, `askDeleteReason` is a `ParadiseDialog` (500-char limit kept via formatter), `phase5InfoRow` uses flex instead of a fixed width, photo loading is a `ParadiseSkeletonBox`, viewer uses the brand-deep token with white token-styled title | `confirmDelete` / `readTomanField` were already converted to Paradise components before this pass; they were left as-is. |
| Motion (`lib/ui/paradise_motion.dart`) | `ParadiseStaggeredEntrance` used an uncancelled `Future.delayed`, leaving a pending timer if the tree was disposed early (failed the home-shell widget test) | The delay is a `Timer` cancelled in `dispose`; behaviour in the app is unchanged | Design-system bug fix, not a screen change. |
