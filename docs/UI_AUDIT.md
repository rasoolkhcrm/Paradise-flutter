# UI Audit — Paradise-Flutter (2026-12-10)

Scope: `lib/pages/*.dart`, `lib/auth/pin_lock.dart`,
`lib/permissions/permission_gate.dart`, `lib/ui/` (theme, widgets,
format). Method: code inspection + WCAG contrast ratios computed
from the token hex values (script `/tmp/contrast.py`, WCAG 2.x
relative-luminance formula). No screen was redesigned here; fixes
land in the design system (`docs/DESIGN_SYSTEM.md`).

## Contrast (measured)

AA normal text needs ≥ 4.5:1; large text (≥ 18 pt / 14 pt bold) ≥ 3:1.

| Pair | Ratio | Verdict |
|---|---|---|
| Light body `#232B26` on surface `#FAF9F4` | 13.79:1 | Pass |
| Light secondary `#4F5A4C` / tertiary `#525E4C` on surface | 6.87 / 6.50:1 | Pass |
| Light primary `#0A5C40` on surface; white on primary | 7.61 / 8.02:1 | Pass |
| Light success `#22713F`, danger `#B3372C`, warning `#85600A`, info `#0E6B7A` on surface | 5.69 / 5.69 / 5.42 / 5.85:1 | Pass |
| Light direction text on its soft fill | 4.72–4.83:1 | Pass |
| Dark body `#E4EAE0`, secondary `#A7B5A1`, tertiary `#93A48E` on surface `#141A15` | 14.43 / 8.22 / 6.68:1 | Pass |
| Dark primary `#79D2AC` on surface; `#052A1E` on primary | 9.78 / 8.57:1 | Pass |
| Dark success/danger/warning/info on surface | 8.97–10.80:1 | Pass |
| Dark direction text on its soft fill | 7.86–8.99:1 | Pass |
| White on every bank-gradient stop | 4.99–19.30:1 | Pass |
| **Light gold `#9A7B14` on surface / on goldSoft** | **3.82 / 3.26:1** | **FAIL AA normal text** |
| **White 70% on bank/hero gradients** (number, holder name, hero captions) | **3.26–3.96:1** | **FAIL AA normal text** |
| White on brand gold `#D9A93C` (never used as text; avatar circle only) | 2.17:1 | Fail — do not use |
| Hairline border (10% ink) on surface | 1.22:1 | Decorative only — OK |

Fixes (in the design system, not in screens): light `gold`
`#9A7B14` → `#7A5F0E` (5.74:1 on surface, 4.91:1 on goldSoft,
5.35:1 on background — same antique-gold hue, darker value);
bank-card secondary text uses pure white instead of white 70%
(pure white is 4.99:1 even on the lightest gradient stop, Saman).
Dark gold `#E2BA55` (9.58:1) is unchanged. Money figures inherit
the body/direction ratios above and pass in both themes.

## Findings

1. **Hard-coded colours outside `lib/ui`** — `dashboard_page.dart:215`
   (`Colors.red`), `:563` (`Colors.white.withValues(alpha: 0.12)`),
   `share_page.dart:233,276-277` (`Colors.red`, `Colors.green.shade700`),
   `map_picker_page.dart:93` (`Colors.red`), `pin_lock.dart:455`
   (`Colors.red`), `phase5_helpers.dart:267-273`
   (`Colors.black`/`Colors.white` photo viewer). These bypass the
   fixed direction colours (in = success green, out = danger red)
   and both themes. Only `ParadiseBankCard` and the dashboard hero
   use a token gradient.
2. **Hard-coded spacing** — raw `SizedBox(height: 24/16/8)` in
   `settings_page.dart:234-286` and elsewhere; 29 `EdgeInsets.all`,
   24 `EdgeInsets.only`, 14 `EdgeInsets.symmetric` in pages, most
   with literal numbers instead of `ParadiseSpacing`. The spacing
   scale itself (`4/8/12/16/24/32`) is used well where it is used
   (98 × `sm`, 46 × `md`, 31 × `pagePadding`).
3. **Radii** — consistent at 14 px via `ParadiseRadii.card` in
   shared widgets, but dialogs and bottom sheets use the framework
   defaults (`showDialog` × 11, `showModalBottomSheet` × 1), so
   their corners do not match the card radius. No elevation or
   shadow exists anywhere: every card is flat surface + hairline
   border, which reads washed-out on the warm-stone background,
   especially in dark theme.
4. **Typography** — hard-coded `TextStyle(fontSize: 28/20/18/14/12/11)`
   in `dashboard_page.dart:225-264,573-577`, `settings_page.dart:270,
   383`, `pin_lock.dart:410,441-442`, `permission_gate.dart:244`.
   `ParadiseTypography` defines sizes/weights but no line heights
   (Persian needs ~1.6), and there is no `heading` or `money` step
   between `title` (20) and `cardTitle` (17). PIN fields use
   `letterSpacing: 8` (`pin_lock.dart:410`, `settings_page.dart:383`;
   Latin digits only, so allowed, but it is a one-off value).
5. **No motion** — the only animation in the app is one
   `AnimatedContainer` (`bank_accounts_page.dart:796`). No page
   transition (plain `MaterialPageRoute` everywhere), no list
   entrance, no press feedback, no staggered content. Tab switches
   in `home_shell.dart` (`IndexedStack`) are instant. Nothing
   checks `MediaQuery.disableAnimations`.
6. **Bare loading spinners** — `CircularProgressIndicator` with no
   label or skeleton in `permission_gate.dart:221`,
   `pin_lock.dart:354,481`, `assets_page.dart:319`,
   `deals_page.dart:234`, `settings_page.dart:312`,
   `phase5_helpers.dart:206`. Only the bank accounts page shows a
   skeleton (`ParadiseSkeletonList`); it is a static grey block,
   not a shimmer, and does not mirror the bank-card hero layout.
7. **Touch targets / semantics** — 20 `IconButton`s vs 11 `tooltip`s
   across pages (e.g. `properties_page.dart:762-788`,
   `people_page.dart:157-161`, `accounting_page.dart:444-452` have
   icon-only buttons with no label); zero `Semantics` /
   `semanticLabel` uses in `lib/`. The five-tab bottom nav
   (`home_shell.dart`) relies on framework defaults.
8. **RTL details** — mostly correct (`CrossAxisAlignment.start`,
   `Directionality.ltr` for money/numbers, no `left`/`right`
   insets found). One risk: `Icons.chevron_left` is used as the
   "forward" chevron (`assets_page.dart:348,370`,
   `more_page.dart:127`) and `chevron_right`/`chevron_left` as
   month prev/next (`accounting_page.dart:445,453`). These icons
   are NOT auto-mirrored, so they point the wrong way if the
   locale ever leaves RTL. Use a direction-aware chevron instead.
9. **Duplication** — 11 `showDialog` call sites and one
   `showModalBottomSheet` each build their own dialog/sheet
   chrome; error display is ad-hoc (`share_page.dart:233`,
   `dashboard_page.dart` bell) with no shared error/empty state
   except `ParadiseEmptyState`, which has no action slot.

## What is already good (keep)

Token discipline in `lib/ui` is strong: one palette per theme,
bank gradients verbatim from the old app, money truncation via
`formatToman`, Persian digits via helpers, Dastkhat bundled.
`ParadiseCard`, `ParadiseTransactionRow`, `ParadiseMoneyText`
are used on most pages. No blue anywhere outside the per-bank
brand gradients. Dark theme tokens are verbatim from the old app.
