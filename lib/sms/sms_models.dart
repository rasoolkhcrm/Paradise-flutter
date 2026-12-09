/// A single SMS message read from the device inbox or received live.
/// Platform-free so unit tests can use it without any plugin.
///
/// Verbatim from the Locket SMS Engine (no changes).
class SmsRecord {
  SmsRecord({
    required this.sender,
    required this.body,
    required this.dateMillis,
  });

  final String sender;
  final String body;
  final int dateMillis;

  factory SmsRecord.fromJson(Map<String, dynamic> json) {
    return SmsRecord(
      sender: json['sender'] as String? ?? '',
      body: json['body'] as String? ?? '',
      dateMillis: (json['dateMillis'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() {
    return {'sender': sender, 'body': body, 'dateMillis': dateMillis};
  }
}
