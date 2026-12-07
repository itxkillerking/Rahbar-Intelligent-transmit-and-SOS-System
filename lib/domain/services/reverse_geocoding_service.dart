import '../models/place_label.dart';

abstract class ReverseGeocodingService {
  bool get isPermanentStorageEnabled;

  Future<ResolvedPlaceLabel> reverseGeocode({
    required double latitude,
    required double longitude,
    bool preferUrdu = false,
    bool offlineDatasetOnly = false,
  });

  ResolvedPlaceLabel? getCachedLabel({
    required double latitude,
    required double longitude,
    bool preferUrdu = false,
  });

  void clearCache();
}
