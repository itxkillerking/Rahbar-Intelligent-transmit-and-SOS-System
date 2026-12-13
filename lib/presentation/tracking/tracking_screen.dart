import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mapbox_maps_flutter/mapbox_maps_flutter.dart';

import '../../application/emergency_controller.dart';
import '../../application/locale_controller.dart';
import '../../application/navigation_controller.dart';
import '../../application/offline_map_controller.dart';
import '../../application/telemetry_controller.dart';
import '../../core/theme/app_theme.dart';
import '../../domain/models/emergency_status.dart';
import '../../domain/models/location_fix.dart';
import '../../domain/models/offline_map_package.dart';
import '../../domain/models/place_label.dart';
import '../../domain/models/routing_models.dart';
import '../../domain/models/sync_models.dart';
import '../../domain/models/tracking_persistence_models.dart';
import '../../domain/services/offline_coverage_checker.dart';
import '../../domain/services/route_deviation_detector.dart';
import '../shared/components/premium_header.dart';
import '../shared/widgets/status_chip.dart';
import 'offline_maps_screen.dart';

const String _mapboxAccessToken = String.fromEnvironment('ACCESS_TOKEN');

/// Returns true for transient Cronet/network tile errors so 4G handoff hiccups
/// do not paint distracting error banners over already-rendered map tiles.
bool isTransientMapTileError(String message) {
  final lower = message.toLowerCase();
  return lower.contains('online connectivity is disabled') ||
      lower.contains('failed to load tile') ||
      lower.contains('croneturlrequest') ||
      lower.contains('cronet') ||
      lower.contains('net::err_') ||
      lower.contains("couldn't connect to server") ||
      lower.contains('unable to resolve host') ||
      lower.contains('failed to connect') ||
      lower.contains('connection reset') ||
      lower.contains('network is unreachable') ||
      lower.contains('timed out') ||
      lower.contains('timeout') ||
      lower.contains('socket');
}

class TrackingScreen extends ConsumerStatefulWidget {
  const TrackingScreen({super.key});

  @override
  ConsumerState<TrackingScreen> createState() => _TrackingScreenState();
}

