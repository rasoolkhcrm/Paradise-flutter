// Public sharing page (R-017, old R-046, old R-241, D-031).
//
// One property file, its share links. The customer opens a link
// without an account and sees only public information and the
// photos chosen here — never the owner, the file code, the street
// address or the coordinates (unless the manager allows the
// location for that link). A link can be disabled by revoking it;
// an expired link stops opening by itself.
//
// Only photos already uploaded to Storage can be shared: a photo
// still only on the phone has no public address yet, so the page
// says so instead of offering it. Sharing needs the internet (the
// link is created on the server); offline, the page says so and
// nothing is created locally.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:paradise/phase5/phase5_models.dart';
import 'package:paradise/phase5/phase5_store.dart';
import 'package:paradise/sync/photo_upload.dart';
import 'package:paradise/sync/sync_coordinator.dart';
import 'package:paradise/sync/sync_payloads.dart';
import 'package:paradise/sync/share_links.dart';
import 'package:paradise/pages/phase5_helpers.dart';
import 'package:paradise/ui/paradise_ui.dart';

class SharePage extends StatefulWidget {
  const SharePage({super.key, required this.file, this.store, this.service});

  final PropertyFile file;

  /// The shared Phase 5 store, used to reload the file before
  /// offering or linking its photos (R-346): the passed-in
  /// [file] is a snapshot from when the detail page opened, and
  /// a photo whose upload finished after that snapshot has its
  /// storage reference only in the store — a link created from
  /// the stale snapshot carried an empty photo list even though
  /// the photo was already on the server. Null in tests that do
  /// not exercise the reload.
  final Phase5Store? store;

  /// Injectable so tests can fake the server.
  final ShareLinkService? service;

  @override
  State<SharePage> createState() => _SharePageState();
}

class _SharePageState extends State<SharePage> {
  late final ShareLinkService _service = widget.service ?? ShareLinkService();
  List<ShareLink> _links = [];
  bool _loading = true;
  bool _creating = false;
  final Set<String> _revoking = {};
  String? _error;

  /// Link expiry choice: 7 days by default (R-357 — links
  /// expire by default); null (never) only when the owner
  /// explicitly picks it.
  int? _expiryDays = ShareLinkService.defaultExpiryDays;
  bool _allowLocation = false;
  final Set<String> _chosenPhotos = {};

  /// The freshest copy of the file this page knows (R-346):
  /// starts as the passed-in snapshot and is replaced by the
  /// store copy on open and again before a link is created.
  late PropertyFile _file = widget.file;

  /// Uploaded references already offered once, so a reload adds
  /// only NEWLY uploaded photos to the chosen set and never
  /// re-checks one the owner deliberately unchecked.
  final Set<String> _seenUploaded = {};

  List<String> get _uploadedPhotos =>
      _file.photoUrls.where(PhotoService.isStorageReference).toList();

  List<String> get _localOnlyPhotos => _file.photoPaths
      .where((path) => !_file.photoUrls.contains(path))
      .toList();

  @override
  void initState() {
    super.initState();
    _seenUploaded.addAll(_uploadedPhotos);
    _chosenPhotos.addAll(_uploadedPhotos);
    _refreshFile();
    _load();
  }

  /// Reloads the file from the store (R-346), so photos whose
  /// upload finished after this page's snapshot was taken are
  /// offered and linked. Best-effort: a failed reload keeps the
  /// snapshot and never blocks sharing.
  Future<void> _refreshFile() async {
    final store = widget.store;
    if (store == null) return;
    try {
      final files = await store.loadProperties();
      PropertyFile? fresh;
      for (final candidate in files) {
        if (candidate.id == _file.id ||
            candidate.id == syncUuidForLocalId(_file.id)) {
          fresh = candidate;
          break;
        }
      }
      if (fresh == null) return;
      _file = fresh;
      for (final ref in _uploadedPhotos) {
        if (_seenUploaded.add(ref)) _chosenPhotos.add(ref);
      }
      if (mounted) setState(() {});
    } catch (_) {
      // Keep the snapshot; sharing still works with what it has.
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final links = await _service.listLinks(_file.id);
      if (!mounted) return;
      setState(() {
        _links = links;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'برای دیدن لینک‌ها اینترنت لازم است.';
      });
    }
  }

