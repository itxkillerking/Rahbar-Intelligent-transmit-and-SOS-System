import 'dart:async';
import 'dart:convert';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';
import 'package:rahbar/core/theme/app_theme.dart';

const String _mapboxToken = String.fromEnvironment('ACCESS_TOKEN');

/// Disposable Batch 1/3 Proof-of-Concept screen for verifying Mapbox Maps SDK
/// offline tiles + native Mapbox Navigation SDK v3 offline routing sharing the
/// same TileStore for Gulberg / Model Town, Lahore.
class MapboxPocScreen extends StatefulWidget {
  const MapboxPocScreen({super.key});

  @override
  State<MapboxPocScreen> createState() => _MapboxPocScreenState();
}

class _MapboxPocScreenState extends State<MapboxPocScreen> {
  static const String _regionId = 'lahore-gulberg-modeltown-poc';
  static const String _routingRegionId = 'lahore-gulberg-modeltown-routing-poc';
  static const String _styleUri = MapboxStyles.STANDARD;

  static const MethodChannel _navChannel = MethodChannel(
    'rahbar/offline_navigation',
  );
  static const EventChannel _navProgressChannel = EventChannel(
    'rahbar/offline_navigation/progress',
  );
  static const EventChannel _navEventsChannel = EventChannel(
    'rahbar/offline_navigation/events',
  );

  // Center near Kalma Chowk / Model Town / Gulberg, Lahore
  static final Point _lahoreCenter = Point(
    coordinates: Position(74.3375, 31.4975),
  );

  // Test endpoints safely inside the Gulberg / Model Town PoC polygon
  static final Point _modelTownOrigin = Point(
    coordinates: Position(74.3248, 31.4839),
  );
  static final Point _gulbergDestination = Point(
    coordinates: Position(74.3461, 31.5122),
  );

  // Small Lahore test polygon (~6km x 7km around Gulberg & Model Town)
  static final Polygon _gulbergModelTownBounds = Polygon(
    coordinates: [
      [
        Position(74.3050, 31.4650),
        Position(74.3700, 31.4650),
        Position(74.3700, 31.5300),
        Position(74.3050, 31.5300),
        Position(74.3050, 31.4650),
      ],
    ],
  );

  MapboxMap? _mapboxMap;
  OfflineManager? _offlineManager;
  TileStore? _tileStore;
  PolylineAnnotationManager? _routePolylineManager;
  CircleAnnotationManager? _puckManager;
  CircleAnnotation? _puckAnnotation;

  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  StreamSubscription<dynamic>? _routingProgressSubscription;
  StreamSubscription<dynamic>? _navEventsSubscription;

  bool _isInitializing = true;
  bool _isDownloading = false;
  bool _isDownloadingRouting = false;
  bool _isCalculatingRoute = false;
  bool _isStartingTrip = false;
  bool _isSimulatedTripActive = false;
  bool _isUpdatingPuck = false;
  bool _hasDownloadedRegion = false;
  bool _hasRoutingRegion = false;
  bool _hasRouteReady = false;
  bool _isStackConnected = true;
  bool _isDeviceOffline = false;

  double _styleProgress = 0.0;
  double _tileProgress = 0.0;
  double _routingProgress = 0.0;
  int _routeVersion = 0;
  double? _remainingMeters;
  double? _remainingSeconds;
  String _statusMessage = 'Checking existing offline packages...';
  String _liveInstruction = '';
  String _progressStateLabel = '';
  String _rerouteStateLabel = '';
  String? _errorMessage;
  String? _savedSummary;
  String? _routingSummary;

  String? _routeDistanceLabel;
  String? _routeEtaLabel;
  String? _routeOriginLabel;
  final List<String> _pocEventLog = <String>[];

  @override
  void initState() {
    super.initState();
    _listenConnectivity();
    _listenRoutingProgress();
    _listenNavEvents();
    _initManagers();
  }

  @override
  void dispose() {
    if (_isSimulatedTripActive) {
      unawaited(
        _navChannel.invokeMethod<void>('stopSimulatedTrip').catchError((_) {}),
      );
    }
    _connectivitySubscription?.cancel();
    _routingProgressSubscription?.cancel();
    _navEventsSubscription?.cancel();
    _puckAnnotation = null;
    _puckManager = null;
    _routePolylineManager = null;
    _mapboxMap = null;
    // Restore Mapbox stack connectivity when leaving the PoC screen so other
    // parts of any test session start cleanly.
    OfflineSwitch.shared.setMapboxStackConnected(true);
    super.dispose();
  }

  bool _resultsMeanOffline(List<ConnectivityResult> results) {
    return results.isEmpty ||
        results.every((result) => result == ConnectivityResult.none);
  }

  void _listenConnectivity() {
    final connectivity = Connectivity();
    connectivity.checkConnectivity().then((results) {
      if (!mounted) return;
      setState(() {
        _isDeviceOffline = _resultsMeanOffline(results);
      });
    });

    _connectivitySubscription = connectivity.onConnectivityChanged.listen((
      results,
    ) {
      if (!mounted) return;
      final offline = _resultsMeanOffline(results);
      setState(() {
        _isDeviceOffline = offline;
        if (offline &&
            (_errorMessage?.toLowerCase().contains(
                  'online connectivity is disabled',
                ) ??
                false)) {
          _errorMessage = null;
        }
      });
    });
  }

