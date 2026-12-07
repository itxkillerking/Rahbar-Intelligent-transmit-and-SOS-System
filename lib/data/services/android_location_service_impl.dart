import 'dart:async';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../domain/models/location_fix.dart';
import '../../domain/services/location_service.dart';

class AndroidLocationServiceImpl implements LocationService {
  static const MethodChannel _methodChannel =
      MethodChannel('rahbar/location_service');
  static const EventChannel _eventChannel =
      EventChannel('rahbar/location_service/updates');

  final StreamController<LocationFix> _locationController =
      StreamController<LocationFix>.broadcast();
  final StreamController<LocationReadinessStatus> _readinessController =
      StreamController<LocationReadinessStatus>.broadcast();

  StreamSubscription<dynamic>? _nativeSubscription;
  bool _streamInitialized = false;

  void _ensureEventStreamListening() {
    if (_streamInitialized) return;
    _streamInitialized = true;
    try {
      _nativeSubscription = _eventChannel.receiveBroadcastStream().listen(
        (dynamic event) {
          if (event is! Map) return;
          final type = event['type'] as String?;
          if (type == 'location') {
            _locationController.add(LocationFix.fromMap(event));
          } else if (type == 'status') {
            _readinessController.add(_parseStatusEvent(event));
          }
        },
        onError: (_) {
          // Swallow transient platform stream errors cleanly.
        },
      );
    } on MissingPluginException {
      // Safe fallback in unit tests or unsupported environments.
    }
  }

  @override
  Stream<LocationFix> get locationStream {
    _ensureEventStreamListening();
    return _locationController.stream;
  }

  @override
  Stream<LocationReadinessStatus> get readinessStream {
    _ensureEventStreamListening();
    return _readinessController.stream;
  }

