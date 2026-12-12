// Map picker for a property's location (old R-041, R-085).
//
// Tapping a point on the map stores its coordinates — the
// Leaflet/OpenStreetMap picker of the old app, rebuilt with
// flutter_map and OpenStreetMap tiles. The tiles need the
// internet. When offline there is NO manual coordinate entry
// anywhere (R-085, owner decision 2026-12-10): the page asks the
// owner to go online and retry, instead of offering a manual
// workaround. The picked point is returned through the Navigator;
// null when the owner cancels. The default centre is Sarein,
// Ardabil (old R-085).
library;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:paradise/sync/online_check.dart';
import 'package:paradise/ui/paradise_ui.dart';

/// Sarein, Ardabil — the app's default city (old R-085).
const double sareinLatitude = 38.1556;
const double sareinLongitude = 48.0714;

/// A full-screen map: tap to place the pin, confirm to return it.
class MapPickerPage extends StatefulWidget {
  const MapPickerPage({
    super.key,
    this.initialLatitude,
    this.initialLongitude,
    this.checkOnline,
  });

  final double? initialLatitude;
  final double? initialLongitude;

  /// Injectable connectivity check, so widget tests can fake
  /// offline/online. Defaults to the real device check.
  final Future<bool> Function()? checkOnline;

  @override
  State<MapPickerPage> createState() => _MapPickerPageState();
}

class _MapPickerPageState extends State<MapPickerPage> {
  LatLng? _picked;

  /// Null while the connectivity check is still running.
  bool? _online;

  @override
  void initState() {
    super.initState();
    if (widget.initialLatitude != null && widget.initialLongitude != null) {
      _picked = LatLng(widget.initialLatitude!, widget.initialLongitude!);
    }
    _refreshOnline();
  }

  Future<void> _refreshOnline() async {
    final online = await isDeviceOnline(checkOnline: widget.checkOnline);
    if (mounted) {
      setState(() => _online = online);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final center = _picked ?? const LatLng(sareinLatitude, sareinLongitude);
    final offline = _online == false;
    return Scaffold(
      appBar: const ParadiseAppBar(title: 'انتخاب موقعیت روی نقشه'),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
            child: ParadiseBanner(
              message: _picked == null
                  ? 'روی نقشه بزنید تا موقعیت ملک مشخص شود. برای نمایش نقشه اینترنت لازم است؛ اگر آفلاین هستید، لطفاً آنلاین شوید و دوباره تلاش کنید.'
                  // P-7: no space before "،" — with a space the
                  // line broke after a dangling comma ("۳۸.۱۵۰۰ ،"
                  // / "۴۸.۰۷۰۰۰"). Glued to the first number, the
                  // comma can only break after itself, with the
                  // second number.
                  : 'موقعیت انتخاب‌شده: ${toFaDigits(_picked!.latitude.toStringAsFixed(5))}، ${toFaDigits(_picked!.longitude.toStringAsFixed(5))}',
              isWarning: false,
            ),
          ),
          Expanded(
            child: offline
                // Offline (R-085): no map tiles and no manual
                // coordinate entry — ask the owner to go online
                // and retry. The retry re-checks connectivity;
                // the map appears as soon as the device is online.
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(
                        ParadiseSpacing.pagePadding,
                      ),
                      child: ParadiseEmptyState(
                        icon: Icons.wifi_off_outlined,
                        title: 'برای نمایش نقشه به اینترنت نیاز است',
                        message:
                            'نقشه بدون اینترنت نمایش داده نمی‌شود. لطفاً به اینترنت وصل شوید و بعد دوباره تلاش کنید تا موقعیت ملک را روی نقشه انتخاب کنید.',
                        actionLabel: 'تلاش دوباره',
                        onAction: _refreshOnline,
                      ),
                    ),
                  )
                // While the check is still running (_online == null)
                // the map is shown: the check resolves in a moment,
                // and building the map on the first frame keeps the
                // tile/attribution loading timing exactly as before
                // (a spinner here delayed the map by one async hop
                // and the attribution logo missed the screenshot
                // capture). If the check then says offline, this
                // branch is replaced by the ask-online state above.
                : Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(
                      ParadiseSpacing.pagePadding,
                      0,
                      ParadiseSpacing.pagePadding,
                      ParadiseSpacing.sm,
                    ),
                    child: ClipRRect(
                      borderRadius: const BorderRadius.all(
                        Radius.circular(ParadiseRadii.card),
                      ),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          border: Border.fromBorderSide(
                            BorderSide(color: palette.border),
                          ),
                          borderRadius: const BorderRadius.all(
                            Radius.circular(ParadiseRadii.card),
                          ),
                        ),
                        child: FlutterMap(
                          options: MapOptions(
                            initialCenter: center,
                            initialZoom: 14,
                            // P-7: the map background follows the
                            // theme — the default is a light
                            // yellow-grey, so in dark mode the whole
                            // map area stayed light and the pale pin
                            // vanished on it. On the dark surface the
                            // pin reads again.
                            backgroundColor: palette.surface,
                            onTap: (_, latLng) {
                              setState(() => _picked = latLng);
                            },
                          ),
                          children: [
                            TileLayer(
                              urlTemplate:
                                  'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                              userAgentPackageName: 'com.paradise.paradise',
                            ),
                            if (_picked != null)
                              MarkerLayer(
                                markers: [
                                  Marker(
                                    point: _picked!,
                                    width: ParadiseTargets.min,
                                    height: ParadiseTargets.min,
                                    child: Icon(
                                      Icons.location_on,
                                      color: palette.danger,
                                      size: ParadiseIconSizes.xl,
                                    ),
                                  ),
                                ],
                              ),
                            const RichAttributionWidget(
                              attributions: [
                                TextSourceAttribution(
                                  'OpenStreetMap contributors',
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
              child: Row(
                children: [
                  Expanded(
                    child: ParadiseButton(
                      label: 'انصراف',
                      variant: ParadiseButtonVariant.secondary,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ),
                  const SizedBox(width: ParadiseSpacing.md),
                  Expanded(
                    child: ParadiseButton(
                      label: 'تأیید موقعیت',
                      onPressed: _picked == null
                          ? null
                          : () => Navigator.of(context).pop(_picked),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
