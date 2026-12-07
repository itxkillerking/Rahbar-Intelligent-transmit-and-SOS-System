class ApiConfig {
  static String get baseUrl {
    return const String.fromEnvironment(
      'API_BASE_URL',
      defaultValue:
          'https://rahbar-intelligent-transmit-and-sos-system-production-d758b1c4.up.railway.app/api/v1',
    );
  }
}
