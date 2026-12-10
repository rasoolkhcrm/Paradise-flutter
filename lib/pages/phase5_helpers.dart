// Shared small UI helpers for the Phase 5 pages (R-015, R-016).
//
// Persian RTL throughout, Paradise palette (R-207), Persian digits
// everywhere (old R-187). Money fields accept Persian digits and
// commas; they are parsed to Rial with parseTomanInput and never
// stored as Toman.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/sync/photo_upload.dart';
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';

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
    padding: const EdgeInsets.only(bottom: ParadiseSpacing.md),
    child: TextField(
      controller: controller,
      keyboardType: keyboardType,
      maxLines: maxLines,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        border: const OutlineInputBorder(
          borderRadius: BorderRadius.all(
            Radius.circular(ParadiseRadii.small),
          ),
        ),
      ),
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
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('مبلغ را وارد کنید.')),
      );
    }
    return null;
  }
  final rial = parseTomanInput(text);
  if (rial == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('مبلغ معتبر نیست؛ فقط عدد وارد کنید.')),
    );
  }
  return rial;
}

/// Asks "are you sure?" before a delete. Deletion always goes to
/// trash (old R-047); this dialog only confirms the move.
Future<bool> confirmDelete(BuildContext context, String title) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: const Text('این مورد به سطل زباله منتقل می‌شود و پس از یک ماه برای همیشه حذف خواهد شد.'),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('انصراف'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('انتقال به سطل زباله'),
        ),
      ],
    ),
  );
  return result ?? false;
}

/// Asks for a mandatory delete reason (old R-064: up to 500
/// characters). Returns null when the owner cancels.
Future<String?> askDeleteReason(BuildContext context) async {
  final controller = TextEditingController();
  final result = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('دلیل حذف'),
      content: TextField(
        controller: controller,
        maxLines: 3,
        maxLength: 500,
        decoration: const InputDecoration(
          hintText: 'دلیل حذف را بنویسید',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(null),
          child: const Text('انصراف'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(controller.text.trim()),
          child: const Text('تأیید'),
        ),
      ],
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
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: ParadiseTypography.label(context.paradisePalette),
            ),
          ),
          Expanded(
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
      style:
          style ?? ParadiseTypography.balanceSmall(context.paradisePalette),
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
              child: Icon(Icons.broken_image, size: 48),
            );
          }
          return const Center(
            child: SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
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
          child: Icon(Icons.broken_image, size: 48),
        ),
      );
    }
    return Image.asset(
      source,
      fit: fit,
      errorBuilder: (context, error, stack) => const Center(
        child: Icon(Icons.broken_image, size: 48),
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
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(
          toFaDigits('${_index + 1} / ${widget.photos.length}'),
          style: const TextStyle(color: Colors.white),
        ),
      ),
      body: PageView.builder(
        controller: _controller,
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
