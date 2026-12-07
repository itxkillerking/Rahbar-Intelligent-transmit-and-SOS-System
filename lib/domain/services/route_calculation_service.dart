import '../models/routing_models.dart';

abstract class RouteCalculationService {
  Future<CalculatedRouteResult?> calculateRoute({
    required double originLat,
    required double originLng,
    required double destLat,
    required double destLng,
    String? offlinePackageId,
  });
}
