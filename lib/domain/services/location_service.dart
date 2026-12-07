import '../models/location_fix.dart';

abstract class LocationService {
  Future<String?> getCurrentLocation();

  Future<LocationReadinessStatus> checkReadiness();

  Future<LocationReadinessStatus> requestTrackingPermissions();

  Future<LocationReadinessStatus> ensureNotificationPermissionIfNeeded();

  Future<bool> openAppPermissionSettings();

  Future<bool> openDeviceLocationSettings();

  Future<LocationFix?> getSingleFix();

  Future<bool> startTrackingService();

  Future<bool> pauseTrackingService();

  Future<bool> resumeTrackingService();

  Future<bool> stopTrackingService();

  Stream<LocationFix> get locationStream;

  Stream<LocationReadinessStatus> get readinessStream;
}
