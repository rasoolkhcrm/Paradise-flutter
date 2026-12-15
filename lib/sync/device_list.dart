// Registered-device list + revocation (F-37): the owner sees
// every device that registered itself (registration stays
// open, D-106) and can revoke a lost one from a surviving
// device. A revoked device's key is rejected server-side.
library;

import 'package:paradise/supabase/edge_functions.dart';

class RegisteredDevice {
  const RegisteredDevice({
    required this.id,
    required this.label,
    required this.platform,
    required this.revoked,
    required this.current,
    this.lastSeenAt,
  });

  final String id;
  final String label;
  final String platform;
  final bool revoked;
  final bool current;
  final DateTime? lastSeenAt;

  factory RegisteredDevice.fromJson(Map<String, dynamic> json) {
    return RegisteredDevice(
      id: json['id'] as String? ?? '',
      label: json['label'] as String? ?? '',
      platform: json['platform'] as String? ?? '',
      revoked: json['revoked'] as bool? ?? false,
      current: json['current'] as bool? ?? false,
      lastSeenAt: DateTime.tryParse(json['last_seen_at'] as String? ?? ''),
    );
  }
}

class DeviceListService {
  DeviceListService({EdgeFunctionInvoker? invoke})
      : _invoke = invoke ?? invokeEdgeFunction;

  final EdgeFunctionInvoker _invoke;

  Future<List<RegisteredDevice>> listDevices() async {
    final result = await _invoke('devices', {'action': 'list'});
    final devices = result['devices'];
    if (devices is! List) return const [];
    return devices
        .whereType<Map<String, dynamic>>()
        .map(RegisteredDevice.fromJson)
        .toList();
  }

  Future<void> revokeDevice(String deviceId) async {
    final result = await _invoke('devices', {
      'action': 'revoke',
      'device_id': deviceId,
    });
    if (result['ok'] != true) {
      throw Exception('devices did not confirm the revoke');
    }
  }
}
