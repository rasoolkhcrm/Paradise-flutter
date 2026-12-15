// Shared small UI helpers for the Phase 5 pages (R-015, R-016).
//
// Persian RTL throughout, Paradise palette (R-207), Persian digits
// everywhere (old R-187). Money fields accept Persian digits and
// commas; they are parsed to Rial with parseTomanInput and never
// stored as Toman.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/sync/photo_upload.dart';
import 'package:paradise/ui/paradise_ui.dart';

/// A labelled Persian text field. [controller] text stays Latin in
/// code; Persian digits typed by the owner are normalised by the
/// caller before parsing (see [parseTomanInput]).
Widget phase5Field({
  required String label,
  required TextEditingController controller,
  TextInputType keyboardType = TextInputType.text,
  String? hint,
  int maxLines = 1,
}) {
  return Padding(
    padding: const EdgeInsetsDirectional.only(bottom: ParadiseSpacing.md),
    child: ParadiseTextField(
      controller: controller,
      label: label,
      hint: hint,
      keyboardType: keyboardType,
      maxLines: maxLines,
    ),
  );
}

/// Reads a Toman money field into Rial. Returns null and shows a
/// snackbar when the text is not a plain amount.
int? readTomanField(
  BuildContext context,
  TextEditingController controller, {
  bool required = true,
}) {
  final text = controller.text.trim();
  if (text.isEmpty) {
    if (required) {
      showParadiseSnackBar(context, 'مبلغ را وارد کنید.', isError: true);
    }
    return null;
  }
  final rial = parseTomanInput(text);
  if (rial == null) {
    showParadiseSnackBar(
      context,
      'مبلغ معتبر نیست؛ فقط عدد وارد کنید.',
      isError: true,
    );
  }
  return rial;
}

/// In-dialog money validation (audit F-20): parses a Toman
/// field to Rial WITHOUT closing anything or showing a
/// snackbar, so the form dialog stays open with every field
/// intact and shows [error] inline. Positive amounts only
/// unless [allowZero].
({int? rial, String? error}) validateTomanField(
  TextEditingController controller, {
  bool required = true,
  bool allowZero = false,
}) {
  final text = controller.text.trim();
  if (text.isEmpty) {
    return required
        ? (rial: null, error: 'مبلغ را وارد کنید.')
        : (rial: null, error: null);
  }
  final rial = parseTomanInput(text);
  if (rial == null || rial < 0 || (rial == 0 && !allowZero)) {
    return (
      rial: null,
      error: 'مبلغ معتبر نیست؛ یک مبلغ بزرگ‌تر از صفر وارد کنید.'
    );
  }
  return (rial: rial, error: null);
}

/// True when a money field still shows exactly the Toman text it
/// was seeded with (digit-for-digit, ignoring separators and
/// Persian/Latin digit choice): the owner did not edit it.
bool moneyFieldUnchanged(String currentText, String seededText) {
  String digits(String text) =>
      normalizeDigits(text.trim()).replaceAll(RegExp(r'[,\s٬]'), '');
  return digits(currentText) == digits(seededText);
}

/// Reads a Toman money field into Rial, preserving the exact
/// stored Rial value when the field is untouched.
///
/// Edit forms seed the field with the stored Rial truncated to
/// Toman for display; re-saving that text would multiply the
/// truncated value by 10 and silently drop the Rial remainder
/// (up to 9 Rial). Display values must never feed calculations,
/// so when the text is unchanged since seeding, [seededRial] —
/// the exact stored value — is returned as-is. Any real edit
/// parses normally through [readTomanField].
int? readTomanFieldPreserving(
  BuildContext context,
  TextEditingController controller, {
  required String seededText,
  required int? seededRial,
  bool required = true,
}) {
  if (moneyFieldUnchanged(controller.text, seededText)) {
    if (required && seededRial == null) {
      showParadiseSnackBar(context, 'مبلغ را وارد کنید.', isError: true);
    }
    return seededRial;
  }
  return readTomanField(context, controller, required: required);
}

/// Asks "are you sure?" before a delete. Deletion always goes to
/// trash (old R-047); this dialog only confirms the move.
Future<bool> confirmDelete(BuildContext context, String title) async {
  final result = await showParadiseConfirmDialog(
    context: context,
    title: title,
    message:
        'این مورد به سطل زباله منتقل می‌شود و پس از یک ماه برای همیشه حذف خواهد شد.',
    confirmLabel: 'انتقال به سطل زباله',
    cancelLabel: 'انصراف',
    destructive: true,
  );
  return result ?? false;
}

