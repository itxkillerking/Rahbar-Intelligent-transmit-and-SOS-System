enum CellularSignalStatus {
  ok('OK'),
  low('LOW'),
  dropping('DROP'),
  unknown('UNK');

  final String code;
  const CellularSignalStatus(this.code);

  static CellularSignalStatus fromCode(String? raw) {
    final normalized = raw?.trim().toUpperCase();
    for (final status in CellularSignalStatus.values) {
      if (status.code == normalized) return status;
    }
    return CellularSignalStatus.unknown;
  }
}

class SmsTrailPoint {
  final double latitude;
  final double longitude;

  const SmsTrailPoint({
    required this.latitude,
    required this.longitude,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SmsTrailPoint &&
          runtimeType == other.runtimeType &&
          latitude == other.latitude &&
          longitude == other.longitude;

  @override
  int get hashCode => Object.hash(latitude, longitude);
}

sealed class OfflineSmsPacket {
  CellularSignalStatus get signalStatus;
  String? get senderPhone;
  DateTime? get receivedAtUtc;
}

class OfflineSosLocationPacket implements OfflineSmsPacket {
  final List<SmsTrailPoint> trailPoints;
  final String areaName;
  final String? destinationLabel;
  @override
  final CellularSignalStatus signalStatus;
  final String timeHhMm;
  @override
  final String? senderPhone;
  @override
  final DateTime? receivedAtUtc;

  const OfflineSosLocationPacket({
    required this.trailPoints,
    required this.areaName,
    this.destinationLabel,
    required this.signalStatus,
    required this.timeHhMm,
    this.senderPhone,
    this.receivedAtUtc,
  });

  SmsTrailPoint? get latestPoint =>
      trailPoints.isEmpty ? null : trailPoints.last;
}

class OfflineSosHistoryPacket implements OfflineSmsPacket {
  final List<String> stopEntries;
  @override
  final CellularSignalStatus signalStatus;
  @override
  final String? senderPhone;
  @override
  final DateTime? receivedAtUtc;

  const OfflineSosHistoryPacket({
    required this.stopEntries,
    required this.signalStatus,
    this.senderPhone,
    this.receivedAtUtc,
  });
}