  Future<void> _create() async {
    if (_creating) return;
    setState(() {
      _creating = true;
      _error = null;
    });
    try {
      // R-346: never create a link from the stale snapshot. If
      // a photo is still only on the phone, run one sync first
      // (its drain uploads the photo and registers the
      // reference), then reload so the new reference is chosen.
      await _refreshFile();
      if (_localOnlyPhotos.isNotEmpty) {
        try {
          await SyncCoordinator.instanceOrNull
              ?.syncNow()
              .timeout(const Duration(seconds: 30));
        } catch (_) {
          // Offline or slow: create the link with what is
          // already uploaded instead of hanging the page.
        }
        await _refreshFile();
      }
      final link = await _service.createLink(
        propertyId: _file.id,
        expiresInDays: _expiryDays,
        allowLocation: _allowLocation,
        photoRefs: _uploadedPhotos.where(_chosenPhotos.contains).toList(),
      );
      if (!mounted) return;
      setState(() {
        _links = [link, ..._links];
        _creating = false;
      });
      showParadiseSnackBar(context, 'لینک اشتراک ساخته شد.');
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _creating = false;
        _error = 'ساخت لینک نیاز به اینترنت دارد.';
      });
    }
  }

  Future<void> _revoke(ShareLink link) async {
    if (_revoking.contains(link.id)) return;
    final confirmed = await showParadiseConfirmDialog(
      context: context,
      title: 'لغو لینک اشتراک',
      message:
          'این لینک دیگر باز نمی‌شود و مشتری نمی‌تواند فایل را ببیند. ادامه می‌دهید؟',
      confirmLabel: 'لغو لینک',
      destructive: true,
    );
    if (confirmed != true || !mounted) return;
    setState(() => _revoking.add(link.id));
    try {
      await _service.revokeLink(link.token, id: link.id);
      if (!mounted) return;
      setState(() {
        _links = _links
            .map(
              (l) => l.id == link.id
                  ? ShareLink(
                      id: l.id,
                      propertyId: l.propertyId,
                      token: l.token,
                      url: l.url,
                      enabled: false,
                      expiresAt: l.expiresAt,
                      allowLocation: l.allowLocation,
                      photoRefs: l.photoRefs,
                      createdAtMillis: l.createdAtMillis,
                    )
                  : l,
            )
            .toList();
      });
    } catch (_) {
      if (!mounted) return;
      showParadiseSnackBar(
        context,
        'لغو لینک نیاز به اینترنت دارد.',
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _revoking.remove(link.id));
    }
  }

  Future<void> _copy(String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    showParadiseSnackBar(context, 'لینک کپی شد.');
  }

  String _expiryText(ShareLink link) {
    if (link.expiresAt == null) return 'بدون انقضا';
    return 'انقضا: ${formatJalaliDateMillis(link.expiresAt!.millisecondsSinceEpoch)}';
  }

  @override
  Widget build(BuildContext context) {
    final hasCoordinates = _file.latitude != null && _file.longitude != null;
    return Scaffold(
      appBar: ParadiseAppBar(
        title: 'اشتراک‌گذاری فایل',
        subtitle: _file.title.isEmpty ? null : _file.title,
      ),
      body: _loading
          ? const Padding(
              padding: EdgeInsets.all(ParadiseSpacing.pagePadding),
              child: ParadiseSkeletonList(itemCount: 4),
            )
          : _error != null && _links.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(
                      ParadiseSpacing.pagePadding,
                    ),
                    child: ParadiseErrorState(
                      message: _error!,
                      onRetry: _load,
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(
                    ParadiseSpacing.pagePadding,
                  ),
                  children: [
                    Text(
                      'مشتری با این لینک فقط اطلاعات عمومی و عکس‌های انتخاب‌شده را می‌بیند؛ نام مالک، کد فایل، آدرس و مختصات در آن نیست.',
                      style: ParadiseTypography.caption(
                        context.paradisePalette,
                      ),
                    ),
                    const SizedBox(height: ParadiseSpacing.md),
                    const ParadiseSectionHeader(title: 'لینک جدید'),
                    const SizedBox(height: ParadiseSpacing.sm),
                    ParadiseCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'انقضای لینک',
                            style: ParadiseTypography.label(
                              context.paradisePalette,
                            ),
                          ),
                          const SizedBox(height: ParadiseSpacing.sm),
                          ParadiseChipRow(
                            children: [
                              for (final expiry in const <(int?, String)>[
                                (7, '۷ روز'),
                                (30, '۳۰ روز'),
                                (null, 'بدون انقضا'),
                              ])
                                ParadiseChip(
                                  label: expiry.$2,
                                  selected: _expiryDays == expiry.$1,
                                  onSelected: (_) =>
                                      setState(() => _expiryDays = expiry.$1),
                                ),
                            ],
                          ),
                          if (hasCoordinates) ...[
                            const SizedBox(height: ParadiseSpacing.sm),
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: const Text(
                                  'نمایش موقعیت مکانی در صفحهٔ عمومی'),
                              value: _allowLocation,
                              onChanged: (v) =>
                                  setState(() => _allowLocation = v),
                            ),
                          ],
                          if (_uploadedPhotos.isNotEmpty) ...[
                            const SizedBox(height: ParadiseSpacing.sm),
                            Text(
                              'عکس‌های این لینک',
                              style: ParadiseTypography.label(
                                context.paradisePalette,
                              ),
                            ),
                            for (var i = 0; i < _uploadedPhotos.length; i++)
                              CheckboxListTile(
                                contentPadding: EdgeInsets.zero,
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                secondary: ClipRRect(
                                  borderRadius: const BorderRadius.all(
                                    Radius.circular(ParadiseRadii.small),
                                  ),
                                  child: SizedBox(
                                    width: 52,
                                    height: 52,
                                    child: PropertyPhotoImage(
                                      source: _uploadedPhotos[i],
                                      fit: BoxFit.cover,
                                    ),
                                  ),
                                ),
                                title: Text(
                                  'عکس ${toFaDigits('${i + 1}')}',
                                ),
                                value:
                                    _chosenPhotos.contains(_uploadedPhotos[i]),
                                onChanged: (v) => setState(() {
                                  if (v == true) {
                                    _chosenPhotos.add(_uploadedPhotos[i]);
                                  } else {
                                    _chosenPhotos.remove(_uploadedPhotos[i]);
                                  }
                                }),
                              ),
                          ],
                          if (_localOnlyPhotos.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(
                                top: ParadiseSpacing.sm,
                              ),
                              child: Text(
                                '${toFaDigits('${_localOnlyPhotos.length}')} عکس هنوز فقط روی گوشی است و بعد از بارگذاری اینترنتی قابل اشتراک می‌شود.',
                                style: ParadiseTypography.caption(
                                  context.paradisePalette,
                                ),
                              ),
                            ),
                          const SizedBox(height: ParadiseSpacing.md),
                          ParadiseButton(
                            label: 'ساخت لینک اشتراک',
                            icon: Icons.link_outlined,
                            onPressed: _creating ? null : _create,
                            loading: _creating,
                            fullWidth: true,
                          ),
                        ],
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: ParadiseSpacing.md),
                      ParadiseBanner(message: _error!, isWarning: true),
                    ],
                    const SizedBox(height: ParadiseSpacing.lg),
                    const ParadiseSectionHeader(title: 'لینک‌های این فایل'),
                    const SizedBox(height: ParadiseSpacing.sm),
                    if (_links.isEmpty)
                      const ParadiseEmptyState(
                        icon: Icons.link_outlined,
                        title: 'هنوز لینکی ساخته نشده است.',
                        message: 'با فرم بالا اولین لینک را بسازید.',
                      ),
                    for (var i = 0; i < _links.length; i++)
                      ParadiseStaggeredEntrance(
                        index: i,
                        child: Padding(
                          padding: const EdgeInsets.only(
                            bottom: ParadiseSpacing.cardGap,
                          ),
                          child: ParadiseCard(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    const ParadiseIconTile(
                                      icon: Icons.link_outlined,
                                    ),
                                    const SizedBox(
                                      width: ParadiseSpacing.md,
                                    ),
                                    Expanded(
                                      child: Text(
                                        _links[i].url.isEmpty
                                            ? 'لینک روی دستگاه سازنده در دسترس است'
                                            : _links[i].url,
                                        textDirection: TextDirection.ltr,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    ParadiseIconButton(
                                      icon: Icons.copy_outlined,
                                      tooltip: 'کپی لینک',
                                      onPressed: _links[i].url.isEmpty
                                          ? null
                                          : () => _copy(_links[i].url),
                                    ),
                                  ],
                                ),
                                Text(
                                  '${_expiryText(_links[i])} • ${_links[i].allowLocation ? 'با موقعیت مکانی' : 'بدون موقعیت مکانی'} • ${toFaDigits('${_links[i].photoRefs.length}')} عکس',
                                  style: ParadiseTypography.caption(
                                    context.paradisePalette,
                                  ),
                                ),
                                const SizedBox(
                                  height: ParadiseSpacing.sm,
                                ),
                                Row(
                                  children: [
                                    ParadiseTag(
                                      label: _links[i].isUsable
                                          ? 'فعال'
                                          : 'غیرفعال',
                                      role: _links[i].isUsable
                                          ? ParadiseTagRole.success
                                          : ParadiseTagRole.danger,
                                    ),
                                    const Spacer(),
                                    if (_links[i].enabled)
                                      ParadiseTextButton(
                                        label: 'لغو لینک',
                                        danger: true,
                                        onPressed:
                                            _revoking.contains(_links[i].id)
                                                ? null
                                                : () => _revoke(_links[i]),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
    );
  }
}