class _TrackingScreenState extends ConsumerState<TrackingScreen>
    with WidgetsBindingObserver {
  static const Color _googleBlueCore = Color(0xFF4285F4);
  static const Color _googleBlueCasing = Color(0xFF174EA6);
  static const Color _googleBlueDot = Color(0xFF1A73E8);
  static const Color _googleRedPin = Color(0xFFEA4335);

  MapboxMap? _mapboxMap;
  PolylineAnnotationManager? _routeCasingManager;
  PolylineAnnotation? _routeCasingAnnotation;
  PolylineAnnotationManager? _routeLineManager;
  PolylineAnnotation? _routeLineAnnotation;
  CircleAnnotationManager? _puckHaloManager;
  CircleAnnotation? _puckHaloAnnotation;
  CircleAnnotationManager? _puckManager;
  CircleAnnotation? _puckAnnotation;
  PointAnnotationManager? _movingArrowManager;
  PointAnnotation? _movingArrowAnnotation;
  PointAnnotationManager? _movingBadgeManager;
  PointAnnotation? _movingBadgeAnnotation;
  CircleAnnotationManager? _destinationPinManager;
  CircleAnnotation? _destinationPinAnnotation;
  CircleAnnotationManager? _destinationInnerDotManager;
  CircleAnnotation? _destinationInnerDotAnnotation;
  String? _lastFittedRouteGeometryJson;
  LatLngPoint? _lastRenderedMarkerPoint;
  double _lastHeadingDegrees = 0.0;
  final Map<String, Uint8List> _markerPngCache = <String, Uint8List>{};
  StreamSubscription<MapContentGestureContext>? _panGestureSub;
  StreamSubscription<MapContentGestureContext>? _zoomGestureSub;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _searchCardKey = GlobalKey();
  bool _isUpdatingPuck = false;
  bool _pendingPuckSync = false;
  Future<void>? _markerPreloadFuture;
  bool _isUpdatingRouteOverlay = false;
  String? _mapErrorNotice;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _searchFocusNode.addListener(_scrollSearchCardIntoView);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(offlineMapControllerProvider.notifier).ensureInitialized();
      ref
          .read(telemetryControllerProvider.notifier)
          .refreshLocationReadiness(fetchSingleFix: true);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      ref
          .read(telemetryControllerProvider.notifier)
          .refreshLocationReadiness(fetchSingleFix: true);
    }
  }

  void _scrollSearchCardIntoView() {
    if (!_searchFocusNode.hasFocus || !mounted) return;
    Future<void>.delayed(const Duration(milliseconds: 220), () {
      if (!mounted || !_searchFocusNode.hasFocus) return;
      final ctx = _searchCardKey.currentContext;
      if (ctx != null && ctx.mounted) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.05,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _panGestureSub?.cancel();
    _zoomGestureSub?.cancel();
    _searchFocusNode.removeListener(_scrollSearchCardIntoView);
    _searchController.dispose();
    _searchFocusNode.dispose();
    _scrollController.dispose();
    _puckHaloAnnotation = null;
    _puckHaloManager = null;
    _puckAnnotation = null;
    _puckManager = null;
    _movingArrowAnnotation = null;
    _movingArrowManager = null;
    _movingBadgeAnnotation = null;
    _movingBadgeManager = null;
    _routeCasingAnnotation = null;
    _routeCasingManager = null;
    _routeLineAnnotation = null;
    _routeLineManager = null;
    _destinationPinAnnotation = null;
    _destinationPinManager = null;
    _destinationInnerDotAnnotation = null;
    _destinationInnerDotManager = null;
    _lastFittedRouteGeometryJson = null;
    _lastRenderedMarkerPoint = null;
    final map = _mapboxMap;
    if (map != null) {
      try {
        map.removeInteraction('tracking_pin_long_tap');
      } catch (_) {}
    }
    _mapboxMap = null;
    super.dispose();
  }

  Future<void> _onMapCreated(MapboxMap map) async {
    _mapboxMap = map;
    _panGestureSub?.cancel();
    _zoomGestureSub?.cancel();

    _panGestureSub = map.gestures.pan.gestureEvents.listen((_) {
      if (mounted) {
        ref
            .read(telemetryControllerProvider.notifier)
            .pauseCameraAutoFollow();
      }
    });
    _zoomGestureSub = map.gestures.zoom.gestureEvents.listen((_) {
      if (mounted) {
        ref
            .read(telemetryControllerProvider.notifier)
            .pauseCameraAutoFollow();
      }
    });
    try {
      map.removeInteraction('tracking_pin_long_tap');
    } catch (_) {}
    map.addInteraction(
      LongTapInteraction.onMap((MapContentGestureContext context) {
        if (!mounted) return;
        final lat = context.point.coordinates.lat.toDouble();
        final lng = context.point.coordinates.lng.toDouble();
        _searchFocusNode.unfocus();
        ref
            .read(telemetryControllerProvider.notifier)
            .selectDestinationByCoordinates(lat, lng)
            .then((selected) {
          if (mounted) {
            _searchController.text = selected.name;
          }
        });
      }),
      interactionID: 'tracking_pin_long_tap',
    );

    final telemetryState = ref.read(telemetryControllerProvider);
    final emergencyState = ref.read(emergencyControllerProvider);
    final isSosActive = emergencyState.activeEmergency != null &&
        emergencyState.activeEmergency!.status != EmergencyStatus.resolved;

    await _syncMapToState(
      telemetryState,
      isSosActive: isSosActive,
      forceCameraMove: true,
    );
  }

  void _handleMapLoadError(MapLoadingErrorEventData error) {
    if (isTransientMapTileError(error.message)) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _mapErrorNotice = error.message;
    });
  }

  Future<void> _ensureAnnotationManagers(MapboxMap map) async {
    if (_routeCasingManager == null) {
      _routeCasingManager =
          await map.annotations.createPolylineAnnotationManager();
      await _routeCasingManager!.setLineCap(LineCap.ROUND);
      await _routeCasingManager!.setLineJoin(LineJoin.ROUND);
    }
    if (_routeLineManager == null) {
      _routeLineManager =
          await map.annotations.createPolylineAnnotationManager();
      await _routeLineManager!.setLineCap(LineCap.ROUND);
      await _routeLineManager!.setLineJoin(LineJoin.ROUND);
    }
    _puckHaloManager ??= await map.annotations.createCircleAnnotationManager();
    _puckManager ??= await map.annotations.createCircleAnnotationManager();
    if (_movingArrowManager == null) {
      _movingArrowManager =
          await map.annotations.createPointAnnotationManager();
      await _movingArrowManager!.setIconAllowOverlap(true);
      await _movingArrowManager!
          .setIconRotationAlignment(IconRotationAlignment.MAP);
      await _movingArrowManager!.setIconAnchor(IconAnchor.CENTER);
    }
    if (_movingBadgeManager == null) {
      _movingBadgeManager =
          await map.annotations.createPointAnnotationManager();
      await _movingBadgeManager!.setIconAllowOverlap(true);
      await _movingBadgeManager!
          .setIconRotationAlignment(IconRotationAlignment.VIEWPORT);
      await _movingBadgeManager!.setIconAnchor(IconAnchor.CENTER);
    }
    _destinationPinManager ??=
        await map.annotations.createCircleAnnotationManager();
    _destinationInnerDotManager ??=
        await map.annotations.createCircleAnnotationManager();
    unawaited(_preloadMarkerIcons());
  }

  Future<void> _preloadMarkerIcons() {
    return _markerPreloadFuture ??= Future.wait<Uint8List>(<Future<Uint8List>>[
      _getOrRenderMarkerPng('nav_arrow'),
      _getOrRenderMarkerPng('heading_cone'),
      for (final mode in TravelMode.values)
        if (mode != TravelMode.autoArrow)
          _getOrRenderMarkerPng('badge_${mode.key}'),
    ]).then((_) {}, onError: (_) {});
  }

  Future<void> _syncMapToState(
    TelemetryState telemetryState, {
    required bool isSosActive,
    bool forceCameraMove = false,
  }) async {
    final map = _mapboxMap;
    if (map == null) return;

    await _ensureAnnotationManagers(map);

    final fix = telemetryState.displayFix;
    final route = telemetryState.activeRoute;
    RouteSnapTrimResult? snapTrim;
    if (fix != null && route != null && route.coordinates.isNotEmpty) {
      snapTrim = RouteDeviationDetector.projectAndTrimRoute(
        latitude: fix.latitude,
        longitude: fix.longitude,
        polyline: route.coordinates,
      );
    }

    if (fix != null) {
      final visualPoint = (snapTrim != null && snapTrim.shouldSnapMarker)
          ? snapTrim.snappedPoint
          : LatLngPoint(latitude: fix.latitude, longitude: fix.longitude);
      await _updateLivePuck(
        fix: fix,
        visualPoint: visualPoint,
        travelMode: telemetryState.travelMode,
        isTrackingActive: telemetryState.isTrackingActive,
        isSosActive: isSosActive,
        isWeakSignal: telemetryState.isWeakSignal,
      );
    }

    final didFitRoute = await _updateRouteAndDestinationOverlay(
      telemetryState,
      snapTrim: snapTrim,
      fitCameraIfChanged: true,
    );

    if (!didFitRoute &&
        (telemetryState.isAutoFollowingCamera || forceCameraMove)) {
      try {
        await map.setCamera(
          CameraOptions(
            center: Point(
              coordinates: Position(
                telemetryState.effectiveCameraLongitude,
                telemetryState.effectiveCameraLatitude,
              ),
            ),
            zoom: telemetryState.effectiveCameraZoom,
          ),
        );
      } catch (e) {
        debugPrint('Camera update skipped: $e');
      }
    }
  }

  Future<void> _updateLivePuck({
    required LocationFix fix,
    required LatLngPoint visualPoint,
    required TravelMode travelMode,
    required bool isTrackingActive,
    required bool isSosActive,
    required bool isWeakSignal,
  }) async {
    final map = _mapboxMap;
    if (map == null) return;
    if (_isUpdatingPuck) {
      _pendingPuckSync = true;
      return;
    }

    _isUpdatingPuck = true;
    await _preloadMarkerIcons();
    try {
      await _ensureAnnotationManagers(map);
      final point = Point(
        coordinates: Position(visualPoint.longitude, visualPoint.latitude),
      );
      final dotColor = isSosActive
          ? AppTheme.primaryColor.toARGB32()
          : _googleBlueDot.toARGB32();
      final haloColor = isSosActive
          ? AppTheme.primaryColor.withValues(alpha: 0.22).toARGB32()
          : _googleBlueCore.withValues(alpha: 0.20).toARGB32();
      final double haloRadius = isWeakSignal ? 26.0 : 20.0;

      if (_puckHaloAnnotation == null) {
        _puckHaloAnnotation = await _puckHaloManager!.create(
          CircleAnnotationOptions(
            geometry: point,
            circleRadius: haloRadius,
            circleColor: haloColor,
          ),
        );
      } else {
        _puckHaloAnnotation!
          ..geometry = point
          ..circleRadius = haloRadius
          ..circleColor = haloColor;
        await _puckHaloManager!.update(_puckHaloAnnotation!);
      }

      // Compute heading cleanly from hardware bearing or displacement vector.
      final hasHardwareHeading =
          fix.headingDegrees != null &&
          fix.headingDegrees!.isFinite &&
          fix.headingDegrees! >= 0;
      double effectiveHeading = _lastHeadingDegrees;
      double displacementMeters = 0.0;
      if (_lastRenderedMarkerPoint != null) {
        displacementMeters = RouteDeviationDetector.haversineMeters(
          _lastRenderedMarkerPoint!.latitude,
          _lastRenderedMarkerPoint!.longitude,
          visualPoint.latitude,
          visualPoint.longitude,
        );
      }
      if (hasHardwareHeading) {
        effectiveHeading = fix.headingDegrees! % 360.0;
      } else if (_lastRenderedMarkerPoint != null && displacementMeters >= 2.0) {
        effectiveHeading = _computeBearingDegrees(
          _lastRenderedMarkerPoint!,
          visualPoint,
        );
      }
      _lastHeadingDegrees = effectiveHeading;
      _lastRenderedMarkerPoint = visualPoint;

      final speedMps = fix.speedMetersPerSec;
      final bool isMoving = !isSosActive &&
          ((speedMps != null && speedMps >= 1.5) ||
              (speedMps == null &&
                  isTrackingActive &&
                  hasHardwareHeading &&
                  displacementMeters >= 2.0));
      final bool showCustomModeBadge =
          !isSosActive && travelMode != TravelMode.autoArrow;
      final bool showAutoArrow =
          !isSosActive && travelMode == TravelMode.autoArrow && isMoving;

      if (showCustomModeBadge || showAutoArrow) {
        if (_puckAnnotation != null && _puckManager != null) {
          await _puckManager!.delete(_puckAnnotation!);
          _puckAnnotation = null;
        }

        if (travelMode == TravelMode.autoArrow) {
          if (_movingBadgeAnnotation != null && _movingBadgeManager != null) {
            await _movingBadgeManager!.delete(_movingBadgeAnnotation!);
            _movingBadgeAnnotation = null;
          }
          final arrowBytes = await _getOrRenderMarkerPng('nav_arrow');
          if (_movingArrowAnnotation == null) {
            _movingArrowAnnotation = await _movingArrowManager!.create(
              PointAnnotationOptions(
                geometry: point,
                image: arrowBytes,
                iconRotate: effectiveHeading,
                iconSize: 0.72,
              ),
            );
          } else {
            _movingArrowAnnotation!
              ..geometry = point
              ..iconRotate = effectiveHeading
              ..image = arrowBytes;
            await _movingArrowManager!.update(_movingArrowAnnotation!);
          }
        } else {
          final coneBytes = await _getOrRenderMarkerPng('heading_cone');
          if (_movingArrowAnnotation == null) {
            _movingArrowAnnotation = await _movingArrowManager!.create(
              PointAnnotationOptions(
                geometry: point,
                image: coneBytes,
                iconRotate: effectiveHeading,
                iconSize: 0.78,
              ),
            );
          } else {
            _movingArrowAnnotation!
              ..geometry = point
              ..iconRotate = effectiveHeading
              ..image = coneBytes;
            await _movingArrowManager!.update(_movingArrowAnnotation!);
          }

          final badgeBytes =
              await _getOrRenderMarkerPng('badge_${travelMode.key}');
          if (_movingBadgeAnnotation == null) {
            _movingBadgeAnnotation = await _movingBadgeManager!.create(
              PointAnnotationOptions(
                geometry: point,
                image: badgeBytes,
                iconRotate: 0.0,
                iconSize: 0.65,
              ),
            );
          } else {
            _movingBadgeAnnotation!
              ..geometry = point
              ..image = badgeBytes;
            await _movingBadgeManager!.update(_movingBadgeAnnotation!);
          }
        }
      } else {
        if (_movingArrowAnnotation != null && _movingArrowManager != null) {
          await _movingArrowManager!.delete(_movingArrowAnnotation!);
          _movingArrowAnnotation = null;
        }
        if (_movingBadgeAnnotation != null && _movingBadgeManager != null) {
          await _movingBadgeManager!.delete(_movingBadgeAnnotation!);
          _movingBadgeAnnotation = null;
        }

        if (_puckAnnotation == null) {
          _puckAnnotation = await _puckManager!.create(
            CircleAnnotationOptions(
              geometry: point,
              circleRadius: 8.5,
              circleColor: dotColor,
              circleStrokeColor: Colors.white.toARGB32(),
              circleStrokeWidth: 3.0,
            ),
          );
        } else {
          _puckAnnotation!
            ..geometry = point
            ..circleColor = dotColor;
          await _puckManager!.update(_puckAnnotation!);
        }
      }
    } catch (e) {
      debugPrint('Failed updating GPS puck: $e');
    } finally {
      _isUpdatingPuck = false;
      if (_pendingPuckSync && mounted) {
        _pendingPuckSync = false;
        final latest = ref.read(telemetryControllerProvider);
        unawaited(
          _syncMapToState(
            latest,
            isSosActive: isSosActive,
          ),
        );
      }
    }
  }

  static double _computeBearingDegrees(LatLngPoint from, LatLngPoint to) {
    final lat1 = from.latitude * (math.pi / 180.0);
    final lat2 = to.latitude * (math.pi / 180.0);
    final dLon = (to.longitude - from.longitude) * (math.pi / 180.0);
    final y = math.sin(dLon) * math.cos(lat2);
    final x = math.cos(lat1) * math.sin(lat2) -
        math.sin(lat1) * math.cos(lat2) * math.cos(dLon);
    final deg = math.atan2(y, x) * (180.0 / math.pi);
    return (deg + 360.0) % 360.0;
  }

  Future<Uint8List> _getOrRenderMarkerPng(String key) async {
    final cached = _markerPngCache[key];
    if (cached != null) return cached;

    final Uint8List bytes;
    if (key == 'nav_arrow') {
      bytes = await _renderNavigationArrowPng();
    } else if (key == 'heading_cone') {
      bytes = await _renderHeadingConePng();
    } else {
      final mode = TravelMode.fromKey(key.replaceFirst('badge_', ''));
      bytes = await _renderModeBadgePng(_travelModeIcon(mode));
    }
    _markerPngCache[key] = bytes;
    return bytes;
  }

  Future<Uint8List> _renderNavigationArrowPng() async {
    const double size = 84.0;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);

    final path = Path()
      ..moveTo(size * 0.50, size * 0.10)
      ..lineTo(size * 0.84, size * 0.82)
      ..lineTo(size * 0.50, size * 0.66)
      ..lineTo(size * 0.16, size * 0.82)
      ..close();

    final borderPaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 8.0
      ..strokeJoin = StrokeJoin.round;
    final fillPaint = Paint()
      ..color = _googleBlueDot
      ..style = PaintingStyle.fill;

    canvas.drawPath(path, borderPaint);
    canvas.drawPath(path, fillPaint);

    final image = await recorder.endRecording().toImage(
      size.toInt(),
      size.toInt(),
    );
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  Future<Uint8List> _renderHeadingConePng() async {
    const double size = 96.0;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final center = Offset(size / 2, size / 2);

    final conePath = Path()
      ..moveTo(center.dx, center.dy - size * 0.44)
      ..lineTo(center.dx + size * 0.22, center.dy - size * 0.08)
      ..lineTo(center.dx - size * 0.22, center.dy - size * 0.08)
      ..close();

    final conePaint = Paint()
      ..color = _googleBlueCore.withValues(alpha: 0.72)
      ..style = PaintingStyle.fill;
    final strokePaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.0
      ..strokeJoin = StrokeJoin.round;

    canvas.drawPath(conePath, strokePaint);
    canvas.drawPath(conePath, conePaint);

    final image = await recorder.endRecording().toImage(
      size.toInt(),
      size.toInt(),
    );
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  Future<Uint8List> _renderModeBadgePng(IconData icon) async {
    const double size = 80.0;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final center = Offset(size / 2, size / 2);

    canvas.drawCircle(
      center,
      size * 0.42,
      Paint()..color = _googleBlueDot,
    );
    canvas.drawCircle(
      center,
      size * 0.42,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5.0,
    );

    final painter = TextPainter(textDirection: TextDirection.ltr)
      ..text = TextSpan(
        text: String.fromCharCode(icon.codePoint),
        style: TextStyle(
          fontSize: 38.0,
          fontFamily: icon.fontFamily,
          package: icon.fontPackage,
          color: Colors.white,
        ),
      )
      ..layout();
    painter.paint(
      canvas,
      Offset(center.dx - painter.width / 2, center.dy - painter.height / 2),
    );

    final image = await recorder.endRecording().toImage(
      size.toInt(),
      size.toInt(),
    );
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  Future<bool> _updateRouteAndDestinationOverlay(
    TelemetryState telemetryState, {
    RouteSnapTrimResult? snapTrim,
    bool fitCameraIfChanged = false,
  }) async {
    final map = _mapboxMap;
    if (map == null || _isUpdatingRouteOverlay) return false;

    _isUpdatingRouteOverlay = true;
    bool didFitCamera = false;
    try {
      await _ensureAnnotationManagers(map);

      final route = telemetryState.activeRoute;
      List<LatLngPoint> visualRoutePoints = const <LatLngPoint>[];
      if (route != null && route.coordinates.length >= 2) {
        if (snapTrim != null && snapTrim.isOnRouteForTrim) {
          visualRoutePoints = snapTrim.remainingPolyline;
        } else {
          visualRoutePoints = route.coordinates;
        }
      }

      if (route != null && visualRoutePoints.length >= 2) {
        final line = LineString(
          coordinates: visualRoutePoints
              .map((pt) => Position(pt.longitude, pt.latitude))
              .toList(),
        );
        final casingColor = telemetryState.isOffRoute
            ? const Color(0xFFB45309).toARGB32()
            : _googleBlueCasing.toARGB32();
        final coreColor = telemetryState.isOffRoute
            ? AppTheme.warningColor.toARGB32()
            : _googleBlueCore.toARGB32();

        if (_routeCasingAnnotation == null) {
          _routeCasingAnnotation = await _routeCasingManager!.create(
            PolylineAnnotationOptions(
              geometry: line,
              lineColor: casingColor,
              lineWidth: 9.0,
              lineOpacity: 0.95,
            ),
          );
        } else {
          _routeCasingAnnotation!
            ..geometry = line
            ..lineColor = casingColor;
          await _routeCasingManager!.update(_routeCasingAnnotation!);
        }

        if (_routeLineAnnotation == null) {
          _routeLineAnnotation = await _routeLineManager!.create(
            PolylineAnnotationOptions(
              geometry: line,
              lineColor: coreColor,
              lineWidth: 5.5,
              lineOpacity: 1.0,
            ),
          );
        } else {
          _routeLineAnnotation!
            ..geometry = line
            ..lineColor = coreColor;
          await _routeLineManager!.update(_routeLineAnnotation!);
        }

        if (fitCameraIfChanged &&
            _lastFittedRouteGeometryJson != route.geometryJson) {
          _lastFittedRouteGeometryJson = route.geometryJson;
          final fitPoints = <Point>[
            if (telemetryState.displayFix != null)
              Point(
                coordinates: Position(
                  telemetryState.displayFix!.longitude,
                  telemetryState.displayFix!.latitude,
                ),
              ),
            ...route.coordinates.map(
              (pt) => Point(coordinates: Position(pt.longitude, pt.latitude)),
            ),
          ];
          try {
            final fittedCamera = await map.cameraForCoordinatesPadding(
              fitPoints,
              CameraOptions(),
              MbxEdgeInsets(top: 64, left: 48, bottom: 52, right: 48),
              16.0,
              null,
            );
            await map.flyTo(
              fittedCamera,
              MapAnimationOptions(duration: 650),
            );
            didFitCamera = true;
          } catch (e) {
            debugPrint('Route camera fit skipped: $e');
          }
        }
      } else {
        _lastFittedRouteGeometryJson = null;
        if (_routeLineAnnotation != null && _routeLineManager != null) {
          await _routeLineManager!.delete(_routeLineAnnotation!);
          _routeLineAnnotation = null;
        }
        if (_routeCasingAnnotation != null && _routeCasingManager != null) {
          await _routeCasingManager!.delete(_routeCasingAnnotation!);
          _routeCasingAnnotation = null;
        }
      }

      final dest = telemetryState.selectedDestination;
      if (dest != null) {
        final pinPoint = Point(
          coordinates: Position(dest.longitude, dest.latitude),
        );
        if (_destinationPinAnnotation == null) {
          _destinationPinAnnotation = await _destinationPinManager!.create(
            CircleAnnotationOptions(
              geometry: pinPoint,
              circleRadius: 11.5,
              circleColor: _googleRedPin.toARGB32(),
              circleStrokeColor: Colors.white.toARGB32(),
              circleStrokeWidth: 3.0,
            ),
          );
        } else {
          _destinationPinAnnotation!.geometry = pinPoint;
          await _destinationPinManager!.update(_destinationPinAnnotation!);
        }

        if (_destinationInnerDotAnnotation == null) {
          _destinationInnerDotAnnotation =
              await _destinationInnerDotManager!.create(
            CircleAnnotationOptions(
              geometry: pinPoint,
              circleRadius: 3.8,
              circleColor: Colors.white.toARGB32(),
            ),
          );
        } else {
          _destinationInnerDotAnnotation!.geometry = pinPoint;
          await _destinationInnerDotManager!
              .update(_destinationInnerDotAnnotation!);
        }
      } else {
        if (_destinationInnerDotAnnotation != null &&
            _destinationInnerDotManager != null) {
          await _destinationInnerDotManager!
              .delete(_destinationInnerDotAnnotation!);
          _destinationInnerDotAnnotation = null;
        }
        if (_destinationPinAnnotation != null &&
            _destinationPinManager != null) {
          await _destinationPinManager!.delete(_destinationPinAnnotation!);
          _destinationPinAnnotation = null;
        }
      }
    } catch (e) {
      debugPrint('Failed updating route overlay: $e');
    } finally {
      _isUpdatingRouteOverlay = false;
    }
    return didFitCamera;
  }

  @override
  Widget build(BuildContext context) {
    final emergencyState = ref.watch(emergencyControllerProvider);
    final telemetryState = ref.watch(telemetryControllerProvider);
    final offlineMapState = ref.watch(offlineMapControllerProvider);
    final isUrdu = ref.watch(localeProvider);

    final isEmergencyActive = emergencyState.activeEmergency != null &&
        emergencyState.activeEmergency!.status != EmergencyStatus.resolved;

    ref.listen<TelemetryState>(telemetryControllerProvider, (prev, next) {
      final fixChanged = prev?.displayFix?.latitude != next.displayFix?.latitude ||
          prev?.displayFix?.longitude != next.displayFix?.longitude ||
          prev?.isWeakSignal != next.isWeakSignal;
      final reengagedFollow =
          !(prev?.isAutoFollowingCamera ?? true) && next.isAutoFollowingCamera;
      final routeChanged =
          prev?.activeRoute?.geometryJson != next.activeRoute?.geometryJson ||
          prev?.currentRouteVersion != next.currentRouteVersion ||
          prev?.isOffRoute != next.isOffRoute ||
          prev?.selectedDestination?.latitude !=
              next.selectedDestination?.latitude ||
          prev?.selectedDestination?.longitude !=
              next.selectedDestination?.longitude;

      final travelModeChanged = prev?.travelMode != next.travelMode;

      if (fixChanged || reengagedFollow || routeChanged || travelModeChanged) {
        unawaited(
          _syncMapToState(
            next,
            isSosActive: isEmergencyActive,
            forceCameraMove: reengagedFollow,
          ),
        );
      }

      if ((prev?.searchSuggestions.isEmpty ?? true) &&
          next.searchSuggestions.isNotEmpty &&
          _searchFocusNode.hasFocus) {
        _scrollSearchCardIntoView();
      }
    });

    ref.listen<int>(appShellIndexProvider, (prev, next) {
      if (next == 1 && prev != 1) {
        final currentTelemetry = ref.read(telemetryControllerProvider);
        unawaited(
          _syncMapToState(
            currentTelemetry,
            isSosActive: isEmergencyActive,
            forceCameraMove: currentTelemetry.isAutoFollowingCamera,
          ),
        );
        unawaited(
          ref
              .read(telemetryControllerProvider.notifier)
              .refreshLocationReadiness(fetchSingleFix: true),
        );
        unawaited(
          ref
              .read(telemetryControllerProvider.notifier)
              .refreshPersistenceSummary(),
        );
      }
    });

    final String networkValue;
    final String networkSubtitle;
    final Color networkColor;
    switch (telemetryState.networkStatus) {
      case NetworkStatus.offline:
        networkValue = AppStrings.get(isUrdu, 'offline_saved_short');
        if (telemetryState.isTrackingActive) {
          networkSubtitle =
              AppStrings.get(isUrdu, 'tracking_active_offline_saved');
        } else if (telemetryState.isTrackingPaused) {
          networkSubtitle = AppStrings.get(isUrdu, 'tracking_paused_offline');
        } else {
          networkSubtitle = AppStrings.get(isUrdu, 'offline_standby_subtitle');
        }
        networkColor = AppTheme.warningColor;
        break;
      case NetworkStatus.reconnecting:
        networkValue = 'Reconnecting...';
        networkSubtitle = 'Checking network connection';
        networkColor = AppTheme.warningColor;
        break;
      case NetworkStatus.syncing:
        networkValue = AppStrings.get(isUrdu, 'syncing_status_short');
        networkSubtitle =
            AppStrings.get(isUrdu, 'tracking_active_online_syncing');
        networkColor = AppTheme.pakistanGreen;
        break;
      case NetworkStatus.online:
        networkValue = AppStrings.get(isUrdu, 'online_local');
        if (telemetryState.isTrackingActive) {
          networkSubtitle =
              AppStrings.get(isUrdu, 'tracking_active_online_local');
        } else if (telemetryState.isTrackingPaused) {
          networkSubtitle = AppStrings.get(isUrdu, 'tracking_paused_online');
        } else {
          networkSubtitle = AppStrings.get(isUrdu, 'online_standby_subtitle');
        }
        networkColor = AppTheme.safeColor;
        break;
    }

    final latestFix = telemetryState.latestFix;
    final accurateFix = telemetryState.lastAccurateFix;
    final lastUpdateTime = latestFix != null
        ? _formatTime(telemetryState.lastUpdate)
        : AppStrings.get(isUrdu, 'unavailable');
    final coordsDisplay = latestFix != null
        ? telemetryState.currentLocation
        : AppStrings.get(isUrdu, 'waiting_for_gps');
    final resolvedPlace = telemetryState.currentPlaceLabel;
    final hasResolvedPlace = resolvedPlace != null && resolvedPlace.isResolved;
    final locationPrimaryValue =
        hasResolvedPlace ? resolvedPlace.displayLabel! : coordsDisplay;
    final String locationSubtitle;
    if (latestFix == null) {
      locationSubtitle = 'Last update: $lastUpdateTime';
    } else if (hasResolvedPlace) {
      final sourceBadge = _labelSourceBadge(resolvedPlace.source, isUrdu);
      final areaHint = telemetryState.offlineAreaContext != null
          ? ' • ${AppStrings.get(isUrdu, 'offline_area_context_prefix')}: ${telemetryState.offlineAreaContext}'
          : '';
      locationSubtitle =
          '$coordsDisplay • $lastUpdateTime (${latestFix.provider}) • $sourceBadge$areaHint';
    } else if (telemetryState.offlineAreaContext != null) {
      locationSubtitle =
          '${AppStrings.get(isUrdu, 'place_name_unavailable')} • $lastUpdateTime (${latestFix.provider}) • ${AppStrings.get(isUrdu, 'offline_area_context_prefix')}: ${telemetryState.offlineAreaContext}';
    } else {
      locationSubtitle = 'Last update: $lastUpdateTime (${latestFix.provider})';
    }

    final speedValue = latestFix?.speedKmh != null
        ? '${latestFix!.speedKmh!.toStringAsFixed(1)} km/h'
        : '--';
    final altitudeValue = latestFix?.altitudeMeters != null
        ? '${latestFix!.altitudeMeters!.toStringAsFixed(0)} m'
        : '--';
    final accuracyValue = latestFix?.accuracyMeters != null
        ? '${latestFix!.accuracyMeters!.toStringAsFixed(0)} m'
        : '--';
    final distanceMeters = telemetryState.sessionDistanceMeters;
    final distanceValue = distanceMeters >= 1000
        ? '${(distanceMeters / 1000).toStringAsFixed(2)} km'
        : '${distanceMeters.toStringAsFixed(0)} m';

    final String headerChipLabel;
    final StatusChipType headerChipType;
    if (isEmergencyActive) {
      headerChipLabel = AppStrings.get(isUrdu, 'status_active');
      headerChipType = StatusChipType.danger;
    } else if (telemetryState.isTrackingActive) {
      headerChipLabel = AppStrings.get(isUrdu, 'status_active');
      headerChipType = StatusChipType.safe;
    } else if (telemetryState.isTrackingPaused) {
      headerChipLabel = AppStrings.get(isUrdu, 'status_paused');
      headerChipType = StatusChipType.warning;
    } else {
      headerChipLabel = AppStrings.get(isUrdu, 'status_idle');
      headerChipType = StatusChipType.neutral;
    }

    final viewInsetsBottom = MediaQuery.viewInsetsOf(context).bottom;
    final bottomPadding = viewInsetsBottom > 0
        ? viewInsetsBottom + 24.0
        : MediaQuery.viewPaddingOf(context).bottom + 124.0;

    return Scaffold(
      backgroundColor: AppTheme.backgroundColor,
      body: SingleChildScrollView(
        controller: _scrollController,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        physics: const BouncingScrollPhysics(),
        padding: EdgeInsets.only(bottom: bottomPadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PremiumHeader(
              title: AppStrings.get(isUrdu, 'live_tracking'),
              subtitle: 'Real-time GPS telemetry and offline maps',
              showProfileMenu: true,
              trailing: StatusChip(
                label: headerChipLabel,
                type: headerChipType,
                isAnimated: isEmergencyActive || telemetryState.isTrackingActive,
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppTheme.spacingMedium,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: AppTheme.spacingLarge),
                  _buildLiveMapCard(
                    context: context,
                    telemetryState: telemetryState,
                    isEmergencyActive: isEmergencyActive,
                    isUrdu: isUrdu,
                  ),
                  const SizedBox(height: AppTheme.spacingMedium),
                  _buildDestinationSearchCard(
                    context: context,
                    telemetryState: telemetryState,
                    isUrdu: isUrdu,
                  ),
                  const SizedBox(height: AppTheme.spacingMedium),
                  _buildTrackingControlsCard(
                    telemetryState: telemetryState,
                    offlineMapState: offlineMapState,
                    accurateFix: accurateFix,
                    isUrdu: isUrdu,
                  ),
                  const SizedBox(height: AppTheme.spacingMedium),
                  _buildOfflineMapsCard(context, offlineMapState, isUrdu),
                  const SizedBox(height: AppTheme.spacingMedium),
                  _buildLocalTripHistoryCard(context, telemetryState, isUrdu),
                  const SizedBox(height: AppTheme.spacingLarge),
                  Text(
                    AppStrings.get(isUrdu, 'live_telemetry'),
                    style: AppTheme.titleStyle,
                  ),
                  const SizedBox(height: AppTheme.spacingMedium),
                  _buildTelemetryCard(
                    icon: Icons.location_on_rounded,
                    title: 'Current Location',
                    value: locationPrimaryValue,
                    subtitle: locationSubtitle,
                    iconColor: AppTheme.accentBlue,
                  ),
                  const SizedBox(height: AppTheme.spacingMedium),
                  Row(
                    children: [
                      Expanded(
                        child: _buildTelemetryCard(
                          icon: Icons.route_rounded,
                          title: AppStrings.get(isUrdu, 'session_distance'),
                          value: distanceValue,
                          subtitle:
                              '${AppStrings.get(isUrdu, 'fixes_recorded')}: ${telemetryState.fixesRecordedCount}',
                          iconColor: AppTheme.pakistanGreen,
                        ),
                      ),
                      const SizedBox(width: AppTheme.spacingMedium),
                      Expanded(
                        child: _buildTelemetryCard(
                          icon: Icons.gps_fixed_rounded,
                          title: AppStrings.get(isUrdu, 'tracking_state'),
                          value: _sessionStatusLabel(telemetryState, isUrdu),
                          subtitle: _precisionSubtitle(telemetryState, isUrdu),
                          iconColor: telemetryState.isTrackingActive
                              ? AppTheme.pakistanGreen
                              : AppTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppTheme.spacingMedium),
                  _buildTelemetryCard(
                    icon: Icons.security_rounded,
                    title: 'Network Status',
                    value: networkValue,
                    subtitle: networkSubtitle,
                    valueColor: networkColor,
                    iconColor: networkColor,
                  ),
                  const SizedBox(height: AppTheme.spacingXLarge),
                  const Text('Telemetry', style: AppTheme.titleStyle),
                  const SizedBox(height: AppTheme.spacingMedium),
                  Row(
                    children: [
                      Expanded(
                        child: _buildTelemetryCard(
                          icon: Icons.speed_rounded,
                          title: 'Speed',
                          value: speedValue,
                          subtitle: latestFix?.speedKmh != null
                              ? 'Live'
                              : AppStrings.get(isUrdu, 'unavailable'),
                          iconColor: AppTheme.accentBlue,
                          singleLineHeader: true,
                        ),
                      ),
                      const SizedBox(width: AppTheme.spacingMedium),
                      Expanded(
                        child: _buildTelemetryCard(
                          icon: Icons.terrain_rounded,
                          title: 'Altitude',
                          value: altitudeValue,
                          subtitle: latestFix?.altitudeMeters != null
                              ? 'Live'
                              : AppStrings.get(isUrdu, 'unavailable'),
                          iconColor: AppTheme.accentBlue,
                          singleLineHeader: true,
                        ),
                      ),
                      const SizedBox(width: AppTheme.spacingMedium),
                      Expanded(
                        child: _buildTelemetryCard(
                          icon: Icons.satellite_alt_rounded,
                          title: 'GPS',
                          value: accuracyValue,
                          subtitle: latestFix?.accuracyMeters == null
                              ? AppStrings.get(isUrdu, 'unavailable')
                              : (telemetryState.isWeakSignal
                                  ? AppStrings.get(isUrdu, 'weak_signal_badge')
                                  : 'Accuracy'),
                          valueColor: telemetryState.isWeakSignal
                              ? AppTheme.warningColor
                              : AppTheme.textPrimary,
                          iconColor: telemetryState.isWeakSignal
                              ? AppTheme.warningColor
                              : (latestFix != null
                                  ? AppTheme.safeColor
                                  : AppTheme.textSecondary),
                          singleLineHeader: true,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLiveMapCard({
    required BuildContext context,
    required TelemetryState telemetryState,
    required bool isEmergencyActive,
    required bool isUrdu,
  }) {
    final screenHeight = MediaQuery.sizeOf(context).height;
    final mapHeight = (screenHeight * 0.36).clamp(260.0, 320.0);

    return LayoutBuilder(
      builder: (context, constraints) {
        return Container(
          height: mapHeight,
          width: constraints.maxWidth,
          decoration: BoxDecoration(
            color: AppTheme.surfaceColor,
            borderRadius: BorderRadius.circular(AppTheme.cornerRadiusLg),
            boxShadow: AppTheme.premiumShadow,
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppTheme.cornerRadiusLg),
            child: Stack(
              children: [
                if (_mapboxAccessToken.isNotEmpty)
                  MapWidget(
                    key: const ValueKey('tracking_live_mapbox_map'),
                    styleUri: MapboxStyles.STANDARD,
                    viewport: CameraViewportState(
                      center: Point(
                        coordinates: Position(
                          telemetryState.effectiveCameraLongitude,
                          telemetryState.effectiveCameraLatitude,
                        ),
                      ),
                      zoom: telemetryState.effectiveCameraZoom,
                    ),
                    gestureRecognizers:
                        <Factory<OneSequenceGestureRecognizer>>{
                      Factory<OneSequenceGestureRecognizer>(
                        () => EagerGestureRecognizer(),
                      ),
                    },
                    onMapCreated: _onMapCreated,
                    onMapLoadErrorListener: _handleMapLoadError,
                  )
                else
                  _buildMissingTokenFallback(isUrdu),
                Positioned(
                  top: 44,
                  left: 12,
                  right: 64,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.surfaceColor.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(
                          AppTheme.cornerRadiusPill,
                        ),
                        boxShadow: AppTheme.premiumShadow,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            telemetryState.usesPakistanFallback
                                ? Icons.public_rounded
                                : Icons.my_location_rounded,
                            size: 14,
                            color: isEmergencyActive
                                ? AppTheme.primaryColor
                                : AppTheme.pakistanGreen,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              telemetryState.usesPakistanFallback
                                  ? AppStrings.get(
                                      isUrdu,
                                      'pakistan_overview_hint',
                                    )
                                  : (telemetryState.isAutoFollowingCamera
                                      ? AppStrings.get(
                                          isUrdu,
                                          'following_live_gps',
                                        )
                                      : telemetryState.currentLocation),
                              style: AppTheme.captionStyle.copyWith(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: AppTheme.textPrimary,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (_mapboxAccessToken.isNotEmpty)
                  Positioned(
                    right: 12,
                    bottom: 12,
                    child: Material(
                      color: AppTheme.surfaceColor,
                      shape: const CircleBorder(),
                      elevation: 3,
                      child: IconButton(
                        tooltip: AppStrings.get(isUrdu, 'recenter'),
                        icon: Icon(
                          telemetryState.isAutoFollowingCamera
                              ? Icons.gps_fixed_rounded
                              : Icons.my_location_rounded,
                          color: telemetryState.isAutoFollowingCamera
                              ? AppTheme.pakistanGreen
                              : AppTheme.accentBlue,
                        ),
                        onPressed: () async {
                          final notifier =
                              ref.read(telemetryControllerProvider.notifier);
                          notifier.recenterCamera();
                          await _syncMapToState(
                            ref.read(telemetryControllerProvider),
                            isSosActive: isEmergencyActive,
                            forceCameraMove: true,
                          );
                        },
                      ),
                    ),
                  ),
                if (_mapErrorNotice != null)
                  Positioned(
                    left: 12,
                    bottom: 12,
                    right: 68,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.warningColor.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(
                          AppTheme.cornerRadiusSm,
                        ),
                      ),
                      child: Text(
                        _mapErrorNotice!,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildMissingTokenFallback(bool isUrdu) {
    return Container(
      color: AppTheme.surfaceColor,
      padding: const EdgeInsets.all(AppTheme.spacingLarge),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.map_outlined,
              size: 40,
              color: AppTheme.pakistanGreen,
            ),
            const SizedBox(height: AppTheme.spacingSmall),
            Text(
              AppStrings.get(isUrdu, 'mapbox_token_missing'),
              style: AppTheme.captionStyle.copyWith(
                fontWeight: FontWeight.w600,
                color: AppTheme.textPrimary,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTrackingControlsCard({
    required TelemetryState telemetryState,
    required OfflineMapState offlineMapState,
    required LocationFix? accurateFix,
    required bool isUrdu,
  }) {
    final notifier = ref.read(telemetryControllerProvider.notifier);
    final status = telemetryState.trackingStatus;
    final originPoint = telemetryState.displayFix != null
        ? LatLngPoint(
            latitude: telemetryState.displayFix!.latitude,
            longitude: telemetryState.displayFix!.longitude,
          )
        : null;
    final destPoint = telemetryState.selectedDestination != null
        ? LatLngPoint(
            latitude: telemetryState.selectedDestination!.latitude,
            longitude: telemetryState.selectedDestination!.longitude,
          )
        : null;
    final offlineCoverage = checkOfflineCoverage(
      originPoint,
      destPoint,
      offlineMapState.packages,
    );
    final showOfflineCoverageWarning = !offlineMapState.isLoading &&
        !offlineMapState.isDownloading &&
        !offlineCoverage.isCovered;

    final Color bannerColor;
    final IconData bannerIcon;
    final String statusText;
    Widget? readinessAction;

    switch (status) {
      case TrackingSessionStatus.permissionRequired:
        bannerColor = AppTheme.warningColor;
        bannerIcon = Icons.location_off_rounded;
        statusText = AppStrings.get(isUrdu, 'tracking_allow_location');
        final isPermanent = telemetryState.readiness.permissionState ==
            LocationPermissionState.permanentlyDenied;
        readinessAction = OutlinedButton.icon(
          onPressed: () {
            if (isPermanent) {
              notifier.openPermissionSettings();
            } else {
              notifier.requestLocationPermission();
            }
          },
          icon: Icon(
            isPermanent ? Icons.settings_rounded : Icons.location_on_rounded,
            size: 16,
          ),
          label: Text(
            AppStrings.get(
              isUrdu,
              isPermanent ? 'open_settings' : 'allow_location',
            ),
          ),
        );
        break;
      case TrackingSessionStatus.approximateOnly:
        bannerColor = AppTheme.warningColor;
        bannerIcon = Icons.gps_not_fixed_rounded;
        statusText = AppStrings.get(isUrdu, 'tracking_approximate_only');
        readinessAction = OutlinedButton.icon(
          onPressed: notifier.openPermissionSettings,
          icon: const Icon(Icons.settings_rounded, size: 16),
          label: Text(AppStrings.get(isUrdu, 'open_settings')),
        );
        break;
      case TrackingSessionStatus.locationDisabled:
        bannerColor = AppTheme.warningColor;
        bannerIcon = Icons.location_disabled_rounded;
        statusText = AppStrings.get(isUrdu, 'tracking_location_disabled');
        readinessAction = OutlinedButton.icon(
          onPressed: notifier.openDeviceLocationSettings,
          icon: const Icon(Icons.settings_rounded, size: 16),
          label: Text(AppStrings.get(isUrdu, 'turn_on_gps')),
        );
        break;
      case TrackingSessionStatus.active:
        bannerColor = AppTheme.pakistanGreen;
        bannerIcon = Icons.radar_rounded;
        statusText = telemetryState.networkStatus == NetworkStatus.offline
            ? AppStrings.get(isUrdu, 'tracking_active_offline_saved')
            : AppStrings.get(isUrdu, 'tracking_active_online_local');
        break;
      case TrackingSessionStatus.paused:
        bannerColor = AppTheme.warningColor;
        bannerIcon = Icons.pause_circle_filled_rounded;
        statusText = AppStrings.get(isUrdu, 'tracking_paused_notice');
        break;
      case TrackingSessionStatus.error:
      case TrackingSessionStatus.idle:
        bannerColor = AppTheme.textSecondary;
        bannerIcon = Icons.play_circle_outline_rounded;
        statusText = AppStrings.get(isUrdu, 'tracking_idle_notice');
        break;
    }

    final accurateTimeStr = accurateFix != null
        ? _formatTime(accurateFix.timestamp)
        : AppStrings.get(isUrdu, 'unavailable');

    return Container(
      padding: const EdgeInsets.all(AppTheme.spacingMedium),
      decoration: BoxDecoration(
        color: AppTheme.surfaceColor,
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
        boxShadow: AppTheme.premiumShadow,
        border: Border.all(color: bannerColor.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: bannerColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
                ),
                child: Icon(bannerIcon, color: bannerColor, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  statusText,
                  style: AppTheme.captionStyle.copyWith(
                    color: AppTheme.textPrimary,
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
          if (telemetryState.isTrackingActive &&
              telemetryState.isWeakSignal) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: AppTheme.warningColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.warning_amber_rounded,
                    color: AppTheme.warningColor,
                    size: 16,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${AppStrings.get(isUrdu, 'tracking_weak_gps')} $accurateTimeStr.',
                      style: AppTheme.captionStyle.copyWith(
                        color: AppTheme.textPrimary,
                        fontWeight: FontWeight.w500,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (readinessAction != null) ...[
            const SizedBox(height: 10),
            Align(alignment: Alignment.centerLeft, child: readinessAction),
          ],
          if (telemetryState.isGpsSignalLost && telemetryState.isTrackingActive) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: AppTheme.warningColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.gps_off_rounded,
                    size: 16,
                    color: AppTheme.warningColor,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      AppStrings.get(isUrdu, 'gps_signal_lost_banner'),
                      style: AppTheme.captionStyle.copyWith(
                        color: AppTheme.textPrimary,
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (telemetryState.isOffRoute && telemetryState.isTrackingActive) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: AppTheme.warningColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.alt_route_rounded,
                    size: 16,
                    color: AppTheme.warningColor,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      AppStrings.get(isUrdu, 'off_route_local_tracking'),
                      style: AppTheme.captionStyle.copyWith(
                        color: AppTheme.textPrimary,
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (showOfflineCoverageWarning) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: AppTheme.warningColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
                border: Border.all(
                  color: AppTheme.warningColor.withValues(alpha: 0.35),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.warning_amber_rounded,
                    size: 16,
                    color: AppTheme.warningColor,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      AppStrings.get(
                        isUrdu,
                        offlineCoverage.status ==
                                OfflineCoverageAssessment.packageMissing
                            ? 'offline_nav_not_ready_area'
                            : 'offline_route_outside_coverage',
                      ),
                      style: AppTheme.captionStyle.copyWith(
                        color: AppTheme.textPrimary,
                        fontWeight: FontWeight.w600,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                  TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: AppTheme.pakistanGreen,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      minimumSize: ui.Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const OfflineMapsScreen(),
                        ),
                      );
                    },
                    child: Text(
                      AppStrings.get(isUrdu, 'offline_maps'),
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (telemetryState.isNearDestination &&
              telemetryState.selectedDestination != null &&
              (telemetryState.isTrackingActive ||
                  telemetryState.isTrackingPaused)) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: AppTheme.pakistanGreen.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
                border: Border.all(
                  color: AppTheme.pakistanGreen.withValues(alpha: 0.35),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.flag_rounded,
                    size: 18,
                    color: AppTheme.pakistanGreen,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      AppStrings.get(isUrdu, 'arrival_prompt'),
                      style: AppTheme.captionStyle.copyWith(
                        color: AppTheme.textPrimary,
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          if (telemetryState.isTrackingActive) ...[
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: notifier.pauseTracking,
                    icon: const Icon(Icons.pause_rounded, size: 18),
                    label: Text(AppStrings.get(isUrdu, 'pause')),
                  ),
                ),
                const SizedBox(width: AppTheme.spacingSmall),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: notifier.stopTracking,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.textPrimary,
                      foregroundColor: Colors.white,
                    ),
                    icon: const Icon(Icons.stop_rounded, size: 18),
                    label: Text(AppStrings.get(isUrdu, 'stop')),
                  ),
                ),
              ],
            ),
            if (telemetryState.selectedDestination != null) ...[
              const SizedBox(height: 8),
              ElevatedButton.icon(
                onPressed: notifier.completeTrip,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.pakistanGreen,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 11),
                ),
                icon: const Icon(Icons.check_circle_rounded, size: 18),
                label: Text(AppStrings.get(isUrdu, 'complete_trip')),
              ),
            ],
          ] else if (telemetryState.isTrackingPaused) ...[
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: notifier.resumeTracking,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.pakistanGreen,
                      foregroundColor: Colors.white,
                    ),
                    icon: const Icon(Icons.play_arrow_rounded, size: 18),
                    label: Text(AppStrings.get(isUrdu, 'resume')),
                  ),
                ),
                const SizedBox(width: AppTheme.spacingSmall),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: notifier.stopTracking,
                    icon: const Icon(Icons.stop_rounded, size: 18),
                    label: Text(AppStrings.get(isUrdu, 'stop')),
                  ),
                ),
              ],
            ),
            if (telemetryState.selectedDestination != null) ...[
              const SizedBox(height: 8),
              ElevatedButton.icon(
                onPressed: notifier.completeTrip,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.pakistanGreen,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 11),
                ),
                icon: const Icon(Icons.check_circle_rounded, size: 18),
                label: Text(AppStrings.get(isUrdu, 'complete_trip')),
              ),
            ],
          ] else
            ElevatedButton.icon(
              onPressed: notifier.startTracking,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.pakistanGreen,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
              icon: const Icon(Icons.play_arrow_rounded, size: 20),
              label: Text(AppStrings.get(isUrdu, 'start_trip')),
            ),
          const SizedBox(height: 12),
          _buildTravelModeSelectorRow(telemetryState, isUrdu),
        ],
      ),
    );
  }

  IconData _travelModeIcon(TravelMode mode) {
    return switch (mode) {
      TravelMode.autoArrow => Icons.navigation_rounded,
      TravelMode.train => Icons.train_rounded,
      TravelMode.bus => Icons.directions_bus_rounded,
      TravelMode.bike => Icons.two_wheeler_rounded,
      TravelMode.car => Icons.directions_car_rounded,
    };
  }

  String _travelModeLabel(TravelMode mode, bool isUrdu) {
    return switch (mode) {
      TravelMode.autoArrow => AppStrings.get(isUrdu, 'mode_auto_arrow'),
      TravelMode.train => AppStrings.get(isUrdu, 'mode_train'),
      TravelMode.bus => AppStrings.get(isUrdu, 'mode_bus'),
      TravelMode.bike => AppStrings.get(isUrdu, 'mode_bike'),
      TravelMode.car => AppStrings.get(isUrdu, 'mode_car'),
    };
  }

  Widget _buildTravelModeSelectorRow(TelemetryState telemetryState, bool isUrdu) {
    final notifier = ref.read(telemetryControllerProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          AppStrings.get(isUrdu, 'travel_mode'),
          style: AppTheme.captionStyle.copyWith(
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: TravelMode.values.map((mode) {
              final selected = telemetryState.travelMode == mode;
              return Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  labelPadding: const EdgeInsets.symmetric(horizontal: 6),
                  avatar: Icon(
                    _travelModeIcon(mode),
                    size: 15,
                    color: selected ? Colors.white : AppTheme.pakistanGreen,
                  ),
                  label: Text(
                    _travelModeLabel(mode, isUrdu),
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: selected ? Colors.white : AppTheme.textPrimary,
                    ),
                  ),
                  selected: selected,
                  selectedColor: AppTheme.pakistanGreen,
                  backgroundColor: AppTheme.backgroundColor,
                  side: BorderSide(
                    color: selected
                        ? AppTheme.pakistanGreen
                        : AppTheme.pakistanGreen.withValues(alpha: 0.25),
                  ),
                  onSelected: (_) => unawaited(notifier.setTravelMode(mode)),
                ),
              );
            }).toList(),
          ),
        ),
      ],
    );
  }

  Widget _buildDestinationSearchCard({
    required BuildContext context,
    required TelemetryState telemetryState,
    required bool isUrdu,
  }) {
    final notifier = ref.read(telemetryControllerProvider.notifier);
    final selected = telemetryState.selectedDestination;
    final suggestions = telemetryState.searchSuggestions;
    final route = telemetryState.activeRoute;
    final remainingDist =
        telemetryState.remainingRouteDistanceMeters ?? route?.distanceMeters;
    final remainingSec =
        telemetryState.remainingRouteDurationSeconds ?? route?.durationSeconds;

    String? routeSummaryText;
    if (telemetryState.isCalculatingRoute) {
      routeSummaryText = AppStrings.get(isUrdu, 'calculating_route');
    } else if (route != null && remainingDist != null && remainingSec != null) {
      final distText = remainingDist >= 1000
          ? '${(remainingDist / 1000).toStringAsFixed(1)} km'
          : '${remainingDist.round()} m';
      final etaMin = (remainingSec / 60).ceil().clamp(1, 999);
      final verSuffix = telemetryState.currentRouteVersion > 0
          ? ' • v${telemetryState.currentRouteVersion}'
          : '';
      routeSummaryText =
          '$distText • $etaMin min (${AppStrings.get(isUrdu, 'route_eta')})$verSuffix';
    } else if (telemetryState.routeNoticeKey != null) {
      routeSummaryText = AppStrings.get(isUrdu, telemetryState.routeNoticeKey!);
    }

    return Container(
      key: _searchCardKey,
      padding: const EdgeInsets.all(AppTheme.spacingMedium),
      decoration: BoxDecoration(
        color: AppTheme.surfaceColor,
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
        boxShadow: AppTheme.premiumShadow,
        border: Border.all(
          color: AppTheme.pakistanGreen.withValues(alpha: 0.2),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _searchController,
            focusNode: _searchFocusNode,
            textInputAction: TextInputAction.search,
            onChanged: notifier.searchDestinations,
            decoration: InputDecoration(
              hintText: AppStrings.get(isUrdu, 'search_destination_hint'),
              hintStyle: AppTheme.captionStyle.copyWith(fontSize: 12.5),
              prefixIcon: const Icon(
                Icons.search_rounded,
                color: AppTheme.pakistanGreen,
                size: 20,
              ),
              suffixIcon: (telemetryState.isSearchingDestination ||
                      telemetryState.isCalculatingRoute)
                  ? const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : ((_searchController.text.isNotEmpty || selected != null)
                      ? IconButton(
                          tooltip: AppStrings.get(isUrdu, 'clear_destination'),
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: () {
                            _searchController.clear();
                            notifier.clearSearchSuggestions();
                            if (selected != null) {
                              unawaited(notifier.setOrChangeDestination(null));
                            }
                          },
                        )
                      : null),
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
              ),
            ),
          ),
          if (suggestions.isEmpty) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                const Icon(
                  Icons.touch_app_outlined,
                  size: 13,
                  color: AppTheme.textSecondary,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    AppStrings.get(isUrdu, 'search_or_long_press_hint'),
                    style: AppTheme.captionStyle.copyWith(fontSize: 11),
                  ),
                ),
              ],
            ),
          ],
          if (suggestions.isNotEmpty) ...[
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 200),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: suggestions.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final item = suggestions[index];
                  return InkWell(
                    onTap: () {
                      _searchFocusNode.unfocus();
                      _searchController.text = item.name;
                      unawaited(notifier.selectDestinationSuggestion(item));
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 8,
                        horizontal: 4,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            item.isOfflineResult
                                ? Icons.place_outlined
                                : Icons.place_rounded,
                            size: 18,
                            color: item.isOfflineResult
                                ? AppTheme.textSecondary
                                : AppTheme.pakistanGreen,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.name,
                                  style: AppTheme.bodyStyle.copyWith(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 13,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                if (item.displaySubtitle.isNotEmpty)
                                  Text(
                                    item.displaySubtitle,
                                    style: AppTheme.captionStyle.copyWith(
                                      fontSize: 11,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                              ],
                            ),
                          ),
                          if (item.isOfflineResult) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: AppTheme.textSecondary
                                    .withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                AppStrings.get(isUrdu, 'offline_search_result'),
                                style: AppTheme.captionStyle.copyWith(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ] else if (selected != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.backgroundColor,
                borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
                border: Border.all(
                  color: AppTheme.pakistanGreen.withValues(alpha: 0.25),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.flag_rounded,
                    size: 18,
                    color: AppTheme.pakistanGreen,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          selected.displayLabel,
                          style: AppTheme.captionStyle.copyWith(
                            fontWeight: FontWeight.w700,
                            color: AppTheme.textPrimary,
                            fontSize: 12.5,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (routeSummaryText != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            routeSummaryText,
                            style: AppTheme.captionStyle.copyWith(
                              fontSize: 11,
                              color: telemetryState.routeNoticeKey != null
                                  ? AppTheme.warningColor
                                  : AppTheme.pakistanGreen,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _sessionStatusLabel(TelemetryState telemetryState, bool isUrdu) {
    if (telemetryState.isTrackingActive) {
      return AppStrings.get(isUrdu, 'status_active');
    }
    if (telemetryState.isTrackingPaused) {
      return AppStrings.get(isUrdu, 'status_paused');
    }
    return AppStrings.get(isUrdu, 'status_idle');
  }

  String _precisionSubtitle(TelemetryState telemetryState, bool isUrdu) {
    switch (telemetryState.readiness.permissionState) {
      case LocationPermissionState.grantedFine:
        return AppStrings.get(isUrdu, 'fine_badge');
      case LocationPermissionState.grantedApproximate:
        return AppStrings.get(isUrdu, 'approximate_badge');
      case LocationPermissionState.denied:
      case LocationPermissionState.permanentlyDenied:
        return AppStrings.get(isUrdu, 'unavailable');
    }
  }

  String _formatTime(DateTime dt) {
    return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}:${dt.second.toString().padLeft(2, '0')}';
  }

  Widget _buildOfflineMapsCard(
    BuildContext context,
    OfflineMapState offlineMapState,
    bool isUrdu,
  ) {
    final saved = offlineMapState.savedPackages;
    final routingReadyCount = saved
        .where(
          (pkg) =>
              pkg.coverageStatus == OfflineCoverageStatus.mapAndRoutingReady,
        )
        .length;
    final totalMb = saved.fold<double>(
      0.0,
      (sum, pkg) => sum + pkg.totalActualMb,
    );

    final String summaryText;
    final Color statusColor;
    if (offlineMapState.isDownloading) {
      final pct =
          ((offlineMapState.activeDownload?.overallProgress ?? 0.0) * 100)
              .round();
      summaryText = 'Downloading offline map package ($pct%)...';
      statusColor = AppTheme.pakistanGreen;
    } else if (saved.isEmpty) {
      summaryText =
          'Offline navigation is not ready for this area. Download the required map before travelling.';
      statusColor = AppTheme.warningColor;
    } else if (routingReadyCount > 0) {
      summaryText =
          '${saved.length} saved (${totalMb.toStringAsFixed(1)} MB) • $routingReadyCount ready for offline routing';
      statusColor = AppTheme.pakistanGreen;
    } else {
      summaryText =
          '${saved.length} map-only package saved — offline routing not downloaded';
      statusColor = AppTheme.warningColor;
    }

    return Container(
      padding: const EdgeInsets.all(AppTheme.spacingMedium),
      decoration: BoxDecoration(
        color: AppTheme.surfaceColor,
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
        boxShadow: AppTheme.premiumShadow,
        border: Border.all(color: statusColor.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
                ),
                child: Icon(
                  Icons.download_for_offline_rounded,
                  color: statusColor,
                  size: 20,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      AppStrings.get(isUrdu, 'offline_maps'),
                      style: AppTheme.bodyStyle.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      summaryText,
                      style: AppTheme.captionStyle.copyWith(fontSize: 12),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ElevatedButton.icon(
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const OfflineMapsScreen()),
              );
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.pakistanGreen,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            ),
            icon: const Icon(Icons.map_outlined, size: 18),
            label: Text(
              '${AppStrings.get(isUrdu, 'offline_maps')} / ${AppStrings.get(isUrdu, 'download_map')}',
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLocalTripHistoryCard(
    BuildContext context,
    TelemetryState telemetryState,
    bool isUrdu,
  ) {
    final pending = telemetryState.pendingOutboxCount;
    final trips = telemetryState.tripHistory;
    final isSyncing = telemetryState.isSyncing;
    final notifier = ref.read(telemetryControllerProvider.notifier);

    final String pendingText =
        _formatPendingStatusText(telemetryState, isUrdu);

    final String? syncHintText = switch (telemetryState.syncRunStatus) {
      SyncRunStatus.deferredOffline =>
        AppStrings.get(isUrdu, 'sync_offline_deferred'),
      SyncRunStatus.deferredUnauthenticated =>
        AppStrings.get(isUrdu, 'sync_waiting_signin'),
      SyncRunStatus.retryScheduled =>
        AppStrings.get(isUrdu, 'sync_retry_scheduled'),
      _ => null,
    };

    final Color accentColor = isSyncing
        ? AppTheme.accentBlue
        : (pending > 0 ? AppTheme.warningColor : AppTheme.pakistanGreen);
    final TripHistorySummary? latestTrip = trips.isNotEmpty ? trips.first : null;

    return Container(
      padding: const EdgeInsets.all(AppTheme.spacingMedium),
      decoration: BoxDecoration(
        color: AppTheme.surfaceColor,
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
        boxShadow: AppTheme.premiumShadow,
        border: Border.all(color: accentColor.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
                ),
                child: Icon(
                  isSyncing ? Icons.cloud_sync_rounded : Icons.storage_rounded,
                  color: accentColor,
                  size: 20,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      AppStrings.get(isUrdu, 'local_trip_history'),
                      style: AppTheme.bodyStyle.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      pendingText,
                      style: AppTheme.captionStyle.copyWith(
                        fontSize: 12,
                        color: isSyncing
                            ? AppTheme.accentBlue
                            : (pending > 0
                                ? AppTheme.warningColor
                                : AppTheme.pakistanGreen),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (syncHintText != null && pending > 0 && !isSyncing) ...[
                      const SizedBox(height: 2),
                      Text(
                        syncHintText,
                        style: AppTheme.captionStyle.copyWith(fontSize: 11),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (latestTrip != null)
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.backgroundColor,
                borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${_localizedTripStatus(latestTrip.trip.status, isUrdu)} • ${_formatDateTime(latestTrip.trip.startedAtUtc.toLocal())}',
                          style: AppTheme.captionStyle.copyWith(
                            fontWeight: FontWeight.w600,
                            color: AppTheme.textPrimary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${latestTrip.pointCount} ${AppStrings.get(isUrdu, 'saved_points')} • ${latestTrip.eventCount} ${AppStrings.get(isUrdu, 'events_count')}',
                          style: AppTheme.captionStyle.copyWith(fontSize: 11),
                        ),
                        if (latestTrip.hasSos) ...[
                          const SizedBox(height: 6),
                          _buildTripSosBadge(latestTrip, isUrdu, compact: true),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            )
          else
            Text(
              AppStrings.get(isUrdu, 'no_trips_saved'),
              style: AppTheme.captionStyle.copyWith(fontSize: 12),
            ),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (context, constraints) {
              final canSyncNow = !isSyncing &&
                  telemetryState.networkStatus != NetworkStatus.offline &&
                  pending > 0;
              return Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        unawaited(notifier.refreshPersistenceSummary());
                        _showTripHistoryModal(context, isUrdu);
                      },
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 10,
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                      icon: const Icon(Icons.timeline_rounded, size: 17),
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '${AppStrings.get(isUrdu, 'view_history')} (${trips.length})',
                          maxLines: 1,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: canSyncNow ? notifier.syncNow : null,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.pakistanGreen,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 10,
                        ),
                        visualDensity: VisualDensity.compact,
                      ),
                      icon: isSyncing
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.cloud_upload_rounded, size: 17),
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          isSyncing
                              ? AppStrings.get(isUrdu, 'syncing_now')
                              : AppStrings.get(isUrdu, 'sync_now'),
                          maxLines: 1,
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  void _showTripHistoryModal(BuildContext context, bool isUrdu) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surfaceColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.cornerRadiusLg),
        ),
      ),
      builder: (modalContext) {
        return Consumer(
          builder: (context, modalRef, _) {
            final state = modalRef.watch(telemetryControllerProvider);
            final notifier =
                modalRef.read(telemetryControllerProvider.notifier);
            final trips = state.tripHistory;
            final canSyncNow = !state.isSyncing &&
                state.networkStatus != NetworkStatus.offline &&
                state.pendingOutboxCount > 0;
            return SafeArea(
              child: DraggableScrollableSheet(
                expand: false,
                initialChildSize: 0.72,
                minChildSize: 0.4,
                maxChildSize: 0.92,
                builder: (_, scrollController) {
                  return Padding(
                    padding: const EdgeInsets.all(AppTheme.spacingMedium),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: Container(
                            width: 40,
                            height: 4,
                            margin: const EdgeInsets.only(bottom: 12),
                            decoration: BoxDecoration(
                              color: AppTheme.textSecondary
                                  .withValues(alpha: 0.3),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    AppStrings.get(
                                      isUrdu,
                                      'local_trip_history',
                                    ),
                                    style: AppTheme.titleStyle,
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    _formatPendingStatusText(state, isUrdu),
                                    style: AppTheme.captionStyle.copyWith(
                                      color: state.isSyncing
                                          ? AppTheme.accentBlue
                                          : (state.pendingOutboxCount > 0
                                              ? AppTheme.warningColor
                                              : AppTheme.pakistanGreen),
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            TextButton.icon(
                              onPressed: canSyncNow ? notifier.syncNow : null,
                              icon: state.isSyncing
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(
                                      Icons.cloud_upload_rounded,
                                      size: 16,
                                    ),
                              label: Text(AppStrings.get(isUrdu, 'sync_now')),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Expanded(
                          child: trips.isEmpty
                              ? Center(
                                  child: Text(
                                    AppStrings.get(isUrdu, 'no_trips_saved'),
                                    style: AppTheme.captionStyle,
                                    textAlign: TextAlign.center,
                                  ),
                                )
                              : ListView.separated(
                                  controller: scrollController,
                                  itemCount: trips.length,
                                  separatorBuilder: (_, __) =>
                                      const SizedBox(height: 10),
                                  itemBuilder: (_, index) {
                                    final item = trips[index];
                                    return _buildTripHistoryTile(
                                      item,
                                      state.ephemeralEventLabels,
                                      isUrdu,
                                      notifier,
                                    );
                                  },
                                ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildTripHistoryTile(
    TripHistorySummary summary,
    Map<String, ResolvedPlaceLabel> ephemeralLabels,
    bool isUrdu,
    TelemetryController notifier,
  ) {
    final trip = summary.trip;
    final Color statusColor = switch (trip.status) {
      TripStatus.active => AppTheme.pakistanGreen,
      TripStatus.paused => AppTheme.warningColor,
      TripStatus.needsAttention => AppTheme.warningColor,
      TripStatus.completed || TripStatus.stopped => AppTheme.accentBlue,
      TripStatus.cancelled || TripStatus.planned => AppTheme.textSecondary,
    };

    return Material(
      color: AppTheme.backgroundColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
        side: BorderSide(color: statusColor.withValues(alpha: 0.25)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        onExpansionChanged: (expanded) {
          if (expanded) {
            unawaited(notifier.resolveTripEventLabelsForDisplay(trip.tripId));
          }
        },
        title: Row(
          children: [
            Expanded(
              child: Text(
                '${_localizedTripStatus(trip.status, isUrdu)} • ${_formatDateTime(trip.startedAtUtc.toLocal())}',
                style: AppTheme.bodyStyle.copyWith(
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
            ),
            if (summary.hasSos) ...[
              const SizedBox(width: 6),
              _buildSosStatusPill(summary.effectiveSosStatus, isUrdu),
            ],
          ],
        ),
        subtitle: Text(
          '${summary.pointCount} ${AppStrings.get(isUrdu, 'saved_points')} • ${summary.eventCount} ${AppStrings.get(isUrdu, 'events_count')} • ${summary.pendingOutboxCount} ${AppStrings.get(isUrdu, 'pending_outbox')}',
          style: AppTheme.captionStyle.copyWith(fontSize: 11),
        ),
        children: [
          if (summary.hasSos) ...[
            _buildTripSosBadge(summary, isUrdu),
            const SizedBox(height: 8),
          ],
          if (trip.endedAtUtc != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  'Ended: ${_formatDateTime(trip.endedAtUtc!.toLocal())}',
                  style: AppTheme.captionStyle.copyWith(fontSize: 11),
                ),
              ),
            ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              AppStrings.get(isUrdu, 'trip_timeline'),
              style: AppTheme.captionStyle.copyWith(
                fontWeight: FontWeight.w700,
                color: AppTheme.textPrimary,
              ),
            ),
          ),
          const SizedBox(height: 6),
          for (final event in summary.events)
            Builder(
              builder: (_) {
                final ephemeral = ephemeralLabels[event.eventId];
                final areaText = event.placeLabel ??
                    ephemeral?.displayLabel ??
                    AppStrings.get(isUrdu, 'place_name_unavailable');
                final resolvedText = _formatTimelineEventText(
                  event: event,
                  areaLabel: areaText,
                  isUrdu: isUrdu,
                );
                final coordsHint =
                    (event.latitude != null && event.longitude != null)
                        ? '${event.latitude!.abs().toStringAsFixed(4)}° ${event.latitude! >= 0 ? 'N' : 'S'}, ${event.longitude!.abs().toStringAsFixed(4)}° ${event.longitude! >= 0 ? 'E' : 'W'} • '
                        : '';
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Icon(
                          Icons.fiber_manual_record,
                          size: 8,
                          color: event.eventType == TripEventType.sosActivated
                              ? AppTheme.primaryColor
                              : (event.eventType == TripEventType.sosResolved
                                  ? AppTheme.safeColor
                                  : statusColor),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Text(
                                    resolvedText,
                                    style: AppTheme.captionStyle.copyWith(
                                      fontWeight: FontWeight.w700,
                                      color: AppTheme.textPrimary,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  '${event.eventType.dbValue} • ${event.syncStatus.dbValue}',
                                  style: AppTheme.captionStyle.copyWith(
                                    fontSize: 10,
                                    color: AppTheme.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 1),
                            Text(
                              '$coordsHint${_formatDateTime(event.occurredAtUtc.toLocal())}',
                              style: AppTheme.captionStyle.copyWith(
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
    ),
    );
  }

  Widget _buildSosStatusPill(TripSosStatus sosStatus, bool isUrdu) {
    final isResolved = sosStatus == TripSosStatus.resolved;
    final color = isResolved ? AppTheme.safeColor : AppTheme.primaryColor;
    final label = AppStrings.get(
      isUrdu,
      isResolved ? 'sos_badge_resolved' : 'sos_badge_active',
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusPill),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  Widget _buildTripSosBadge(
    TripHistorySummary summary,
    bool isUrdu, {
    bool compact = false,
  }) {
    final sosStatus = summary.effectiveSosStatus;
    if (sosStatus == TripSosStatus.none) return const SizedBox.shrink();

    final isResolved = sosStatus == TripSosStatus.resolved;
    final accentColor = isResolved ? AppTheme.safeColor : AppTheme.primaryColor;
    final triggeredAt = summary.effectiveSosTriggeredAtUtc;
    final resolvedAt = summary.effectiveSosResolvedAtUtc;

    String detailText;
    if (isResolved) {
      final prefix = AppStrings.get(isUrdu, 'sos_triggered_resolved_prefix');
      if (triggeredAt != null && resolvedAt != null) {
        detailText =
            '$prefix • ${_formatTime(triggeredAt.toLocal())} → ${_formatTime(resolvedAt.toLocal())}';
      } else if (resolvedAt != null) {
        detailText = '$prefix • ${_formatTime(resolvedAt.toLocal())}';
      } else {
        detailText = prefix;
      }
    } else {
      final prefix = AppStrings.get(isUrdu, 'sos_triggered_at_prefix');
      detailText = triggeredAt != null
          ? '$prefix • ${_formatTime(triggeredAt.toLocal())}'
          : AppStrings.get(isUrdu, 'sos_badge_active');
    }

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 10,
        vertical: compact ? 5 : 8,
      ),
      decoration: BoxDecoration(
        color: accentColor.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
        border: Border.all(color: accentColor.withValues(alpha: 0.32)),
      ),
      child: Row(
        mainAxisSize: compact ? MainAxisSize.min : MainAxisSize.max,
        children: [
          Icon(
            isResolved
                ? Icons.verified_user_rounded
                : Icons.warning_amber_rounded,
            size: compact ? 14 : 16,
            color: accentColor,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              detailText,
              style: AppTheme.captionStyle.copyWith(
                color: accentColor,
                fontWeight: FontWeight.w700,
                fontSize: compact ? 11 : 11.5,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  String _formatTimelineEventText({
    required TripEventRecord event,
    required String areaLabel,
    required bool isUrdu,
  }) {
    if (event.eventType == TripEventType.sosActivated) {
      return '${AppStrings.get(isUrdu, 'evt_sos_activated')} • $areaLabel';
    }
    if (event.eventType == TripEventType.sosResolved) {
      final note = event.newValue?.trim();
      final base = '${AppStrings.get(isUrdu, 'evt_sos_resolved')} • $areaLabel';
      return (note != null && note.isNotEmpty) ? '$base ($note)' : base;
    }
    if (event.eventType == TripEventType.movementStopped) {
      return '${AppStrings.get(isUrdu, 'stopped_moving_near')} $areaLabel';
    }
    if (event.eventType == TripEventType.movementResumed) {
      int? stopSec;
      final rawPayload = event.payloadJson;
      if (rawPayload != null && rawPayload.isNotEmpty) {
        try {
          final decoded = jsonDecode(rawPayload);
          if (decoded is Map<String, dynamic>) {
            stopSec = (decoded['stop_duration_sec'] as num?)?.toInt();
          }
        } catch (_) {}
      }
      final base = '${AppStrings.get(isUrdu, 'started_moving_near')} $areaLabel';
      if (stopSec == null || stopSec <= 0) return base;
      final mins = stopSec ~/ 60;
      final secs = stopSec % 60;
      final durText = mins > 0 ? '${mins}m ${secs}s' : '${secs}s';
      return '$base (${AppStrings.get(isUrdu, 'stopped_for_prefix')} $durText)';
    }
    return areaLabel;
  }

  String _formatPendingStatusText(TelemetryState telemetryState, bool isUrdu) {
    final pending = telemetryState.pendingOutboxCount;
    final trips = telemetryState.tripHistory;
    if (telemetryState.isSyncing) {
      return AppStrings.get(isUrdu, 'syncing_now');
    }
    if (pending == 1) {
      return AppStrings.get(isUrdu, 'records_waiting_sync_one');
    }
    if (pending > 1) {
      return '$pending ${AppStrings.get(isUrdu, 'records_waiting_sync_many')}';
    }
    if (trips.isNotEmpty) {
      return AppStrings.get(isUrdu, 'all_records_synced');
    }
    return AppStrings.get(isUrdu, 'no_pending_outbox');
  }

  String _labelSourceBadge(PlaceLabelSource source, bool isUrdu) {
    return switch (source) {
      PlaceLabelSource.temporaryDisplay =>
        AppStrings.get(isUrdu, 'temporary_label_badge'),
      PlaceLabelSource.permanentMapbox ||
      PlaceLabelSource.osmNominatim =>
        AppStrings.get(isUrdu, 'saved_label_badge'),
      PlaceLabelSource.approvedDataset ||
      PlaceLabelSource.offlineSearch =>
        AppStrings.get(isUrdu, 'offline_dataset_label_badge'),
      PlaceLabelSource.unresolved =>
        AppStrings.get(isUrdu, 'unresolved_label_badge'),
    };
  }

  String _localizedTripStatus(TripStatus status, bool isUrdu) {
    return switch (status) {
      TripStatus.active => AppStrings.get(isUrdu, 'trip_status_active'),
      TripStatus.paused => AppStrings.get(isUrdu, 'trip_status_paused'),
      TripStatus.stopped => AppStrings.get(isUrdu, 'trip_status_stopped'),
      TripStatus.completed => AppStrings.get(isUrdu, 'trip_status_completed'),
      TripStatus.needsAttention =>
        AppStrings.get(isUrdu, 'trip_status_needs_attention'),
      TripStatus.cancelled => AppStrings.get(isUrdu, 'trip_status_cancelled'),
      TripStatus.planned => AppStrings.get(isUrdu, 'trip_status_planned'),
    };
  }

  String _formatDateTime(DateTime localDt) {
    final m = localDt.month.toString().padLeft(2, '0');
    final d = localDt.day.toString().padLeft(2, '0');
    return '$d/$m ${_formatTime(localDt)}';
  }

  Widget _buildTelemetryCard({
    required IconData icon,
    required String title,
    required String value,
    required String subtitle,
    Color? valueColor,
    required Color iconColor,
    bool singleLineHeader = false,
  }) {
    return Container(
      padding: const EdgeInsets.all(AppTheme.spacingMedium),
      decoration: BoxDecoration(
        color: AppTheme.surfaceColor,
        borderRadius: BorderRadius.circular(AppTheme.cornerRadiusMd),
        boxShadow: AppTheme.premiumShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: iconColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(AppTheme.cornerRadiusSm),
                ),
                child: Icon(icon, color: iconColor, size: 16),
              ),
              const SizedBox(width: AppTheme.spacingSmall),
              Expanded(
                child: singleLineHeader
                    ? FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          title,
                          style: AppTheme.captionStyle.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                          maxLines: 1,
                          softWrap: false,
                        ),
                      )
                    : Text(
                        title,
                        style: AppTheme.captionStyle.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 2,
                        softWrap: true,
                        overflow: TextOverflow.ellipsis,
                      ),
              ),
            ],
          ),
          const SizedBox(height: AppTheme.spacingMedium),
          Text(
            value,
            style: AppTheme.titleStyle.copyWith(
              color: valueColor ?? AppTheme.textPrimary,
              fontSize: 16,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            style: AppTheme.captionStyle.copyWith(fontSize: 11),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}
