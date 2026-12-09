/// Normalizes Pakistani & international numbers and deduplicates SOS SMS
/// recipients across accepted guardians, non-RAHBAR contacts, and Command Center.
class SmsRecipientResolver {
  SmsRecipientResolver._();

  static String? normalizePhone(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.contains('*')) {
      return null;
    }

    final stripped = trimmed.replaceAll(RegExp(r'[\s\-().]+'), '');
    if (stripped.isEmpty) return null;

    if (stripped.startsWith('00') && stripped.length > 4) {
      return normalizePhone('+${stripped.substring(2)}');
    }

    final digits = stripped.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length < 7 || digits.length > 15) {
      return null;
    }

    if (digits.startsWith('03') && digits.length == 11) {
      return '+92${digits.substring(1)}';
    }
    if (digits.startsWith('923') && digits.length == 12) {
      return '+$digits';
    }
    if (digits.startsWith('3') && digits.length == 10 && !stripped.startsWith('+')) {
      return '+92$digits';
    }

    if (stripped.startsWith('+')) {
      return '+$digits';
    }
    return digits;
  }

  static List<String> resolveUniqueRecipients({
    Iterable<String?> guardianPhones = const <String?>[],
    Iterable<String?> emergencyContactPhones = const <String?>[],
    String? commandCenterPhone,
  }) {
    final seen = <String>{};
    final result = <String>[];

    void addCandidate(String? raw) {
      final normalized = normalizePhone(raw);
      if (normalized != null && seen.add(normalized)) {
        result.add(normalized);
      }
    }

    for (final phone in guardianPhones) {
      addCandidate(phone);
    }
    for (final phone in emergencyContactPhones) {
      addCandidate(phone);
    }
    addCandidate(commandCenterPhone);

    return List<String>.unmodifiable(result);
  }
}