  void _listenRoutingProgress() {
    _routingProgressSubscription = _navProgressChannel
        .receiveBroadcastStream()
        .listen(
          (event) {
            if (!mounted || event is! Map) return;
            final rawProgress = event['progress'];
            if (rawProgress is num) {
              setState(() {
                _routingProgress = rawProgress.toDouble().clamp(0.0, 1.0);
              });
            }
          },
          onError: (Object err) {
            debugPrint('Routing progress stream error: $err');
          },
        );
  }

  void _listenNavEvents() {
    _navEventsSubscription = _navEventsChannel.receiveBroadcastStream().listen(
      (event) {
        if (!mounted || event is! Map) return;
        final type = event['type'] as String?;
        switch (type) {
          case 'route_progress':
            final instruction = event['instruction'] as String? ?? '';
            final state = event['progressState'] as String? ?? '';
            final distRem = (event['distanceRemainingMeters'] as num?)
                ?.toDouble();
            final durRem = (event['durationRemainingSeconds'] as num?)
                ?.toDouble();
            final version = (event['routeVersion'] as num?)?.toInt();
            setState(() {
              _liveInstruction = instruction;
              _progressStateLabel = state;
              _remainingMeters = distRem;
              _remainingSeconds = durRem;
              if (version != null && version > 0) {
                _routeVersion = version;
              }
            });
            break;
          case 'location_update':
            final lat = (event['latitude'] as num?)?.toDouble();
            final lng = (event['longitude'] as num?)?.toDouble();
            final isOffRoad = event['isOffRoad'] == true;
            if (lat != null && lng != null) {
              unawaited(_updateSimulatedPuck(lat, lng, isOffRoad));
            }
            break;
          case 'route_deviation':
            final before = (event['routeVersionBefore'] as num?)?.toInt() ?? 1;
            setState(() {
              _progressStateLabel = 'OFF_ROUTE';
              _pocEventLog.add('route_deviation (left v$before)');
              _statusMessage =
                  'Off-route detected (route_deviation). Requesting reroute...';
            });
            break;
          case 'reroute_state':
            final rerouteState = event['state'] as String? ?? '';
            final origin = event['routerOrigin'] as String?;
            final msg = event['message'] as String?;
            setState(() {
              if (rerouteState == 'ROUTE_FETCHED' && origin != null) {
                _rerouteStateLabel = 'ROUTE_FETCHED ($origin)';
              } else if (rerouteState == 'FAILED' && msg != null) {
                _rerouteStateLabel = 'REROUTE FAILED: $msg';
              } else {
                _rerouteStateLabel = rerouteState;
              }
            });
            break;
          case 'route_recalculated':
            final before = (event['routeVersionBefore'] as num?)?.toInt() ?? 1;
            final after = (event['routeVersionAfter'] as num?)?.toInt() ?? 2;
            final origin =
                (event['routerOrigin'] as String?)?.toUpperCase() ?? 'UNKNOWN';
            final dist = (event['distanceMeters'] as num?)?.toDouble() ?? 0.0;
            final dur = (event['durationSeconds'] as num?)?.toDouble() ?? 0.0;
            final payloadJson = event['routePayloadJson'] as String?;
            if (payloadJson != null && payloadJson.isNotEmpty) {
              try {
                final decoded = jsonDecode(payloadJson) as Map<String, dynamic>;
                final geometry = decoded['geometry'] as Map<String, dynamic>?;
                final rawCoords =
                    geometry?['coordinates'] as List<dynamic>? ?? const [];
                unawaited(_drawRoutePolyline(rawCoords, recenter: false));
              } catch (e) {
                debugPrint('Failed to redraw rerouted polyline: $e');
              }
            }
            setState(() {
              _routeVersion = after;
              _routeDistanceLabel =
                  '${(dist / 1000).toStringAsFixed(2)} km (${dist.round()} m)';
              _routeEtaLabel = '${(dur / 60).toStringAsFixed(1)} min';
              _routeOriginLabel = origin;
              _remainingMeters = dist;
              _remainingSeconds = dur;
              _pocEventLog.add(
                'route_recalculated (v$before → v$after • $origin)',
              );
              _statusMessage = 'Rerouted to v$after via $origin.';
            });
            break;
        }
      },
      onError: (Object err) {
        debugPrint('Navigation events stream error: $err');
      },
    );
  }

