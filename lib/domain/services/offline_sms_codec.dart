import '../models/offline_sms_packet.dart';

/// Pure 7-bit printable ASCII encoder and decoder for Phase 2B Offline SOS SMS.
/// Guarantees every encoded packet fits inside a single 160-character SMS credit.
class OfflineSmsCodec {
  static const int maxSmsChars = 160;
  static const String _protocolPrefix = 'RHB';

  OfflineSmsCodec._();

  static String encodeSosLocation(OfflineSosLocationPacket packet) {
    final validPoints = packet.trailPoints
        .where(
          (p) =>
              p.latitude.isFinite &&
              p.longitude.isFinite &&
              p.latitude >= -90.0 &&
              p.latitude <= 90.0 &&
              p.longitude >= -180.0 &&
              p.longitude <= 180.0,
        )
        .toList();

    if (validPoints.isEmpty) {
      throw ArgumentError('At least one valid coordinate point is required.');
    }

    final cleanTime = _sanitizeTime(packet.timeHhMm);
    final sigCode = packet.signalStatus.code;
    String cleanArea = sanitizeAsciiField(packet.areaName);
    if (cleanArea.isEmpty) {
      cleanArea = 'Unknown';
    }
    String? cleanDest = packet.destinationLabel == null
        ? null
        : sanitizeAsciiField(packet.destinationLabel!);
    if (cleanDest != null && cleanDest.isEmpty) {
      cleanDest = null;
    }

    String buildMessage({
      required List<SmsTrailPoint> points,
      required String area,
      required String? dest,
    }) {
      final trailStr = points
          .map(
            (p) =>
                '${p.latitude.toStringAsFixed(5)},${p.longitude.toStringAsFixed(5)}',
          )
          .join(';');
      final destPart = dest ?? 'NONE';
      return '$_protocolPrefix|SOS|$trailStr|$area|D:$destPart|S:$sigCode|$cleanTime';
    }

    var current = buildMessage(
      points: validPoints,
      area: cleanArea,
      dest: cleanDest,
    );
    if (current.length <= maxSmsChars) {
      return current;
    }

    // 1. Trim destination then area gently while preserving trail hops.
    String areaWork = cleanArea;
    String? destWork = cleanDest;
    if (destWork != null && destWork.length > 22) {
      destWork = destWork.substring(0, 22).trim();
    }
    if (areaWork.length > 26) {
      areaWork = areaWork.substring(0, 26).trim();
    }
    current = buildMessage(
      points: validPoints,
      area: areaWork,
      dest: destWork,
    );
    if (current.length <= maxSmsChars) {
      return current;
    }

    // 2. Drop oldest intermediate trail hops while ALWAYS retaining the latest coordinate.
    final workingPoints = List<SmsTrailPoint>.from(validPoints);
    while (workingPoints.length > 1) {
      workingPoints.removeAt(0);
      current = buildMessage(
        points: workingPoints,
        area: areaWork,
        dest: destWork,
      );
      if (current.length <= maxSmsChars) {
        return current;
      }
    }

    // 3. Final tight budget clamp on dest/area with latest point only.
    final overheadNoText = buildMessage(
      points: workingPoints,
      area: '',
      dest: null,
    ).replaceFirst('D:NONE', 'D:');
    final remaining = maxSmsChars - overheadNoText.length;

    if (destWork != null) {
      final maxDest = (remaining ~/ 2).clamp(4, destWork.length);
      destWork = destWork.substring(0, maxDest).trim();
      if (destWork.isEmpty) destWork = null;
    }
    final usedByDest = (destWork ?? 'NONE').length;
    final maxArea = (maxSmsChars -
            buildMessage(
              points: workingPoints,
              area: '',
              dest: destWork,
            ).length)
        .clamp(1, areaWork.length);
    areaWork = areaWork.substring(0, maxArea).trim();
    if (areaWork.isEmpty) areaWork = 'Area';

    final finalMsg = buildMessage(
      points: workingPoints,
      area: areaWork,
      dest: destWork,
    );
    if (finalMsg.length <= maxSmsChars) {
      return finalMsg;
    }

    // Emergency fallback if extreme coordinate formatting ever leaves <0 room.
    final tightAreaBudget = (remaining - usedByDest).clamp(1, areaWork.length);
    return buildMessage(
      points: workingPoints,
      area: areaWork.substring(0, tightAreaBudget),
      dest: destWork,
    );
  }

