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
import 'package:paradise/ui/paradise_format.dart';
import 'package:paradise/ui/paradise_theme.dart';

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
      appBar: AppBar(
        title: const Text('انتخاب موقعیت روی نقشه'),
        centerTitle: true,
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(ParadiseSpacing.md),
            color: palette.primarySoft,
            child: Text(
              _picked == null
                  ? 'روی نقشه بزنید تا موقعیت ملک مشخص شود. برای نمایش نقشه اینترنت لازم است؛ بدون اینترنت، مختصات را در فرم وارد کنید.'
                  : 'موقعیت انتخاب‌شده: ${toFaDigits(_picked!.latitude.toStringAsFixed(5))} ، ${toFaDigits(_picked!.longitude.toStringAsFixed(5))}',
              style: ParadiseTypography.body(context.paradisePalette),
              textAlign: TextAlign.center,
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
                        width: 48,
                        height: 48,
                        child: const Icon(
                          Icons.location_on,
                          color: Colors.red,
                          size: 44,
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
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('انصراف'),
                    ),
                  ),
                  const SizedBox(width: ParadiseSpacing.md),
                  Expanded(
                    child: FilledButton(
                      onPressed: _picked == null
                          ? null
                          : () => Navigator.of(context).pop(_picked),
                      child: const Text('تأیید موقعیت'),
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
