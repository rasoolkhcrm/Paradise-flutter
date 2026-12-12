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
import 'package:paradise/sync/photo_upload.dart';
import 'package:paradise/sync/share_links.dart';
import 'package:paradise/ui/paradise_ui.dart';

class SharePage extends StatefulWidget {
  const SharePage({super.key, required this.file, this.service});

  final PropertyFile file;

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
  String? _error;
  int? _expiryDays;
  bool _allowLocation = false;
  final Set<String> _chosenPhotos = {};

  List<String> get _uploadedPhotos =>
      widget.file.photoUrls.where(PhotoService.isStorageReference).toList();

  List<String> get _localOnlyPhotos => widget.file.photoPaths
      .where((path) => !widget.file.photoUrls.contains(path))
      .toList();

  @override
  void initState() {
    super.initState();
    _chosenPhotos.addAll(_uploadedPhotos);
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final links = await _service.listLinks(widget.file.id);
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
      final link = await _service.createLink(
        propertyId: widget.file.id,
        expiresInDays: _expiryDays,
        allowLocation: _allowLocation,
        photoRefs: _chosenPhotos.toList(),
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
    try {
      await _service.revokeLink(link.token);
      if (!mounted) return;
      setState(() {
        _links = _links
            .map(
              (l) => l.token == link.token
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
    final hasCoordinates =
        widget.file.latitude != null && widget.file.longitude != null;
    return Scaffold(
      appBar: ParadiseAppBar(
        title: 'اشتراک‌گذاری فایل',
        subtitle: widget.file.title.isEmpty ? null : widget.file.title,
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
                                (null, 'بدون انقضا'),
                                (7, '۷ روز'),
                                (30, '۳۰ روز'),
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
                            for (final ref in _uploadedPhotos)
                              CheckboxListTile(
                                contentPadding: EdgeInsets.zero,
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                title: Text(
                                  ref.split('/').last,
                                  textDirection: TextDirection.ltr,
                                ),
                                value: _chosenPhotos.contains(ref),
                                onChanged: (v) => setState(() {
                                  if (v == true) {
                                    _chosenPhotos.add(ref);
                                  } else {
                                    _chosenPhotos.remove(ref);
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
                                        _links[i].url,
                                        textDirection: TextDirection.ltr,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    ParadiseIconButton(
                                      icon: Icons.copy_outlined,
                                      tooltip: 'کپی لینک',
                                      onPressed: () => _copy(_links[i].url),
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
                                        onPressed: () => _revoke(_links[i]),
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
