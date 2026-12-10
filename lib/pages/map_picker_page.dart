// Map picker for a property's location (old R-041, R-085).
//
// Tapping a point on the map stores its coordinates — the
// Leaflet/OpenStreetMap picker of the old app, rebuilt with
// flutter_map and OpenStreetMap tiles. The tiles need the
// internet; when offline the map stays empty and the owner uses
// the coordinate fields in the form instead (the offline
// fallback, D-024). The picked point is returned through the
// Navigator; null when the owner cancels.
library;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:paradise/ui/paradise_ui.dart';

/// Sarein, Ardabil — the app's default city (old R-085).
const double sareinLatitude = 38.1556;
const double sareinLongitude = 48.0714;

/// A full-screen map: tap to place the pin, confirm to return it.
class MapPickerPage extends StatefulWidget {
  const MapPickerPage({super.key, this.initialLatitude, this.initialLongitude});

  final double? initialLatitude;
  final double? initialLongitude;

  @override
  State<MapPickerPage> createState() => _MapPickerPageState();
}

class _MapPickerPageState extends State<MapPickerPage> {
  LatLng? _picked;

  @override
  void initState() {
    super.initState();
    if (widget.initialLatitude != null &&
        widget.initialLongitude != null) {
      _picked = LatLng(widget.initialLatitude!, widget.initialLongitude!);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.paradisePalette;
    final center = _picked ??
        const LatLng(sareinLatitude, sareinLongitude);
    return Scaffold(
      appBar: const ParadiseAppBar(title: 'انتخاب موقعیت روی نقشه'),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(ParadiseSpacing.pagePadding),
            child: ParadiseBanner(
              message: _picked == null
                  ? 'روی نقشه بزنید تا موقعیت ملک مشخص شود. برای نمایش نقشه اینترنت لازم است؛ بدون اینترنت، مختصات را در فرم وارد کنید.'
                  : 'موقعیت انتخاب‌شده: ${toFaDigits(_picked!.latitude.toStringAsFixed(5))} ، ${toFaDigits(_picked!.longitude.toStringAsFixed(5))}',
              isWarning: false,
            ),
          ),
          Expanded(
            child: FlutterMap(
              options: MapOptions(
                initialCenter: center,
                initialZoom: 14,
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