  static String encodeSosHistory(OfflineSosHistoryPacket packet) {
    final cleanStops = packet.stopEntries
        .map(sanitizeAsciiField)
        .where((s) => s.isNotEmpty)
        .toList();

    final sigCode = packet.signalStatus.code;
    String buildHistory(List<String> stops) {
      return '$_protocolPrefix|HIST|${stops.join(';')}|S:$sigCode';
    }

    if (cleanStops.isEmpty) {
      return buildHistory(const <String>['NONE']);
    }

    var working = List<String>.from(cleanStops);
    var encoded = buildHistory(working);
    while (encoded.length > maxSmsChars && working.length > 1) {
      // Drop oldest stop first so most recent stops are preserved.
      working.removeAt(0);
      encoded = buildHistory(working);
    }

    if (encoded.length > maxSmsChars && working.length == 1) {
      final overhead = buildHistory(const <String>['']).length;
      final budget = (maxSmsChars - overhead).clamp(1, working.first.length);
      working = <String>[working.first.substring(0, budget).trim()];
      encoded = buildHistory(working);
    }

    return encoded;
  }

  static OfflineSmsPacket? tryDecode(
    String rawBody, {
    String? senderPhone,
    DateTime? receivedAtUtc,
  }) {
    final trimmed = rawBody.trim();
    if (!trimmed.startsWith('$_protocolPrefix|')) {
      return null;
    }

    final parts = trimmed.split('|');
    if (parts.length < 4 || parts[0] != _protocolPrefix) {
      return null;
    }

    final kind = parts[1];
    if (kind == 'SOS') {
      if (parts.length != 7) return null;
      final rawTrail = parts[2].trim();
      final area = parts[3].trim();
      final rawDest = parts[4].trim();
      final rawSig = parts[5].trim();
      final rawTime = parts[6].trim();

      if (rawTrail.isEmpty ||
          area.isEmpty ||
          !rawDest.startsWith('D:') ||
          !rawSig.startsWith('S:') ||
          !_isValidHhMm(rawTime)) {
        return null;
      }

      final trailPoints = <SmsTrailPoint>[];
      for (final hop in rawTrail.split(';')) {
        final coords = hop.trim().split(',');
        if (coords.length != 2) return null;
        final lat = double.tryParse(coords[0].trim());
        final lng = double.tryParse(coords[1].trim());
        if (lat == null ||
            lng == null ||
            !lat.isFinite ||
            !lng.isFinite ||
            lat < -90.0 ||
            lat > 90.0 ||
            lng < -180.0 ||
            lng > 180.0) {
          return null;
        }
        trailPoints.add(SmsTrailPoint(latitude: lat, longitude: lng));
      }
      if (trailPoints.isEmpty) return null;

      final destValue = rawDest.substring(2).trim();
      final destination =
          (destValue.isEmpty || destValue == 'NONE') ? null : destValue;

      return OfflineSosLocationPacket(
        trailPoints: trailPoints,
        areaName: area,
        destinationLabel: destination,
        signalStatus: CellularSignalStatus.fromCode(rawSig.substring(2)),
        timeHhMm: rawTime,
        senderPhone: senderPhone,
        receivedAtUtc: receivedAtUtc,
      );
    }

    if (kind == 'HIST') {
      if (parts.length != 4) return null;
      final rawStops = parts[2].trim();
      final rawSig = parts[3].trim();
      if (!rawSig.startsWith('S:')) return null;

      final stops = (rawStops.isEmpty || rawStops == 'NONE')
          ? const <String>[]
          : rawStops
              .split(';')
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .toList(growable: false);

      return OfflineSosHistoryPacket(
        stopEntries: stops,
        signalStatus: CellularSignalStatus.fromCode(rawSig.substring(2)),
        senderPhone: senderPhone,
        receivedAtUtc: receivedAtUtc,
      );
    }

    return null;
  }

  /// Strips non-ASCII characters (such as Urdu script or emojis) and delimiter
  /// characters (`|`, `;`, newlines) so SMS stays strictly single-part 7-bit ASCII.
  static String sanitizeAsciiField(String input) {
    final normalizedPunct = input
        .replaceAll('\u2014', '-')
        .replaceAll('\u2013', '-')
        .replaceAll('\u2018', "'")
        .replaceAll('\u2019', "'")
        .replaceAll('\u201C', '"')
        .replaceAll('\u201D', '"')
        .replaceAll('|', ' ')
        .replaceAll(';', ' ')
        .replaceAll('\r', ' ')
        .replaceAll('\n', ' ');

    final buffer = StringBuffer();
    for (final unit in normalizedPunct.codeUnits) {
      if (unit >= 0x20 && unit <= 0x7E) {
        buffer.writeCharCode(unit);
      }
    }
    return buffer.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  static String _sanitizeTime(String raw) {
    final ascii = sanitizeAsciiField(raw);
    return _isValidHhMm(ascii) ? ascii : '00:00';
  }

  static bool _isValidHhMm(String raw) {
    final match = RegExp(r'^(\d{2}):(\d{2})$').firstMatch(raw);
    if (match == null) return false;
    final hh = int.tryParse(match.group(1)!);
    final mm = int.tryParse(match.group(2)!);
    if (hh == null || mm == null) return false;
    return hh >= 0 && hh <= 23 && mm >= 0 && mm <= 59;
  }
}