  @override
  Future<String?> getCurrentLocation() async {
    try {
      final fix = await getSingleFix();
      return fix?.formattedCoordinates;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<LocationReadinessStatus> checkReadiness() async {
    PermissionStatus locationPerm = PermissionStatus.denied;
    PermissionStatus notifPerm = PermissionStatus.denied;

    try {
      locationPerm = await Permission.locationWhenInUse.status;
      notifPerm = await Permission.notification.status;
    } on MissingPluginException {
      // Test environment without permission_handler plugin.
    } on PlatformException {
      // Keep default denied state.
    }

    try {
      final native =
          await _methodChannel.invokeMapMethod<String, dynamic>('checkReadiness');
      return _combineReadiness(
        native: native,
        locationStatus: locationPerm,
        notificationStatus: notifPerm,
      );
    } on MissingPluginException {
      return const LocationReadinessStatus();
    } on PlatformException {
      return const LocationReadinessStatus();
    }
  }

  @override
  Future<LocationReadinessStatus> requestTrackingPermissions() async {
    PermissionStatus locationPerm = PermissionStatus.denied;
    PermissionStatus notifPerm = PermissionStatus.denied;

    try {
      locationPerm = await Permission.locationWhenInUse.request();
      final currentNotif = await Permission.notification.status;
      if (!currentNotif.isGranted && !currentNotif.isPermanentlyDenied) {
        notifPerm = await Permission.notification.request();
      } else {
        notifPerm = currentNotif;
      }
    } on MissingPluginException {
      // Ignore in test environments.
    } on PlatformException {
      // Ignore in unsupported environments.
    }

    try {
      final native =
          await _methodChannel.invokeMapMethod<String, dynamic>('checkReadiness');
      return _combineReadiness(
        native: native,
        locationStatus: locationPerm,
        notificationStatus: notifPerm,
      );
    } on MissingPluginException {
      return const LocationReadinessStatus();
    } on PlatformException {
      return const LocationReadinessStatus();
    }
  }

  @override
  Future<LocationReadinessStatus> ensureNotificationPermissionIfNeeded() async {
    try {
      final currentNotif = await Permission.notification.status;
      if (!currentNotif.isGranted && !currentNotif.isPermanentlyDenied) {
        await Permission.notification.request();
      }
    } on MissingPluginException {
      // Ignore in test environments.
    } on PlatformException {
      // Ignore in unsupported environments.
    }
    return checkReadiness();
  }

  @override
  Future<bool> openAppPermissionSettings() async {
    try {
      return await openAppSettings();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> openDeviceLocationSettings() async {
    try {
      final opened =
          await _methodChannel.invokeMethod<bool>('openLocationSettings');
      return opened ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<LocationFix?> getSingleFix() async {
    try {
      final map =
          await _methodChannel.invokeMapMethod<String, dynamic>('getSingleFix');
      if (map == null) return null;
      return LocationFix.fromMap(map);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<bool> startTrackingService() async {
    _ensureEventStreamListening();
    try {
      final started =
          await _methodChannel.invokeMethod<bool>('startTrackingService');
      return started ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> pauseTrackingService() async {
    try {
      final paused =
          await _methodChannel.invokeMethod<bool>('pauseTrackingService');
      return paused ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> resumeTrackingService() async {
    _ensureEventStreamListening();
    try {
      final resumed =
          await _methodChannel.invokeMethod<bool>('resumeTrackingService');
      return resumed ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> stopTrackingService() async {
    try {
      final stopped =
          await _methodChannel.invokeMethod<bool>('stopTrackingService');
      return stopped ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  LocationReadinessStatus _combineReadiness({
    required Map<String, dynamic>? native,
    required PermissionStatus locationStatus,
    required PermissionStatus notificationStatus,
  }) {
    final hasFine = (native?['hasFineLocation'] as bool?) ?? false;
    final hasCoarse = (native?['hasCoarseLocation'] as bool?) ?? false;
    final hasNotifNative =
        (native?['hasNotificationPermission'] as bool?) ??
            notificationStatus.isGranted;
    final isLocationEnabled =
        (native?['isLocationEnabled'] as bool?) ?? false;
    final isServiceRunning =
        (native?['isServiceRunning'] as bool?) ?? false;
    final isPaused = (native?['isPaused'] as bool?) ?? false;

    final LocationPermissionState permState;
    if (hasFine) {
      permState = LocationPermissionState.grantedFine;
    } else if (hasCoarse) {
      permState = LocationPermissionState.grantedApproximate;
    } else if (locationStatus.isPermanentlyDenied) {
      permState = LocationPermissionState.permanentlyDenied;
    } else {
      permState = LocationPermissionState.denied;
    }

    return LocationReadinessStatus(
      permissionState: permState,
      isLocationEnabled: isLocationEnabled,
      hasNotificationPermission: hasNotifNative,
      isServiceRunning: isServiceRunning,
      isPaused: isPaused,
    );
  }

  LocationReadinessStatus _parseStatusEvent(Map<dynamic, dynamic> event) {
    final hasFine = (event['hasFineLocation'] as bool?) ?? false;
    final hasCoarse = (event['hasCoarseLocation'] as bool?) ?? false;
    final hasNotif = (event['hasNotificationPermission'] as bool?) ?? true;
    final isLocationEnabled = (event['isLocationEnabled'] as bool?) ?? false;
    final isServiceRunning = (event['isServiceRunning'] as bool?) ?? false;
    final isPaused = (event['isPaused'] as bool?) ?? false;
    final error = event['error'] as String?;

    final permState = hasFine
        ? LocationPermissionState.grantedFine
        : (hasCoarse
            ? LocationPermissionState.grantedApproximate
            : LocationPermissionState.denied);

    return LocationReadinessStatus(
      permissionState: permState,
      isLocationEnabled: isLocationEnabled,
      hasNotificationPermission: hasNotif,
      isServiceRunning: isServiceRunning,
      isPaused: isPaused,
      errorCode: error,
    );
  }

  void dispose() {
    _nativeSubscription?.cancel();
    _locationController.close();
    _readinessController.close();
  }
}
