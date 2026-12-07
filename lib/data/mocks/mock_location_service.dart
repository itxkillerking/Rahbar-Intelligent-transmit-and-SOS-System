import '../../domain/models/location_fix.dart';
import '../../domain/services/location_service.dart';

class MockLocationService implements LocationService {
  @override
  Future<String?> getCurrentLocation() async {
    await Future.delayed(const Duration(milliseconds: 500));
    return "31.5204° N, 74.3587° E";
  }

  @override
  Future<LocationReadinessStatus> checkReadiness() async {
    return const LocationReadinessStatus(
      permissionState: LocationPermissionState.grantedFine,
      isLocationEnabled: true,
      hasNotificationPermission: true,
      isServiceRunning: false,
      isPaused: false,
    );
  }

  @override
  Future<LocationReadinessStatus> requestTrackingPermissions() {
    return checkReadiness();
  }

  @override
  Future<LocationReadinessStatus> ensureNotificationPermissionIfNeeded() {
    return checkReadiness();
  }

  @override
  Future<bool> openAppPermissionSettings() async => true;

  @override
  Future<bool> openDeviceLocationSettings() async => true;

  @override
  Future<LocationFix?> getSingleFix() async {
    return LocationFix(
      latitude: 31.5204,
      longitude: 74.3587,
      accuracyMeters: 12.0,
      altitudeMeters: 217.0,
      speedMetersPerSec: 0.0,
      timestamp: DateTime.now(),
      provider: 'mock',
      isMock: true,
    );
  }

  @override
  Future<bool> startTrackingService() async => true;

  @override
  Future<bool> pauseTrackingService() async => true;

  @override
  Future<bool> resumeTrackingService() async => true;

  @override
  Future<bool> stopTrackingService() async => true;

  @override
  Stream<LocationFix> get locationStream => const Stream.empty();

  @override
  Stream<LocationReadinessStatus> get readinessStream => const Stream.empty();
}
