import '../models/routing_models.dart';

abstract class DestinationSearchService {
  Future<List<DestinationSuggestion>> suggest({
    required String query,
    double? proximityLat,
    double? proximityLng,
    int limit = 6,
  });

  Future<SelectedDestination?> retrieve(DestinationSuggestion suggestion);

  void resetSession();
}