/// Asks for a mandatory delete reason (old R-064: up to 500
/// characters). Returns null when the owner cancels.
Future<String?> askDeleteReason(BuildContext context) async {
  final controller = TextEditingController();
  String? error;
  final result = await showParadiseDialog<String>(
    context: context,
    // Form dialog (audit F-20): barrier tap cannot discard the
    // typed reason; validation happens inside, keeping the text.
    barrierDismissible: false,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) => ParadiseDirtyGuard(
        controllers: [controller],
        child: ParadiseDialog(
          title: 'دلیل حذف',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ParadiseTextField(
                controller: controller,
                hint: 'دلیل حذف را بنویسید',
                maxLines: 3,
                inputFormatters: [LengthLimitingTextInputFormatter(500)],
              ),
              if (error != null) ...[
                const SizedBox(height: ParadiseSpacing.sm),
                Text(
                  error!,
                  style: ParadiseTypography.caption(
                    dialogContext.paradisePalette,
                  ).copyWith(color: dialogContext.paradisePalette.danger),
                ),
              ],
            ],
          ),
          actions: [
            ParadiseButton(
              label: 'انصراف',
              variant: ParadiseButtonVariant.secondary,
              onPressed: () => popGuardedForm<String>(
                dialogContext,
                dirty: controller.text.trim().isNotEmpty,
              ),
            ),
            ParadiseButton(
              label: 'تأیید',
              onPressed: () {
                final text = controller.text.trim();
                if (text.isEmpty) {
                  setDialogState(() => error = 'دلیل حذف را بنویسید.');
                  return;
                }
                Navigator.of(dialogContext).pop(text);
              },
            ),
          ],
        ),
      ),
    ),
  );
  return result;
}

/// A small label + value row used on detail pages.
Widget phase5InfoRow(String label, String value) {
  // A Builder supplies the BuildContext the palette needs; the
  // callers stay context-free.
  return Builder(
    builder: (context) => Padding(
      padding: const EdgeInsetsDirectional.symmetric(
        vertical: ParadiseSpacing.xs,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 2,
            child: Text(
              label,
              style: ParadiseTypography.label(context.paradisePalette),
            ),
          ),
          Expanded(
            flex: 3,
            child: Text(
              value,
              style: ParadiseTypography.body(context.paradisePalette),
            ),
          ),
        ],
      ),
    ),
  );
}

/// Money in Toman with the unit word, Persian digits.
Widget phase5Money(int rial, {TextStyle? style}) {
  return Builder(
    builder: (context) => Text(
      formatTomanWithUnit(rial),
      style: style ?? ParadiseTypography.balanceSmall(context.paradisePalette),
    ),
  );
}

/// Jalali date chip text for a millis timestamp.
String phase5Date(int millis) => formatJalaliDateMillis(millis);

/// Shows one property photo from any source (D-030):
/// - an http(s) URL (a signed display URL) loads directly;
/// - a storage reference (`property-photos/...`) resolves to a
///   short-lived signed URL through the `photo-url` Edge Function
///   (cached in memory for the session);
/// - an absolute path is a local file on this device;
/// - anything else falls back to an asset, as before.
class PropertyPhotoImage extends StatelessWidget {
  const PropertyPhotoImage({
    super.key,
    required this.source,
    required this.fit,
  });

  final String source;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    if (source.startsWith('http')) {
      return Image.network(source, fit: fit);
    }
    if (PhotoService.isStorageReference(source)) {
      return FutureBuilder<String>(
        future: PhotoService.instance.signedUrl(source),
        builder: (context, snapshot) {
          if (snapshot.hasData) {
            return Image.network(snapshot.data!, fit: fit);
          }
          if (snapshot.hasError) {
            return const Center(
              child: Icon(
                Icons.broken_image,
                size: ParadiseIconSizes.xl,
              ),
            );
          }
          return const Center(
            child: ParadiseSkeletonBox(
              width: 120,
              height: 120,
              borderRadius: ParadiseRadii.card,
            ),
          );
        },
      );
    }
    if (source.startsWith('/')) {
      return Image.file(
        File(source),
        fit: fit,
        errorBuilder: (context, error, stack) => const Center(
          child: Icon(
            Icons.broken_image,
            size: ParadiseIconSizes.xl,
          ),
        ),
      );
    }
    return Image.asset(
      source,
      fit: fit,
      errorBuilder: (context, error, stack) => const Center(
        child: Icon(
          Icons.broken_image,
          size: ParadiseIconSizes.xl,
        ),
      ),
    );
  }
}

/// A full-screen photo viewer with previous/next (old R-162).
class PhotoViewerPage extends StatefulWidget {
  const PhotoViewerPage({
    super.key,
    required this.photos,
    this.initialIndex = 0,
  });

  /// Photo sources: local file paths or network URLs, mixed.
  final List<String> photos;
  final int initialIndex;

  @override
  State<PhotoViewerPage> createState() => _PhotoViewerPageState();
}

class _PhotoViewerPageState extends State<PhotoViewerPage> {
  late final PageController _controller;
  late int _index;

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex;
    _controller = PageController(initialPage: _index);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    // The viewer stays dark in both themes (brand deep, the
    // darkest token) so photos read the same as before; the
    // title is white body text on it.
    return Scaffold(
      backgroundColor: ParadiseColors.brandDeep,
      appBar: AppBar(
        backgroundColor: ParadiseColors.brandDeep,
        foregroundColor: Colors.white,
        title: Text(
          toFaDigits('${_index + 1} / ${widget.photos.length}'),
          style: ParadiseTypography.body(
            palette,
          ).copyWith(color: Colors.white),
        ),
      ),
      body: PageView.builder(
        controller: _controller,
        // No `reverse`: the default follows the ambient RTL
        // Directionality (R-212b), like the bank cards — first
        // photo on the right, next on the left.
        itemCount: widget.photos.length,
        onPageChanged: (i) => setState(() => _index = i),
        itemBuilder: (context, i) {
          return Center(
            child: PropertyPhotoImage(
              source: widget.photos[i],
              fit: BoxFit.contain,
            ),
          );
        },
      ),
    );
  }
}
