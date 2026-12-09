class ApiConfig {
  static String get baseUrl {
    return const String.fromEnvironment(
      'API_BASE_URL',
      defaultValue:
          'https://rahbar-intelligent-transmit-and-sos-system-production-d758b1c4.up.railway.app/api/v1',
    );
  }

  /// Optional Command Center offline SOS SMS receiver configured via dart-define.
  static String? get commandCenterSmsNumber {
    const raw = String.fromEnvironment('RAHBAR_COMMAND_CENTER_SMS');
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}