  Future<void> _initManagers() async {
    if (_mapboxToken.isEmpty) {
      if (!mounted) return;
      setState(() {
        _isInitializing = false;
        _statusMessage = 'Mapbox ACCESS_TOKEN missing.';
        _errorMessage =
            'Run with --dart-define=ACCESS_TOKEN=pk.your_public_token to load Mapbox tiles.';
      });
      return;
    }

    try {
      final offlineManager = await OfflineManager.create();
      final tileStore = await TileStore.createDefault();
      await tileStore.setDiskQuota(null);

      final connected = await OfflineSwitch.shared.isMapboxStackConnected;
      final regions = await tileStore.allTileRegions();
      final stylePacks = await offlineManager.allStylePacks();

      TileRegion? existingRegion;
      for (final r in regions) {
        if (r.id == _regionId) {
          existingRegion = r;
          break;
        }
      }

      StylePack? existingStyle;
      for (final s in stylePacks) {
        if (s.styleURI == _styleUri) {
          existingStyle = s;
          break;
        }
      }

      final routingStatus = await _queryRoutingRegionStatus();

      if (!mounted) return;
      final isReady =
          existingRegion != null &&
          existingRegion.completedResourceCount > 0 &&
          existingStyle != null;
      final routingReady = routingStatus?['exists'] == true;

      setState(() {
        _offlineManager = offlineManager;
        _tileStore = tileStore;
        _isStackConnected = connected;
        _hasDownloadedRegion = isReady;
        _hasRoutingRegion = routingReady;
        _isInitializing = false;

        if (existingRegion != null &&
            existingRegion.completedResourceCount > 0 &&
            existingStyle != null) {
          final sizeMb = (existingRegion.completedResourceSize / (1024 * 1024))
              .toStringAsFixed(2);
          _styleProgress = 1.0;
          _tileProgress = 1.0;
          _savedSummary =
              'Map "$_regionId" ($sizeMb MB tiles, ${existingRegion.completedResourceCount} resources)';
        } else {
          _savedSummary = null;
        }

        if (routingReady && routingStatus != null) {
          final bytes =
              (routingStatus['completedResourceSize'] as num?)?.toDouble() ??
              0.0;
          final count =
              (routingStatus['completedResourceCount'] as num?)?.toInt() ?? 0;
          final sizeMb = (bytes / (1024 * 1024)).toStringAsFixed(2);
          _routingProgress = 1.0;
          _routingSummary =
              'Routing "$_routingRegionId" ($sizeMb MB, $count resources)';
        } else {
          _routingProgress = 0.0;
          _routingSummary = null;
        }

        if (isReady || routingReady) {
          _statusMessage = 'Offline packages inspected on device.';
        } else {
          _statusMessage =
              'Ready to download Gulberg / Model Town map & routing tiles.';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isInitializing = false;
        _errorMessage = 'Failed to initialize Mapbox offline store: $e';
        _statusMessage = 'Initialization error.';
      });
    }
  }

  Future<Map<String, dynamic>?> _queryRoutingRegionStatus() async {
    try {
      final result = await _navChannel.invokeMapMethod<String, dynamic>(
        'hasRoutingRegion',
        {'regionId': _routingRegionId, 'accessToken': _mapboxToken},
      );
      return result;
    } catch (e) {
      debugPrint('Routing region status check skipped: $e');
      return null;
    }
  }

  Future<void> _downloadTestRegion() async {
    if (_offlineManager == null || _tileStore == null || _isDownloading) {
      return;
    }

    setState(() {
      _isDownloading = true;
      _errorMessage = null;
      _styleProgress = 0.0;
      _tileProgress = 0.0;
      _statusMessage = 'Downloading style pack & Lahore test tiles...';
    });

    try {
      // Ensure network stack is connected while downloading.
      if (!_isStackConnected) {
        await OfflineSwitch.shared.setMapboxStackConnected(true);
        if (mounted) setState(() => _isStackConnected = true);
      }

      final styleTask = _offlineManager!.loadStylePack(
        _styleUri,
        StylePackLoadOptions(
          glyphsRasterizationMode:
              GlyphsRasterizationMode.IDEOGRAPHS_RASTERIZED_LOCALLY,
          metadata: const {'area': 'lahore_gulberg_modeltown_poc'},
          acceptExpired: false,
        ),
        (progress) {
          if (!mounted) return;
          final requiredCount =
              progress.requiredResourceCount > 0 ? progress.requiredResourceCount : 1;
          setState(() {
            _styleProgress =
                (progress.completedResourceCount / requiredCount).clamp(0.0, 1.0);
          });
        },
      );

      final tileTask = _tileStore!.loadTileRegion(
        _regionId,
        TileRegionLoadOptions(
          geometry: _gulbergModelTownBounds.toJson(),
          descriptorsOptions: [
            TilesetDescriptorOptions(
              styleURI: _styleUri,
              minZoom: 11,
              maxZoom: 16,
            ),
          ],
          metadata: const {
            'province': 'Punjab',
            'city': 'Lahore',
            'zone': 'Gulberg / Model Town PoC',
          },
          acceptExpired: true,
          networkRestriction: NetworkRestriction.NONE,
        ),
        (progress) {
          if (!mounted) return;
          final requiredCount =
              progress.requiredResourceCount > 0 ? progress.requiredResourceCount : 1;
          setState(() {
            _tileProgress =
                (progress.completedResourceCount / requiredCount).clamp(0.0, 1.0);
          });
        },
      );

      final (_, tileRegion) = await (styleTask, tileTask).wait;
      final sizeMb =
          (tileRegion.completedResourceSize / (1024 * 1024)).toStringAsFixed(2);

      if (!mounted) return;
      setState(() {
        _isDownloading = false;
        _hasDownloadedRegion = true;
        _styleProgress = 1.0;
        _tileProgress = 1.0;
        _savedSummary =
            'Saved "$_regionId" ($sizeMb MB tiles, ${tileRegion.completedResourceCount} resources)';
        _statusMessage =
            'Offline package downloaded. Disable Wi-Fi/Data or toggle offline stack to test.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isDownloading = false;
        _errorMessage = 'Download failed: $e';
        _statusMessage = 'Download failed.';
      });
    }
  }

  Future<void> _deleteTestRegion() async {
    if (_offlineManager == null || _tileStore == null || _isDownloading) {
      return;
    }

    setState(() {
      _errorMessage = null;
      _statusMessage = 'Removing offline package...';
    });

    try {
      final regions = await _tileStore!.allTileRegions();
      if (regions.any((r) => r.id == _regionId)) {
        await _tileStore!.removeRegion(_regionId);
      }
      // Force eviction of unreferenced tiles from predictive cache, then restore default quota.
      await _tileStore!.setDiskQuota(0);
      await _tileStore!.setDiskQuota(null);

      final stylePacks = await _offlineManager!.allStylePacks();
      if (stylePacks.any((s) => s.styleURI == _styleUri)) {
        await _offlineManager!.removeStylePack(_styleUri);
      }

      if (!mounted) return;
      setState(() {
        _hasDownloadedRegion = false;
        _styleProgress = 0.0;
        _tileProgress = 0.0;
        _savedSummary = null;
        _statusMessage = 'Offline package deleted.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Delete failed: $e';
        _statusMessage = 'Delete error.';
      });
    }
  }

  Future<void> _downloadRoutingTiles() async {
    if (_isInitializing ||
        _isDownloading ||
        _isDownloadingRouting ||
        _isCalculatingRoute ||
        _mapboxToken.isEmpty) {
      return;
    }

    setState(() {
      _isDownloadingRouting = true;
      _errorMessage = null;
      _routingProgress = 0.0;
      _statusMessage =
          'Downloading Navigation v3 routing tiles for Gulberg / Model Town...';
    });

    try {
      if (!_isStackConnected) {
        await OfflineSwitch.shared.setMapboxStackConnected(true);
        if (mounted) setState(() => _isStackConnected = true);
      }

      final result = await _navChannel.invokeMapMethod<String, dynamic>(
        'downloadRoutingRegion',
        {
          'regionId': _routingRegionId,
          'minLng': 74.3050,
          'minLat': 31.4650,
          'maxLng': 74.3700,
          'maxLat': 31.5300,
          'accessToken': _mapboxToken,
        },
      );

      final bytes =
          (result?['completedResourceSize'] as num?)?.toDouble() ?? 0.0;
      final count = (result?['completedResourceCount'] as num?)?.toInt() ?? 0;
      final sizeMb = (bytes / (1024 * 1024)).toStringAsFixed(2);

      if (!mounted) return;
      setState(() {
        _isDownloadingRouting = false;
        _hasRoutingRegion = count > 0;
        _routingProgress = 1.0;
        _routingSummary =
            'Routing "$_routingRegionId" ($sizeMb MB, $count resources)';
        _statusMessage =
            'Routing tiles ready. Toggle offline stack or disable network to test offline routing.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isDownloadingRouting = false;
        _errorMessage = 'Routing tile download failed: $e';
        _statusMessage = 'Routing download failed.';
      });
    }
  }

  Future<void> _deleteRoutingRegion() async {
    if (_isDownloadingRouting || _isCalculatingRoute) return;

    setState(() {
      _errorMessage = null;
      _statusMessage = 'Removing routing tile package...';
    });

    try {
      await _navChannel.invokeMapMethod<String, dynamic>(
        'deleteRoutingRegion',
        {'regionId': _routingRegionId},
      );
      if (!mounted) return;
      setState(() {
        _hasRoutingRegion = false;
        _routingProgress = 0.0;
        _routingSummary = null;
        _statusMessage = 'Routing tile region deleted.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Delete routing failed: $e';
        _statusMessage = 'Delete routing error.';
      });
    }
  }

  Future<void> _testModelTownToGulbergRoute() async {
    if (_isInitializing ||
        _isDownloadingRouting ||
        _isCalculatingRoute ||
        _mapboxToken.isEmpty) {
      return;
    }

    setState(() {
      _isCalculatingRoute = true;
      _errorMessage = null;
      _statusMessage = 'Calculating route (Model Town → Gulberg)...';
    });

    try {
      final rawJson = await _navChannel.invokeMethod<String>('calculateRoute', {
        'originLat': _modelTownOrigin.coordinates.lat.toDouble(),
        'originLng': _modelTownOrigin.coordinates.lng.toDouble(),
        'destLat': _gulbergDestination.coordinates.lat.toDouble(),
        'destLng': _gulbergDestination.coordinates.lng.toDouble(),
        'accessToken': _mapboxToken,
      });

      if (rawJson == null || rawJson.isEmpty) {
        throw StateError('Empty route payload returned from native bridge.');
      }

      final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
      final geometry = decoded['geometry'] as Map<String, dynamic>?;
      final rawCoords = geometry?['coordinates'] as List<dynamic>? ?? const [];
      await _drawRoutePolyline(rawCoords, recenter: true);

      final distanceMeters =
          (decoded['distanceMeters'] as num?)?.toDouble() ?? 0.0;
      final durationSeconds =
          (decoded['durationSeconds'] as num?)?.toDouble() ?? 0.0;
      final routerOrigin =
          (decoded['routerOrigin'] as String?)?.toUpperCase() ?? 'UNKNOWN';

      if (!mounted) return;
      setState(() {
        _isCalculatingRoute = false;
        _hasRouteReady = true;
        _isSimulatedTripActive = false;
        _routeVersion = 1;
        _routeDistanceLabel =
            '${(distanceMeters / 1000).toStringAsFixed(2)} km (${distanceMeters.round()} m)';
        _routeEtaLabel = '${(durationSeconds / 60).toStringAsFixed(1)} min';
        _routeOriginLabel = routerOrigin;
        _remainingMeters = distanceMeters;
        _remainingSeconds = durationSeconds;
        _liveInstruction = '';
        _progressStateLabel = '';
        _rerouteStateLabel = '';
        _pocEventLog
          ..clear()
          ..add('route_planned (v1 • $routerOrigin)');
        _statusMessage = 'Route v1 ready via $routerOrigin router.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isCalculatingRoute = false;
        _errorMessage = 'Route calculation failed: $e';
        _statusMessage = 'Route calculation failed.';
      });
    }
  }

  Future<void> _drawRoutePolyline(
    List<dynamic> rawCoords, {
    required bool recenter,
  }) async {
    final positions = <Position>[];
    for (final item in rawCoords) {
      if (item is List && item.length >= 2) {
        final lng = (item[0] as num).toDouble();
        final lat = (item[1] as num).toDouble();
        positions.add(Position(lng, lat));
      }
    }

    if (positions.length < 2) {
      throw StateError('Route returned fewer than 2 coordinates.');
    }

    if (_mapboxMap != null) {
      _routePolylineManager ??= await _mapboxMap!.annotations
          .createPolylineAnnotationManager();
      await _routePolylineManager!.deleteAll();
      await _routePolylineManager!.create(
        PolylineAnnotationOptions(
          geometry: LineString(coordinates: positions),
          lineColor: AppTheme.pakistanGreen.toARGB32(),
          lineWidth: 5.5,
          lineBorderColor: Colors.white.toARGB32(),
          lineBorderWidth: 1.5,
          lineJoin: LineJoin.ROUND,
        ),
      );
      if (recenter) {
        await _mapboxMap!.setCamera(
          CameraOptions(center: _lahoreCenter, zoom: 12.6),
        );
      }
    }
  }

  Future<void> _updateSimulatedPuck(
    double lat,
    double lng,
    bool isOffRoad,
  ) async {
    if (_mapboxMap == null || _isUpdatingPuck) return;
    _isUpdatingPuck = true;
    try {
      _puckManager ??= await _mapboxMap!.annotations
          .createCircleAnnotationManager();
      final point = Point(coordinates: Position(lng, lat));
      final fillColor = (isOffRoad || _progressStateLabel == 'OFF_ROUTE')
          ? AppTheme.warningColor.toARGB32()
          : AppTheme.pakistanGreen.toARGB32();
      if (_puckAnnotation == null) {
        _puckAnnotation = await _puckManager!.create(
          CircleAnnotationOptions(
            geometry: point,
            circleRadius: 7.5,
            circleColor: fillColor,
            circleStrokeColor: Colors.white.toARGB32(),
            circleStrokeWidth: 2.5,
          ),
        );
      } else {
        _puckAnnotation!
          ..geometry = point
          ..circleColor = fillColor;
        await _puckManager!.update(_puckAnnotation!);
      }
    } catch (e) {
      debugPrint('Failed updating simulated puck: $e');
    } finally {
      _isUpdatingPuck = false;
    }
  }

  Future<void> _startSimulatedTrip() async {
    if (_isInitializing ||
        _isDownloading ||
        _isDownloadingRouting ||
        _isCalculatingRoute ||
        _isStartingTrip ||
        _isSimulatedTripActive ||
        _mapboxToken.isEmpty) {
      return;
    }

    if (!_hasRouteReady) {
      await _testModelTownToGulbergRoute();
      if (!_hasRouteReady || !mounted) return;
    }

    setState(() {
      _isStartingTrip = true;
      _errorMessage = null;
      _rerouteStateLabel = '';
      _statusMessage = 'Starting simulated replay trip...';
    });

    try {
      final result = await _navChannel.invokeMapMethod<String, dynamic>(
        'startSimulatedTrip',
        {'accessToken': _mapboxToken},
      );
      final version = (result?['routeVersion'] as num?)?.toInt() ?? 1;

      if (!mounted) return;
      setState(() {
        _isStartingTrip = false;
        _isSimulatedTripActive = true;
        _routeVersion = version;
        _progressStateLabel = 'TRACKING';
        if (_liveInstruction.isEmpty) {
          _liveInstruction = 'Proceed along planned Model Town → Gulberg route';
        }
        _pocEventLog.add('trip_started (v$version replay)');
        _statusMessage = 'Simulated trip active (v$version).';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isStartingTrip = false;
        _errorMessage = 'Start simulated trip failed: $e';
        _statusMessage = 'Simulated trip failed to start.';
      });
    }
  }

  Future<void> _simulateOffRoute() async {
    if (!_isSimulatedTripActive || _isStartingTrip) return;

    setState(() {
      _errorMessage = null;
      _statusMessage =
          'Injecting off-route coordinates inside Gulberg / Model Town box...';
    });

    try {
      await _navChannel.invokeMapMethod<String, dynamic>('simulateOffRoute');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Simulate off-route failed: $e';
        _statusMessage = 'Simulate off-route failed.';
      });
    }
  }

  Future<void> _stopSimulatedTrip() async {
    if (!_isSimulatedTripActive && !_isStartingTrip) return;

    try {
      await _navChannel.invokeMapMethod<String, dynamic>('stopSimulatedTrip');
      await _puckManager?.deleteAll();
      _puckAnnotation = null;

      if (!mounted) return;
      setState(() {
        _isStartingTrip = false;
        _isSimulatedTripActive = false;
        _progressStateLabel = 'STOPPED';
        _rerouteStateLabel = '';
        _pocEventLog.add('trip_stopped');
        _statusMessage = 'Simulated trip stopped.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Stop simulated trip failed: $e';
      });
    }
  }

  Future<void> _toggleStackConnectivity() async {
    try {
      final next = !_isStackConnected;
      await OfflineSwitch.shared.setMapboxStackConnected(next);
      if (!mounted) return;
      setState(() {
        _isStackConnected = next;
        if (!next &&
            (_errorMessage?.toLowerCase().contains(
                  'online connectivity is disabled',
                ) ??
                false)) {
          _errorMessage = null;
        }
        _statusMessage = next
            ? 'Mapbox network stack CONNECTED.'
            : 'Mapbox network stack DISCONNECTED (simulated offline).';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = 'Failed to toggle Mapbox network stack: $e');
    }
  }

  Future<void> _handleMapLoadError(MapLoadingErrorEventData error) async {
    final msg = error.message;
    final isExpectedOfflineNotice = msg.toLowerCase().contains(
      'online connectivity is disabled',
    );
    if (isExpectedOfflineNotice) {
      if (!_isStackConnected || _isDeviceOffline) {
        debugPrint('Suppressed expected offline map tile warning: $msg');
        return;
      }
      final results = await Connectivity().checkConnectivity();
      if (_resultsMeanOffline(results)) {
        if (mounted) {
          setState(() => _isDeviceOffline = true);
        }
        debugPrint('Suppressed expected device-offline tile warning: $msg');
        return;
      }
    }

    if (!mounted) return;
    setState(() {
      _errorMessage = 'Map load error: $msg';
    });
  }

  Future<void> _recenterLahore() async {
    await _mapboxMap?.setCamera(
      CameraOptions(center: _lahoreCenter, zoom: 13.0),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.backgroundColor,
      appBar: AppBar(
        title: const Text('Mapbox Offline PoC (Lahore)'),
        actions: [
          if (_mapboxToken.isNotEmpty)
            IconButton(
              tooltip: 'Recenter Lahore',
              icon: const Icon(Icons.my_location_rounded),
              onPressed: _recenterLahore,
            ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final maxControlHeight = (constraints.maxHeight * 0.50).clamp(
              180.0,
              460.0,
            );
            return Column(
              children: [
                Expanded(
                  child: Stack(
                    children: [
                      if (_mapboxToken.isNotEmpty)
                        MapWidget(
                          key: const ValueKey('mapbox_poc_map'),
                          styleUri: _styleUri,
                          viewport: CameraViewportState(
                            center: _lahoreCenter,
                            zoom: 13.0,
                          ),
                          onMapCreated: (map) {
                            _mapboxMap = map;
                          },
                          onMapLoadErrorListener: _handleMapLoadError,
                        )
                      else
                        Center(
                          child: Padding(
                            padding: const EdgeInsets.all(AppTheme.spacingLarge),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: const [
                                Icon(
                                  Icons.map_outlined,
                                  size: 56,
                                  color: AppTheme.pakistanGreen,
                                ),
                                SizedBox(height: AppTheme.spacingMedium),
                                Text(
                                  'ACCESS_TOKEN Not Provided',
                                  style: AppTheme.titleStyle,
                                  textAlign: TextAlign.center,
                                ),
                                SizedBox(height: AppTheme.spacingSmall),
                                Text(
                                  'Launch with:\nflutter run --dart-define=ACCESS_TOKEN=pk.your_token',
                                  style: AppTheme.captionStyle,
                                  textAlign: TextAlign.center,
                                ),
                              ],
                            ),
                          ),
                        ),
                      Positioned(
                        top: 12,
                        left: 12,
                        right: 12,
                        child: _buildTopStatusPill(),
                      ),
                    ],
                  ),
                ),
                _buildControlPanel(maxHeight: maxControlHeight),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildTopStatusPill() {
    final bool isOfflineActive = !_isStackConnected || _isDeviceOffline;
    final Color badgeColor =
        isOfflineActive ? AppTheme.warningColor : AppTheme.pakistanGreen;

    final String pillText;
    if (_isDeviceOffline) {
      pillText = 'Device Offline (Testing Local Map & Routing Tiles)';
    } else if (!_isStackConnected) {
      pillText = 'Mapbox Stack: Simulated Offline (Maps + Nav v3)';
    } else {
      pillText = 'Mapbox Stack: Connected (Punjab → Lahore PoC)';
    }

    return Material(
      color: Colors.white.withValues(alpha: 0.94),
      borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(
              isOfflineActive ? Icons.cloud_off_rounded : Icons.cloud_done_rounded,
              size: 18,
              color: badgeColor,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                pillText,
                style: AppTheme.captionStyle.copyWith(
                  color: AppTheme.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildControlPanel({required double maxHeight}) {
    final bool busy =
        _isInitializing ||
        _isDownloading ||
        _isDownloadingRouting ||
        _isCalculatingRoute ||
        _isStartingTrip;
    final bool tripLocksPackageOps = busy || _isSimulatedTripActive;

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: AppTheme.surfaceColor,
          border: Border(
            top: BorderSide(
              color: AppTheme.textSecondary.withValues(alpha: 0.15),
            ),
          ),
          boxShadow: AppTheme.premiumShadow,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppTheme.spacingMedium),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.layers_rounded,
                    color: AppTheme.pakistanGreen,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Region: Gulberg / Model Town (Maps + Nav v3)',
                      style: AppTheme.bodyStyle.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(_statusMessage, style: AppTheme.captionStyle),
              if (_savedSummary != null) ...[
                const SizedBox(height: 2),
                Text(
                  _savedSummary!,
                  style: AppTheme.captionStyle.copyWith(
                    fontSize: 11,
                    color: AppTheme.pakistanGreen,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              if (_routingSummary != null) ...[
                const SizedBox(height: 2),
                Text(
                  _routingSummary!,
                  style: AppTheme.captionStyle.copyWith(
                    fontSize: 11,
                    color: AppTheme.pakistanGreen,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              if (_routeDistanceLabel != null &&
                  _routeEtaLabel != null &&
                  _routeOriginLabel != null) ...[
                const SizedBox(height: 8),
                _buildRouteResultBanner(),
              ],
              if (_isSimulatedTripActive || _pocEventLog.isNotEmpty) ...[
                const SizedBox(height: 8),
                _buildLiveGuidanceBanner(),
              ],
              if (_errorMessage != null) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AppTheme.errorColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
                  ),
                  child: Text(
                    _errorMessage!,
                    style: AppTheme.captionStyle.copyWith(
                      color: AppTheme.errorColor,
                    ),
                  ),
                ),
              ],
              if (_isDownloading || _styleProgress > 0 || _tileProgress > 0) ...[
                const SizedBox(height: 8),
                _buildProgressRow('Style Pack', _styleProgress),
                const SizedBox(height: 4),
                _buildProgressRow('Tile Region', _tileProgress),
              ],
              if (_isDownloadingRouting || _routingProgress > 0) ...[
                const SizedBox(height: 4),
                _buildProgressRow('Routing Tiles', _routingProgress),
              ],
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ElevatedButton.icon(
                    onPressed: (tripLocksPackageOps || _mapboxToken.isEmpty)
                        ? null
                        : _downloadTestRegion,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.pakistanGreen,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    icon: Icon(
                      _hasDownloadedRegion
                          ? Icons.refresh_rounded
                          : Icons.download_rounded,
                      size: 18,
                    ),
                    label: Text(
                      _isDownloading
                          ? 'Downloading...'
                          : (_hasDownloadedRegion
                                ? 'Refresh Region'
                                : 'Download Test Area'),
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                  ElevatedButton.icon(
                    onPressed: (tripLocksPackageOps || _mapboxToken.isEmpty)
                        ? null
                        : _downloadRoutingTiles,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF065F46),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    icon: Icon(
                      _hasRoutingRegion
                          ? Icons.sync_rounded
                          : Icons.alt_route_rounded,
                      size: 18,
                    ),
                    label: Text(
                      _isDownloadingRouting
                          ? 'Routing ${(_routingProgress * 100).round()}%'
                          : (_hasRoutingRegion
                                ? 'Refresh Routing Tiles'
                                : 'Download Routing Tiles'),
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                  ElevatedButton.icon(
                    onPressed: (tripLocksPackageOps || _mapboxToken.isEmpty)
                        ? null
                        : _testModelTownToGulbergRoute,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.premiumGreen,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    icon: const Icon(Icons.directions_rounded, size: 18),
                    label: Text(
                      _isCalculatingRoute
                          ? 'Routing...'
                          : 'Test Route (Model Town → Gulberg)',
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                  ElevatedButton.icon(
                    onPressed:
                        (busy ||
                            _isSimulatedTripActive ||
                            _mapboxToken.isEmpty)
                        ? null
                        : _startSimulatedTrip,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.pakistanGreen,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    icon: const Icon(Icons.play_arrow_rounded, size: 18),
                    label: Text(
                      _isStartingTrip ? 'Starting...' : 'Start Simulated Trip',
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: (_isSimulatedTripActive && !busy)
                        ? _simulateOffRoute
                        : null,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.warningColor,
                      side: BorderSide(
                        color: _isSimulatedTripActive
                            ? AppTheme.warningColor.withValues(alpha: 0.6)
                            : AppTheme.textSecondary.withValues(alpha: 0.25),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    icon: const Icon(Icons.wrong_location_rounded, size: 18),
                    label: const Text(
                      'Simulate Off-Route',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: _isSimulatedTripActive
                        ? _stopSimulatedTrip
                        : null,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.textPrimary,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    icon: const Icon(Icons.stop_rounded, size: 18),
                    label: const Text(
                      'Stop Simulated Trip',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: (busy || _mapboxToken.isEmpty)
                        ? null
                        : _toggleStackConnectivity,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _isStackConnected
                          ? AppTheme.textPrimary
                          : AppTheme.warningColor,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    icon: Icon(
                      _isStackConnected
                          ? Icons.signal_wifi_off_rounded
                          : Icons.wifi_rounded,
                      size: 18,
                    ),
                    label: Text(
                      _isStackConnected ? 'Simulate Offline' : 'Reconnect Stack',
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                  if (_hasDownloadedRegion)
                    OutlinedButton.icon(
                      onPressed: tripLocksPackageOps ? null : _deleteTestRegion,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppTheme.textPrimary,
                        side: BorderSide(
                          color: AppTheme.textSecondary.withValues(alpha: 0.4),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                      ),
                      icon: const Icon(Icons.delete_outline_rounded, size: 18),
                      label: const Text(
                        'Delete Map Region',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                  if (_hasRoutingRegion)
                    OutlinedButton.icon(
                      onPressed: tripLocksPackageOps
                          ? null
                          : _deleteRoutingRegion,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppTheme.textPrimary,
                        side: BorderSide(
                          color: AppTheme.textSecondary.withValues(alpha: 0.4),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                      ),
                      icon: const Icon(Icons.layers_clear_rounded, size: 18),
                      label: const Text(
                        'Delete Routing',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLiveGuidanceBanner() {
    final bool isOffRouteState = _progressStateLabel == 'OFF_ROUTE';
    final Color accentColor =
        isOffRouteState ? AppTheme.warningColor : AppTheme.pakistanGreen;
    final String remText =
        (_remainingMeters != null && _remainingSeconds != null)
        ? '${(_remainingMeters! / 1000).toStringAsFixed(2)} km • ${(_remainingSeconds! / 60).toStringAsFixed(1)} min left'
        : 'Waiting for progress...';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: accentColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
        border: Border.all(color: accentColor.withValues(alpha: 0.32)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isOffRouteState
                    ? Icons.alt_route_rounded
                    : Icons.navigation_rounded,
                size: 16,
                color: accentColor,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Route v$_routeVersion • ${_progressStateLabel.isEmpty ? 'READY' : _progressStateLabel}${_rerouteStateLabel.isEmpty ? '' : ' • $_rerouteStateLabel'}',
                  style: AppTheme.captionStyle.copyWith(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: accentColor,
                  ),
                ),
              ),
            ],
          ),
          if (_liveInstruction.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              _liveInstruction,
              style: AppTheme.bodyStyle.copyWith(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              remText,
              style: AppTheme.captionStyle.copyWith(fontSize: 11),
            ),
          ],
          if (_pocEventLog.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: _pocEventLog
                  .map(
                    (entry) => Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: AppTheme.textSecondary.withValues(alpha: 0.2),
                        ),
                      ),
                      child: Text(
                        entry,
                        style: AppTheme.captionStyle.copyWith(fontSize: 10.5),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRouteResultBanner() {
    final bool isOfflineRoute =
        _routeOriginLabel == 'OFFLINE' || _routeOriginLabel == 'ONBOARD';
    final Color originColor =
        isOfflineRoute ? AppTheme.pakistanGreen : const Color(0xFF0F766E);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: AppTheme.pakistanGreen.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
        border: Border.all(
          color: AppTheme.pakistanGreen.withValues(alpha: 0.28),
        ),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.route_rounded,
            size: 18,
            color: AppTheme.pakistanGreen,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Model Town → Gulberg (v$_routeVersion): $_routeDistanceLabel • ETA $_routeEtaLabel',
                  style: AppTheme.captionStyle.copyWith(
                    color: AppTheme.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Router Origin: $_routeOriginLabel${isOfflineRoute ? ' (On-Device Routing Graph)' : ' (Live API)'}',
                  style: AppTheme.captionStyle.copyWith(
                    fontSize: 11,
                    color: originColor,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProgressRow(String label, double value) {
    return Row(
      children: [
        SizedBox(
          width: 104,
          child: Text(
            '$label ${(value * 100).round()}%',
            style: AppTheme.captionStyle.copyWith(fontSize: 11),
          ),
        ),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: value,
              minHeight: 6,
              backgroundColor: AppTheme.textSecondary.withValues(alpha: 0.15),
              valueColor:
                  const AlwaysStoppedAnimation<Color>(AppTheme.pakistanGreen),
            ),
          ),
        ),
      ],
    );
  }
}
